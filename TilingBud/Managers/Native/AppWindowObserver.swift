// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppWindowObserver.swift
//  TilingBud
//
//  Accessibility notifications of every regular app: a window was created, closed, minimized or
//  restored, the focused window changed, or a window moved or changed its size (macOS's own tiling
//  arranges windows without a mouse drag and without another event). The window server's own "window created" event does
//  not arrive on macOS 26.6.2, and polling finds a new window only up to a poll interval later, so
//  managed spaces would take new windows in late. AeroSpace, Amethyst and yabai observe the same
//  notifications.
//

import AppKit
@preconcurrency import ApplicationServices   // AXUIElement is handed to the window ID queue; the API is thread-safe
import os

nonisolated final class AppWindowObserver: @unchecked Sendable {

    /// Notifications registered on each application element
    static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification
    ]

    /// Registered on each application element too, once per app and not per window; reported with the window's ID
    /// apart from the others, since they arrive in bursts while a window moves and need no new snapshot
    static let frameNotifications = [kAXWindowMovedNotification, kAXWindowResizedNotification]

    /// Registered on each application element as well (yabai does the same): a window's title changed. The window
    /// server's title event does not arrive (`connection-event-numbers`), so without this a title came only with the
    /// safety-net re-read
    // macos-behavior: ax-title-changed-notification
    static let titleNotification = kAXTitleChangedNotification

    /// How long an app may take to answer a registration before it is skipped
    static let messagingTimeout: Float = 0.5

    /// An app that is still starting (Chromium apps) accepts no notification yet: the registration is tried again this
    /// many times, `retryPause` apart
    static let registrationRetries = 3
    static let retryPause: DispatchTimeInterval = .milliseconds(150)

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "events")

    private let lock = NSLock()
    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Registrations talk to other apps and can be slow: they run here, not on the main thread
    private let queue = DispatchQueue(label: "TilingBud.appWindowObserver")
    /// The window ID of a moved or resized window is a message to its app: looked up here, one after another so the
    /// changes are reported in the order they came, instead of on the main thread
    // macos-behavior: ax-get-window-asks-the-app
    private let windowIDQueue = DispatchQueue(label: "TilingBud.appWindowObserver.windowIDs")
    private let onEvent: @Sendable () -> Void
    private let onFrameChange: @Sendable (Int) -> Void
    private let onWindowCreated: @Sendable (Int?) -> Void
    private let onTitleChange: @Sendable () -> Void
    private let windowID: @Sendable (AXUIElement) -> Int?
    /// Window IDs already looked up, by element; only touched on `windowIDQueue`. A window's ID never changes, and the
    /// lookup is a message to its app: a row that slides sends a move notification for every window and frame, and
    /// asking each time took as long as the moves themselves in iTerm (sampled)
    private var knownIDs: [Element: Int] = [:]
    /// Limit: emptied whole at this size instead of following closed windows; elements of closed windows are dead
    private static let knownIDsLimit = 512

    /// An element as a dictionary key: equal and hashed as Accessibility compares elements
    private struct Element: Hashable {
        let element: AXUIElement
        static func == (a: Element, b: Element) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    /// Registers the app's notifications; false if none could be registered. Replaced in tests.
    var register: (pid_t) -> Bool = { _ in false }

    /// - Parameters:
    ///   - onEvent: Called on the main thread for every notification but a frame change
    ///   - onFrameChange: Called on the main thread with the window's ID when a window moved or changed its size, in the
    ///     order of the notifications
    ///   - onWindowCreated: Called on the main thread with the ID of a new window (nil when it cannot be read); without
    ///     it, a new window is reported through `onEvent`
    ///   - onTitleChange: Called on the main thread when a title changed; without it, through `onEvent`
    ///   - windowID: The window server's ID of a window element
    init(onEvent: @escaping @Sendable () -> Void,
         onFrameChange: @escaping @Sendable (Int) -> Void = { _ in },
         onWindowCreated: (@Sendable (Int?) -> Void)? = nil,
         onTitleChange: (@Sendable () -> Void)? = nil,
         windowID: @escaping @Sendable (AXUIElement) -> Int? = { _ in nil }) {
        self.onEvent = onEvent
        self.onFrameChange = onFrameChange
        self.onWindowCreated = onWindowCreated ?? { _ in onEvent() }
        self.onTitleChange = onTitleChange ?? onEvent
        self.windowID = windowID
        register = { [unowned self] pid in registerNow(pid) }
    }

    /// Observes every regular app that runs now and every one that starts later.
    @MainActor
    func start() {
        guard AXIsProcessTrusted() else { return }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != ownPid {
            observe(app.processIdentifier)
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.activationPolicy == .regular else { return }
                self?.observe(app.processIdentifier)
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.forget(app.processIdentifier)
            }
        ]
    }

    @MainActor
    func stop() {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        lock.lock()
        let all = observers
        observers.removeAll()
        lock.unlock()
        for observer in all.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
    }

    /// Registers the app's notifications on the observer queue, again up to `registrationRetries` times while it
    /// accepts none
    func observe(_ pid: pid_t, retriesLeft: Int = AppWindowObserver.registrationRetries) {
        queue.async { [self] in
            lock.lock()
            let known = observers[pid] != nil
            lock.unlock()
            guard !known, !register(pid) else { return }
            guard retriesLeft > 0 else {
                Self.logger.info("app \(pid, privacy: .public) accepted no Accessibility notification, not observed")
                return
            }
            queue.asyncAfter(deadline: .now() + Self.retryPause) { [self] in observe(pid, retriesLeft: retriesLeft - 1) }
        }
    }

    private func registerNow(_ pid: pid_t) -> Bool {
        var created: AXObserver?
        guard AXObserverCreate(pid, appWindowObserverCallback, &created) == .success, let observer = created else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var registered = 0
        for name in Self.appNotifications where AXObserverAddNotification(observer, app, name as CFString, refcon) == .success {
            registered += 1
        }
        for name in Self.frameNotifications + [Self.titleNotification] {
            AXObserverAddNotification(observer, app, name as CFString, refcon)
        }
        guard registered > 0 else { return false }
        // Windows that exist already report when they close
        let windows: [AXUIElement] = AXWindowAccess.attribute(kAXWindowsAttribute, of: app) ?? []
        for window in windows { watchClosing(of: window, with: observer) }

        lock.lock()
        observers[pid] = observer
        lock.unlock()
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        return true
    }

    private func forget(_ pid: pid_t) {
        lock.lock()
        let observer = observers.removeValue(forKey: pid)
        lock.unlock()
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
    }

    /// Reports a moved or resized window once its ID is known
    func frameChanged(_ element: AXUIElement) {
        windowIDQueue.async { [self] in
            guard let id = knownIDs[Element(element: element)] ?? windowID(element) else { return }
            if knownIDs.count >= Self.knownIDsLimit { knownIDs.removeAll() }
            knownIDs[Element(element: element)] = id
            DispatchQueue.main.async { [onFrameChange] in onFrameChange(id) }
        }
    }

    /// Reports a new window with its ID, looked up in order with the frame changes
    func windowCreated(_ element: AXUIElement) {
        windowIDQueue.async { [self] in
            let id = windowID(element)
            DispatchQueue.main.async { [onWindowCreated] in onWindowCreated(id) }
        }
    }

    /// "Closed" is only sent to the window itself, so every window registers for it.
    private func watchClosing(of window: AXUIElement, with observer: AXObserver) {
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString,
                                  Unmanaged.passUnretained(self).toOpaque())
    }

    func received(_ notification: String, element: AXUIElement, observer: AXObserver) {
        if Self.frameNotifications.contains(where: { $0 as String == notification }) {
            frameChanged(element)
            return
        }
        if notification == Self.titleNotification as String {
            onTitleChange()
            return
        }
        if notification == kAXWindowCreatedNotification as String {
            // Registered right here: the element and observer belong to this run loop callback
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            watchClosing(of: element, with: observer)
            windowCreated(element)
            return
        }
        onEvent()
    }
}

/// C callback of the Accessibility observers; runs on the main run loop.
nonisolated private let appWindowObserverCallback: AXObserverCallback = { observer, element, notification, refcon in
    guard let refcon else { return }
    Unmanaged<AppWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
        .received(notification as String, element: element, observer: observer)
}
