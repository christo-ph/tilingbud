// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarPage.swift
//  TilingBud
//
//  Settings > Control Bar (`[control_bar]`): when the bar shows, its form and look, its edge, whether it
//  lists the windows of a stacked space, its sections in their places and the commands of its Actions section.
//

import SwiftUI

struct ControlBarPage: View {
    /// The shared store; tests pass their own
    @ObservedObject var configuration = ConfigStore.shared
    @ObservedObject var navigation: SettingsNavigation

    private var bar: ControlBarConfig { configuration.settingsConfig.controlBar }
    private let defaults = ControlBarConfig()

    /// Name of an entry of the Actions section
    static func title(_ action: ControlBarConfig.Action) -> LocalizedStringKey {
        switch action {
        case .balance: return "Balance Sizes"
        case .autoBalance: return "Balance Automatically"
        case .gaps: return "Gaps"
        case .arrange: return "Rotate & Flip"
        case .raiseFloating: return "Bring Floating Windows to Front"
        case .overview: return "Overview of This Space"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ControlBarPreviewHeader()
            form
        }
    }

    private var form: some View {
        Form {
            // Off is `show = "off"`; on again is the default, "docked"
            SettingsPageHeader(page: .controlBar, isOn: Binding(
                get: { bar.show != .off },
                set: { on in
                    if on {
                        configuration.removeValue(forKey: "show", inTable: "control_bar")
                    } else {
                        configuration.setValue(.string(ControlBarConfig.Show.off.rawValue), forKey: "show", inTable: "control_bar")
                    }
                }))
            // Off, nothing below applies
            if bar.show != .off {
                barSection
                appearanceSection
                spaceLabelSection
                sectionsSection
                actionsSection
            }
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }

    private var showExplanation: LocalizedStringKey {
        switch bar.show {
        case .auto, .off: return "While a floating window is covered or the space is stacked"
        case .docked: return "The windows are arranged beside the bar"
        case .always: return "Above the windows, which keep their room"
        case .hover: return "Shows while the pointer is at the edge"
        }
    }

    private var barSection: some View {
        Section {
            SettingRow(title: "Show", explanation: showExplanation, reset: reset("show", bar.show, defaults.show)) {
                Picker("Show", selection: binding("show", \.show)) {
                    Text("When needed").tag(ControlBarConfig.Show.auto)
                    Text("Always").tag(ControlBarConfig.Show.always)
                    Text("Docked").tag(ControlBarConfig.Show.docked)
                    Text("Hide automatically").tag(ControlBarConfig.Show.hover)
                }
                .labelsHidden()
                .fixedSize()
            }
            // What the bar is there for: in `auto` these bring it
            if bar.show == .auto {
                SettingToggle(title: "Covered floating windows", explanation: "Brings the bar while a floating window is covered",
                              isOn: Binding(get: { bar.coveredFloating },
                                            set: { configuration.setValue(.bool($0), forKey: "covered_floating", inTable: "control_bar") }),
                              reset: reset("covered_floating", bar.coveredFloating, defaults.coveredFloating))
            }
            SettingToggle(title: "Windows assigned to all spaces", explanation: "Count as floating windows of the space they are shown on",
                          isOn: Binding(get: { bar.allSpacesWindows },
                                        set: { configuration.setValue(.bool($0), forKey: "all_spaces_windows", inTable: "control_bar") }),
                          reset: reset("all_spaces_windows", bar.allSpacesWindows, defaults.allSpacesWindows))
            SettingRow(title: "Icons", explanation: "Windows of the same app share one icon; resting on it lists them",
                       reset: reset("icon_grouping", bar.iconGrouping, defaults.iconGrouping)) {
                Picker("Icons", selection: Binding(get: { bar.iconGrouping },
                                                   set: { configuration.setValue(.string($0.configValue), forKey: "icon_grouping", inTable: "control_bar") })) {
                    ForEach(IconGroupingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingToggle(title: "Lists the windows of a stacked space", explanation: nil,
                          isOn: Binding(get: { bar.replacesStackBar },
                                        set: { configuration.setValue(.bool($0), forKey: "replaces_stack_bar", inTable: "control_bar") }),
                          reset: reset("replaces_stack_bar", bar.replacesStackBar, defaults.replacesStackBar))
            SettingRow(title: "Edge", explanation: nil, reset: reset("edge", bar.edge, defaults.edge)) {
                ScreenEdgePicker(title: "Edge", edge: binding("edge", \.edge))
            }
        } footer: {
            Text("space --toggle control-bar shows or hides the bar of the shown space, for a shortcut.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.controlBar)
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section {
            SettingRow(title: "Theme", explanation: "The corners of the bar, its marks and its block, as on the menu bar",
                       reset: reset("theme", bar.theme, defaults.theme)) {
                TilePicker(options: MenuBarConfig.Theme.allCases, selection: binding("theme", \.theme),
                           title: { Text($0.title) }) { ThemePicture(theme: $0) }
            }
            SettingRow(title: "Size", explanation: "Thickness of the bar; a docked bar keeps this much room",
                       reset: reset("size", bar.size, defaults.size)) {
                ReleaseSlider(value: bar.size, range: ControlBarConfig.sizeRange, step: 4, unit: .points) {
                    configuration.setValue(.double($0), forKey: "size", inTable: "control_bar")
                }
            }
            SettingRow(title: "Background blur", explanation: "0 %: only the buttons, without a panel",
                       reset: reset("background_opacity", bar.backgroundOpacity, defaults.backgroundOpacity)) {
                ReleaseSlider(value: bar.backgroundOpacity, range: ControlBarConfig.backgroundOpacityRange, step: 0.1, unit: .percent) {
                    configuration.setValue(.double($0), forKey: "background_opacity", inTable: "control_bar")
                }
            }
            SettingToggle(title: "Border", explanation: nil,
                          isOn: Binding(get: { bar.border },
                                        set: { configuration.setValue(.bool($0), forKey: "border", inTable: "control_bar") }),
                          reset: reset("border", bar.border, defaults.border))
            SettingRow(title: "Block", explanation: "Parts of the label on a block at the bar's start, light or dark with the look",
                       reset: reset("label_block", bar.labelBlock, defaults.labelBlock)) {
                TilePicker(options: [.none, .first, .label], selection: binding("label_block", \.labelBlock),
                           title: { Text($0.title) }) { ThemePicture(theme: bar.theme, block: $0) }
            }
            SettingRow(title: "Block color", explanation: "Automatic follows the look; on another color the parts are black or white, whichever reads better",
                       reset: reset("block_color", bar.blockColor.text, defaults.blockColor.text)) {
                BlockColorPicker(color: bar.blockColor) {
                    configuration.setValue(.string($0.text), forKey: "block_color", inTable: "control_bar")
                }
            }
            .disabled(bar.labelBlock == .none)
        } header: {
            Text("Appearance")
        } footer: {
            Text("The window in front is marked with the color of its border (Windows > Window Borders).")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.controlBarAppearance)
    }

    // MARK: Sections

    private var sectionsSection: some View {
        Section {
            ControlBarSectionBoard(bar: bar, write: writeSections)
            SettingRow(title: "Order", explanation: "Drag a section to its place in the bar or to Hidden, or right-click it. One with nothing to show is left out; sections in the middle or at the end make the bar as long as its edge.",
                       reset: sectionsReset) {
                EmptyView()
            }
        } header: {
            Text("Sections")
        }
        .settingsAnchor(.controlBarSections)
    }

    static func title(of section: ControlBarConfig.Section) -> LocalizedStringResource {
        switch section {
        case .space: return "Space"
        case .layout: return "Layout"
        case .windows: return "Windows"
        case .floating: return "Floating windows"
        case .presets: return "Saved layouts"
        case .actions: return "Actions"
        case .mode: return "Shortcut mode"
        }
    }

    /// Writes the three lists of `placed`
    private func writeSections(_ placed: ControlBarConfig) {
        for place in ControlBarConfig.Placement.allCases {
            configuration.setValue(.array(placed.sections(at: place).map { .string($0.rawValue) }), forKey: place.key, inTable: "control_bar")
        }
    }

    /// Removes the three lists so their defaults apply; nil while the sections stand as by default
    private var sectionsReset: SettingReset {
        let placements = ControlBarConfig.Placement.allCases
        let changed = placements.contains { bar.sections(at: $0) != defaults.sections(at: $0) }
        return SettingReset(key: "control_bar.sections", action: changed ? {
            for place in placements { configuration.removeValue(forKey: place.key, inTable: "control_bar") }
        } : nil)
    }

    // MARK: Space label

    private var spaceLabelSection: some View {
        Section {
            SpaceLabelRows(parts: bar.label, defaultParts: defaults.label, table: "control_bar",
                           available: ControlBarConfig.labelParts)
        } header: {
            Text("Space Section")
        } footer: {
            Text("The layout has a section of its own; the block is set under Appearance. At a left or right edge, a part too wide for the bar is turned on its side.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.controlBarLabel)
    }

    // MARK: Actions

    private var actionsSection: some View {
        Section {
            OrderRows(items: bar.actions, available: ControlBarConfig.Action.allCases, minimum: 0,
                      title: { Text(Self.title($0)) },
                      icon: { action in ControlBarModel.action(action, mode: .bsp, floating: []).symbol.image(size: 14).map { Image(nsImage: $0) } },
                      write: setActions)
            SettingRow(title: "Entries", explanation: "What the Actions section offers, in this order; Gaps and Rotate & Flip open a choice",
                       reset: reset("actions", bar.actions.map(\.rawValue), defaults.actions.map(\.rawValue))) {
            }
        } header: {
            Text("Actions")
        }
        .settingsAnchor(.controlBarActions)
    }

    private func setActions(_ actions: [ControlBarConfig.Action]) {
        configuration.setValue(.array(actions.map { .string($0.rawValue) }), forKey: "actions", inTable: "control_bar")
    }

    // MARK: Helpers

    private func binding<Value: RawRepresentable>(_ key: String, _ path: KeyPath<ControlBarConfig, Value>) -> Binding<Value> where Value.RawValue == String {
        Binding(get: { bar[keyPath: path] },
                set: { configuration.setValue(.string($0.rawValue), forKey: key, inTable: "control_bar") })
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "control_bar", value: value, default: defaultValue)
    }
}
