// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarContent.swift
//  TilingBud
//
//  What the menu bar item shows, the same for every display's menu bar.
//

import Cocoa

/// The spaces, icons and titles the menu bar item shows. Each view takes the values of the display its menu bar is on
/// (`[menu_bar]` with the display's profiles) and, with own spaces per display, that display's spaces.
struct MenuBarContent {
    var spaces: [Space]
    /// The windows of each space in its order, by space ID
    var windows: [Int: [Window]]
    var focusedWindow: Window?
    /// The front window's title of each shown space without the focus, by space ID
    var shownWindowTitles: [Int: String]
    var switchShortcuts: SpaceSwitchShortcuts
    var layoutMode: (Space) -> LayoutMode
    /// The `[menu_bar]` values on a display (nil: the file's own)
    var options: (String?) -> MenuBarConfig
    /// The active shortcut mode, shown before the pills
    var mode: String?
    /// Whether the mark of an available update comes first
    var showsUpdate = false

    /// Hands the content to a view drawn on the given display (nil: not known, the view shows the focused display's spaces)
    @MainActor
    func apply(to view: MenuBarStatusView, display: String?) {
        view.displayIdentifier = display
        view.options = options(display)
        view.switchShortcuts = switchShortcuts
        view.layoutMode = layoutMode
        view.modeName = mode
        view.showsUpdate = showsUpdate
        view.spaces = spaces
        view.spaceWindows = windows
        view.focusedWindow = focusedWindow
        view.shownWindowTitles = shownWindowTitles
    }
}
