// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StatusItemCopies.swift
//  TilingBud
//
//  The copies of the menu bar item on the other menu bars, each with a view of its own.
//

import Cocoa
import os

/// Gives every copy of the status item an own `MenuBarStatusView` and tells which display a view is on.
///
/// AppKit asks the item's delegate for each copy's view and then draws no snapshot of the item into it. Clicks never
/// reach a copy: the item itself moves to the clicked display's menu bar, and a copy takes its former place. Pointer
/// moves do not reach a copy either; they are followed here with a global monitor. The copies
/// count as verified once AppKit asked for a view; until then every copy is a snapshot of the item.
final class StatusItemCopies: NSObject {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")
    private static let drawLogger = Logger(subsystem: "com.quantor.TilingBud", category: "menubar")

    /// A second look after a move: a copy's display identifier follows its move by about 90 ms
    private static let displayIdentifierDelay: Duration = .milliseconds(150)

    private let makeView: () -> MenuBarStatusView
    private let copyViews = NSHashTable<MenuBarStatusView>.weakObjects()
    private var moveObserver: NSObjectProtocol?
    private var pointerMonitor: Any?
    private weak var copyUnderPointer: MenuBarStatusView?
    /// Where the menu bars show the item and its copies, read at most once a second while the pointer is in a menu bar
    private var itemFrames: [NSRect] = []
    private var itemFramesRead = Date.distantPast
    private static let itemFramesAge: TimeInterval = 1

    /// The item's own view (the one that receives clicks)
    let itemView: MenuBarStatusView

    /// Called when a copy was created or the item or a copy moved; the views have to be drawn again
    var onChange: (() -> Void)?

    /// AppKit asked for at least one copy's view
    private(set) var isVerified = false

    init(itemView: MenuBarStatusView, makeView: @escaping () -> MenuBarStatusView) {
        self.itemView = itemView
        self.makeView = makeView
        super.init()
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated { self?.windowMoved(notification.object as? NSWindow) }
        }
        // macos-behavior: status-item-copy-no-events
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
    }

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
    }

    /// The item's view first, then the view of every copy that still exists
    var views: [MenuBarStatusView] {
        [itemView] + copyViews.allObjects
    }

    /// Makes this object the item's delegate, so AppKit asks it for the copies' views
    func attach(to item: NSStatusItem) {
        if !StatusItemPrivateAPI.setDelegate(self, of: item) {
            Self.logger.info("menu bar copies: status item has no delegate, every display shows the item's spaces")
        }
    }

    /// AppKit passes the item, not the copy; the copy's display is read from the view's window when it is drawn
    @objc(createReplicantViewOfStatusItem:)
    func createCopyView(of item: NSObject) -> NSView {
        if !isVerified {
            isVerified = true
            Self.logger.info("menu bar copies: own view per display (createReplicantViewOfStatusItem)")
        }
        let view = makeView()
        copyViews.add(view)
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
        return view
    }

    /// The display (UUID) a view is drawn on. The item's window lies on its screen. A copy's frame does not tell: a copy
    /// on the second display's menu bar was seen with a frame on the main display's menu bar until the next focus change,
    /// while the display Control Center assigned to it named the second display. A copy therefore goes by the assigned
    /// display; it follows a move by about 90 ms, which the second look after a move (`displayIdentifierDelay`) covers.
    // macos-behavior: status-item-copy-frame-not-its-display
    func displayIdentifier(of view: MenuBarStatusView) -> String? {
        guard let window = view.window else { return nil }
        if view === itemView {
            let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? window.screen else { return nil }
            return DisplayFacts(screen: screen)?.uuid
        }
        return StatusItemPrivateAPI.displayIdentifier(ofCopyWindow: window)
            ?? window.screen.flatMap { DisplayFacts(screen: $0)?.uuid }
    }

    /// A copy gets no mouse events, so the pointer is followed here: over the place a display's menu bar shows the item
    /// on (the menu bar agent knows it, the copy's window does not), that display's copy hears of it as the item's view
    /// hears of it through its own events
    private func pointerMoved() {
        let pointer = NSEvent.mouseLocation
        let copy = copyShown(at: pointer)
        if copyUnderPointer !== copy.view { copyUnderPointer?.pointerExited() }
        copyUnderPointer = copy.view
        copy.view?.shownFrame = copy.frame
        copy.view?.pointerMoved()
    }

    /// The copy a display's menu bar shows at a screen point, with where it is shown; nothing on the item's own
    /// display, where the item gets its events itself
    private func copyShown(at pointer: NSPoint) -> (view: MenuBarStatusView?, frame: NSRect?) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }),
              pointer.y >= screen.frame.maxY - NSStatusBar.system.thickness - 8,
              screen != itemView.window?.screen else { return (nil, nil) }
        if Date().timeIntervalSince(itemFramesRead) > Self.itemFramesAge {
            itemFrames = StatusItemPrivateAPI.itemFramesInMenuBars(ofProcess: ProcessInfo.processInfo.processIdentifier)
            itemFramesRead = Date()
        }
        let frame = itemFrames.first(where: { $0.contains(pointer) })
        let display = DisplayFacts(screen: screen)?.uuid
        let view = copyViews.allObjects.first { $0.displayIdentifier?.caseInsensitiveCompare(display ?? "") == .orderedSame }
        guard let frame else { return (nil, nil) }
        return (view, frame)
    }

    private func windowMoved(_ window: NSWindow?) {
        guard let window, views.contains(where: { $0.window === window }) else { return }
        Self.drawLogger.debug("moved \(window === self.itemView.window ? "item" : "copy", privacy: .public) to \(NSStringFromRect(window.frame), privacy: .public)")
        onChange?()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.displayIdentifierDelay)
            self?.onChange?()
        }
    }
}
