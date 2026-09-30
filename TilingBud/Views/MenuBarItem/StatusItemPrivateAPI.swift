// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StatusItemPrivateAPI.swift
//  TilingBud
//
//  The private AppKit behavior of status items that the menu bar item relies on. Nothing else in the app uses
//  private status item API.
//

import Cocoa

/// Private AppKit calls on a status item and its copies ("replicants"), the images of the item that macOS shows on
/// the other menu bars (Control Center draws one copy per display and space).
///
/// Every call is looked up at runtime and reports when the running macOS does not have it; the menu bar item then
/// leaves the copies to macOS (snapshots of the item). Results per macOS build: `docs/macos-compatibility.md`.
@MainActor
enum StatusItemPrivateAPI {

    /// The selector AppKit sends to the item's delegate for each copy's view (optional method of the private
    /// `NSStatusItemDelegate` protocol). The delegate implements it with `@objc(createReplicantViewOfStatusItem:)`.
    static let copyViewSelector = NSSelectorFromString("createReplicantViewOfStatusItem:")

    /// Installs the item's delegate; false where the item has no `setDelegate:`
    // macos-behavior: status-item-replicant-view
    static func setDelegate(_ delegate: NSObject, of item: NSStatusItem) -> Bool {
        let setter = NSSelectorFromString("setDelegate:")
        guard item.responds(to: setter), delegate.responds(to: copyViewSelector) else { return false }
        item.perform(setter, with: delegate)
        return true
    }

    /// The display (UUID) Control Center assigned to the copy behind a window, from the copy's `_displayIdentifier`.
    /// It follows a move of the copy by about 90 ms.
    // macos-behavior: status-item-replicant-view
    static func displayIdentifier(ofCopyWindow window: NSWindow) -> String? {
        let itemGetter = NSSelectorFromString("statusItem")
        let displayGetter = NSSelectorFromString("_displayIdentifier")
        guard window.responds(to: itemGetter),
              let copy = window.perform(itemGetter)?.takeUnretainedValue() as? NSObject,
              copy.responds(to: displayGetter) else { return nil }
        return copy.perform(displayGetter)?.takeUnretainedValue() as? String
    }

    /// Where the menu bars show a process's status item on each display, the item and its copies, in screen
    /// coordinates. The menu bar agent (`MenuBarAgent`, macOS 27) lists one Accessibility window per display's menu bar
    /// with an element per status item whose child is the item's app. Empty where there is no such agent or no
    /// Accessibility access; blocks for the Accessibility calls, so callers read it rarely.
    // macos-behavior: menu-bar-agent-item-frames
    static func itemFramesInMenuBars(ofProcess pid: pid_t) -> [NSRect] {
        guard let agent = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "MenuBarAgent" }),
              let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        let app = AXUIElementCreateApplication(agent.processIdentifier)
        return children(of: app).flatMap { menuBar in
            children(of: menuBar).compactMap { entry -> NSRect? in
                guard children(of: entry).contains(where: { processID(of: $0) == pid }),
                      let frame = frame(of: entry) else { return nil }
                // Accessibility counts from the top of the main screen, AppKit from its bottom
                return NSRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
            }
        }
    }

    /// What a display's menu bar offers the item
    nonisolated struct MenuBarRoom: Equatable, Sendable {
        /// The item's width on that menu bar; nil where macOS hides it for lack of room
        let itemWidth: CGFloat?
        /// Room between the end of the frontmost app's menus and the first status item
        let freeWidth: CGFloat

        /// The widest the item may be there: its own width, if shown, and the free room
        var widthForItem: CGFloat { (itemWidth ?? 0) + freeWidth }
    }

    /// What reading the menu bars' room needs from AppKit, gathered on the main thread
    nonisolated struct MenuBarScene: Sendable {
        /// Displays by UUID, in Accessibility coordinates (from the top of the main screen)
        let displays: [(uuid: String, frame: CGRect)]
        let agentPid: pid_t
        /// The front app whose menus are read off the main thread; nil when it is TilingBud itself
        let frontPid: pid_t?
        /// The end of TilingBud's own menus, read on the main thread: an Accessibility call into the own process is
        /// answered on the calling thread and touches its menus, which must stay on the main thread
        let ownMenusEnd: CGFloat?
        let ownPid: pid_t
    }

    /// The scene for `menuBarRooms(in:)`; nil where there is no `MenuBarAgent`.
    static func menuBarScene(ofProcess pid: pid_t) -> MenuBarScene? {
        guard let agent = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "MenuBarAgent" }),
              let mainHeight = NSScreen.screens.first?.frame.height else { return nil }
        // Accessibility counts from the top of the main screen, AppKit from its bottom
        let displays: [(uuid: String, frame: CGRect)] = NSScreen.screens.compactMap { screen in
            DisplayFacts(screen: screen).map { ($0.uuid, CGRect(x: screen.frame.minX, y: mainHeight - screen.frame.maxY,
                                                                 width: screen.frame.width, height: screen.frame.height)) }
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ownMenusEnd = front == pid ? menusEnd(ofProcess: pid, displays: displays) : nil
        return MenuBarScene(displays: displays, agentPid: agent.processIdentifier,
                            frontPid: front == pid ? nil : front, ownMenusEnd: ownMenusEnd, ownPid: pid)
    }

    /// The room every display's menu bar offers a process's status item, by display UUID. `MenuBarAgent` lists one
    /// Accessibility window per display and space with every status item shown there; an item macOS hides for lack of
    /// room is not listed at all (measured with a Sidecar display). The frontmost app's menus take the
    /// same room from the left on every display. Empty where there is no Accessibility access. Blocks for the
    /// Accessibility calls (a starting front app answers slowly), so it runs off the main thread.
    // macos-behavior: menu-bar-agent-free-width
    nonisolated static func menuBarRooms(in scene: MenuBarScene) -> [String: MenuBarRoom] {
        let displays = scene.displays
        func display(containing rect: CGRect) -> (uuid: String, frame: CGRect)? {
            Self.display(containing: rect, in: displays)
        }

        // The menus' end, as a distance from the left edge of the display they are on
        let menusEnd = scene.ownMenusEnd ?? scene.frontPid.flatMap { Self.menusEnd(ofProcess: $0, displays: displays) } ?? 0

        // Per display the window that lists the most items (one window per space lists the same items)
        var best: [String: [AXUIElement]] = [:]
        for window in children(of: AXUIElementCreateApplication(scene.agentPid)) {
            guard let windowFrame = frame(of: window), let shown = display(containing: windowFrame) else { continue }
            let entries = children(of: window)
            if entries.count > best[shown.uuid]?.count ?? 0 { best[shown.uuid] = entries }
        }
        var rooms: [String: MenuBarRoom] = [:]
        for (uuid, entries) in best {
            guard let displayFrame = displays.first(where: { $0.uuid == uuid })?.frame else { continue }
            let items = entries.compactMap { entry -> (frame: CGRect, isOwn: Bool)? in
                frame(of: entry).map { ($0, children(of: entry).contains { processID(of: $0) == scene.ownPid }) }
            }
            guard let leftEdge = items.map(\.frame.minX).min() else { continue }
            rooms[uuid] = MenuBarRoom(itemWidth: items.first(where: \.isOwn)?.frame.width,
                                      freeWidth: max(0, leftEdge - (displayFrame.minX + menusEnd)))
        }
        return rooms
    }

    /// Where a process's menus end, as a distance from the left edge of the display they are on
    nonisolated private static func menusEnd(ofProcess pid: pid_t, displays: [(uuid: String, frame: CGRect)]) -> CGFloat? {
        var menuBar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMenuBarAttribute as CFString, &menuBar) == .success,
              let menuBar, CFGetTypeID(menuBar) == AXUIElementGetTypeID() else { return nil }
        let frames = children(of: menuBar as! AXUIElement).compactMap(frame(of:))
        guard let last = frames.max(by: { $0.maxX < $1.maxX }), let shown = display(containing: last, in: displays) else { return nil }
        return last.maxX - shown.frame.minX
    }

    nonisolated private static func display(containing rect: CGRect, in displays: [(uuid: String, frame: CGRect)]) -> (uuid: String, frame: CGRect)? {
        displays.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
    }

    nonisolated private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    nonisolated private static func processID(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    nonisolated private static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// What setting a copy's own length did
    enum LengthChange: Equatable {
        /// The window has no `setDefaultItemLength:`; the copy keeps the item's length
        case unsupported
        case unchanged
        case shrank
        /// Control Center shows a copy that grew only once the item's own length changed as well
        case grew
    }

    /// Gives a copy's window a length of its own instead of the item's.
    ///
    /// AppKit copies the item's length into every copy on each update with `setDefaultItemLength:` on the copy's window
    /// (Control Center reads it as the copy's size). That method is replaced once on the class that declares it
    /// (`NSStatusBarWindow`): a window with an own length set here keeps it, every other window gets the length it is
    /// given. Changing a single window's class instead broke AppKit's key-value observing of the window.
    // macos-behavior: status-item-replicant-length
    static func setOwnLength(_ length: CGFloat, ofCopyWindow window: NSWindow) -> LengthChange {
        guard let declaring = CopyLengthHook.declaringClass(of: window),
              let original = CopyLengthHook.install(on: declaring) else { return .unsupported }
        let previous = CopyLengthHook.ownLength(of: window)
        guard previous != length else { return .unchanged }
        CopyLengthHook.setOwnLength(length, of: window)
        original(window, CopyLengthHook.setter, length)
        guard let previous else { return .grew }
        return length > previous ? .grew : .shrank
    }
}

/// The replaced `setDefaultItemLength:` of status item windows and the own length it keeps per window
@MainActor
private enum CopyLengthHook {
    typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void

    static let setter = NSSelectorFromString("setDefaultItemLength:")
    private static var lengthKey: UInt8 = 0
    private static var originals: [ObjectIdentifier: Setter] = [:]

    static func ownLength(of window: AnyObject) -> CGFloat? {
        (objc_getAssociatedObject(window, &lengthKey) as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    static func setOwnLength(_ length: CGFloat, of window: AnyObject) {
        objc_setAssociatedObject(window, &lengthKey, NSNumber(value: Double(length)), .OBJC_ASSOCIATION_RETAIN)
    }

    /// The window's class or superclass that implements the setter itself, past key-value observing's runtime subclass
    static func declaringClass(of window: NSWindow) -> AnyClass? {
        var candidate: AnyClass? = object_getClass(window)
        while let current = candidate {
            if !NSStringFromClass(current).hasPrefix("NSKVONotifying_"), declaresSetter(current) { return current }
            candidate = class_getSuperclass(current)
        }
        return nil
    }

    /// Replaces the setter of a class once; returns the original implementation
    static func install(on cls: AnyClass) -> Setter? {
        if let original = originals[ObjectIdentifier(cls)] { return original }
        guard let method = class_getInstanceMethod(cls, setter) else { return nil }
        let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        let keepOwnLength: @convention(block) (AnyObject, CGFloat) -> Void = { window, itemLength in
            original(window, setter, ownLength(of: window) ?? itemLength)
        }
        method_setImplementation(method, imp_implementationWithBlock(keepOwnLength))
        originals[ObjectIdentifier(cls)] = original
        return original
    }

    private static func declaresSetter(_ cls: AnyClass) -> Bool {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return false }
        defer { free(methods) }
        return (0..<Int(count)).contains { method_getName(methods[$0]) == setter }
    }
}
