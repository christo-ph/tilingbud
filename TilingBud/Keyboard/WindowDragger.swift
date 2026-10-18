// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowDragger.swift
//  TilingBud
//
//  Moves or resizes a window from anywhere inside it while a modifier key is held (`[keyboard] drag_windows`), as
//  yabai's `mouse_modifier` and OmniWM do. An event tap takes the presses with the modifier held, so the app under the
//  pointer never sees them; the window is moved through Accessibility on a queue of its own, the newest frame only.
//  Where the window is let go, the layout decides as after a drag at the title bar (swap, insert, dock).
//

import AppKit
import os

/// What a drag does to the window's frame: the pointer's way added to the frame it had at the press. A resize moves the
/// corner nearest to where the press was and keeps the opposite one.
nonisolated struct WindowDrag: Equatable {
    enum Kind: Equatable {
        case move
        /// The corner that follows the pointer: on the left or right, at the top or bottom
        case resize(left: Bool, top: Bool)
    }

    let kind: Kind
    let startPointer: CGPoint
    let startFrame: CGRect

    /// A resize never makes the window smaller than this
    static let minimumSize = CGSize(width: 120, height: 80)

    /// The resize for a press at `point`: the corner of the quarter of the window the press is in
    static func resize(at point: CGPoint, in frame: CGRect) -> Kind {
        .resize(left: point.x < frame.midX, top: point.y < frame.midY)
    }

    /// The window's frame with the pointer at `pointer` (window server coordinates, origin at the top left)
    func frame(at pointer: CGPoint) -> CGRect {
        let dx = pointer.x - startPointer.x
        let dy = pointer.y - startPointer.y
        switch kind {
        case .move:
            return startFrame.offsetBy(dx: dx, dy: dy)
        case .resize(let left, let top):
            var minX = startFrame.minX, maxX = startFrame.maxX, minY = startFrame.minY, maxY = startFrame.maxY
            if left { minX = min(minX + dx, maxX - Self.minimumSize.width) } else { maxX = max(maxX + dx, minX + Self.minimumSize.width) }
            if top { minY = min(minY + dy, maxY - Self.minimumSize.height) } else { maxY = max(maxY + dy, minY + Self.minimumSize.height) }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }
}

/// Sets the dragged window's frame on a queue of its own: an app that answers Accessibility slowly delays only its own
/// window, and frames that arrive while one is being set are dropped for the newest.
nonisolated final class DraggedWindowMover: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.quantor.TilingBud.window-drag", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (frame: CGRect, resizes: Bool)?
    private var isScheduled = false
    /// Only touched on `queue`
    private var control: WindowFrameControl?

    func begin(_ makeControl: @escaping @Sendable () -> WindowFrameControl?) {
        queue.async { self.control = makeControl() }
    }

    func set(_ frame: CGRect, resizes: Bool) {
        lock.lock()
        pending = (frame, resizes)
        let mustSchedule = !isScheduled
        isScheduled = true
        lock.unlock()
        guard mustSchedule else { return }
        queue.async {
            self.lock.lock()
            let next = self.pending
            self.pending = nil
            self.isScheduled = false
            self.lock.unlock()
            guard let next, let control = self.control else { return }
            control.setPosition(next.frame.origin)
            if next.resizes { control.setSize(next.frame.size) }
        }
    }

    /// Calls `done` on the main queue once every frame set before is applied
    func end(then done: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            self.control = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
    }
}

@MainActor
final class WindowDragger {

    /// The window under a point: its ID, app and frame (window server coordinates)
    struct Target: Equatable {
        let windowID: Int
        let pid: Int
        let frame: CGRect
    }

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "drag")

    private let windowAt: (CGPoint) -> Target?
    private let makeControl: @Sendable (Int, Int) -> WindowFrameControl?
    /// False in tests: no tap takes the real mouse presses
    private let usesEventTap: Bool
    private let mover = DraggedWindowMover()

    /// A drag began on a window: the window, where the press was, and whether it moves (left button) or resizes
    var onStarted: ((Int, CGPoint, Bool) -> Void)?
    /// The pointer moved during a drag with the left button
    var onMoved: ((CGPoint) -> Void)?
    /// A drag ended with the window's last frame set: the window, where the pointer was let go
    var onEnded: ((Int, CGPoint) -> Void)?

    private var config = KeyboardConfig()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var active: (button: CGMouseButton, drag: WindowDrag, windowID: Int)?

    /// Whether a window is being dragged now (the layout waits while it is)
    var isDragging: Bool { active != nil }

    /// - Parameter windowAt: The window under a point; nil reads the window list
    init(windowAt: ((CGPoint) -> Target?)? = nil,
         makeControl: @escaping @Sendable (Int, Int) -> WindowFrameControl? = WindowDragger.systemControl,
         usesEventTap: Bool = true) {
        self.windowAt = windowAt ?? { WindowDragger.systemWindow(at: $0, ownWindows: WindowDragger.ownTitledWindows()) }
        self.makeControl = makeControl
        self.usesEventTap = usesEventTap
    }

    /// Starts or stops taking presses for the configuration
    func apply(_ newConfig: KeyboardConfig) {
        config = newConfig
        if config.dragWindows && usesEventTap { startTap() } else { stopTap() }
    }

    // MARK: - Events

    /// Handles one mouse event; true when it was taken (the app under the pointer does not get it)
    func handle(_ type: CGEventType, location: CGPoint, flags: CGEventFlags) -> Bool {
        if let active {
            switch (type, active.button) {
            case (.leftMouseDragged, .left), (.rightMouseDragged, .right):
                drag(to: location)
                return true
            case (.leftMouseUp, .left), (.rightMouseUp, .right):
                drag(to: location)
                end(at: location)
                return true
            default:
                return false
            }
        }
        let button: CGMouseButton
        switch type {
        case .leftMouseDown: button = .left
        case .rightMouseDown where config.rightDrag == .resize: button = .right
        default: return false
        }
        guard config.dragWindows, config.dragModifier.isHeld(in: flags), let target = windowAt(location) else { return false }
        let kind: WindowDrag.Kind = button == .left ? .move : WindowDrag.resize(at: location, in: target.frame)
        active = (button, WindowDrag(kind: kind, startPointer: location, startFrame: target.frame), target.windowID)
        let makeControl = makeControl
        mover.begin { makeControl(target.windowID, target.pid) }
        onStarted?(target.windowID, location, button == .left)
        return true
    }

    private func drag(to location: CGPoint) {
        guard let active else { return }
        let resizes = active.drag.kind != .move
        mover.set(active.drag.frame(at: location), resizes: resizes)
        if !resizes { onMoved?(location) }
    }

    private func end(at location: CGPoint) {
        guard let active else { return }
        self.active = nil
        let windowID = active.windowID
        mover.end { [weak self] in self?.onEnded?(windowID, location) }
    }

    // MARK: - Event tap

    private func startTap() {
        guard tap == nil else { return }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: windowDragTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Self.logger.error("event tap for dragging windows not created (Accessibility missing?)")
            return
        }
        tap = port
        runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func stopTap() {
        if let active { end(at: active.drag.startPointer) }
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        self.tap = nil
        runLoopSource = nil
    }

    /// macOS turns a tap off that took too long; it is turned on again
    fileprivate func tapWasDisabled() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    // MARK: - System

    /// The frontmost window under the point, from the window list (front to back): a window of another app at the
    /// normal or a floating level (below the Dock and the menu bar), or one of TilingBud's titled windows. Its borders,
    /// bars and panels are passed over.
    nonisolated static func systemWindow(at point: CGPoint, ownWindows: Set<Int>) -> Target? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, (0..<Self.dockLayer).contains(layer),
                  let pid = info[kCGWindowOwnerPID as String] as? Int,
                  let id = info[kCGWindowNumber as String] as? Int, pid != ownPid || ownWindows.contains(id),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            return Target(windowID: id, pid: pid, frame: frame)
        }
        return nil
    }

    /// The Dock's window level; menu bar and status items lie above it
    private nonisolated static let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
    private nonisolated static let ownPid = Int(ProcessInfo.processInfo.processIdentifier)

    /// TilingBud's windows a user can drag (Settings and the other titled ones)
    static func ownTitledWindows() -> Set<Int> {
        Set(NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.map(\.windowNumber))
    }

    /// TilingBud's own windows are moved by AppKit (Accessibility calls to the own process can hang), others through
    /// Accessibility
    nonisolated static func systemControl(windowID: Int, pid: Int) -> WindowFrameControl? {
        pid == ownPid ? OwnWindowFrameControl(windowNumber: windowID) : AXFrameControl(windowID: windowID, pid: pid, api: .system, timeout: 0.25)
    }
}

/// One of TilingBud's windows, moved on the main queue through AppKit
nonisolated final class OwnWindowFrameControl: WindowFrameControl {
    private let windowNumber: Int
    let attributes = WindowAttributes(role: TilingEligibility.windowRole, subrole: TilingEligibility.standardWindowSubrole,
                                      isMinimized: false, isFullScreen: false)

    init(windowNumber: Int) {
        self.windowNumber = windowNumber
    }

    func currentFrame() -> CGRect? { nil }

    func setPosition(_ position: CGPoint) {
        let number = windowNumber
        DispatchQueue.main.async {
            guard let window = NSApp.window(withWindowNumber: number), let height = NSScreen.screens.first?.frame.height else { return }
            window.setFrameOrigin(CGPoint(x: position.x, y: height - position.y - window.frame.height))
        }
    }

    func setSize(_ size: CGSize) {
        let number = windowNumber
        DispatchQueue.main.async {
            guard let window = NSApp.window(withWindowNumber: number) else { return }
            // The top left corner stays where `setPosition` put it
            var frame = window.frame
            frame.origin.y += frame.height - size.height
            frame.size = size
            window.setFrame(frame, display: true)
        }
    }

    func suppressAnimations() -> (() -> Void)? { nil }
}

/// C callback of the event tap; runs on the main run loop
private let windowDragTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let dragger = Unmanaged<WindowDragger>.fromOpaque(userInfo).takeUnretainedValue()
    return MainActor.assumeIsolated {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            dragger.tapWasDisabled()
            return Unmanaged.passUnretained(event)
        }
        return dragger.handle(type, location: event.location, flags: event.flags) ? nil : Unmanaged.passUnretained(event)
    }
}
