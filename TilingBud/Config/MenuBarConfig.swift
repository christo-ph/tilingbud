// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarConfig.swift
//  TilingBud
//
//  What the status item shows (`[menu_bar]` in the configuration file).
//

import Foundation

nonisolated struct MenuBarConfig: Equatable {
    /// What the item in the menu bar shows
    var show = Show.spaces
    var showIcons = true
    var iconGrouping = IconGroupingMode.perApp
    var highlightActiveIcon = true
    var showStickyWindows = false
    var compactIcons = false
    var showWindowTitle = false
    /// Room for the focused window's title on the focused pill; longer titles are cut
    var titleWidth = 160.0
    var hoverPanelWidth = 300.0
    var leftMargin = 0.0
    var rightMargin = 0.0
    /// What a pill's label is made of, in this order
    var label: [SpaceLabelPart] = [.number, .name]
    /// Which spaces the menu bar shows with several displays
    var displays = DisplaysMode.own
    /// The look of the pills
    var theme = Theme.soft
    /// Theme option: the pills of a display are segments of one bar with a divider between two, instead of standing apart
    var segmented = false
    /// Theme option: which parts of the label stand on a block at the pill's left edge
    var labelBlock = LabelBlock.first
    /// Theme option: the color of the block where it is solid
    var blockColor = BlockColor.auto
    /// A display whose menu bar has too little room shrinks its pills step by step (`ShrinkStep`)
    var autoShrink = true

    /// What the item in the menu bar shows (`show`)
    enum Show: String, CaseIterable {
        /// A pill for every space
        case spaces
        /// Only the pill of the space each display shows
        case current
        /// Only TilingBud's symbol, which opens the menu
        case icon
        /// No item; opening TilingBud again (a double click on the app) opens Settings
        case off
    }

    /// The parts of the label on the block at the pill's left edge
    enum LabelBlock: String, CaseIterable {
        case none
        /// The first part, e.g. the number
        case first
        /// Every part of the label
        case label
        /// The whole pill: the focused pill is light with dark content (label and title; the icons keep their colors)
        case pill
    }

    /// The color of a solid label block (`block_color`): the text background color of the look (light in the light
    /// look, dark in the dark one), the system accent color, or a color of its own
    enum BlockColor: Equatable {
        case auto
        case accent
        case custom(HexColor)

        static func parse(_ text: String) -> BlockColor? {
            switch text {
            case "auto": return .auto
            case "accent": return .accent
            default: return HexColor.parse(text).map(BlockColor.custom)
            }
        }

        var text: String {
            switch self {
            case .auto: return "auto"
            case .accent: return "accent"
            case .custom(let color): return color.text
            }
        }

        static let invalidMessage: LocalizedStringResource = "block_color must be \"auto\", \"accent\" or a color like \"#4C9AFF\""
    }

    /// The built-in looks of the pills (`PillTheme`)
    enum Theme: String, CaseIterable {
        /// Rounded corners
        case soft
        /// Nearly square corners
        case square
        /// Round ends (capsules)
        case rounded
    }

    enum DisplaysMode: String, CaseIterable {
        /// Every display's menu bar shows that display's spaces; where macOS gives the item's copies on the other
        /// menu bars no own view (`MenuBarItem`), `active`
        case own
        /// The spaces of the active display (the one with the focused window) on every menu bar
        case active
        /// Every display's spaces, grouped by display
        case all
    }

    static let keys: Set<String> = [
        "show", "show_icons", "icon_grouping", "highlight_active_icon", "show_sticky_windows", "compact_icons",
        "show_window_title", "title_width", "hover_panel_width", "left_margin", "right_margin", "label", "displays",
        "theme", "segmented", "label_block", "block_color", "auto_shrink",
    ]

    static let titleWidthRange = 60.0...400.0
    static let hoverPanelRange = 200.0...600.0
    static let marginRange = -8.0...8.0

    /// Reads the `[menu_bar]` table; problems are reported with their line.
    static func parse(_ table: TOMLTable?) -> (config: MenuBarConfig, issues: [ConfigIssue]) {
        var config = MenuBarConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }

        func flag(_ entry: TOMLEntry, _ apply: (Bool) -> Void) {
            if let value = entry.value.boolValue { apply(value) } else {
                issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) must be true or false"))
            }
        }
        func number(_ entry: TOMLEntry, _ range: ClosedRange<Double>, _ apply: (Double) -> Void) {
            if let value = entry.value.doubleValue, range.contains(value) { apply(value) } else {
                issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) must be a number from \(range.lowerBound.formatted()) to \(range.upperBound.formatted())"))
            }
        }

        for entry in table.entries {
            switch entry.key {
            case "show":
                if let show = entry.value.stringValue.flatMap(Show.init(rawValue:)) { config.show = show } else {
                    issues.append(ConfigIssue(line: entry.line, message: "show must be \"spaces\", \"current\", \"icon\" or \"off\""))
                }
            case "show_icons": flag(entry) { config.showIcons = $0 }
            case "highlight_active_icon": flag(entry) { config.highlightActiveIcon = $0 }
            case "show_sticky_windows": flag(entry) { config.showStickyWindows = $0 }
            case "compact_icons": flag(entry) { config.compactIcons = $0 }
            case "show_window_title": flag(entry) { config.showWindowTitle = $0 }
            case "title_width": number(entry, titleWidthRange) { config.titleWidth = $0 }
            case "label":
                if let parts = SpaceLabelPart.parts(of: entry.value) { config.label = parts } else {
                    issues.append(ConfigIssue(line: entry.line, message: SpaceLabelPart.invalidMessage))
                }
            case "hover_panel_width": number(entry, hoverPanelRange) { config.hoverPanelWidth = $0 }
            case "left_margin": number(entry, marginRange) { config.leftMargin = $0 }
            case "right_margin": number(entry, marginRange) { config.rightMargin = $0 }
            case "displays":
                if let mode = entry.value.stringValue.flatMap(DisplaysMode.init(rawValue:)) { config.displays = mode } else {
                    issues.append(ConfigIssue(line: entry.line, message: "displays must be \"own\", \"active\" or \"all\""))
                }
            case "theme":
                if let theme = entry.value.stringValue.flatMap(Theme.init(rawValue:)) { config.theme = theme } else {
                    issues.append(ConfigIssue(line: entry.line, message: "theme must be \"soft\", \"square\" or \"rounded\""))
                }
            case "segmented": flag(entry) { config.segmented = $0 }
            case "auto_shrink": flag(entry) { config.autoShrink = $0 }
            case "label_block":
                if let block = entry.value.stringValue.flatMap(LabelBlock.init(rawValue:)) { config.labelBlock = block } else {
                    issues.append(ConfigIssue(line: entry.line, message: "label_block must be \"none\", \"first\", \"label\" or \"pill\""))
                }
            case "block_color":
                if let color = entry.value.stringValue.flatMap(BlockColor.parse) { config.blockColor = color } else {
                    issues.append(ConfigIssue(line: entry.line, message: BlockColor.invalidMessage))
                }
            case "icon_grouping":
                if let mode = entry.value.stringValue.flatMap(IconGroupingMode.init(configValue:)) { config.iconGrouping = mode } else {
                    issues.append(ConfigIssue(line: entry.line, message: "icon_grouping must be \"per_app\" or \"per_window\""))
                }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [menu_bar]"))
            }
        }
        return (config, issues)
    }
}

/// How far the pills of a display are shrunk to fit its menu bar; each step keeps what the one before left out
nonisolated enum ShrinkStep: Int, CaseIterable, Comparable {
    case full
    /// Without the window title
    case noTitle
    /// The label keeps only the number and the layout symbol
    case shortLabel
    /// Compact icons
    case compactIcons
    /// Only the numbers: no icons, no layout symbol
    case numbersOnly

    static func < (lhs: ShrinkStep, rhs: ShrinkStep) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension MenuBarConfig {
    /// The options with everything the step leaves out taken away
    nonisolated func shrunk(to step: ShrinkStep) -> MenuBarConfig {
        var options = self
        if step >= .noTitle { options.showWindowTitle = false }
        if step >= .shortLabel {
            let short = label.filter { $0 == .number || $0 == .layout }
            options.label = short.isEmpty ? [.number] : short
        }
        if step >= .compactIcons { options.compactIcons = true }
        if step >= .numbersOnly {
            options.showIcons = false
            options.label = [.number]
        }
        return options
    }
}

/// A part of a pill's label (`[menu_bar] label`).
nonisolated enum SpaceLabelPart: String, CaseIterable {
    case name, number, shortcut, layout, icon

    static let invalidMessage: LocalizedStringResource = "label must list \"name\", \"number\", \"shortcut\", \"layout\" and \"icon\", each at most once"

    /// The parts of a `label` entry; nil when it is empty, repeats a part or has one that is none
    static func parts(of value: TOMLValue) -> [SpaceLabelPart]? {
        let parts = value.arrayValue?.compactMap { $0.stringValue.flatMap(SpaceLabelPart.init(rawValue:)) } ?? []
        guard !parts.isEmpty, parts.count == value.arrayValue?.count, Set(parts).count == parts.count else { return nil }
        return parts
    }

    /// A piece of a label as drawn
    struct Segment: Equatable {
        enum Kind: Equatable {
            case number
            case name
            /// Drawn smaller and weaker
            case shortcut
            /// The symbol of the space's layout mode; `off` keeps the place empty
            case layout(LayoutMode)
            /// The symbol of a full-screen space, which has no layout
            case fullScreen
            /// The symbol of a space that keeps a saved layout, in place of its mode's symbol
            case savedLayout
            /// The space's own symbol (`[[space]] icon`): an SF Symbol drawn as a symbol, an emoji as text
            case icon(SpaceIcon)
        }

        let text: String
        let kind: Kind

        /// Drawn as a symbol, without text: the layout or full-screen symbol
        var isSymbol: Bool {
            switch kind {
            case .layout, .fullScreen, .savedLayout: return true
            case .icon(let icon): return icon.image(size: 1) != nil
            case .number, .name, .shortcut: return false
            }
        }
    }

    /// The label of a space in pieces, e.g. "7", "Work", "⌃F1". A space without a name shows its number in
    /// place of the name, unless the number is a part of its own; a space without a shortcut leaves that part out.
    /// A label without text shows the number. A full-screen space always shows the full-screen symbol: in place of
    /// the layout symbol, else at the end.
    static func segments(_ parts: [SpaceLabelPart], name: String?, number: Int, shortcut: KeyCombo?,
                         layout: LayoutMode = .off, isFullScreen: Bool = false, icon: SpaceIcon? = nil,
                         keepsSavedLayout: Bool = false) -> [Segment] {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        var segments = parts.compactMap { part -> Segment? in
            switch part {
            case .name:
                if let name { return Segment(text: name, kind: .name) }
                return parts.contains(.number) ? nil : Segment(text: "\(number)", kind: .number)
            case .number: return Segment(text: "\(number)", kind: .number)
            case .shortcut: return shortcut.map { Segment(text: $0.displayString, kind: .shortcut) }
            case .layout:
                if isFullScreen { return Segment(text: "", kind: .fullScreen) }
                return Segment(text: "", kind: keepsSavedLayout && layout != .off ? .savedLayout : .layout(layout))
            case .icon: return icon.map { Segment(text: $0.text, kind: .icon($0)) }
            }
        }
        if isFullScreen && !segments.contains(where: { $0.kind == .fullScreen }) {
            segments.append(Segment(text: "", kind: .fullScreen))
        }
        if segments.allSatisfy(\.isSymbol) {
            segments.insert(Segment(text: "\(number)", kind: .number), at: 0)
        }
        return segments
    }

    /// The label as one text, e.g. "7 Work ⌃F1"; the symbols have no text
    static func compose(_ parts: [SpaceLabelPart], name: String?, number: Int, shortcut: KeyCombo?) -> String {
        segments(parts, name: name, number: number, shortcut: shortcut).filter { !$0.isSymbol }.map(\.text).joined(separator: " ")
    }
}

extension IconGroupingMode {

    /// The value in the configuration file (`per_app`, `per_window`)
    nonisolated var configValue: String {
        switch self {
        case .perApp: return "per_app"
        case .perWindow: return "per_window"
        }
    }

    nonisolated init?(configValue: String) {
        guard let mode = Self.allCases.first(where: { $0.configValue == configValue }) else { return nil }
        self = mode
    }
}
