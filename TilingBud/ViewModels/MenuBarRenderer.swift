// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarRenderer.swift
//  TilingBud
//
//  What the menu bar item shows for a snapshot: each space with its windows in the space's order
//  (`SpaceWindowList`), the focused window and the front window's title of the other displays' shown spaces. The
//  icons are made from the windows by `SpaceEntries` in the view, with the options of its display.
//

import Foundation

enum MenuBarRenderer {

    struct Input {
        var snapshot: SpaceSnapshot
        /// The window lists of the layout (`LayoutManager.windowLists`)
        var lists: [Int: SpaceWindowList]
        var switchShortcuts: SpaceSwitchShortcuts
        var layoutMode: (Space) -> LayoutMode
        var options: (String?) -> MenuBarConfig
        var mode: String?
        var showsUpdate = false
    }

    static func content(_ input: Input) -> MenuBarContent {
        let snapshot = input.snapshot
        let byID = Dictionary(snapshot.windowsIncludingOwn.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var windows: [Int: [Window]] = [:]
        for space in snapshot.spaces {
            // TilingBud's own windows (Settings) are on no layout's list; they come after the space's windows
            let own = snapshot.ownWindows.filter { $0.space == space.id || $0.isSticky }
            windows[space.id] = (input.lists[space.id]?.ids ?? []).compactMap { byID[$0] } + own
        }
        // The other displays show the title of their shown space's front window: the snapshot is ordered front to back
        var shownWindowTitles: [Int: String] = [:]
        for space in snapshot.spaces where space.isVisible && !space.hasFocus {
            if let front = snapshot.windows(forSpace: space.id).first(where: { !$0.isSticky }) {
                shownWindowTitles[space.id] = SpaceEntries.title(of: front)
            }
        }
        return MenuBarContent(
            spaces: snapshot.spaces, windows: windows, focusedWindow: snapshot.listedFocusedWindow,
            shownWindowTitles: shownWindowTitles, switchShortcuts: input.switchShortcuts, layoutMode: input.layoutMode,
            options: input.options, mode: input.mode,
            showsUpdate: input.showsUpdate)
    }
}
