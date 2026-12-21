// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppConfig.swift
//  TilingBud
//
//  The typed configuration, read from the TOML document. Defaults apply for everything that is
//  missing; wrong types, out-of-range values and unknown keys are reported as issues with their
//  line and do not stop the remaining entries from applying.
//

import Foundation

struct AppConfig: Equatable {
    /// Window rules also act on the windows that are open when TilingBud starts
    var applyRulesAtLaunch = true
    /// The first space of a display that goes away gets a stand-in on the main display until the display returns
    var standInFirstSpaces = false
    /// The Mission Control spaces or workspaces of TilingBud's own (`spaces`); takes effect at the next start
    var spaces = SpaceMode.native
    var innerGap = 8.0
    var outerGap: EdgeGaps = 8
    /// The pointer goes along when the focus moves to another display (`[tiling] mouse_follows_focus`)
    var mouseFollowsFocus = true
    /// The window under the pointer gets the focus (`[tiling] focus_follows_mouse`)
    var focusFollowsMouse = FocusFollowsMouseMode.off
    /// Layout mode of every space without its own `layout` in its `[[space]]` entry
    var layout = LayoutMode.bsp
    /// Share of the first window when a managed window's area is split
    var splitRatio = 0.5
    var newWindowPlacement = LayoutPlacement.second
    /// Where a window taken out of the layout lies, and where it comes back
    var floatPosition = FloatPosition.center
    var tilePosition = TilePosition.previous
    /// Restore equal areas whenever windows join or leave a managed space
    var autoBalance = false
    /// A managed window dragged within its space keeps the place it is let go at, its neighbors make room
    var dragKeepsPlace = true
    /// A tile is split side by side while it is at least this many times as wide as high
    var splitWidthMultiplier = 1.0
    /// Modes `space --layout next|prev` steps through (`[tiling] layout_cycle`)
    var layoutCycle: [LayoutMode] = [.bsp, .main, .stacked]
    /// Shares `window --ratio next|prev` steps through (`[tiling] ratio_steps`)
    var ratioSteps = [0.5, 0.667, 0.333]
    /// `main` layout: side, share and number of windows of the main area
    var mainPosition = MainPosition.auto
    var mainRatio = 0.5
    var mainCount = 1
    /// `scroll` layout: width of a new column, the widths `window --ratio next|prev` steps through, and how focusing
    /// scrolls the row
    var scrollWidth = 0.5
    var scrollWidths = [0.5, 0.667, 1.0]
    /// `scroll`: the shares of its column's height `window --height next|prev` steps a window through
    var scrollHeights = [0.333, 0.5, 0.667]
    var scrollReveal = ScrollReveal.nearest
    /// Fingers of the horizontal swipe that scrolls a `scroll` row (3 or 4; 0 off), and the key that makes the scroll
    /// wheel scroll it (nil: none)
    var scrollSwipeFingers = 0
    var scrollModifier: DragModifier?
    /// Gaps a layout sets for itself (`[tiling] bsp_inner_gap`, `stacked_outer_gap`), instead of `innerGap` and `outerGap`
    var layoutInnerGaps: [LayoutMode: Double] = [:]
    var layoutOuterGaps: [LayoutMode: EdgeGaps] = [:]
    /// Docked zone: when its strip exists, and its size with `always`
    var dockZone = DockZoneMode.auto
    var dockSize = 340.0
    /// Name and layout per space by its Mission Control identifier (`[[space]]`), in file order
    var spaceEntries: [SpaceEntry] = []
    /// Keyboard shortcuts in file order (`[shortcuts]`, without the modes)
    var shortcuts: [ShortcutBinding] = []
    /// Named sets of shortcuts (`[shortcuts.mode.<name>]`) in file order
    var shortcutModes: [ShortcutMode] = []
    /// Apps in which no TilingBud shortcut runs (`[shortcuts] exclude_apps`)
    var shortcutExcludedApps: [String] = []
    /// Window rules in file order (later rules override earlier ones)
    var rules: [WindowRule] = []
    /// `[[signal]]` entries: shell commands run on events
    var signals: [Signal] = []
    var borders = BorderConfig()
    /// What the status item shows
    var menuBar = MenuBarConfig()
    /// The bar of a space with its windows and controls
    var controlBar = ControlBarConfig()
    /// What Caps Lock and Escape do
    var keyboard = KeyboardConfig()
    var updates = UpdatesConfig()
    /// Whether AI apps may control TilingBud (`tilingbud mcp`)
    var mcp = MCPConfig()
    /// Seconds between publishes that only changed window titles
    var titleUpdateInterval = 2.0
    /// Seconds between the safety re-reads of the window state
    var pollInterval = 5.0
    /// Settings per display and setup (`[[display_profile]]`), in file order; applied by `ProfileResolver`
    var displayProfiles: [DisplayProfile] = []
    /// Layouts a display profile gives spaces on its display, by space name or identifier (set by `ProfileResolver`)
    var profileSpaceLayouts: [String: LayoutMode] = [:]
    /// The layout a display profile gives every space on its display (`all_spaces.layout`)
    var profileAllSpacesLayout: LayoutMode?

    /// The `[[space]]` entry of a space, found by its identifier
    func spaceEntry(of space: Space) -> SpaceEntry? {
        guard let id = space.stableID else { return nil }
        return spaceEntries.first { $0.id == id }
    }

    /// The saved layout a space keeps (`[[space]] layout_preset`), written when it is applied
    func keptLayout(of space: Space) -> String? { spaceEntry(of: space)?.layoutPreset }

    /// The space's own layout from its `[[space]]` entry; nil when it follows the default
    func ownLayoutMode(of space: Space) -> LayoutMode? {
        spaceEntry(of: space)?.layout
    }

    /// The layout mode of a space: a display profile's layout for it, else the profile's layout for all spaces, else
    /// its own, else the global one.
    func layoutMode(of space: Space) -> LayoutMode {
        profileLayoutMode(of: space) ?? profileAllSpacesLayout ?? ownLayoutMode(of: space) ?? layout
    }

    private func profileLayoutMode(of space: Space) -> LayoutMode? {
        guard !profileSpaceLayouts.isEmpty else { return nil }
        if let id = space.stableID, let mode = profileSpaceLayouts[id] { return mode }
        return name(of: space).flatMap { profileSpaceLayouts[$0] }
    }

    /// The name the user gave the space; nil when it has none
    func name(of space: Space) -> String? {
        spaceNaming.name(of: space)
    }

    /// How TilingBud writes a reference to the space into the configuration (Settings > Shortcuts, the rule form): its
    /// name when no other space has it, so the reference stays with the space when the numbers move; else its number
    /// over all displays
    func reference(to space: Space) -> SpaceTarget {
        uniqueName(of: space).map(SpaceTarget.name) ?? .index(space.index)
    }

    /// The entries of a rule that sends windows to the space (Settings > Spaces, "Opens Here"): its name as in
    /// `reference(to:)`, else its number on its display together with that display, as rules count
    func ruleEntries(sendingTo space: Space) -> [(key: String, value: TOMLValue)] {
        if let name = uniqueName(of: space) { return [("space", .string(name))] }
        return [("space", .integer(space.displayPosition ?? space.index)), ("display", .integer(space.display))]
    }

    /// The space's name while no other space carries it
    func uniqueName(of space: Space) -> String? {
        name(of: space).flatMap { spaceCount(named: $0) == 1 ? $0 : nil }
    }

    /// Every way the file can reach the space now: its number, and its name when it has one
    func references(reaching space: Space) -> [SpaceTarget] {
        [.index(space.index)] + (name(of: space).map { [.name($0)] } ?? [])
    }

    /// How many spaces carry the name, ignoring case
    private func spaceCount(named name: String) -> Int {
        spaceNaming.byID.values
            .filter { $0.caseInsensitiveCompare(name) == .orderedSame }.count
    }

    /// Rules and shortcuts that name a space no `[[space]]` entry has, or several have; they move and switch nothing
    func spaceNameIssues() -> [ConfigIssue] {
        func problem(_ target: SpaceTarget?) -> LocalizedStringResource? {
            guard case .name(let name)? = target else { return nil }
            let count = spaceCount(named: name)
            if count == 0 { return "no space is named \"\(name)\"" }
            return count > 1 ? "\(count) spaces are named \"\(name)\"; give them different names" : nil
        }
        var issues: [ConfigIssue] = []
        for rule in rules {
            if let text = problem(rule.space) { issues.append(ConfigIssue(line: rule.line, message: text)) }
        }
        for binding in shortcuts + shortcutModes.flatMap(\.bindings) {
            for command in binding.action.commands {
                let target: SpaceTarget?
                switch command {
                case .focusSpace(let space, _), .moveWindow(let space, _, _, _, _): target = space
                default: target = nil
                }
                if let text = problem(target) { issues.append(ConfigIssue(line: binding.line, message: text)) }
            }
        }
        return issues
    }

    /// Names of saved layouts that do not exist, places a layout does not have, and slots of a layout no space keeps
    func layoutIssues(layouts: [String: SavedLayout]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        let kept = Set(spaceEntries.compactMap(\.layoutPreset))
        for entry in spaceEntries {
            if let preset = entry.layoutPreset, layouts[preset] == nil {
                issues.append(ConfigIssue(line: entry.layoutPresetLine, message: "there is no saved layout \"\(preset)\" (layouts/\(preset).json)"))
            }
        }
        for rule in rules {
            guard let slot = rule.slot else { continue }
            if let layout = layouts[slot.layout] {
                if !slot.exists(in: layout) {
                    issues.append(ConfigIssue(line: rule.line, message: "the saved layout \"\(slot.layout)\" has no such place in slot"))
                } else if !kept.contains(slot.layout) {
                    issues.append(ConfigIssue(line: rule.line, message: "no space keeps the layout \"\(slot.layout)\" of slot (layout_preset in its [[space]])"))
                }
            } else {
                issues.append(ConfigIssue(line: rule.line, message: "there is no saved layout \"\(slot.layout)\" (layouts/\(slot.layout).json)"))
            }
        }
        return issues
    }

    /// Shortcuts that open an app that is not installed; the other shortcuts stay active
    func unknownAppIssues(isInstalled: (String) -> Bool) -> [ConfigIssue] {
        (shortcuts + shortcutModes.flatMap(\.bindings)).flatMap { binding in
            binding.action.commands.compactMap { command -> ConfigIssue? in
                guard case .openApp(let opening) = command, !isInstalled(opening.app) else { return nil }
                return ConfigIssue(line: binding.line, message: "\(binding.key): no app named \"\(opening.app)\" was found")
            }
        }
    }

    /// `[[space]]` entries whose space does not exist any more (removed, or from another machine); they are
    /// kept in the file and listed in Settings
    func unusedSpaceEntries(spaces: [Space]) -> [SpaceEntry] {
        let current = Set(spaces.compactMap(\.stableID))
        // The entries of the other space mode wait for it
        let workspaces = self.spaces == .virtual
        return spaceEntries.filter { !current.contains($0.id) && WorkspaceStore.isStableID($0.id) == workspaces }
    }

    /// The shortcuts that switch to a space by its number or its name, for the shortcut shown in a space's label
    var switchSpaceShortcuts: SpaceSwitchShortcuts {
        SpaceSwitchShortcuts(entries: shortcuts.compactMap { binding in
            guard case .focusSpace(let target, nil)? = binding.command else { return nil }
            return SpaceSwitchShortcuts.Entry(target: target, combo: binding.combo)
        }, naming: spaceNaming)
    }

    var spaceNaming: SpaceNaming {
        SpaceNaming(byID: Dictionary(spaceEntries.compactMap { entry in entry.name.map { (entry.id, $0) } },
                                     uniquingKeysWith: { first, _ in first }),
                    iconsByID: Dictionary(spaceEntries.compactMap { entry in entry.icon.map { (entry.id, $0) } },
                                          uniquingKeysWith: { first, _ in first }),
                    layoutsByID: Dictionary(spaceEntries.compactMap { entry in entry.layoutPreset.map { (entry.id, $0) } },
                                            uniquingKeysWith: { first, _ in first }))
    }

    var layoutSettings: LayoutSettings {
        LayoutSettings(innerGap: innerGap, outerGap: outerGap, splitRatio: splitRatio,
                       newWindowPlacement: newWindowPlacement, tilePosition: tilePosition, floatPosition: floatPosition, autoBalance: autoBalance, dragKeepsPlace: dragKeepsPlace, splitWidthMultiplier: splitWidthMultiplier,
                       mainPosition: mainPosition, mainRatio: mainRatio, mainCount: mainCount,
                       stackBar: stackBarSide, layoutInnerGaps: layoutInnerGaps.mapValues { CGFloat($0) },
                       layoutOuterGaps: layoutOuterGaps, dockZone: dockZone, dockSize: dockSize,
                       dockEdges: Set(rules.compactMap(\.dock)), scrollWidth: scrollWidth, scrollWidths: scrollWidths,
                       scrollHeights: scrollHeights, scrollReveal: scrollReveal)
    }

    /// Where a `stacked` space keeps room for the control bar that lists its windows
    var stackBarSide: StackBarSide {
        // A docked bar has its room on every arranged space already
        guard controlBar.replacesStackBar, controlBar.show != .off, !controlBar.isDocked else { return .off }
        return StackBarSide(controlBar.edge)
    }

    /// Tables that other features read themselves (shortcuts, rules, borders) and their keys are
    /// validated by them; here they are only known so they are not reported as unknown.
    static let featureTables: Set<String> = ["shortcuts", "rule", "signal"]

    /// Keys of the tables this type reads. An empty set means the table takes any key.
    static let schema: [String: Set<String>] = [
        "": ["apply_rules_at_launch", "stand_in_first_spaces", "spaces"],
        "tiling": ["inner_gap", "outer_gap", "mouse_follows_focus", "focus_follows_mouse", "layout", "split_ratio",
                   "new_window_placement", "float_position", "tile_position", "auto_balance", "drag_keeps_place", "split_width_multiplier", "layout_cycle", "ratio_steps", "main_position", "main_ratio", "main_count",
                   "scroll_width", "scroll_widths", "scroll_heights", "scroll_reveal", "scroll_swipe_fingers", "scroll_modifier",
                   "bsp_inner_gap", "bsp_outer_gap", "main_inner_gap", "main_outer_gap", "stacked_inner_gap", "stacked_outer_gap",
                   "scroll_inner_gap", "scroll_outer_gap",
                   "dock_zone", "dock_size"],
        // Every [[space]] entry
        "space": SpaceEntry.keys,
        "borders": BorderConfig.keys,
        "menu_bar": MenuBarConfig.keys,
        "control_bar": ControlBarConfig.keys,
        "keyboard": KeyboardConfig.keys,
        "updates": UpdatesConfig.keys,
        "mcp": MCPConfig.keys,
        "performance": ["title_update_interval", "poll_interval"],
        // Every [[display_profile]]; its keys are checked by `DisplayProfile`
        "display_profile": []
    ]

    static let splitRatioRange = 0.1...0.9
    static let mainCountRange = 1...10
    static let scrollSwipeFingerCounts = [0, 3, 4]
    static let dockSizeRange = 100.0...1000.0
    static let splitWidthMultiplierRange = 0.1...3.0
    static var layoutModeMessage: LocalizedStringResource {
        "layout must be one of \(LayoutMode.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))"
    }

    nonisolated static let gapRange = 0.0...200.0
    /// Wider than `gapRange`: an edge can keep room for widgets
    nonisolated static let outerGapRange = 0.0...1000.0
    static let titleIntervalRange = 0.2...30.0
    static let pollIntervalRange = 0.25...10.0

    /// - Parameter resolvingProfiles: False while `ProfileResolver` reads a file with a profile applied
    static func from(_ document: TOMLDocument, resolvingProfiles: Bool = true) -> (config: AppConfig, issues: [ConfigIssue]) {
        var config = AppConfig()
        var issues = document.issues

        // Unknown sections and keys
        for table in document.tables {
            let schemaName = table.name
            if table.name != "", schema[schemaName] == nil, !featureTables.contains(table.name),
               !table.name.hasPrefix(ShortcutTable.modePrefix) || table.name == ShortcutTable.modePrefix {
                issues.append(ConfigIssue(line: table.line, message: "unknown section [\(table.name)]"))
                continue
            }
            guard let known = schema[schemaName], !known.isEmpty else { continue }
            for entry in table.entries where !known.contains(entry.key) {
                issues.append(ConfigIssue(line: entry.line, message: table.name.isEmpty
                    ? "unknown key \(entry.key)"
                    : "unknown key \(entry.key) in [\(table.name)]"))
            }
        }

        let root = document.table("")

        if let entry = root?.entry("apply_rules_at_launch") {
            if let value = entry.value.boolValue {
                config.applyRulesAtLaunch = value
            } else {
                issues.append(ConfigIssue(line: entry.line, message: "apply_rules_at_launch must be true or false"))
            }
        }

        if let entry = root?.entry("stand_in_first_spaces") {
            if let value = entry.value.boolValue {
                config.standInFirstSpaces = value
            } else {
                issues.append(ConfigIssue(line: entry.line, message: "stand_in_first_spaces must be true or false"))
            }
        }

        if let entry = root?.entry("spaces") {
            if let mode = entry.value.stringValue.flatMap(SpaceMode.init(rawValue:)) {
                config.spaces = mode
            } else {
                issues.append(ConfigIssue(line: entry.line, message: "spaces must be \"native\" or \"virtual\""))
            }
        }

        if let tiling = document.table("tiling") {
            func gap(_ key: String) -> Double? {
                guard let entry = tiling.entry(key) else { return nil }
                if let value = entry.value.doubleValue, gapRange.contains(value) { return value }
                issues.append(ConfigIssue(line: entry.line, message: "\(key) must be a number from 0 to 200"))
                return nil
            }
            /// One number for every edge, or four: top, right, bottom, left
            func edgeGaps(_ key: String) -> EdgeGaps? {
                guard let entry = tiling.entry(key) else { return nil }
                if let value = entry.value.doubleValue, outerGapRange.contains(value) { return EdgeGaps(value) }
                if let sides = entry.value.arrayValue?.compactMap(\.doubleValue), sides.count == 4,
                   entry.value.arrayValue?.count == 4, sides.allSatisfy(outerGapRange.contains) {
                    return EdgeGaps(top: sides[0], right: sides[1], bottom: sides[2], left: sides[3])
                }
                issues.append(ConfigIssue(line: entry.line, message: "\(key) must be a number from 0 to 1000, or four of them: top, right, bottom, left"))
                return nil
            }
            config.innerGap = gap("inner_gap") ?? config.innerGap
            config.outerGap = edgeGaps("outer_gap") ?? config.outerGap

            if let entry = tiling.entry("mouse_follows_focus") {
                if let value = entry.value.boolValue {
                    config.mouseFollowsFocus = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "mouse_follows_focus must be true or false"))
                }
            }

            if let entry = tiling.entry("focus_follows_mouse") {
                if let mode = entry.value.stringValue.flatMap(FocusFollowsMouseMode.init(rawValue:)) {
                    config.focusFollowsMouse = mode
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "focus_follows_mouse must be \"off\", \"autoraise\" or \"autofocus\""))
                }
            }

            if let entry = tiling.entry("layout") {
                if let mode = entry.value.stringValue.flatMap(LayoutMode.init(rawValue:)) {
                    config.layout = mode
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: layoutModeMessage))
                }
            }
            if let entry = tiling.entry("split_ratio") {
                if let value = entry.value.doubleValue, splitRatioRange.contains(value) {
                    config.splitRatio = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "split_ratio must be a number from 0.1 to 0.9"))
                }
            }
            if let entry = tiling.entry("new_window_placement") {
                if let placement = entry.value.stringValue.flatMap(LayoutPlacement.init(rawValue:)) {
                    config.newWindowPlacement = placement
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "new_window_placement must be \"first\" or \"second\""))
                }
            }
            if let entry = tiling.entry("float_position") {
                if let value = entry.value.stringValue.flatMap(FloatPosition.init(rawValue:)) {
                    config.floatPosition = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "float_position must be \"center\", \"stay\" or \"last\""))
                }
            }
            if let entry = tiling.entry("tile_position") {
                if let value = entry.value.stringValue.flatMap(TilePosition.init(rawValue:)) {
                    config.tilePosition = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "tile_position must be \"previous\" or \"focused\""))
                }
            }
            if let entry = tiling.entry("auto_balance") {
                if let value = entry.value.boolValue {
                    config.autoBalance = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "auto_balance must be true or false"))
                }
            }
            if let entry = tiling.entry("drag_keeps_place") {
                if let value = entry.value.boolValue {
                    config.dragKeepsPlace = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "drag_keeps_place must be true or false"))
                }
            }
            if let entry = tiling.entry("split_width_multiplier") {
                if let value = entry.value.doubleValue, splitWidthMultiplierRange.contains(value) {
                    config.splitWidthMultiplier = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "split_width_multiplier must be a number from 0.1 to 3"))
                }
            }
            if let entry = tiling.entry("layout_cycle") {
                if let modes = entry.value.stringArray?.map(LayoutMode.init(rawValue:)), !modes.isEmpty, !modes.contains(nil) {
                    config.layoutCycle = modes.compactMap { $0 }
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "layout_cycle must be a list of \(LayoutMode.allCases.map(\.rawValue).joined(separator: ", "))"))
                }
            }
            if let entry = tiling.entry("ratio_steps") {
                let steps = entry.value.arrayValue?.compactMap(\.doubleValue) ?? []
                if !steps.isEmpty, steps.count == entry.value.arrayValue?.count, steps.allSatisfy(splitRatioRange.contains) {
                    config.ratioSteps = steps
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "ratio_steps must be a list of numbers from 0.1 to 0.9"))
                }
            }
            if let entry = tiling.entry("main_position") {
                if let position = entry.value.stringValue.flatMap(MainPosition.init(rawValue:)) {
                    config.mainPosition = position
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "main_position must be \"auto\", \"left\", \"right\", \"top\" or \"bottom\""))
                }
            }
            if let entry = tiling.entry("main_ratio") {
                if let value = entry.value.doubleValue, splitRatioRange.contains(value) {
                    config.mainRatio = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "main_ratio must be a number from 0.1 to 0.9"))
                }
            }
            if let entry = tiling.entry("main_count") {
                if let value = entry.value.intValue, mainCountRange.contains(value) {
                    config.mainCount = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "main_count must be a whole number from 1 to 10"))
                }
            }
            if let entry = tiling.entry("scroll_width") {
                if let value = entry.value.doubleValue, ScrollLayout.widthRange.contains(value) {
                    config.scrollWidth = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_width must be a number from 0.1 to 1"))
                }
            }
            if let entry = tiling.entry("scroll_widths") {
                let widths = entry.value.arrayValue?.compactMap(\.doubleValue) ?? []
                if !widths.isEmpty, widths.count == entry.value.arrayValue?.count, widths.allSatisfy(ScrollLayout.widthRange.contains) {
                    config.scrollWidths = widths
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_widths must be a list of numbers from 0.1 to 1"))
                }
            }
            if let entry = tiling.entry("scroll_heights") {
                let heights = entry.value.arrayValue?.compactMap(\.doubleValue) ?? []
                if !heights.isEmpty, heights.count == entry.value.arrayValue?.count, heights.allSatisfy(splitRatioRange.contains) {
                    config.scrollHeights = heights
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_heights must be a list of numbers from 0.1 to 0.9"))
                }
            }
            if let entry = tiling.entry("scroll_reveal") {
                if let value = entry.value.stringValue.flatMap(ScrollReveal.init(rawValue:)) {
                    config.scrollReveal = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_reveal must be \"nearest\" or \"center\""))
                }
            }
            if let entry = tiling.entry("scroll_swipe_fingers") {
                if let value = entry.value.intValue, scrollSwipeFingerCounts.contains(value) {
                    config.scrollSwipeFingers = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_swipe_fingers must be 0 (off), 3 or 4"))
                }
            }
            if let entry = tiling.entry("scroll_modifier") {
                if let text = entry.value.stringValue, text.isEmpty || DragModifier(rawValue: text) != nil {
                    config.scrollModifier = DragModifier(rawValue: text)
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "scroll_modifier must be \"\" (none), \"option\", \"control\", \"command\", \"shift\", \"fn\" or \"control_command\""))
                }
            }
            for mode in LayoutMode.arranging {
                config.layoutInnerGaps[mode] = gap("\(mode.rawValue)_inner_gap")
                config.layoutOuterGaps[mode] = edgeGaps("\(mode.rawValue)_outer_gap")
            }
            if let entry = tiling.entry("dock_zone") {
                if let mode = entry.value.stringValue.flatMap(DockZoneMode.init(rawValue:)) {
                    config.dockZone = mode
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "dock_zone must be \"auto\" or \"always\""))
                }
            }
            if let entry = tiling.entry("dock_size") {
                if let value = entry.value.doubleValue, dockSizeRange.contains(value) {
                    config.dockSize = value
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "dock_size must be a number from 100 to 1000"))
                }
            }
        }

        for table in document.arrayTables("space") {
            guard let id = table.value("id")?.stringValue, !id.isEmpty else {
                issues.append(ConfigIssue(line: table.line, message: "[[space]] needs id = \"<identifier>\"; the entry is ignored"))
                continue
            }
            guard !config.spaceEntries.contains(where: { $0.id == id }) else {
                issues.append(ConfigIssue(line: table.line, message: "a second [[space]] with id \(id); the entry is ignored"))
                continue
            }
            var entry = SpaceEntry(id: id)
            if let name = table.entry("name") {
                if let text = name.value.stringValue { entry.name = text } else {
                    issues.append(ConfigIssue(line: name.line, message: "name must be text"))
                }
            }
            if let iconEntry = table.entry("icon") {
                if let icon = iconEntry.value.stringValue.flatMap(SpaceIcon.init) { entry.icon = icon } else {
                    issues.append(ConfigIssue(line: iconEntry.line, message: SpaceIcon.invalidMessage))
                }
            }
            if let layoutEntry = table.entry("layout") {
                if let mode = layoutEntry.value.stringValue.flatMap(LayoutMode.init(rawValue:)) { entry.layout = mode } else {
                    issues.append(ConfigIssue(line: layoutEntry.line, message: layoutModeMessage))
                }
            }
            if let displayEntry = table.entry("display") {
                if let names = displayEntry.value.stringValue.map({ [$0] }) ?? displayEntry.value.stringArray, !names.isEmpty {
                    entry.displays = names
                } else {
                    issues.append(ConfigIssue(line: displayEntry.line, message: "display must be a display name, \"main\" or a list of them"))
                }
            }
            if let preset = table.entry("layout_preset") {
                if let name = preset.value.stringValue, !name.isEmpty {
                    entry.layoutPreset = name
                    entry.layoutPresetLine = preset.line
                } else {
                    issues.append(ConfigIssue(line: preset.line, message: "layout_preset must be the name of a saved layout"))
                }
            }
            config.spaceEntries.append(entry)
        }


        if let shortcuts = document.table("shortcuts") {
            config.shortcuts = ShortcutTable.bindings(of: shortcuts, isMode: false, skipping: ["exclude_apps"], issues: &issues)
            if let entry = shortcuts.entry("exclude_apps") {
                if let names = entry.value.stringArray {
                    config.shortcutExcludedApps = names
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "exclude_apps must be a list of app names or bundle identifiers, e.g. [\"Factorio\"]"))
                }
            }
        }
        for table in document.tables where table.name.hasPrefix(ShortcutTable.modePrefix) && !table.isArrayElement {
            let name = String(table.name.dropFirst(ShortcutTable.modePrefix.count))
            var mode = ShortcutMode(name: name, line: table.line)
            if let entry = table.entry("capture") {
                if let flag = entry.value.boolValue { mode.capture = flag } else {
                    issues.append(ConfigIssue(line: entry.line, message: "capture must be true or false"))
                }
            }
            mode.bindings = ShortcutTable.bindings(of: table, isMode: true, skipping: ["capture"], issues: &issues)
            config.shortcutModes.append(mode)
        }

        if let performance = document.table("performance") {
            func seconds(_ key: String, _ range: ClosedRange<Double>, _ current: Double) -> Double {
                guard let entry = performance.entry(key) else { return current }
                if let value = entry.value.doubleValue, range.contains(value) { return value }
                issues.append(ConfigIssue(line: entry.line, message: "\(key) must be a number of seconds from \(range.lowerBound) to \(range.upperBound)"))
                return current
            }
            config.titleUpdateInterval = seconds("title_update_interval", titleIntervalRange, config.titleUpdateInterval)
            config.pollInterval = seconds("poll_interval", pollIntervalRange, config.pollInterval)
        }

        let parsedBorders = BorderConfig.parse(document.table("borders"))
        config.borders = parsedBorders.config
        issues.append(contentsOf: parsedBorders.issues.filter { issue in !issues.contains(issue) })

        let parsedMenuBar = MenuBarConfig.parse(document.table("menu_bar"))
        config.menuBar = parsedMenuBar.config
        issues.append(contentsOf: parsedMenuBar.issues.filter { issue in !issues.contains(issue) })

        let parsedControlBar = ControlBarConfig.parse(document.table("control_bar"))
        config.controlBar = parsedControlBar.config
        issues.append(contentsOf: parsedControlBar.issues.filter { issue in !issues.contains(issue) })

        let parsedKeyboard = KeyboardConfig.parse(document.table("keyboard"))
        config.keyboard = parsedKeyboard.config
        issues.append(contentsOf: parsedKeyboard.issues.filter { issue in !issues.contains(issue) })

        let parsedUpdates = UpdatesConfig.parse(document.table("updates"))
        config.updates = parsedUpdates.config
        issues.append(contentsOf: parsedUpdates.issues.filter { issue in !issues.contains(issue) })

        let parsedMCP = MCPConfig.parse(document.table("mcp"))
        config.mcp = parsedMCP.config
        issues.append(contentsOf: parsedMCP.issues.filter { issue in !issues.contains(issue) })

        let parsedRules = WindowRuleParser.parse(document)
        config.rules = parsedRules.rules
        issues.append(contentsOf: parsedRules.issues)
        let parsedSignals = SignalParser.parse(document)
        config.signals = parsedSignals.signals
        issues.append(contentsOf: parsedSignals.issues)
        issues.append(contentsOf: config.spaceNameIssues())

        if resolvingProfiles {
            let parsedProfiles = DisplayProfile.parseAll(document)
            config.displayProfiles = parsedProfiles.profiles
            let profileIssues = parsedProfiles.issues + ProfileResolver.issues(document, profiles: parsedProfiles.profiles)
            issues += profileIssues.sorted { ($0.line ?? 0) < ($1.line ?? 0) }
        }

        return (config, issues)
    }
}

/// Name and layout of one space, stored by the space's Mission Control identifier (`Space.stableID`).
nonisolated struct SpaceEntry: Equatable {
    static let keys: Set<String> = ["id", "name", "icon", "layout", "display", "layout_preset"]

    let id: String
    var name: String?
    /// The symbol shown with the name (label part `icon`)
    var icon: SpaceIcon?
    var layout: LayoutMode?
    /// Displays the space belongs on, the first connected one wins: display names or "main" (`display = "Monitor 27"`
    /// or `display = ["Monitor 27", "main"]`); without a connected one it goes to the main display
    var displays: [String] = []
    /// The saved layout the space is arranged by, and the line that sets it
    var layoutPreset: String?
    var layoutPresetLine = 0
}

/// The shortcuts that switch to a space (`space --focus 3`, `space --focus Comm`), in the file's order: a space's label
/// shows the first one that reaches it, by its number over all displays or by its name, so a shortcut by name stays
/// with its space when the numbers move
nonisolated struct SpaceSwitchShortcuts: Equatable {
    struct Entry: Equatable {
        let target: SpaceTarget
        let combo: KeyCombo
    }

    var entries: [Entry] = []
    var naming = SpaceNaming()

    func combo(for space: Space) -> KeyCombo? {
        let name = naming.name(of: space)
        return entries.first { entry in
            switch entry.target {
            case .index(let number): number == space.index
            case .name(let target): name?.caseInsensitiveCompare(target) == .orderedSame
            case .next, .prev, .recent: false
            }
        }?.combo
    }
}

/// The names the user gave spaces, by the space's identifier.
nonisolated struct SpaceNaming: Equatable {
    var byID: [String: String] = [:]
    var iconsByID: [String: SpaceIcon] = [:]
    /// The saved layout each space keeps (`layout_preset`)
    var layoutsByID: [String: String] = [:]

    var isEmpty: Bool { byID.isEmpty && iconsByID.isEmpty && layoutsByID.isEmpty }

    func name(of space: Space) -> String? {
        space.stableID.flatMap { byID[$0] }
    }

    func icon(of space: Space) -> SpaceIcon? {
        space.stableID.flatMap { iconsByID[$0] }
    }

    func savedLayout(of space: Space) -> String? {
        space.stableID.flatMap { layoutsByID[$0] }
    }
}
