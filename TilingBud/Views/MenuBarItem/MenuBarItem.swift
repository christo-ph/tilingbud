// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarItem.swift
//  TilingBud
//
//  TilingBud's item in the menu bar: the status item, its view, and its copies on the other displays' menu bars.
//

import Cocoa
import os

/// The menu bar item as the rest of the app sees it: something that shows a `MenuBarContent`, on every display's menu
/// bar with that display's spaces when `ownSpacesPerDisplay` is on.
///
/// How the copies on the other menu bars get their own view and length is macOS behavior that can change with any
/// build; it stays behind this type (`StatusItemCopies`, `StatusItemPrivateAPI`). Where it is missing, every menu bar
/// shows macOS's snapshot of the item, and the views are told no display, so they show the spaces of the display with
/// the focus.
@MainActor
final class MenuBarItem {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "menubar")
    /// How long the item stays 1 pt longer after a copy grew (see `StatusItemPrivateAPI.LengthChange.grew`)
    private static let growNudge: Duration = .milliseconds(200)

    private let itemView: MenuBarStatusView
    private let makeCopyView: () -> MenuBarStatusView
    private let configureButton: (NSStatusBarButton) -> Void
    private var statusItem: NSStatusItem
    private var copies: StatusItemCopies?
    private var content: MenuBarContent?
    private let fit = MenuBarFit.shared
    /// The room each display's menu bar offers, read at most once a second and again after an app or display change
    private var rooms: [String: StatusItemPrivateAPI.MenuBarRoom] = [:]
    private var roomsRead = Date.distantPast
    private var roomsReading = false
    private static let roomsAge: TimeInterval = 1
    /// The frontmost app's menus take their place a moment after it is activated
    private static let menusSettle: Duration = .milliseconds(300)
    private var observers: [NSObjectProtocol] = []

    /// Every display's menu bar shows its own spaces. Costs one drawn view per display and space; off, macOS shows
    /// snapshots of the item. Changing it replaces the status item, since copies keep the kind of view they were
    /// made with.
    var ownSpacesPerDisplay: Bool {
        didSet {
            guard ownSpacesPerDisplay != oldValue else { return }
            replaceStatusItem()
        }
    }

    /// Only TilingBud's symbol instead of the spaces (`[menu_bar] show = "icon"`); changing it replaces the status item
    var showsSymbol = false {
        didSet {
            guard showsSymbol != oldValue else { return }
            replaceStatusItem()
        }
    }

    /// Whether the item is in the menu bar (`[menu_bar] show` is not "off")
    var isVisible = true {
        didSet { statusItem.isVisible = isVisible }
    }

    /// The item's button, for menus that open from the item
    var button: NSStatusBarButton? { statusItem.button }

    init(itemView: MenuBarStatusView, ownSpacesPerDisplay: Bool,
         makeCopyView: @escaping () -> MenuBarStatusView, configureButton: @escaping (NSStatusBarButton) -> Void) {
        self.itemView = itemView
        self.ownSpacesPerDisplay = ownSpacesPerDisplay
        self.makeCopyView = makeCopyView
        self.configureButton = configureButton
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setUp(statusItem)
        // A new frontmost app brings menus of another width, a display change another menu bar
        observers = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.roomChanged() }
            },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.roomChanged() }
            },
        ]
    }

    /// Shows the content on every menu bar; each view gets its display's values and its own length
    func show(_ content: MenuBarContent) {
        self.content = content
        guard !showsSymbol else { return }
        let showsOwnSpaces = copies?.isVerified == true
        let views = copies?.views ?? [itemView]
        for view in views {
            let display = showsOwnSpaces ? copies?.displayIdentifier(of: view) : nil
            content.apply(to: view, display: display)
            shrinkToFit(view, display: display ?? view.window?.screen.flatMap(DisplayFacts.init(screen:))?.uuid)
        }
        applyLengths(of: views)
    }

    // MARK: - Narrow menu bars

    /// Takes away from the view's options what its display's menu bar has no room for (`[menu_bar] auto_shrink`)
    private func shrinkToFit(_ view: MenuBarStatusView, display: String?) {
        guard view.options.autoShrink, let display else { return }
        if Date().timeIntervalSince(roomsRead) > Self.roomsAge { readRooms() }
        let base = view.options
        let lengths = Dictionary(uniqueKeysWithValues: ShrinkStep.allCases.map { ($0, view.makeLayout(options: base.shrunk(to: $0)).totalLength) })
        let name = NSScreen.screens.first { DisplayFacts(screen: $0)?.uuid == display }?.localizedName ?? display
        let step = fit.step(forDisplay: display, name: name, lengths: lengths, room: rooms[display]?.widthForItem)
        view.options = base.shrunk(to: step)
    }

    /// Reads the rooms off the main thread and draws again when they changed; until then the last rooms hold
    private func readRooms() {
        guard !roomsReading, let scene = StatusItemPrivateAPI.menuBarScene(ofProcess: ProcessInfo.processInfo.processIdentifier) else { return }
        roomsReading = true
        // Set at the start: an app or display change during the read asks for another one
        roomsRead = Date()
        Task { @MainActor [weak self] in
            let read = await Task.detached(priority: .utility) { StatusItemPrivateAPI.menuBarRooms(in: scene) }.value
            guard let self else { return }
            roomsReading = false
            guard read != rooms else { return }
            rooms = read
            redraw()
        }
    }

    private func roomChanged() {
        roomsRead = .distantPast
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.menusSettle)
            self?.redraw()
        }
    }

    // MARK: - Status item

    private func replaceStatusItem() {
        NSStatusBar.system.removeStatusItem(statusItem)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setUp(statusItem)
    }

    /// Puts the item's view, or the symbol, into a new status item and, with own spaces per display, takes over its
    /// copies
    private func setUp(_ item: NSStatusItem) {
        item.isVisible = isVisible
        copies = nil
        if showsSymbol, let button = item.button {
            itemView.removeFromSuperview()
            configureButton(button)
            button.image = NSImage(named: "MenuBarIcon")
            item.length = NSStatusItem.squareLength
            return
        }
        if ownSpacesPerDisplay {
            let copies = StatusItemCopies(itemView: itemView, makeView: makeCopyView)
            copies.onChange = { [weak self] in self?.redraw() }
            copies.attach(to: item)
            self.copies = copies
        }
        if let button = item.button {
            button.addSubview(itemView)
            itemView.frame.origin.x = MenuBarLayout.statusItemXOffset
            configureButton(button)
        }
        redraw()
    }

    private func redraw() {
        if let content { show(content) }
    }

    // MARK: - Lengths

    /// The item gets the length of the display it is on, every copy the length of its own display. A copy that grew
    /// is shown by Control Center only after the item's length changed too, so the item is 1 pt longer for a moment.
    private func applyLengths(of views: [MenuBarStatusView]) {
        let lengths = views.map { $0.makeLayout().totalLength }
        var copyGrew = false
        for (view, length) in zip(views, lengths) where view !== itemView {
            guard let window = view.window else { continue }
            copyGrew = StatusItemPrivateAPI.setOwnLength(length, ofCopyWindow: window) == .grew || copyGrew
        }
        let itemLength = lengths.first ?? 0
        Self.logger.debug("lengths \(lengths.map { Int($0) }, privacy: .public)")
        if statusItem.length != itemLength || copyGrew { setItemLength(itemLength, nudged: copyGrew) }
        for (view, length) in zip(views, lengths) { view.updateSpaces(totalWidth: length) }
    }

    // macos-behavior: status-item-replicant-length
    private func setItemLength(_ length: CGFloat, nudged: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        statusItem.length = nudged ? length + 1 : length
        CATransaction.commit()
        guard nudged else { return }
        let item = statusItem
        Task { @MainActor in
            try? await Task.sleep(for: Self.growNudge)
            if item.length == length + 1 { item.length = length }
        }
    }
}
