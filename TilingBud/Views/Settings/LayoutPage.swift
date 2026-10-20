// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutPage.swift
//  TilingBud
//
//  Settings > Layout: the preview pinned on top with the default layout, the gaps for every layout, the options of
//  each layout with the spaces using it and its own gaps, taking a window out, moving one by hand and the windows left floating, the
//  docked zone and the layouts to switch through. Sliders write when they are released.
//

import SwiftUI

struct LayoutPage: View {
    /// The shared store; tests pass their own
    @ObservedObject var configuration = ConfigStore.shared
    @ObservedObject var store: SpaceStore
    var layoutManager: LayoutManager?
    var windowName: (Int) -> String = { String(localized: "Window \($0)") }
    @ObservedObject var navigation: SettingsNavigation

    private var config: AppConfig { configuration.settingsConfig }

    /// Keys whose edges the user chose to set one by one, while all four still have the same value
    @State private var perSideKeys: Set<String> = []
    /// Layouts whose section headers are on screen now, for the mark in the pinned preview (on the header: on the
    /// section it would merge the sections into one group)
    @State private var visibleModes: Set<LayoutMode> = []
    @StateObject private var recorder = ShortcutRecording()

    /// Layouts some space is arranged in now (also one chosen in the control bar and not saved), with the space numbers
    private var modesInUse: [LayoutMode: [Int]] {
        var result: [LayoutMode: [Int]] = [:]
        for space in store.snapshot.spaces.sorted(by: { $0.index < $1.index }) where space.type != .fullscreen {
            result[layoutManager?.mode(of: space) ?? config.layoutMode(of: space), default: []].append(space.index)
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            LayoutPreviewHeader(current: LayoutMode.arranging.first(where: visibleModes.contains))
            form
        }
        .onDisappear { recorder.stop() }
    }

    private var form: some View {
        Form {
            gapsSection
            splitSection(modesInUse[.bsp] ?? [])
            mainSection(modesInUse[.main] ?? [])
            stackedSection(modesInUse[.stacked] ?? [])
            scrollSection(modesInUse[.scroll] ?? [])
            floatingSection
            movingByHandSection
            if let layoutManager {
                NotArrangedSection(layoutManager: layoutManager, windowName: windowName)
            }
            dockedZoneSection
            defaultsSection
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }

    private var defaultsSection: some View {
        Section {
            SettingRow(title: "Layouts to switch through", explanation: "space --layout next and prev step through these, in this order",
                       reset: reset("layout_cycle", config.layoutCycle, defaults.layoutCycle)) {
                HStack {
                    ForEach(LayoutMode.allCases, id: \.self) { mode in
                        Toggle(mode.shortName, isOn: Binding(
                            get: { config.layoutCycle.contains(mode) },
                            set: { on in
                                let cycle = LayoutMode.allCases.filter { $0 == mode ? on : config.layoutCycle.contains($0) }
                                guard !cycle.isEmpty else { return }
                                configuration.setValue(.array(cycle.map { .string($0.rawValue) }), forKey: "layout_cycle", inTable: "tiling")
                            }))
                    }
                }
            }
            SettingRow(title: "Width steps",
                       explanation: "window --ratio next and prev step through these shares, from the one nearest to the window's share now",
                       reset: reset("ratio_steps", config.ratioSteps, defaults.ratioSteps)) {
                RatioStepsField(steps: config.ratioSteps) { steps in
                    configuration.setValue(.array(steps.map { .double($0) }), forKey: "ratio_steps", inTable: "tiling")
                }
            }
        } header: {
            Text("Layout")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Each space can have its own layout (Spaces). The menu bar pill shows it as a symbol when \"Layout\" is part of the space label (Menu Bar).")
                Text("A window placed with macOS (green button, Window > Move & Resize) goes back to its place on a space with a layout: float it first. Tiling by dragging windows to the screen edges can be turned off in System Settings > Desktop & Dock.")
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .settingsAnchor(.layoutDefaults)
    }

    // MARK: - Layout options

    private func tracks(_ mode: LayoutMode, visible: Bool) {
        if visible { visibleModes.insert(mode) } else { visibleModes.remove(mode) }
    }

    private func usedBy(_ spaces: [Int]) -> String {
        if spaces.isEmpty { return String(localized: "no space") }
        return spaces.count == 1
            ? String(localized: "Space \(spaces[0])")
            : String(localized: "Spaces \(spaces.map(String.init).joined(separator: ", "))")
    }

    private func splitSection(_ spaces: [Int]) -> some View {
        Section {
            SettingRow(title: "A new window goes", explanation: "Beside the focused window, which gives up part of its area",
                       reset: reset("new_window_placement", config.newWindowPlacement, defaults.newWindowPlacement)) {
                Picker("A new window goes", selection: Binding(
                    get: { config.newWindowPlacement },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "new_window_placement", inTable: "tiling") }
                )) {
                    Text("Right of or below it").tag(LayoutPlacement.second)
                    Text("Left of or above it").tag(LayoutPlacement.first)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingToggle(title: "Balance automatically", explanation: "Balance window sizes whenever a window opens or closes, except on a space a saved layout arranges",
                          isOn: Binding(
                              get: { config.autoBalance },
                              set: { configuration.setValue(.bool($0), forKey: "auto_balance", inTable: "tiling") }),
                          reset: reset("auto_balance", config.autoBalance, defaults.autoBalance))
            // Balancing evens out every split right away, so the ratio only matters without it
            if !config.autoBalance {
                SettingRow(title: "Split ratio", explanation: "What the focused window keeps of its area",
                           reset: reset("split_ratio", config.splitRatio, defaults.splitRatio)) {
                    ReleaseSlider(value: config.splitRatio, range: AppConfig.splitRatioRange, step: 0.05, unit: .percent) {
                        configuration.setValue(.double($0), forKey: "split_ratio", inTable: "tiling")
                    }
                }
            }
            SettingRow(title: "Split side by side when wider than", explanation: "An area is split side by side while it is at least this many times as wide as high, else on top of each other (1 as yabai)",
                       reset: reset("split_width_multiplier", config.splitWidthMultiplier, defaults.splitWidthMultiplier)) {
                ReleaseSlider(value: config.splitWidthMultiplier, range: AppConfig.splitWidthMultiplierRange, step: 0.1, unit: .factor) {
                    configuration.setValue(.double($0), forKey: "split_width_multiplier", inTable: "tiling")
                }
            }
            ownGapsRows(.bsp)
        } header: {
            Text("Split (\(usedBy(spaces)))")
                .onScrollVisibilityChange { visible in tracks(.bsp, visible: visible) }
        }
        .settingsAnchor(.splitOptions)
    }

    private func mainSection(_ spaces: [Int]) -> some View {
        Section {
            SettingRow(title: "Main area", explanation: "Automatic: left on a wide display, on top on a tall one",
                       reset: reset("main_position", config.mainPosition, defaults.mainPosition)) {
                Picker("Main area", selection: Binding(
                    get: { config.mainPosition },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "main_position", inTable: "tiling") }
                )) {
                    Text("Automatic").tag(MainPosition.auto)
                    Text("Left").tag(MainPosition.left)
                    Text("Right").tag(MainPosition.right)
                    Text("Top").tag(MainPosition.top)
                    Text("Bottom").tag(MainPosition.bottom)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Share of the main area", explanation: "Dragging the divider changes it for that space until TilingBud restarts",
                       reset: reset("main_ratio", config.mainRatio, defaults.mainRatio)) {
                ReleaseSlider(value: config.mainRatio, range: AppConfig.splitRatioRange, step: 0.05, unit: .percent) {
                    configuration.setValue(.double($0), forKey: "main_ratio", inTable: "tiling")
                }
            }
            SettingStepper(title: "Windows in the main area", explanation: nil,
                           value: Binding(
                               get: { config.mainCount },
                               set: { configuration.setValue(.integer($0), forKey: "main_count", inTable: "tiling") }),
                           range: AppConfig.mainCountRange, step: 1, unit: .count,
                           reset: reset("main_count", config.mainCount, defaults.mainCount))
            ownGapsRows(.main)
        } header: {
            Text("Main and Secondary (\(usedBy(spaces)))")
                .onScrollVisibilityChange { visible in tracks(.main, visible: visible) }
        }
        .settingsAnchor(.mainOptions)
    }

    private func stackedSection(_ spaces: [Int]) -> some View {
        Section {
            ownGapsRows(.stacked)
        } header: {
            Text("Stacked (\(usedBy(spaces)))")
                .onScrollVisibilityChange { visible in tracks(.stacked, visible: visible) }
        }
        .settingsAnchor(.stackedOptions)
    }

    private func scrollSection(_ spaces: [Int]) -> some View {
        Section {
            SettingRow(title: "New column", explanation: "Width of a new window's column, as a share of the screen",
                       reset: reset("scroll_width", config.scrollWidth, defaults.scrollWidth)) {
                ReleaseSlider(value: config.scrollWidth, range: ScrollLayout.widthRange, step: 0.05, unit: .percent) {
                    configuration.setValue(.double($0), forKey: "scroll_width", inTable: "tiling")
                }
            }
            SettingRow(title: "Column widths", explanation: "window --ratio next and prev step the focused column through these",
                       reset: reset("scroll_widths", config.scrollWidths, defaults.scrollWidths)) {
                RatioStepsField(steps: config.scrollWidths, percents: 10...100) { widths in
                    configuration.setValue(.array(widths.map { .double($0) }), forKey: "scroll_widths", inTable: "tiling")
                }
            }
            SettingRow(title: "Window heights", explanation: "window --height next and prev step a window sharing a column through these",
                       reset: reset("scroll_heights", config.scrollHeights, defaults.scrollHeights)) {
                RatioStepsField(steps: config.scrollHeights) { heights in
                    configuration.setValue(.array(heights.map { .double($0) }), forKey: "scroll_heights", inTable: "tiling")
                }
            }
            SettingRow(title: "Focus shows", explanation: "How the row scrolls to a column that gets the focus",
                       reset: reset("scroll_reveal", config.scrollReveal, defaults.scrollReveal)) {
                Picker("Focus shows", selection: Binding(
                    get: { config.scrollReveal },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "scroll_reveal", inTable: "tiling") }
                )) {
                    Text("Just enough").tag(ScrollReveal.nearest)
                    Text("In the middle").tag(ScrollReveal.center)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            SettingRow(title: Text("Swipe with"), explanation: Text("A horizontal swipe with this many fingers scrolls the row under the pointer"),
                       reset: reset("scroll_swipe_fingers", config.scrollSwipeFingers, defaults.scrollSwipeFingers)) {
                Picker("Swipe with", selection: Binding(
                    get: { config.scrollSwipeFingers },
                    set: { configuration.setValue(.integer($0), forKey: "scroll_swipe_fingers", inTable: "tiling") }
                )) {
                    Text("Off").tag(0)
                    Text("3 fingers").tag(3)
                    Text("4 fingers").tag(4)
                }
                .labelsHidden()
                .fixedSize()
            }
            if config.scrollSwipeFingers > 0 {
                MacOSSpaceSwipeRow(fingers: config.scrollSwipeFingers)
            }
            SettingRow(title: "Scroll wheel with", explanation: "With this key held, the scroll wheel scrolls the row under the pointer",
                       reset: reset("scroll_modifier", config.scrollModifier, defaults.scrollModifier)) {
                Picker("Scroll wheel with", selection: Binding(
                    get: { config.scrollModifier },
                    set: { configuration.setValue(.string($0?.rawValue ?? ""), forKey: "scroll_modifier", inTable: "tiling") }
                )) {
                    Text("No key").tag(DragModifier?.none)
                    ForEach(DragModifier.allCases, id: \.self) { Text($0.name).tag(DragModifier?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            ownGapsRows(.scroll)
        } header: {
            Text("Scroll (\(usedBy(spaces)))")
                .onScrollVisibilityChange { visible in tracks(.scroll, visible: visible) }
        }
        .settingsAnchor(.scrollOptions)
    }

    private var gapsSection: some View {
        Section {
            SettingStepper(title: "Inner gaps", explanation: "Between windows",
                           value: Binding(
                               get: { config.innerGap },
                               set: { configuration.setValue(.double($0), forKey: "inner_gap", inTable: "tiling") }),
                           range: AppConfig.gapRange, step: 1, unit: .points,
                           reset: reset("inner_gap", config.innerGap, defaults.innerGap))
            edgeGapRows(title: "Outer gaps", explanation: "At the screen edges; a wider edge keeps room for widgets",
                        key: "outer_gap", value: config.outerGap, reset: reset("outer_gap", config.outerGap, defaults.outerGap))
        } header: {
            Text("Gaps")
        } footer: {
            Text("For every layout; a layout can have its own below")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.gaps)
    }

    /// The shortcut that takes the focused window out of the layout and puts it back
    /// The commands that take the focused window out, with or without a grid of their own
    private var floatToggles: Set<Command> {
        Set(config.shortcuts.compactMap(\.command).filter { if case .toggleFloat(app: false, windowID: nil, _) = $0 { true } else { false } })
    }

    private var floatingSection: some View {
        Section {
            // Without a default layout there is nothing to take a window out of
            if config.layout != .off {
                FloatTogglePreview(mode: config.layout, settings: config.layoutSettings, floatPosition: config.floatPosition)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            SettingRow(title: "A window taken out lies", explanation: "Also a window put on all spaces. A shortcut with --grid puts it on its grid instead",
                       reset: reset("float_position", config.floatPosition, defaults.floatPosition)) {
                Picker("A window taken out lies", selection: Binding(
                    get: { config.floatPosition },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "float_position", inTable: "tiling") }
                )) {
                    Text("In the middle, half the width").tag(FloatPosition.center)
                    Text("Where it was").tag(FloatPosition.stay)
                    Text("Where it floated last").tag(FloatPosition.last)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Back in the layout it goes", explanation: "Also a window back on one space. Its old place keeps its neighbors and the split it had; when they are gone, it goes beside the focused window",
                       reset: reset("tile_position", config.tilePosition, defaults.tilePosition)) {
                Picker("Back in the layout it goes", selection: Binding(
                    get: { config.tilePosition },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "tile_position", inTable: "tiling") }
                )) {
                    Text("To its old place").tag(TilePosition.previous)
                    Text("Beside the focused window").tag(TilePosition.focused)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: Text("Shortcut"),
                       explanation: Text("Takes the focused window out and puts it back. In the configuration file a shortcut can also give it a place of its own: window --toggle float --grid 20:4:1:1:2:18")) {
                ShortcutRecorderField(recorder: recorder, command: .toggleFloat(), sameAs: floatToggles)
            }
            if let warning = recorder.warning {
                Text(verbatim: warning).foregroundColor(.orange).font(.caption)
            }
            Button("All Shortcuts") { navigation.open(SettingsAnchor.shortcuts) }
                .buttonStyle(.link)
        } header: {
            Text("Taking a Window Out")
        } footer: {
            Text("For a meeting or a quick look: \"Float Window\" in its menu or a shortcut takes a window out of the layout, and the same shortcut puts it back. It stays a normal window: others can still cover it.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.floatToggle)
    }

    private var movingByHandSection: some View {
        Section {
            DragWithinPreview(settings: config.layoutSettings, keepsPlace: config.dragKeepsPlace)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
            SettingToggle(title: "Windows stay where they are dropped",
                          explanation: "The neighbors make room; off, the window goes back to its place",
                          isOn: Binding(
                              get: { config.dragKeepsPlace },
                              set: { configuration.setValue(.bool($0), forKey: "drag_keeps_place", inTable: "tiling") }),
                          reset: reset("drag_keeps_place", config.dragKeepsPlace, defaults.dragKeepsPlace))
        } header: {
            Text("Moving a Window by Hand")
        } footer: {
            Text("A window of the split layout dragged by its title bar or with the drag key. Let go over another window, it swaps or goes beside it instead.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.movingByHand)
    }

    private var dockedZoneSection: some View {
        Section {
            SettingRow(title: "Reserved area", explanation: "Automatic: only while a docked window is on the space. Always: also without one, so the tiled windows do not move when it opens or closes",
                       reset: reset("dock_zone", config.dockZone, defaults.dockZone)) {
                Picker("Reserved area", selection: Binding(
                    get: { config.dockZone },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "dock_zone", inTable: "tiling") }
                )) {
                    Text("Automatic").tag(DockZoneMode.auto)
                    Text("Always").tag(DockZoneMode.always)
                }
                .labelsHidden()
                .fixedSize()
            }
            if config.dockZone == .always {
                SettingStepper(title: "Area width", explanation: "A wider docked window widens it",
                               value: Binding(
                                   get: { config.dockSize },
                                   set: { configuration.setValue(.double($0), forKey: "dock_size", inTable: "tiling") }),
                               range: AppConfig.dockSizeRange, step: 10, unit: .points,
                               reset: reset("dock_size", config.dockSize, defaults.dockSize))
            }
        } header: {
            Text("Docked Windows")
        } footer: {
            Text("A rule can dock an app's window to an edge (Apps). The tiled windows leave an area for it, so they never cover it: macOS does not let TilingBud keep another app's window on top.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.dockedZone)
    }

    // MARK: - Rows

    private let defaults = AppConfig()


    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "tiling", value: value, default: defaultValue)
    }

    /// A layout's own gaps (`stacked_inner_gap`, `stacked_outer_gap`): off, it uses the gaps for every layout; turned
    /// on, it starts from them
    @ViewBuilder
    private func ownGapsRows(_ mode: LayoutMode) -> some View {
        let innerKey = "\(mode.rawValue)_inner_gap", outerKey = "\(mode.rawValue)_outer_gap"
        let inner = config.layoutInnerGaps[mode], outer = config.layoutOuterGaps[mode]
        SettingToggle(title: "Own gaps", explanation: "Instead of the gaps for every layout",
                      isOn: Binding(
                          get: { inner != nil || outer != nil },
                          set: { on in
                              if on {
                                  configuration.setValue(.double(config.innerGap), forKey: innerKey, inTable: "tiling")
                                  configuration.setValue(config.outerGap.isUniform ? .double(config.outerGap.top)
                                                             : .array(config.outerGap.sides.map { .double($0) }),
                                                         forKey: outerKey, inTable: "tiling")
                              } else {
                                  configuration.removeValue(forKey: innerKey, inTable: "tiling")
                                  configuration.removeValue(forKey: outerKey, inTable: "tiling")
                              }
                          }))
        if inner != nil || outer != nil {
            SettingStepper(title: "Inner gaps", explanation: "Between windows",
                           value: Binding(
                               get: { inner ?? config.innerGap },
                               set: { configuration.setValue(.double($0), forKey: innerKey, inTable: "tiling") }),
                           range: AppConfig.gapRange, step: 1, unit: .points)
            edgeGapRows(title: "Outer gaps", explanation: "At the screen edges; a wider edge keeps room for widgets",
                        key: outerKey, value: outer ?? config.outerGap, reset: nil)
        }
    }

    /// One stepper for every edge, or with "Per side" one stepper per edge (written as top, right, bottom, left)
    @ViewBuilder
    private func edgeGapRows(title: LocalizedStringKey, explanation: LocalizedStringKey?, key: String,
                             value: EdgeGaps, reset: SettingReset?) -> some View {
        let perSide = perSideKeys.contains(key) || !value.isUniform
        SettingStepper(title: title, explanation: explanation,
                       value: Binding(
                           get: { value.top },
                           set: { configuration.setValue(.double($0), forKey: key, inTable: "tiling") }),
                       range: AppConfig.outerGapRange, step: 1, unit: .points,
                       reset: reset)
            .disabled(perSide)
        SettingToggle(title: "Per side", explanation: nil,
                      isOn: Binding(
                          get: { perSide },
                          set: { on in
                              if on {
                                  perSideKeys.insert(key)
                              } else {
                                  perSideKeys.remove(key)
                                  configuration.setValue(.double(value.top), forKey: key, inTable: "tiling")
                              }
                          }))
        if perSide {
            ForEach([ScreenEdge.top, .right, .bottom, .left], id: \.self) { edge in
                SettingStepper(title: edgeTitle(edge), explanation: nil,
                               value: Binding(
                                   get: { value[edge] },
                                   set: { newValue in
                                       var sides = value
                                       sides[edge] = newValue
                                       configuration.setValue(.array(sides.sides.map { .double($0) }), forKey: key, inTable: "tiling")
                                   }),
                               range: AppConfig.outerGapRange, step: 1, unit: .points)
                    .padding(.leading, 16)
            }
        }
    }

    private func edgeTitle(_ edge: ScreenEdge) -> LocalizedStringKey {
        switch edge {
        case .top: return "Top"
        case .right: return "Right"
        case .bottom: return "Bottom"
        case .left: return "Left"
        }
    }
}

/// Windows a managed space could not arrange, with the reason.
struct NotArrangedSection: View {
    @ObservedObject var layoutManager: LayoutManager
    let windowName: (Int) -> String

    var body: some View {
        // Shown only while there is something to report
        if !layoutManager.reports.isEmpty {
            section
        }
    }

    private var section: some View {
        Section {
            ForEach(layoutManager.reports, id: \.windowID) { report in
                LabeledContent {
                    switch report.reason {
                    case .doesNotFit: Text("does not fit next to the others")
                    case .keepsResizing: Text("keeps changing its own size")
                    case .fixedSize: Text("cannot grow to its place")
                    }
                } label: {
                    Text(verbatim: windowName(report.windowID))
                }
            }
        } header: {
            Text("Floated Automatically")
        } footer: {
            Text("A window that does not fit or keeps changing its size floats instead of being pushed around, and joins again when there is room.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.notArranged)
    }
}

/// A picker for an edge of the display (docked windows, the bar of covered windows).
struct ScreenEdgePicker: View {
    let title: LocalizedStringKey
    @Binding var edge: ScreenEdge

    var body: some View {
        Picker(title, selection: $edge) {
            Label("Left", systemImage: "rectangle.leftthird.inset.filled").tag(ScreenEdge.left)
            Label("Right", systemImage: "rectangle.rightthird.inset.filled").tag(ScreenEdge.right)
            Label("Top", systemImage: "rectangle.topthird.inset.filled").tag(ScreenEdge.top)
            Label("Bottom", systemImage: "rectangle.bottomthird.inset.filled").tag(ScreenEdge.bottom)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }
}

/// The shares of `ratio_steps` as whole percentages separated by commas ("50, 67, 33"); a list with a value outside 10 to
/// 90 is marked and not saved
struct RatioStepsField: View {
    let steps: [Double]
    /// The whole percentages a step may have: up to 90 for a split, up to 100 for a `scroll` column
    var percents: ClosedRange<Int> = 10...90
    let save: ([Double]) -> Void

    @State private var text = ""
    @State private var isValid = true

    var body: some View {
        TextField(String("50, 67, 33"), text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(width: 160)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(isValid ? Color.clear : Color.red))
            .onSubmit {
                guard let parsed = Self.parse(text, percents: percents) else { isValid = false; return }
                isValid = true
                save(parsed)
            }
            .onAppear { text = Self.text(of: steps) }
            .onChange(of: steps) { _, new in
                text = Self.text(of: new)
                isValid = true
            }
    }

    static func text(of steps: [Double]) -> String {
        steps.map { String(Int(($0 * 100).rounded())) }.joined(separator: ", ")
    }

    /// The shares of "50, 67 %, 33"; nil when a part is not a whole number in `percents` or the list is empty
    static func parse(_ text: String, percents allowed: ClosedRange<Int> = 10...90) -> [Double]? {
        let parts = text.split(separator: ",").map { $0.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces) }
        let percents = parts.compactMap { Int($0) }.filter(allowed.contains)
        guard !parts.isEmpty, percents.count == parts.count else { return nil }
        return percents.map { Double($0) / 100 }
    }
}

/// What macOS swipes between spaces with right now, read again every two seconds so a change in System Settings shows
/// at once; while it takes the finger count of the `scroll` swipe, the swipe never reaches TilingBud, and the row says
/// which System Settings choice frees it and opens the Trackpad page.
struct MacOSSpaceSwipeRow: View {
    /// The finger count of `[tiling] scroll_swipe_fingers`
    let fingers: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let used = TrackpadGestures.spaceSwitchFingers
            let clash = SystemRequirement.swipeFingersFree(fingers)
            SettingRow(title: Text("macOS switches spaces with"), explanation: used.contains(fingers) ? Text(clash.instructions) : nil) {
                HStack(spacing: 6) {
                    if used.contains(fingers) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Text(Self.text(of: used))
                    if used.contains(fingers), let url = clash.settingsURL {
                        Button("Open Trackpad Settings") { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
    }

    /// The finger counts macOS switches spaces with, as its settings name them
    static func text(of fingers: Set<Int>) -> String {
        switch (fingers.contains(3), fingers.contains(4)) {
        case (true, true): String(localized: "three and four fingers")
        case (true, false): String(localized: "three fingers")
        case (false, true): String(localized: "four fingers")
        case (false, false): String(localized: "no swipe")
        }
    }
}
