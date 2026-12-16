// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RecommendedSettings.swift
//  TilingBud
//
//  The recommended settings of the first start, in the groups the setup assistant shows one by
//  one. They are written on top of the defaults only when the user accepts them, each as a value the user could also
//  set by hand in Settings or the file. Nothing here is on by default: a skipped assistant leaves the defaults.
//

import Foundation

enum RecommendedSettings {

    /// The groups in the order the assistant shows them
    enum Group: CaseIterable, Hashable {
        /// Chosen only when the user turns it on on its page: hiding the Dock changes macOS, and people click through the
        /// assistant fast
        var isOptIn: Bool { self == .dock }

        /// Workspaces of TilingBud's own (`spaces = "virtual"`): offered only where they are recommended
        /// (`SpaceMode.recommended`) and Mission Control spaces are in use; TilingBud starts again to use them
        case spaces
        /// Caps Lock as Control, tapped alone Escape
        case keyboard
        /// A window moves from anywhere inside it with Option held
        case mouse
        /// The recommended set of shortcuts (`CommandCatalog.recommended`), keys in use left alone
        case shortcuts
        /// Equal areas when a window joins or leaves; a scroll row scrolls by swipe and with Option and the wheel
        case layout
        /// The control bar as the user chooses it (`ControlBarChoice`): its edge and its actions, or no bar
        case controlBar
        /// macOS hides the Dock automatically (`SystemSetting.dockHidden`); a setting of macOS, not of the file
        case dock
        /// Video calls and viewers float; stand-ins for a display's first spaces with more than one display
        case rules
    }

    /// The groups the assistant offers: the space mode only where workspaces are recommended
    static func offered(workspacesRecommended: Bool) -> [Group] {
        Group.allCases.filter { $0 != .spaces || workspacesRecommended }
    }

    /// The groups "Use Recommended" writes and the overview lists: every offered group but the ones the user turns on
    /// alone
    static func recommended(among groups: [Group]) -> Set<Group> { Set(groups.filter { !$0.isOptIn }) }

    /// One change of the file
    enum Edit: Equatable {
        case value(TOMLValue, key: String, table: String)
        case removal(key: String, table: String)
        /// A `[[rule]]` that lets every window of the app float
        case floatingRule(app: String)
    }

    /// What the edits depend on, read from the Mac and the file when the assistant applies them
    struct Context {
        /// Finger counts macOS switches spaces with, so a row's swipe takes another one
        var spaceSwitchFingers: Set<Int>
        var displayCount: Int
        var shortcuts: [ShortcutBinding]
        /// Apps that have a rule already; the recommended rules leave them alone
        var appsWithRules: Set<String>
        /// The control bar as chosen on its page; "Use Recommended" takes the default
        var controlBar = ControlBarChoice()
    }

    /// The control bar's step: the default is the docked bar on the left with its actions
    struct ControlBarChoice: Equatable {
        var shows = true
        var edge = ControlBarConfig().edge
        var actions = true
    }

    /// Apps whose windows are better left floating: video calls, a camera, a player, a viewer
    static let floatingApps = ["FaceTime", "Photo Booth", "VLC", "Preview"]

    /// The finger count for scrolling a row: three, or four when macOS switches spaces with three; none when it takes both
    static func swipeFingers(besides used: Set<Int>) -> Int? {
        [3, 4].first { !used.contains($0) }
    }

    static func edits(_ group: Group, in context: Context) -> [Edit] {
        switch group {
        case .spaces:
            return [.value(.string(SpaceMode.virtual.rawValue), key: "spaces", table: "")]
        case .keyboard:
            return [.value(.bool(true), key: "caps_lock_control_escape", table: "keyboard")]
        case .mouse:
            return [.value(.bool(true), key: "drag_windows", table: "keyboard"),
                    .value(.string(DragModifier.option.rawValue), key: "drag_modifier", table: "keyboard")]
        case .shortcuts:
            let plan = CommandCatalog.recommendedPlan(existing: context.shortcuts)
            return plan.remove.map { .removal(key: $0.description, table: "shortcuts") }
                + plan.add.map { .value(.string($0.command.text), key: $0.combo.description, table: "shortcuts") }
        case .layout:
            var edits: [Edit] = [.value(.bool(true), key: "auto_balance", table: "tiling"),
                                 .value(.string("option"), key: "scroll_modifier", table: "tiling")]
            if let fingers = swipeFingers(besides: context.spaceSwitchFingers) {
                edits.append(.value(.integer(fingers), key: "scroll_swipe_fingers", table: "tiling"))
            }
            return edits
        case .controlBar:
            let choice = context.controlBar
            let defaults = ControlBarConfig()
            guard choice.shows else {
                return [.value(.string(ControlBarConfig.Show.off.rawValue), key: "show", table: "control_bar")]
            }
            var edits: [Edit] = []
            if choice.edge != defaults.edge {
                edits.append(.value(.string(choice.edge.rawValue), key: "edge", table: "control_bar"))
            }
            if !choice.actions {
                let end = defaults.sections(at: .end).filter { $0 != .actions }.map { TOMLValue.string($0.rawValue) }
                edits.append(.value(.array(end), key: ControlBarConfig.Placement.end.key, table: "control_bar"))
            }
            return edits
        case .dock:
            // Switched in macOS by the assistant (`DockState.hide`), nothing in the file
            return []
        case .rules:
            var edits: [Edit] = floatingApps.filter { !context.appsWithRules.contains($0) }.map { .floatingRule(app: $0) }
            if context.displayCount > 1 {
                edits.append(.value(.bool(true), key: "stand_in_first_spaces", table: ""))
            }
            return edits
        }
    }

    /// Writes the chosen groups into the configuration file, through the same comment-keeping writer as Settings
    static func apply(_ groups: Set<Group>, in context: Context, to configuration: ConfigStore) {
        for group in Group.allCases where groups.contains(group) {
            for edit in edits(group, in: context) {
                switch edit {
                case .value(let value, let key, let table):
                    configuration.setFileValue(value, forKey: key, inTable: table)
                case .removal(let key, let table):
                    configuration.removeValue(forKey: key, inTable: table)
                case .floatingRule(let app):
                    configuration.appendArrayTable("rule", entries: [("app", .string(app)), ("float", .bool(true))])
                }
            }
        }
    }
}
