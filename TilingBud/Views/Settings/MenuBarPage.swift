// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarPage.swift
//  TilingBud
//
//  Menu Bar: everything the status item shows (`[menu_bar]` of the configuration file).
//

import SwiftUI

struct MenuBarPage: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared
    /// Hiding the item while the control bar is off too asks first: it is the usual way into Settings
    @State private var confirmsHiding = false

    private var show: MenuBarConfig.Show { configuration.settingsConfig.menuBar.show }
    /// No item and no control bar: only opening TilingBud again leads back to Settings
    private var hasNoWayIn: Bool { show == .off && configuration.settingsConfig.controlBar.show == .off }

    var body: some View {
        VStack(spacing: 0) {
            MenuBarPreviewHeader()
            form
        }
    }

    private var form: some View {
        Form {
            SettingsPageHeader(page: .menuBar) {
                TilePicker(options: MenuBarConfig.Show.allCases, selection: Binding(get: { show }, set: choose),
                           title: { Text($0.title) }) { MenuBarShowPicture(show: $0) }
            }
            .settingsAnchor(.menuBar)
            if hasNoWayIn {
                Section {
                    Text(Self.waysIn).font(.callout).foregroundStyle(.secondary)
                }
            }
            // The symbol and no item have nothing of the pills to set
            if show == .spaces || show == .current {
                AppearanceSection()
                SpaceLabelSection()
                IconsSection()
                WindowTitleSection()
                MenuBarDisplaySection(navigation: navigation)
            }
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
        .alert("Hide the menu bar item?", isPresented: $confirmsHiding) {
            Button("Set a Shortcut") { navigation.open(SettingsAnchor.shortcuts) }
            Button("Cancel", role: .cancel) {}
            Button("Hide") { setShow(.off) }
        } message: {
            Text(Self.waysIn)
        }
    }

    private static let waysIn: LocalizedStringKey = "Without it, open Settings by opening TilingBud again (Spotlight, Finder), with a shortcut for \"Open Settings\" or with tilingbud settings in Terminal."

    private func choose(_ choice: MenuBarConfig.Show) {
        if choice == .off && configuration.settingsConfig.controlBar.show == .off {
            confirmsHiding = true
        } else {
            setShow(choice)
        }
    }

    private func setShow(_ choice: MenuBarConfig.Show) {
        configuration.setValue(.string(choice.rawValue), forKey: "show", inTable: "menu_bar")
    }
}

/// What a pill's label is made of: name, number, switch shortcut and layout symbol, in an order the user chooses.
struct SpaceLabelSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        Section {
            SpaceLabelRows(parts: configuration.settingsConfig.menuBar.label, defaultParts: MenuBarConfig().label, table: "menu_bar")
        } header: {
            Text("Space Labels")
        } footer: {
            Text("A space without a name shows its number; a shortcut appears once one is set on the Shortcuts page. Names are set on Spaces.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.spaceLabels)
    }
}

/// The rows that choose the parts of a space's label (`label` in `table`) and their order: the menu bar's pills and
/// the control bar's Space section.
struct SpaceLabelRows: View {
    let parts: [SpaceLabelPart]
    let defaultParts: [SpaceLabelPart]
    let table: String
    /// The parts this label can have
    var available: [SpaceLabelPart] = SpaceLabelPart.allCases
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        OrderRows(items: parts, available: available, title: { Text($0.title) }, explanation: { Text($0.explanation) }, write: write)
        SettingRow(title: "Order", explanation: "Drag a part that is on to move it",
                   reset: configuration.reset("label", inTable: table, value: parts, default: defaultParts)) {
            EmptyView()
        }
    }

    private func write(_ newParts: [SpaceLabelPart]) {
        configuration.setValue(.array(newParts.map { .string($0.rawValue) }), forKey: "label", inTable: table)
    }
}

extension SpaceLabelPart {
    var title: LocalizedStringResource {
        switch self {
        case .name: return "Name"
        case .number: return "Number"
        case .shortcut: return "Shortcut"
        case .layout: return "Layout"
        case .icon: return "Symbol"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .name: return "The space's name, or its number while it has none"
        case .number: return "The space's position on its display"
        case .shortcut: return "The keys that switch to the space"
        case .layout: return "A symbol for how the space's windows are arranged, or for the saved layout the space keeps; empty while they are left alone"
        case .icon: return "The space's own symbol or emoji, chosen on the Spaces page"
        }
    }
}

/// The look of the pills: a theme and its options.
struct AppearanceSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    private var options: MenuBarConfig { configuration.settingsConfig.menuBar }
    private let defaults = MenuBarConfig()

    var body: some View {
        Section {
            SettingRow(title: "Theme", explanation: "How the pills look; none has an outline",
                       reset: reset("theme", options.theme, defaults.theme)) {
                TilePicker(options: MenuBarConfig.Theme.allCases,
                           selection: configuration.menuBarBinding("theme", options.theme) { .string($0.rawValue) },
                           title: { Text($0.title) }) { ThemePicture(theme: $0) }
            }
            SettingToggle(title: "Segments", explanation: "The pills of a display are segments of one bar, with a divider between two",
                          isOn: configuration.menuBarBinding("segmented", options.segmented, TOMLValue.bool),
                          reset: reset("segmented", options.segmented, defaults.segmented))
            SettingRow(title: "Block", explanation: "Parts of the label on a block at the pill's left edge, solid on the space you are on, light or dark with the look",
                       reset: reset("label_block", options.labelBlock, defaults.labelBlock)) {
                TilePicker(options: MenuBarConfig.LabelBlock.allCases,
                           selection: configuration.menuBarBinding("label_block", options.labelBlock) { .string($0.rawValue) },
                           title: { Text($0.title) }) { ThemePicture(theme: options.theme, block: $0) }
            }
            SettingRow(title: "Block color", explanation: "Automatic follows the look; on another color the parts are black or white, whichever reads better",
                       reset: reset("block_color", options.blockColor.text, defaults.blockColor.text)) {
                BlockColorPicker(color: options.blockColor) {
                    configuration.setValue(.string($0.text), forKey: "block_color", inTable: "menu_bar")
                }
            }
            .disabled(options.labelBlock == .none)
        } header: {
            Text("Appearance")
        }
        .settingsAnchor(.appearance)
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "menu_bar", value: value, default: defaultValue)
    }
}

extension MenuBarConfig.Show {
    var title: LocalizedStringResource {
        switch self {
        case .spaces: return "Spaces"
        case .current: return "Current Space"
        case .icon: return "Symbol"
        case .off: return "Off"
        }
    }
}

/// A small picture of what the menu bar item shows
private struct MenuBarShowPicture: View {
    let show: MenuBarConfig.Show

    var body: some View {
        HStack(spacing: 3) {
            switch show {
            case .spaces:
                pill(isCurrent: true)
                pill(isCurrent: false)
                pill(isCurrent: false)
            case .current:
                pill(isCurrent: true)
            case .icon:
                Image("MenuBarIcon").renderingMode(.template).resizable().frame(width: 14, height: 14)
            case .off:
                Image(systemName: "eye.slash").foregroundStyle(.secondary)
            }
        }
    }

    private func pill(isCurrent: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.primary.opacity(isCurrent ? 0.75 : 0.25))
            .frame(width: 14, height: 12)
    }
}

extension MenuBarConfig.Theme {
    var title: LocalizedStringResource {
        switch self {
        case .soft: return "Soft"
        case .square: return "Square"
        case .rounded: return "Rounded"
        }
    }
}

struct IconsSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    private var options: MenuBarConfig { configuration.settingsConfig.menuBar }
    private let defaults = MenuBarConfig()

    var body: some View {
        Section {
            SettingToggle(title: "Show app icons", explanation: "An icon in the menu bar for each window",
                          isOn: configuration.menuBarBinding("show_icons", options.showIcons, TOMLValue.bool),
                          reset: reset("show_icons", options.showIcons, defaults.showIcons))
            SettingRow(title: "Icons per space", explanation: "Windows of the same app share one icon and show how many there are",
                       reset: reset("icon_grouping", options.iconGrouping, defaults.iconGrouping)) {
                Picker("Icons per space", selection: configuration.menuBarBinding("icon_grouping", options.iconGrouping) { .string($0.configValue) }) {
                    ForEach(IconGroupingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .disabled(!options.showIcons)
            SettingToggle(title: "Highlight the focused window's icon",
                          isOn: configuration.menuBarBinding("highlight_active_icon", options.highlightActiveIcon, TOMLValue.bool),
                          reset: reset("highlight_active_icon", options.highlightActiveIcon, defaults.highlightActiveIcon))
                .disabled(!options.showIcons)
            SettingToggle(title: "Show windows assigned to all spaces on every pill", explanation: "Windows that appear on every space get an icon on each",
                          isOn: configuration.menuBarBinding("show_sticky_windows", options.showStickyWindows, TOMLValue.bool),
                          reset: reset("show_sticky_windows", options.showStickyWindows, defaults.showStickyWindows))
                .disabled(!options.showIcons)
            SettingToggle(title: "Compact icons", explanation: "Icons overlap to save room; the focused window's icon is shown in full",
                          isOn: configuration.menuBarBinding("compact_icons", options.compactIcons, TOMLValue.bool),
                          reset: reset("compact_icons", options.compactIcons, defaults.compactIcons))
                .disabled(!options.showIcons)
        } header: {
            Text("Icons")
        }
        .settingsAnchor(.icons)
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "menu_bar", value: value, default: defaultValue)
    }
}


/// Margins of the menu bar item and the hover panel.
struct MenuBarDisplaySection: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var fit = MenuBarFit.shared

    private var options: MenuBarConfig { configuration.settingsConfig.menuBar }
    private let defaults = MenuBarConfig()

    var body: some View {
        Section {
            SettingRow(title: "Window list width", explanation: "Widest the window list shown on hover may get",
                       reset: reset("hover_panel_width", options.hoverPanelWidth, defaults.hoverPanelWidth)) {
                ReleaseSlider(value: options.hoverPanelWidth, range: MenuBarConfig.hoverPanelRange, step: 10, unit: .pixels) {
                    configuration.setValue(.double($0), forKey: "hover_panel_width", inTable: "menu_bar")
                }
            }
            SettingRow(title: Text("With several displays"), explanation: Text(displaysExplanation),
                       reset: reset("displays", options.displays, defaults.displays)) {
                Picker("With several displays", selection: configuration.menuBarBinding("displays", options.displays) { .string($0.rawValue) }) {
                    Text("Each display its own spaces").tag(MenuBarConfig.DisplaysMode.own)
                    Text("Spaces of the active display").tag(MenuBarConfig.DisplaysMode.active)
                    Text("All displays, grouped").tag(MenuBarConfig.DisplaysMode.all)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingToggle(title: "Shrink on narrow displays",
                          explanation: "Where a menu bar has too little room, its pills lose the title, then names and shortcuts, then icons, instead of macOS hiding them",
                          isOn: configuration.menuBarBinding("auto_shrink", options.autoShrink, TOMLValue.bool),
                          reset: reset("auto_shrink", options.autoShrink, defaults.autoShrink))
            if !fit.hiddenDisplays.isEmpty {
                SettingRow(title: Text("Hidden by macOS"), detail: Text("Too little room even for the numbers on \(fit.hiddenDisplays.formatted(.list(type: .and))): fewer spaces or a display profile with other options helps")) {
                    Button("Display Profiles") { navigation.open(SettingsPage.displays) }
                }
            }
            SettingRow(title: "Left margin", explanation: "Margin before the first pill in the menu bar",
                       reset: reset("left_margin", options.leftMargin, defaults.leftMargin)) {
                ReleaseSlider(value: options.leftMargin, range: MenuBarConfig.marginRange, step: 1, unit: .pixels) {
                    configuration.setValue(.double($0), forKey: "left_margin", inTable: "menu_bar")
                }
            }
            SettingRow(title: "Right margin", explanation: "Margin after the last pill in the menu bar",
                       reset: reset("right_margin", options.rightMargin, defaults.rightMargin)) {
                ReleaseSlider(value: options.rightMargin, range: MenuBarConfig.marginRange, step: 1, unit: .pixels) {
                    configuration.setValue(.double($0), forKey: "right_margin", inTable: "menu_bar")
                }
            }
        } header: {
            Text("Display")
        }
        .settingsAnchor(.menuBarDisplay)
    }

    private var displaysExplanation: LocalizedStringResource {
        switch options.displays {
        case .own: return "Every menu bar shows the spaces of its display; if macOS does not allow that, those of the display with the focused window. Draws one view per display and space, which costs more CPU"
        case .active: return "Every menu bar shows the spaces of the display with the focused window"
        case .all: return "Every menu bar shows all spaces, grouped by display"
        }
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "menu_bar", value: value, default: defaultValue)
    }
}


/// The focused window's title on the focused pill.
struct WindowTitleSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    private var options: MenuBarConfig { configuration.settingsConfig.menuBar }
    private let defaults = MenuBarConfig()

    var body: some View {
        Section {
            SettingToggle(title: "Show the focused window's title", explanation: "On the pill of the space you are on, after its icons",
                          isOn: configuration.menuBarBinding("show_window_title", options.showWindowTitle, TOMLValue.bool),
                          reset: reset("show_window_title", options.showWindowTitle, defaults.showWindowTitle))
            SettingRow(title: "Title width", explanation: "The room the title always takes, so the menu bar does not move; longer titles are cut",
                       reset: reset("title_width", options.titleWidth, defaults.titleWidth)) {
                ReleaseSlider(value: options.titleWidth, range: MenuBarConfig.titleWidthRange, step: 10, unit: .pixels) {
                    configuration.setValue(.double($0), forKey: "title_width", inTable: "menu_bar")
                }
            }
            .disabled(!options.showWindowTitle)
        } header: {
            Text("Window Title")
        }
        .settingsAnchor(.windowTitle)
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "menu_bar", value: value, default: defaultValue)
    }
}
