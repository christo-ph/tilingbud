// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMenu.swift
//  TilingBud
//
//  The options for one window: move it to a space, float it or arrange it again, dock it, its app on all spaces, the
//  layout of its space, minimize, close and a rule for its app. The one window menu
//  everywhere: a window row of the hover list, an icon of the control bar and
//  `window --menu` at the focused window.
//

import AppKit
import os

@MainActor
final class WindowMenu {

    /// Runs a command of the command language
    var perform: (Command) async throws -> Void = { _ in }
    /// The spaces to move to, in Mission Control's order
    var spaces: () -> [Space] = { [] }
    /// Whether windows can be moved between spaces on this system
    var canMove: () -> Bool = { false }
    /// Whether an app can be put on all spaces on this system
    var canSetAllSpaces: () -> Bool = { false }
    /// Whether the window is arranged by its space's layout; nil where its space has no layout
    var isArranged: (Window) -> Bool? = { _ in nil }
    /// The layout menu of a space (`LayoutMenu`); nil where it cannot be arranged
    var layoutMenu: (Space) -> NSMenu? = { _ in nil }
    /// Opens the rules in Settings with a new rule for the window's app filled in
    var openRule: (Window) -> Void = { _ in }
    /// Docks a floating window's app at an edge (asks first)
    var dock: (Window, ScreenEdge) -> Void = { _, _ in }

    /// While the menu is shown at a window, the chosen option waits until the window has the focus again
    private var defersChoice = false
    private var chosen: (() -> Void)?

    /// The menu for a window
    func menu(for window: Window) -> NSMenu {
        let menu = NSMenu()
        let regular = spaces().sorted { $0.index < $1.index }.filter { $0.type != .fullscreen }

        if canMove() {
            menu.addItem(spaceSubmenu(String(localized: "Move Window to"), spaces: regular, window: window) { space in
                .moveWindow(to: .index(space.number), follow: false, wholeApp: false, windowID: window.id, display: .number(space.display))
            })
            menu.addItem(spaceSubmenu(String(localized: "Move Window and Follow to"), spaces: regular, window: window) { space in
                .moveWindow(to: .index(space.number), follow: true, wholeApp: false, windowID: window.id, display: .number(space.display))
            })
            menu.addItem(spaceSubmenu(String(localized: "Move All \(window.app) Windows to"), spaces: regular, window: window) { space in
                .moveWindow(to: .index(space.number), follow: false, wholeApp: true, windowID: window.id, display: .number(space.display))
            })
        }

        let space = regular.first { $0.id == window.space }
        if let arranged = isArranged(window) {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            menu.addItem(item(arranged ? String(localized: "Float Window") : String(localized: "Tile Window")) { [weak self] in
                self?.run(.toggleFloat(windowID: window.id))
            })
            if !arranged {
                for edge in [ScreenEdge.left, .right] {
                    let title = edge == .left ? String(localized: "Dock on the Left…") : String(localized: "Dock on the Right…")
                    menu.addItem(item(title) { [weak self] in self?.dock(window, edge) })
                }
            }
        }
        if canSetAllSpaces() {
            if menu.numberOfItems > 0, isArranged(window) == nil { menu.addItem(.separator()) }
            // macOS assigns spaces per app, so the tooltip says the app's other windows go along
            let allSpaces = item(String(localized: "On All Spaces")) { [weak self] in
                self?.run(.toggleAllSpaces(windowID: window.id))
            }
            allSpaces.toolTip = String(localized: "macOS puts every window of \(window.app) on all spaces, not only this one")
            allSpaces.state = window.isSticky ? .on : .off
            menu.addItem(allSpaces)
        }
        if let space, let layouts = layoutMenu(space) {
            let layoutItem = NSMenuItem(title: String(localized: "Layout of Space \(space.number)"), action: nil, keyEquivalent: "")
            layoutItem.submenu = layouts
            menu.addItem(layoutItem)
        }

        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(item(String(localized: "Minimize")) { [weak self] in self?.run(.minimizeWindow(window.id, minimized: true)) })
        menu.addItem(item(String(localized: "Close")) { [weak self] in self?.run(.closeWindow(window.id)) })
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Rule for \(window.app)…")) { [weak self] in self?.openRule(window) })
        return menu
    }

    /// Shows the menu at a point and returns the chosen option without running it, nil when none was chosen
    /// Pops the menu up at the window's top left corner; see `popUp(for:at:)`
    func popUp(atCornerOf window: Window) -> (() -> Void)? {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return popUp(for: window, at: NSPoint(x: window.cgFrame.minX + 12, y: mainHeight - window.cgFrame.minY - 28))
    }

    func popUp(for window: Window, at point: NSPoint) -> (() -> Void)? {
        defersChoice = true
        chosen = nil
        defer { defersChoice = false }
        menu(for: window).popUp(positioning: nil, at: point, in: nil)
        return chosen
    }

    private func spaceSubmenu(_ title: String, spaces: [Space], window: Window, command: @escaping (Space) -> Command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let severalDisplays = Set(spaces.map(\.display)).count > 1
        for space in spaces {
            if severalDisplays, space.number == 1 {
                if menu.numberOfItems > 0 { menu.addItem(.separator()) }
                menu.addItem(NSMenuItem.sectionHeader(title: String(localized: "Display \(space.display)")))
            }
            let label = space.icon?.prefixing(space.label) ?? space.label
            let name = space.label.isEmpty ? String(localized: "Space \(space.number)") : "\(space.number)  \(label)"
            let entry = self.item(name) { [weak self] in self?.run(command(space)) }
            entry.image = space.icon?.image(size: 13)
            entry.isEnabled = space.id != window.space
            menu.addItem(entry)
        }
        item.submenu = menu
        return item
    }

    private func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let handler = MenuAction { [weak self] in
            guard let self else { return }
            if defersChoice { chosen = action } else { action() }
        }
        let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: "")
        item.target = handler
        // The target is weak: the item keeps its handler, so every menu built (one per control bar icon) stays usable
        item.representedObject = handler
        return item
    }

    private func run(_ command: Command) {
        Task { @MainActor in
            do {
                try await perform(command)
            } catch {
                Logger(subsystem: "com.quantor.TilingBud", category: "move")
                    .error("\(command.text, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    /// Closure holder used as target of menu items
    private final class MenuAction: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func invoke() { run() }
    }
}
