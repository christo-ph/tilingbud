// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingsSearch.swift
//  TilingBud
//
//  The search of the Settings sidebar: pages and sections, found by their titles and the titles of their rows
//  in the app's language and in English, and by the keys of the configuration file they edit. Choosing a result opens it at its section.
//

import Foundation

/// One result: a page or a section on one
struct SettingsSearchResult: Hashable, Identifiable {
    let page: SettingsPage
    /// The section to bring into view; nil for a page itself
    let anchor: SettingsAnchor?
    let title: String

    var id: String { "\(page.rawValue)/\(anchor?.rawValue ?? "")" }

    /// Where the result is: its page
    var path: String { page.title }
}

enum SettingsSearch {

    /// Pages first, then sections, each in the sidebar's order; empty for an empty query
    static func results(for query: String) -> [SettingsSearchResult] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        // Every text in the app's language and in English, so an English word finds a setting in a German window too
        func matches(_ texts: [LocalizedStringResource], keys: [String] = []) -> Bool {
            (texts.flatMap { [String(localized: $0), $0.english] } + keys).contains { $0.localizedStandardContains(query) }
        }

        let pages = SettingsPage.allCases.filter { matches([$0.titleResource]) }
            .map { SettingsSearchResult(page: $0, anchor: nil, title: $0.title) }
        let sections = SettingsAnchor.allCases
            .filter { matches([$0.titleResource] + $0.terms, keys: SettingsAnchor.keys[$0] ?? []) }
            .map { SettingsSearchResult(page: $0.page, anchor: $0, title: $0.title) }
        return pages + sections
    }
}

extension SettingsAnchor {

    /// The section's header as shown
    var title: String { String(localized: titleResource) }

    var titleResource: LocalizedStringResource {
        switch self {
        case .startup: return "Startup"
        case .status: return "Status"
        case .menuBar: return "Menu Bar"
        case .appearance: return "Appearance"
        case .icons: return "Icons"
        case .spaceLabels: return "Space Labels"
        case .windowTitle: return "Window Title"
        case .menuBarDisplay: return "With several displays"
        case .spaces: return "Spaces"
        case .layoutDefaults: return "Default layout"
        case .splitOptions: return "Split"
        case .mainOptions: return "Main and Secondary"
        case .stackedOptions: return "Stacked"
        case .scrollOptions: return "Scroll"
        case .gaps: return "Gaps"
        case .dockedZone: return "Docked Windows"
        case .controlBar: return "Control Bar"
        case .controlBarSections: return "Sections"
        case .controlBarLabel: return "Space Section"
        case .controlBarAppearance: return "Appearance"
        case .controlBarActions: return "Actions"
        case .floatToggle: return "Taking a Window Out"
        case .movingByHand: return "Moving a Window by Hand"
        case .notArranged: return "Floated Automatically"
        case .borders: return "Window Borders"
        case .focus: return "Focus"
        case .spaceMode: return "Space Mode"
        case .unpluggedDisplay: return "When a Display Is Unplugged"
        case .rules: return "Your Rules"
        case .shortcuts: return "Switch to Space"
        case .signals: return "Your Signals"
        case .keyboardKeys: return "Keys"
        case .windowDrag: return "Windows with the Mouse"
        case .shortcutHelp: return "Try It"
        case .keyboardReaders: return "Apps Reading the Keyboard First"
        case .commandLine: return "Command Line"
        case .aiApps: return "AI Apps (MCP)"
        case .permissions: return "Permissions"
        case .features: return "Features"
        case .displays: return "Displays"
        case .configurationFile: return "Configuration File"
        case .unusedSpaces: return "Settings of Spaces That No Longer Exist"
        case .problems: return "Problems"
        case .backups: return "Backups"
        case .performance: return "Performance"
        case .ownUse: return "TilingBud's own use"
        case .updates: return "Updates"
        }
    }

    /// Titles of the section's rows, found by the search as well
    var terms: [LocalizedStringResource] {
        switch self {
        case .startup: return ["Launch at login", "Setup assistant"]
        case .status: return ["Features"]
        case .menuBar: return ["Current Space", "Symbol"]
        case .appearance: return ["Theme", "Segments", "Block", "Block color"]
        case .icons:
            return ["Show app icons", "Icons per space", "Compact icons",
                    "Highlight the focused window's icon", "Show windows assigned to all spaces on every pill"]
        case .spaceLabels: return ["Order", "First part"]
        case .windowTitle: return ["Show the focused window's title", "Title width"]
        case .menuBarDisplay:
            return ["Each display its own spaces", "Shrink on narrow displays",
                    "Window list width", "Left margin", "Right margin"]
        case .spaces: return ["Add Space", "Display", "Layout"]
        case .layoutDefaults: return ["Layout", "Layouts to switch through"]
        case .splitOptions:
            return ["A new window goes", "Split ratio", "Balance automatically", "Split side by side when wider than", "Own gaps"]
        case .mainOptions:
            return ["Main area", "Share of the main area", "Windows in the main area", "Own gaps"]
        case .stackedOptions: return ["Own gaps"]
        case .scrollOptions: return ["New column", "Column widths", "Window heights", "Focus shows", "Swipe with", "Scroll wheel with", "Own gaps"]
        case .gaps: return ["Inner gaps", "Outer gaps"]
        case .dockedZone: return ["Reserved area", "Area width"]
        case .controlBar:
            return ["Show", "Edge", "Covered floating windows", "Windows assigned to all spaces", "Icons",
                    "Lists the windows of a stacked space"]
        case .controlBarAppearance: return ["Theme", "Size", "Background blur", "Border", "Block", "Block color"]
        case .controlBarLabel: return ["Name", "Number", "Shortcut"]
        case .controlBarSections: return ["Space", "Layout", "Windows", "Floating windows", "Saved layouts", "Actions", "Shortcut mode", "Middle"]
        case .controlBarActions: return ["Entries"]
        case .movingByHand: return ["Windows stay where they are dropped", "Drag", "Move", "Snap back"]
        case .floatToggle: return ["A window taken out lies", "Back in the layout it goes", "Float", "Floating", "Untile", "Meeting"]
        case .notArranged: return []
        case .borders:
            return ["Draw borders around windows", "Line width", "Corner radius",
                    "Border lies", "Gradient", "Follow windows without move events",
                    "Also draw a border around other windows"]
        case .focus:
            return ["Pointer follows the focus to another display", "Focus follows the mouse", "Move Window and Follow to"]
        case .spaceMode:
            return ["Mission Control spaces", "TilingBud workspaces", "Virtual spaces", "Workspaces", "Restart TilingBud"]
        case .unpluggedDisplay:
            return ["Stand in for the first space", "Display", "Monitor", "Unplug"]
        case .rules:
            return ["New Rule", "Open on space", "Dock to an edge", "Assign to all spaces",
                    "Always on top", "Also at launch", "No border", "Subrole", "Except apps"]
        case .shortcuts:
            return ["Move the Focused Window to Space", "Move the Focused Window and Follow to Space", "Spaces and Windows",
                    "Add a Shortcut", "More Shortcuts"]
        case .signals: return ["New Signal", "Event", "Command", "SketchyBar"]
        case .keyboardKeys: return ["Caps Lock as Control and Escape", "Longest tap"]
        case .windowDrag: return ["Drag windows with a modifier key", "Modifier key", "Dragging with the right button", "Resize"]
        case .shortcutHelp: return ["Try shortcuts", "Show what a shortcut does", "Recently Run"]
        case .keyboardReaders: return ["skhd"]
        case .commandLine: return ["tilingbud command", "Command server"]
        case .aiApps: return ["MCP", "AI", "Claude", "Let AI apps control TilingBud", "Add to Claude Desktop", "Copy Configuration"]
        case .permissions: return []
        case .features: return ["Features", "Available", "Not available"]
        case .displays: return []
        case .configurationFile: return ["File"]
        case .unusedSpaces, .problems: return []
        case .backups: return ["Restore Defaults…", "Show Backups in Finder"]
        case .performance: return ["Window titles", "Refresh interval"]
        case .ownUse: return ["CPU", "Memory"]
        case .updates: return ["Check for Updates…", "Check for updates automatically", "Download and install updates automatically", "Version"]
        }
    }
}
