// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarConfig.swift
//  TilingBud
//
//  The control bar of a space (`[control_bar]` in the configuration file): when it shows, its form and look, at which
//  edge, its sections and the commands of its Actions section. It replaces the icon bar of `stacked` spaces
//  and the bar of covered floating windows.
//

import Foundation

nonisolated struct ControlBarConfig: Equatable {

    /// When a space has a bar and in which form. A docked bar is always there: one that came and went would move the
    /// windows beside it each time, so docking and showing are one choice.
    enum Show: String, CaseIterable {
        /// Floating, while a section has something the user should see: a covered floating window, or a `stacked`
        /// space when the bar replaces the stack bar
        case auto
        /// Floating, on every space
        case always
        /// A strip along the whole edge on every space; the windows are arranged beside it
        case docked
        /// Floating, while the pointer rests at the bar's edge
        case hover
        case off
    }

    /// The form of the bar, which follows from `show`
    enum Style: String, CaseIterable {
        /// A short bar centered at the edge, above the windows
        case floating
        /// A strip along the whole edge; the layout keeps room for it, so it covers nothing and nothing covers it
        case docked
    }

    enum Section: String, CaseIterable {
        /// The space's label: its number, name, switch shortcut or layout symbol (`label`)
        case space
        case layout, windows, floating, presets, actions
        /// The shortcut mode that is on (`shortcuts --mode`), while one is
        case mode
    }

    /// Where along the bar a group of sections stands: at its start (left or top), in its middle or at its end (right
    /// or bottom). A bar with sections in the middle or at the end spans its whole edge.
    enum Placement: String, CaseIterable {
        case start, center, end

        /// The place a configuration key lists the sections of
        init?(key: String) {
            guard let placement = Self.allCases.first(where: { $0.key == key }) else { return nil }
            self = placement
        }

        /// The configuration key that lists the sections of this place
        var key: String {
            switch self {
            case .start: return "sections"
            case .center: return "sections_center"
            case .end: return "sections_end"
            }
        }
    }

    /// An entry of the Actions section: one command at a click, or a choice of values (`gaps`, `arrange`)
    enum Action: String, CaseIterable {
        case balance
        case autoBalance = "auto-balance"
        case gaps, arrange
        case raiseFloating = "raise-floating"
        case overview
    }

    var show = Show.docked
    /// Thickness of the bar across its edge in points; its buttons are 8 pt smaller
    var size = 32.0
    /// How much of the bar's translucent background shows: 0 leaves only its buttons
    var backgroundOpacity = 0.4
    /// A thin line around the bar
    var border = false
    /// The corners of the bar, its block and its marks, as `[menu_bar] theme`
    var theme = MenuBarConfig.Theme.soft
    var edge = ScreenEdge.left
    /// Sections at the bar's start, in order (`sections`)
    var sections: [Section] = [.space, .layout, .presets]
    /// Sections in the bar's middle (`sections_center`)
    var centerSections: [Section] = [.mode, .windows, .floating]
    /// Sections at the bar's end (`sections_end`)
    var endSections: [Section] = [.actions]
    /// The parts of the Space section, as `[menu_bar] label` without the layout, which has a section of its own
    var label: [SpaceLabelPart] = [.number, .name]
    /// Which parts of the Space section sit on a block, as `[menu_bar] label_block` without `pill`
    var labelBlock = MenuBarConfig.LabelBlock.first
    /// The color of the block, as `[menu_bar] block_color`
    var blockColor = MenuBarConfig.BlockColor.auto

    static let labelParts: [SpaceLabelPart] = [.number, .icon, .name, .shortcut]
    static let labelBlocks: [MenuBarConfig.LabelBlock] = [.none, .first, .label]
    /// Entries of the Actions section in display order
    var actions: [Action] = ControlBarConfig.defaultActions
    /// A `stacked` space shows its windows in the control bar (in `auto`, it then always has a bar)
    var replacesStackBar = true
    /// In `auto`, a covered floating window brings the bar
    var coveredFloating = true
    /// Windows on all spaces (`all_spaces`) count as floating windows of the space they are shown on
    var allSpacesWindows = true
    /// One icon per app in the Windows and Floating sections, with the number of its windows, as `[menu_bar]
    /// icon_grouping`; or one icon per window
    var iconGrouping = IconGroupingMode.perApp

    static let defaultActions: [Action] = [.balance, .gaps, .arrange, .raiseFloating, .overview]

    static let keys: Set<String> = ["show", "size", "background_opacity", "border", "theme", "edge", "sections", "sections_center", "sections_end", "label", "label_block", "block_color",
                                         "actions", "replaces_stack_bar", "covered_floating", "all_spaces_windows",
                                         "icon_grouping"]

    static let backgroundOpacityRange = 0.0...1.0
    static let sizeRange = 24.0...56.0

    var style: Style {
        switch show {
        case .docked: return .docked
        case .auto, .always, .hover, .off: return .floating
        }
    }

    /// A `docked` bar is there on every space, so the windows beside it never move because it comes
    /// and goes
    var isDocked: Bool { style != .floating }

    func sections(at placement: Placement) -> [Section] {
        switch placement {
        case .start: return sections
        case .center: return centerSections
        case .end: return endSections
        }
    }

    mutating func setSections(_ list: [Section], at placement: Placement) {
        switch placement {
        case .start: sections = list
        case .center: centerSections = list
        case .end: endSections = list
        }
    }

    /// The sections in use with their places, from the bar's start to its end
    var placedSections: [(section: Section, placement: Placement)] {
        Placement.allCases.flatMap { placement in sections(at: placement).map { (section: $0, placement: placement) } }
    }

    /// Where a section stands; nil for one the bar does not show
    func placement(of section: Section) -> Placement? {
        Placement.allCases.first { sections(at: $0).contains(section) }
    }

    /// The bar with `section` moved to `placement`, before `successor` or at the end of that place, or left out
    /// without a placement; nil when the bar would have no section left
    func placing(_ section: Section, at placement: Placement?, before successor: Section? = nil) -> ControlBarConfig? {
        guard successor != section else { return self }
        var placed = self
        for place in Placement.allCases {
            placed.setSections(sections(at: place).filter { $0 != section }, at: place)
        }
        if let placement {
            var list = placed.sections(at: placement)
            list.insert(section, at: successor.flatMap { list.firstIndex(of: $0) } ?? list.endIndex)
            placed.setSections(list, at: placement)
        }
        return Placement.allCases.contains { !placed.sections(at: $0).isEmpty } ? placed : nil
    }

    /// Reads the `[control_bar]` table; problems are reported with their line and the default is used.
    static func parse(_ table: TOMLTable?) -> (config: ControlBarConfig, issues: [ConfigIssue]) {
        var config = ControlBarConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }

        func choice<T: RawRepresentable & CaseIterable>(_ entry: TOMLEntry, _ type: T.Type, _ apply: (T) -> Void) where T.RawValue == String {
            if let value = entry.value.stringValue.flatMap(T.init(rawValue:)) { apply(value) } else {
                let allowed = T.allCases.map { "\"\($0.rawValue)\"" }
                issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) must be \(allowed.dropLast().joined(separator: ", ")) or \(allowed.last ?? "")"))
            }
        }

        // The section lists read so far: a section a later list names again is a problem of that list
        var placedKeys: Set<String> = []
        for entry in table.entries {
            switch entry.key {
            case "show": choice(entry, Show.self) { config.show = $0 }
            case "size":
                if let value = entry.value.doubleValue, sizeRange.contains(value) { config.size = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "size must be a number from 24 to 56"))
                }
            case "background_opacity":
                if let value = entry.value.doubleValue, backgroundOpacityRange.contains(value) { config.backgroundOpacity = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "background_opacity must be a number from 0 to 1"))
                }
            case "border":
                if let value = entry.value.boolValue { config.border = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "border must be true or false"))
                }
            case "theme": choice(entry, MenuBarConfig.Theme.self) { config.theme = $0 }
            case "edge": choice(entry, ScreenEdge.self) { config.edge = $0 }
            case "sections", "sections_center", "sections_end":
                let placement = Placement(key: entry.key) ?? .start
                let sections = entry.value.arrayValue?.compactMap { $0.stringValue.flatMap(Section.init(rawValue:)) } ?? []
                let elsewhere = Placement.allCases.filter { $0 != placement && placedKeys.contains($0.key) }.flatMap { config.sections(at: $0) }
                if let values = entry.value.arrayValue, sections.count == values.count, Set(sections).count == sections.count,
                   Set(sections).isDisjoint(with: elsewhere) {
                    config.setSections(sections, at: placement)
                    placedKeys.insert(entry.key)
                } else {
                    let names = Section.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
                    issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) must list \(names), each once in sections, sections_center and sections_end together"))
                }
            case "label":
                if let parts = SpaceLabelPart.parts(of: entry.value), parts.allSatisfy(labelParts.contains) { config.label = parts } else {
                    issues.append(ConfigIssue(line: entry.line, message: "label must list \"number\", \"name\" and \"shortcut\", each at most once"))
                }
            case "label_block":
                if let block = entry.value.stringValue.flatMap(MenuBarConfig.LabelBlock.init(rawValue:)), labelBlocks.contains(block) {
                    config.labelBlock = block
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "label_block must be \"none\", \"first\" or \"label\""))
                }
            case "block_color":
                if let color = entry.value.stringValue.flatMap(MenuBarConfig.BlockColor.parse) { config.blockColor = color } else {
                    issues.append(ConfigIssue(line: entry.line, message: MenuBarConfig.BlockColor.invalidMessage))
                }
            case "actions":
                let entries = entry.value.arrayValue?.compactMap { $0.stringValue.flatMap(Action.init(rawValue:)) } ?? []
                if entries.count == entry.value.arrayValue?.count, Set(entries).count == entries.count {
                    config.actions = entries
                } else {
                    let names = Action.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
                    issues.append(ConfigIssue(line: entry.line, message: "actions must list \(names), each at most once"))
                }
            case "replaces_stack_bar":
                if let value = entry.value.boolValue { config.replacesStackBar = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "replaces_stack_bar must be true or false"))
                }
            case "covered_floating":
                if let value = entry.value.boolValue { config.coveredFloating = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "covered_floating must be true or false"))
                }
            case "all_spaces_windows":
                if let value = entry.value.boolValue { config.allSpacesWindows = value } else {
                    issues.append(ConfigIssue(line: entry.line, message: "all_spaces_windows must be true or false"))
                }
            case "icon_grouping":
                if let mode = entry.value.stringValue.flatMap(IconGroupingMode.init(configValue:)) { config.iconGrouping = mode } else {
                    issues.append(ConfigIssue(line: entry.line, message: "icon_grouping must be \"per_app\" or \"per_window\""))
                }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [control_bar]"))
            }
        }
        // A list left at its default gives up a section that a list of the file names
        let named = placedKeys.flatMap { key in config.sections(at: Placement(key: key) ?? .start) }
        for placement in Placement.allCases where !placedKeys.contains(placement.key) {
            config.setSections(config.sections(at: placement).filter { !named.contains($0) }, at: placement)
        }
        return (config, issues)
    }
}
