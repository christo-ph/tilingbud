// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceEntries.swift
//  TilingBud
//
//  The icons of a space, for every surface that shows them: the menu bar's pills and hover list, the control bar and
//  the Settings previews. The windows come in the space's order
//  (`SpaceWindowList`); this decides only how they become icons.
//

import Foundation

/// How the windows of a space become icons
enum IconGroupingMode: String, CaseIterable, Identifiable {
    /// One icon per app on a space; several windows show a count
    case perApp

    /// One icon per window
    case perWindow

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .perApp: return String(localized: "One icon per app")
        case .perWindow: return String(localized: "One icon per window")
        }
    }
}

/// One icon of a space
nonisolated struct WindowEntry {
    /// The window a click focuses: the focused one of the icon's windows, else the first
    let window: Window
    /// The windows the icon stands for, in the space's order; one for an icon per window
    let members: [Window]

    /// Number of windows the icon stands for
    var count: Int { members.count }

    /// Whether the icon stands for the focused window
    var holdsFocus: Bool { members.contains(where: \.hasFocus) }

    /// What the icon is called: the window's title for one window, the app's name for several
    var title: String { members.count == 1 ? SpaceEntries.title(of: window) : window.app }
}

nonisolated enum SpaceEntries {

    /// A window's title, its app's name when it has none
    static func title(of window: Window) -> String {
        window.title.isEmpty ? window.app : window.title
    }

    /// The icons for the windows of a space, in their order. Windows on all spaces are left out first when they are not
    /// shown, so an app's icon and its count never depend on one. With one icon per app, windows are grouped by their
    /// app's process where the app first appears.
    static func entries(_ windows: [Window], grouping: IconGroupingMode, includesSticky: Bool = true) -> [WindowEntry] {
        let shown = includesSticky ? windows : windows.filter { !$0.isSticky }
        switch grouping {
        case .perWindow:
            return shown.map { WindowEntry(window: $0, members: [$0]) }
        case .perApp:
            var order: [Int] = []
            var groups: [Int: [Window]] = [:]
            for window in shown {
                if groups[window.pid] == nil { order.append(window.pid) }
                groups[window.pid, default: []].append(window)
            }
            return order.compactMap { pid in
                guard let group = groups[pid], let first = group.first else { return nil }
                return WindowEntry(window: group.first(where: \.hasFocus) ?? first, members: group)
            }
        }
    }
}

