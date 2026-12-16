// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AXWindowAccess.swift
//  TilingBud
//
//  Accessibility helpers for windows of other applications: finding the AX element for a
//  window ID (also for windows on other spaces) and reading/setting basic attributes.
//
//  Windows on other spaces are not listed in an app's `AXWindows`. They are reached through
//  the focused/main window attributes and, as last resort, by trying element IDs directly
//  with a remote token, within a small time budget.
//

import Foundation
import ApplicationServices

nonisolated enum AXWindowAccess {

    /// Time allowed for the brute-force search of other-space windows
    static let searchBudget: TimeInterval = 0.25

    /// Longest wait for one Accessibility call to another app, unless an element sets its own
    static let processMessagingTimeout: Float = 1.0

    /// A timeout set on the system-wide element becomes the default of every Accessibility call
    /// of this process (Vorssaint relies on this, their issue #938); per-element timeouts still
    /// override it. Without it a hung app stalls each call for the system default of about 6 s.
    static func capMessagingTimeoutForProcess() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), processMessagingTimeout)
    }

    /// Finds the accessibility element of a window.
    ///
    /// Returns nil for this app's own windows (Accessibility calls to the calling process can
    /// hang or crash), when Accessibility is not granted, or when the window cannot be reached.
    static func element(forWindowID windowID: Int, pid: Int, api: SkyLightAPI) -> AXUIElement? {
        guard pid != Int(ProcessInfo.processInfo.processIdentifier),
              AXIsProcessTrusted(),
              let getWindow = api.axUIElementGetWindow else {
            return nil
        }
        let wanted = UInt32(truncatingIfNeeded: windowID)

        func matches(_ element: AXUIElement) -> Bool {
            var id: UInt32 = 0
            return getWindow(element, &id) == .success && id == wanted
        }

        // 0. The element found before, if it still names the window (a closed window's element answers no ID)
        if let kept = keptElements.element(for: windowID), matches(kept) { return kept }
        guard let found = search(pid: pid, matches: matches, api: api) else { return nil }
        keptElements.keep(found, for: windowID)
        return found
    }

    /// Elements found by window ID: asking for one window costs one message to the app, listing its windows one
    /// message per window (yabai and AeroSpace keep them the same way); a third of the main thread during space
    /// switches went into the listing (sampled)
    static let keptElements = KeptElements()

    private static func search(pid: Int, matches: (AXUIElement) -> Bool, api: SkyLightAPI) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid_t(pid))

        // 1. Windows the app lists (current space)
        if let windows: [AXUIElement] = attribute(kAXWindowsAttribute, of: app),
           let found = windows.first(where: matches) {
            return found
        }
        // 2. Focused and main window are not filtered by space
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let candidate: AXUIElement = attribute(name, of: app), matches(candidate) { return candidate }
        }
        // 3. Try element IDs directly
        return searchByRemoteToken(pid: pid_t(pid), matches: matches, api: api)
    }

    /// Accessibility elements by window ID, safe to use from any thread
    final class KeptElements: @unchecked Sendable {
        private let lock = NSLock()
        private var elements: [Int: AXUIElement] = [:]
        /// Limit: emptied whole at this size instead of following closed windows; a stale entry fails its check
        private static let limit = 512

        func element(for windowID: Int) -> AXUIElement? { lock.withLock { elements[windowID] } }

        func keep(_ element: AXUIElement, for windowID: Int) {
            lock.withLock {
                if elements.count >= Self.limit { elements.removeAll() }
                elements[windowID] = element
            }
        }
    }

    /// Whether the app refuses every Accessibility call: some apps answer `kAXErrorAPIDisabled` for their own element
    /// although TilingBud is trusted, so none of their windows can be found, read or moved
    // macos-behavior: app-refuses-accessibility
    static func refusesAccessibility(pid: Int) -> Bool {
        guard pid != Int(ProcessInfo.processInfo.processIdentifier), AXIsProcessTrusted() else { return false }
        var value: CFTypeRef?
        let app = AXUIElementCreateApplication(pid_t(pid))
        return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value) == .apiDisabled
    }

    /// The 20 byte token that addresses element `index` of a process: pid, 0, a fixed marker, ID.
    // macos-behavior: ax-remote-token
    static func remoteToken(pid: pid_t, elementID: UInt64) -> Data {
        var data = Data(count: 20)
        var pidValue = pid
        var zero: Int32 = 0
        var marker: Int32 = 0x636f636f
        var id = elementID
        data.replaceSubrange(0..<4, with: Data(bytes: &pidValue, count: 4))
        data.replaceSubrange(4..<8, with: Data(bytes: &zero, count: 4))
        data.replaceSubrange(8..<12, with: Data(bytes: &marker, count: 4))
        data.replaceSubrange(12..<20, with: Data(bytes: &id, count: 8))
        return data
    }

    private static func searchByRemoteToken(pid: pid_t, matches: (AXUIElement) -> Bool, api: SkyLightAPI) -> AXUIElement? {
        guard let create = api.axUIElementCreateWithRemoteToken else { return nil }
        return firstWindow(element: { create(remoteToken(pid: pid, elementID: $0) as CFData)?.takeRetainedValue() },
                           matches: matches, role: { attribute(kAXRoleAttribute, of: $0) },
                           deadline: Date().addingTimeInterval(searchBudget))
    }

    /// The first element, by element ID, that answers with the window's ID and is a window. An app's menu bar and the
    /// buttons in a window's title bar answer with the window's ID too, and the menu bar comes first: placing it moves
    /// nothing. Only elements that answer with the window's ID are asked for their role: asking an application element
    /// for it switches Chromium apps into full accessibility for the rest of their life (seen by Vorssaint, their
    /// issue #953).
    // macos-behavior: ax-window-id-of-menu-bar
    static func firstWindow<Element>(element: (UInt64) -> Element?, matches: (Element) -> Bool,
                                     role: (Element) -> String?, deadline: Date) -> Element? {
        var elementID: UInt64 = 0
        while Date() < deadline && elementID < 5000 {
            defer { elementID += 1 }
            if let candidate = element(elementID), matches(candidate), role(candidate) == kAXWindowRole { return candidate }
        }
        return nil
    }

    // MARK: - Attributes and actions

    static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func isMinimized(_ element: AXUIElement) -> Bool {
        (attribute(kAXMinimizedAttribute, of: element) as Bool?) ?? false
    }

    static func setMinimized(_ minimized: Bool, on element: AXUIElement) {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, minimized as CFBoolean)
    }

    /// The window attributes read in one message to the app (`readTogether`), in this order
    // macos-behavior: ax-full-screen-attribute
    static let attributesReadTogether = [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, "AXFullScreen",
                                         kAXZoomButtonAttribute]

    /// Attributes that decide whether a window can be tiled. Role, subrole, minimized, full screen and the zoom button
    /// come in one message to the app (a starting app took 220 ms for the role alone); whether the size can be set,
    /// whether the zoom button is enabled and the app's main window need calls of their own.
    static func attributes(of element: AXUIElement, pid: pid_t) -> WindowAttributes {
        attributes(from: readTogether(attributesReadTogether, of: element),
                   isSizeSettable: isSettable(kAXSizeAttribute, on: element),
                   isEnabled: { attribute(kAXEnabledAttribute, of: $0) },
                   isMainWindow: isMainWindow(element, pid: pid))
    }

    /// Builds the attributes from the values of `attributesReadTogether` (nil where one could not be read)
    ///
    /// - Parameter isEnabled: Whether the zoom button is enabled; nil when it cannot be read
    static func attributes(from values: [CFTypeRef?], isSizeSettable: Bool?, isEnabled: (AXUIElement) -> Bool?,
                           isMainWindow: Bool?) -> WindowAttributes {
        func value<T>(_ index: Int) -> T? { index < values.count ? values[index] as? T : nil }
        let zoomButton = values.count > 4 ? values[4].flatMap(asElement) : nil
        return WindowAttributes(
            role: value(0),
            subrole: value(1),
            isMinimized: value(2) ?? false,
            isFullScreen: value(3) ?? false,
            isResizable: (isSizeSettable ?? true) && zoomButtonWorks(zoomButton, isEnabled: isEnabled),
            isMainWindow: isMainWindow)
    }

    private static func asElement(_ value: CFTypeRef) -> AXUIElement? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    /// Several attributes of an element in one message to its app; nil for each one that could not be read
    static func readTogether(_ names: [String], of element: AXUIElement) -> [CFTypeRef?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success,
              let array = values as? [CFTypeRef], array.count == names.count else {
            return names.map { _ in nil }
        }
        // An attribute that could not be read comes back as an AXValue holding its error
        return array.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
    }

    /// Whether the window's zoom (green) button is enabled; true for a window without one. A disabled zoom button marks
    /// a window of fixed size even where its size attribute reads as settable (Finder's copy window).
    // macos-behavior: zoom-button-marks-fixed-size
    static func zoomButtonWorks(_ button: AXUIElement?, isEnabled: (AXUIElement) -> Bool?) -> Bool {
        guard let button else { return true }
        return isEnabled(button) ?? true
    }

    /// Whether the app allows an attribute to be set; nil when the answer cannot be read.
    static func isSettable(_ name: String, on element: AXUIElement) -> Bool? {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }

    /// Whether the window is its app's main window; nil when the app has none or does not tell.
    static func isMainWindow(_ element: AXUIElement, pid: pid_t) -> Bool? {
        let app = AXUIElementCreateApplication(pid)
        guard let main: AXUIElement = attribute(kAXMainWindowAttribute, of: app) else { return nil }
        return CFEqual(main, element)
    }

    static func point(_ name: String, of element: AXUIElement) -> CGPoint? {
        guard let value: AXValue = attribute(name, of: element), AXValueGetType(value) == .cgPoint else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    static func size(_ name: String, of element: AXUIElement) -> CGSize? {
        guard let value: AXValue = attribute(name, of: element), AXValueGetType(value) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    /// Raises the window within its application's window stack.
    @discardableResult
    static func raise(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    /// Longest walk from an element up to its window
    static let roleChainLimit = 12

    /// Roles of the app's element at a point (top-left origin) and of its parents up to the window,
    /// innermost first. Nil for this app's own process or when the app does not answer within the
    /// process's messaging timeout.
    static func roleChain(at point: CGPoint, pid: Int) -> [String]? {
        guard pid != Int(ProcessInfo.processInfo.processIdentifier) else { return nil }
        let app = AXUIElementCreateApplication(pid_t(pid))
        AXUIElementSetMessagingTimeout(app, processMessagingTimeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        var roles: [String] = []
        for _ in 0..<roleChainLimit {
            let role: String? = attribute(kAXRoleAttribute, of: element)
            roles.append(role ?? "")
            guard role != kAXWindowRole, let parent: AXUIElement = attribute(kAXParentAttribute, of: element) else { break }
            element = parent
        }
        return roles
    }

    /// The app and window a click at a point (top-left origin) reaches, as Accessibility routes it; no window for an
    /// element outside any (Finder's desktop). Nil when Accessibility is not granted or no app answers within the
    /// messaging timeout; the caller makes sure no window of this process takes the click (calls to it can hang).
    ///
    /// - Parameter pid: The app to ask what it has at the point, whatever covers it; nil asks where the click goes
    static func clickTarget(at point: CGPoint, inApp pid: Int? = nil, api: SkyLightAPI) -> (pid: Int, windowID: Int?)? {
        guard AXIsProcessTrusted(), pid != Int(ProcessInfo.processInfo.processIdentifier),
              let getWindow = api.axUIElementGetWindow else { return nil }
        let asked = pid.map { AXUIElementCreateApplication(pid_t($0)) } ?? AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(asked, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &pid) == .success else { return nil }
        var id: UInt32 = 0
        // Any element inside a window answers with the window's ID (`ax-window-id-of-menu-bar`)
        return (Int(pid), getWindow(hit, &id) == .success && id != 0 ? Int(id) : nil)
    }

    /// ID of the app's focused window, nil if it has none or it cannot be read.
    ///
    /// - Parameter timeout: Longest wait for the app, in seconds; nil keeps the process default
    static func focusedWindowID(pid: Int, api: SkyLightAPI, timeout: Float? = nil) -> Int? {
        guard pid != Int(ProcessInfo.processInfo.processIdentifier), let getWindow = api.axUIElementGetWindow else { return nil }
        let app = AXUIElementCreateApplication(pid_t(pid))
        if let timeout { AXUIElementSetMessagingTimeout(app, timeout) }
        guard let window: AXUIElement = attribute(kAXFocusedWindowAttribute, of: app) else { return nil }
        var id: UInt32 = 0
        return getWindow(window, &id) == .success ? Int(id) : nil
    }

    /// The window server's ID of a window element; answered in this process, no call to the app
    static func windowID(of element: AXUIElement, api: SkyLightAPI) -> Int? {
        guard let getWindow = api.axUIElementGetWindow else { return nil }
        var id: UInt32 = 0
        return getWindow(element, &id) == .success && id != 0 ? Int(id) : nil
    }

    /// Makes the window its app's main window and raises it, before the app is fronted: an app
    /// that is fronted first orders its own windows and can undo a raise that comes after
    /// (AeroSpace's order, `MacApp.nativeFocus`).
    @discardableResult
    static func raiseAsMain(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        return raise(element)
    }
}
