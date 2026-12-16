// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConfigTests.swift
//  TilingBudTests
//
//  Tests for the configuration: location, schema validation, comment-preserving edits, and the
//  store's file handling (creation, reload, retention on errors, write-back).
//

import XCTest
@testable import TilingBud

/// A space at a position, with an identifier or without one (a backend that has none)
private func spaceAt(_ index: Int, id: String? = nil) -> Space {
    Space(id: index * 10, index: index, label: "", type: .float, display: 1, hasFocus: false,
          isVisible: false, stableID: id)
}

// MARK: - Location

final class ConfigLocationTests: XCTestCase {

    func testDefaultIsDotConfigInHome() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let directory = ConfigLocation.directory(environment: [:], home: home)
        XCTAssertEqual(directory.path, "/Users/someone/.config/TilingBud")
    }

    func testXDGConfigHomeOverridesTheDefault() {
        let directory = ConfigLocation.directory(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg"], home: URL(fileURLWithPath: "/Users/someone"))
        XCTAssertEqual(directory.path, "/tmp/xdg/TilingBud")
    }

    func testEmptyXDGConfigHomeIsIgnored() {
        let directory = ConfigLocation.directory(
            environment: ["XDG_CONFIG_HOME": ""], home: URL(fileURLWithPath: "/Users/someone"))
        XCTAssertEqual(directory.path, "/Users/someone/.config/TilingBud")
    }
}

// MARK: - Schema

@MainActor
final class AppConfigTests: XCTestCase {

    private func parse(_ text: String) -> (config: AppConfig, issues: [ConfigIssue]) {
        AppConfig.from(TOMLLite.parse(text))
    }

    func testLayoutKeysWithPerSpaceOverride() {
        let result = parse("""
        [tiling]
        layout = "bsp"
        split_ratio = 0.6
        new_window_placement = "first"
        auto_balance = true

        [[space]]
        id = "S3"
        layout = "off"
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(1)), .bsp)
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(3, id: "S3")), .off, "the space's entry overrides [tiling]")
        XCTAssertEqual(result.config.layoutSettings.splitRatio, 0.6)
        XCTAssertEqual(result.config.layoutSettings.newWindowPlacement, .first)
        XCTAssertTrue(result.config.layoutSettings.autoBalance)

        let defaults = parse("").config
        XCTAssertEqual(defaults.layoutMode(of: spaceAt(1)), .bsp, "a tiling manager arranges windows out of the box")
        XCTAssertEqual(defaults.layoutSettings, LayoutSettings(innerGap: 8, outerGap: 8))
    }

    func testTheMenuWritesTheLayoutOfOneSpace() {
        // What "Layout of This Space" writes, into a file without that entry yet
        func write(_ mode: String, to text: String) -> String {
            ConfigWriter.setting("layout", to: .string(mode), inArrayTable: "space", where: "id", is: "S6", headerComment: "space 6", of: text)
        }
        let text = write("bsp", to: "[tiling]\nlayout = \"off\"\ninner_gap = 8\n")
        let config = parse(text).config
        XCTAssertEqual(config.layoutMode(of: spaceAt(6, id: "S6")), .bsp)
        XCTAssertEqual(config.layoutMode(of: spaceAt(5, id: "S5")), .off)
        let off = write("off", to: text)
        XCTAssertEqual(parse(off).config.layoutMode(of: spaceAt(6, id: "S6")), .off)
        XCTAssertEqual(off.components(separatedBy: "[[space]]").count, 2, "the entry is changed, not added twice")
    }

    func testMainAndStackedLayoutsAndTheirOptions() {
        let result = parse("""
        [tiling]
        layout = "main"
        main_position = "right"
        main_ratio = 0.6
        main_count = 2
        stacked_outer_gap = 24

        [control_bar]
        show = "auto"
        edge = "top"

        [[space]]
        id = "S4"
        layout = "stacked"
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(1)), .main)
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(4, id: "S4")), .stacked)
        XCTAssertEqual(result.config.layoutSettings.mainPosition, .right)
        XCTAssertEqual(result.config.layoutSettings.mainRatio, 0.6)
        XCTAssertEqual(result.config.layoutSettings.mainCount, 2)
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .stacked).outerGap, 24)
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .main).outerGap, 8, "the other layouts keep outer_gap")
        XCTAssertEqual(result.config.layoutSettings.stackBar, .top)

        let defaults = parse("").config.layoutSettings
        XCTAssertEqual(defaults.mainPosition, .auto)
        XCTAssertEqual(defaults.mainRatio, 0.5)
        XCTAssertEqual(defaults.mainCount, 1)
        XCTAssertEqual(defaults.withGaps(of: .stacked), defaults, "every layout uses the gaps for all layouts")
        XCTAssertEqual(defaults.stackBar, .off, "the docked bar has its room on every space already")

        let invalid = parse("""
        [tiling]
        main_position = "center"
        main_ratio = 1.2
        main_count = 0
        stacked_outer_gap = -1
        """)
        XCTAssertEqual(invalid.issues.compactMap(\.line).sorted(), [2, 3, 4, 5])
        XCTAssertEqual(invalid.config.layoutSettings, LayoutSettings())
    }

    func testHowWindowsAreTakenOutMovedAndPutBack() {
        let result = parse("""
        [tiling]
        float_position = "last"
        tile_position = "focused"
        drag_keeps_place = false
        bsp_inner_gap = 4
        main_inner_gap = 6
        stacked_inner_gap = 2
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.floatPosition, .last)
        XCTAssertEqual(result.config.layoutSettings.tilePosition, .focused)
        XCTAssertFalse(result.config.layoutSettings.dragKeepsPlace)
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .bsp).innerGap, 4)
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .main).innerGap, 6)
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .stacked).innerGap, 2)
        XCTAssertTrue(parse("").config.layoutSettings.dragKeepsPlace, "on by default")

        let invalid = parse("""
        [tiling]
        float_position = "corner"
        tile_position = "anywhere"
        drag_keeps_place = "yes"
        bsp_inner_gap = -3
        """)
        XCTAssertEqual(invalid.issues.compactMap(\.line).sorted(), [2, 3, 4, 5])
        XCTAssertEqual(invalid.config.floatPosition, .center)
        XCTAssertEqual(invalid.config.layoutSettings, LayoutSettings())
    }

    func testDockedZoneOptions() {
        let result = parse("""
        [tiling]
        dock_zone = "always"
        dock_size = 400

        [[rule]]
        app = "iPhone Mirroring"
        dock = "left"
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.layoutSettings.dockZone, .always)
        XCTAssertEqual(result.config.layoutSettings.dockSize, 400)
        XCTAssertEqual(result.config.layoutSettings.dockEdges, [.left], "the edges the rules dock to")

        let defaults = parse("").config
        XCTAssertEqual(defaults.layoutSettings.dockZone, .auto)
        XCTAssertEqual(defaults.layoutSettings.dockSize, 340)

        let invalid = parse("""
        [tiling]
        dock_zone = "sometimes"
        dock_size = 20
        """)
        XCTAssertEqual(invalid.issues.compactMap(\.line).sorted(), [2, 3])
        XCTAssertEqual(invalid.config.layoutSettings, LayoutSettings())
    }

    func testControlBarOptions() {
        let result = parse("""
        [control_bar]
        show = "docked"
        size = 48
        label = ["shortcut", "number"]
        label_block = "label"
        block_color = "accent"
        background_opacity = 0.0
        border = true
        theme = "rounded"
        edge = "bottom"
        sections = ["floating", "layout"]
        actions = ["arrange", "balance"]
        replaces_stack_bar = false
        covered_floating = false
        all_spaces_windows = false
        icon_grouping = "per_window"
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.controlBar, ControlBarConfig(show: .docked, size: 48,
                                                                 backgroundOpacity: 0, border: true, theme: .rounded, edge: .bottom,
                                                                 sections: [.floating, .layout], centerSections: [.mode, .windows],
                                                                 label: [.shortcut, .number], labelBlock: .label,
                                                                 blockColor: .accent, actions: [.arrange, .balance],
                                                                 replacesStackBar: false, coveredFloating: false, allSpacesWindows: false, iconGrouping: .perWindow))
        XCTAssertEqual(result.config.layoutSettings.stackBar, .off, "no room kept when the bar does not list the stack")

        let defaults = parse("").config.controlBar
        XCTAssertEqual(defaults, ControlBarConfig())
        XCTAssertEqual(defaults.show, .docked)
        XCTAssertEqual(defaults.edge, .left)
        XCTAssertEqual(defaults.sections, [.space, .layout, .presets])
        XCTAssertEqual(defaults.centerSections, [.mode, .windows, .floating], "the windows in the middle")
        XCTAssertEqual(defaults.endSections, [.actions])

        for value in ControlBarConfig.Show.allCases {
            XCTAssertEqual(parse("[control_bar]\nshow = \"\(value.rawValue)\"").config.controlBar.show, value)
        }
    }

    func testControlBarSectionsStandAtTheStartInTheMiddleOrAtTheEnd() {
        XCTAssertEqual(ControlBarConfig().centerSections, [.mode, .windows, .floating], "the mode and the windows in the middle by default")
        let moved = parse("[control_bar]\nsections = [\"mode\", \"layout\"]\nsections_end = [\"actions\"]")
        XCTAssertTrue(moved.issues.isEmpty, "\(moved.issues)")
        XCTAssertEqual(moved.config.controlBar.sections, [.mode, .layout])
        XCTAssertEqual(moved.config.controlBar.centerSections, [.windows, .floating], "the default middle gives up the mode the file put at the start")
        XCTAssertEqual(moved.config.controlBar.endSections, [.actions])
        XCTAssertEqual(moved.config.controlBar.placement(of: .actions), .end)
        XCTAssertNil(moved.config.controlBar.placement(of: .space))

        let twice = parse("[control_bar]\nsections = [\"space\"]\nsections_center = [\"space\"]")
        XCTAssertEqual(twice.issues.map(\.line), [3], "a section in two places is a problem of the later list")
        XCTAssertEqual(twice.config.controlBar.centerSections, [.mode, .windows, .floating])
    }

    func testAControlBarSectionMovesToAPlaceBeforeAnotherOrOutOfTheBar() throws {
        let bar = ControlBarConfig()
        let atEnd = try XCTUnwrap(bar.placing(.layout, at: .end))
        XCTAssertEqual(atEnd.sections, [.space, .presets])
        XCTAssertEqual(atEnd.endSections, [.actions, .layout])

        let beforeSpace = try XCTUnwrap(atEnd.placing(.actions, at: .start, before: .space))
        XCTAssertEqual(beforeSpace.sections, [.actions, .space, .presets])
        XCTAssertEqual(beforeSpace.endSections, [.layout])
        XCTAssertEqual(bar.placing(.layout, at: .start, before: .layout)?.sections, bar.sections, "dropped on itself, nothing moves")

        let hidden = try XCTUnwrap(bar.placing(.mode, at: nil))
        XCTAssertNil(hidden.placement(of: .mode))

        var single = ControlBarConfig()
        ControlBarConfig.Placement.allCases.forEach { single.setSections([], at: $0) }
        single.setSections([.space], at: .center)
        XCTAssertNil(single.placing(.space, at: nil), "the bar keeps one section")
    }

    func testInvalidControlBarValuesAreReportedWithTheirLineAndDefaulted() {
        let invalid = parse("""
        [control_bar]
        show = "sometimes"
        size = 80
        label = ["layout"]
        label_block = "pill"
        background_opacity = 1.5
        border = "thin"
        theme = "wavy"
        edge = "middle"
        sections = ["layout", "clock"]
        actions = ["balance", "window --focus north"]
        replaces_stack_bar = "yes"
        colour = "red"
        block_color = "neon"
        """)
        XCTAssertEqual(invalid.issues.compactMap(\.line).sorted(), [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
        XCTAssertEqual(invalid.config.controlBar, ControlBarConfig())
        XCTAssertTrue(invalid.issues.contains { $0.message.contains("actions must list \"balance\", \"auto-balance\"") },
                      "only the entries of the bar, no other commands")
    }

    func testTheKeysOfTheEarlierBarsAreUnknown() {
        let result = parse("""
        [tiling]
        stack_bar = "left"
        float_bar = "off"
        float_bar_edge = "right"
        """)
        XCTAssertEqual(result.issues.compactMap(\.line).sorted(), [2, 3, 4])
        XCTAssertTrue(result.issues.allSatisfy { $0.message.contains("unknown") }, "\(result.issues)")
    }

    func testADisplayProfileSetsTheEdgeOfTheControlBar() {
        let document = TOMLLite.parse("""
        [[display_profile]]
        name = "laptop"
        when.builtin = true
        control_bar.edge = "bottom"
        """)
        let parsed = DisplayProfile.parseAll(document)
        XCTAssertTrue(parsed.issues.isEmpty, "\(parsed.issues)")
        XCTAssertEqual(parsed.profiles.first?.overrides.map(\.key), ["control_bar.edge"])
    }

    func testInvalidLayoutValuesAreReportedWithTheirLineAndDefaulted() {
        let result = parse("""
        [tiling]
        layout = "stack"
        split_ratio = 5
        new_window_placement = "left"
        auto_balance = "yes"

        [[space]]
        id = "S2"
        layout = 1
        gaps = 3
        """)
        XCTAssertEqual(result.issues.compactMap(\.line).sorted(), [2, 3, 4, 5, 9, 10])
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(2, id: "S2")), .bsp, "invalid values fall back to the default")
        XCTAssertEqual(result.config.splitRatio, 0.5)
    }

    func testEmptyFileGivesDefaults() {
        let result = parse("")
        XCTAssertEqual(result.config, AppConfig())
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testTheShippedDefaultFileParsesWithoutProblemsToTheDefaults() {
        let result = parse(ConfigDefaults.fileContents())
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        var config = result.config
        XCTAssertEqual(config.rules.map(\.app), ["TilingBud", "iPhone Mirroring", nil, nil, "Phone", nil], "the rules the file starts with: Settings on top on every space, the phone docked on every space, the simulators docked, the call window and System Settings floating")
        XCTAssertEqual(config.rules[1].dock, .right)
        XCTAssertEqual(config.rules[4].floating, true, "the call window floats")
        let simulator = RuleOutcome.combine(config.rules, for: RuleContext(app: "Simulator", bundleID: "com.apple.iphonesimulator", title: "iPhone 17"))
        XCTAssertEqual(simulator.dock, .right)
        let emulator = RuleOutcome.combine(config.rules, for: RuleContext(app: "qemu-system-aarch64", bundleID: nil, title: "Android Emulator - Medium_Phone_API_35:5554"))
        XCTAssertEqual(emulator.dock, .right)
        let systemSettings = RuleOutcome.combine(config.rules, for: RuleContext(app: "Systemeinstellungen", bundleID: "com.apple.systempreferences", title: ""))
        XCTAssertEqual(systemSettings.floating, true, "System Settings floats in every language")
        let phone = config.rules[1]
        let outcome = RuleOutcome.combine([phone], for: RuleContext(app: "iPhone Mirroring", bundleID: nil, title: ""))
        XCTAssertEqual(outcome.floating, true, "docked, so floating")
        XCTAssertEqual(phone.allSpaces, true)
        XCTAssertNil(phone.alwaysOnTop, "not possible for another app's window")
        XCTAssertEqual(phone.border, false)
        XCTAssertEqual(config.rules.first?.alwaysOnTop, true)
        XCTAssertEqual(config.rules.first?.allSpaces, true)
        XCTAssertEqual(config.shortcuts.count, 31, "float, then show, move and move along for desktops 1 to 10")
        XCTAssertEqual(config.shortcuts.first?.command, .toggleFloat())
        let byKey = Dictionary(uniqueKeysWithValues: config.shortcuts.map { ($0.key, $0.command) })
        XCTAssertEqual(byKey["ctrl+0"], .focusSpace(.index(10)))
        XCTAssertEqual(byKey["ctrl+alt+3"], .moveWindow(to: .index(3), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(byKey["ctrl+alt+shift+3"], .moveWindow(to: .index(3), follow: true, wholeApp: false, windowID: nil))
        config.rules = []
        config.shortcuts = []
        XCTAssertEqual(config, AppConfig())
    }

    func testAllKnownValuesAreRead() {
        let result = parse("""
        apply_rules_at_launch = false
        [tiling]
        inner_gap = 4
        outer_gap = 12.5
        mouse_follows_focus = false
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertFalse(result.config.applyRulesAtLaunch)
        XCTAssertEqual(result.config.innerGap, 4)
        XCTAssertEqual(result.config.outerGap, 12.5)
        XCTAssertFalse(result.config.mouseFollowsFocus)
        XCTAssertTrue(AppConfig().mouseFollowsFocus, "on by default")
    }

    func testSpacesAreNativeOrVirtual() {
        XCTAssertEqual(AppConfig().spaces, .native, "the Mission Control spaces by default")
        XCTAssertEqual(parse("spaces = \"virtual\"").config.spaces, .virtual)
        let wrong = parse("spaces = \"own\"")
        XCTAssertEqual(wrong.config.spaces, .native)
        XCTAssertEqual(wrong.issues.map(\.message), ["spaces must be \"native\" or \"virtual\""])
    }

    func testWrongValuesAreReportedWithTheirLineAndOthersStillApply() {
        let result = parse("""
        apply_rules_at_launch = "maybe"
        [tiling]
        inner_gap = "wide"
        outer_gap = 10
        mouse_follows_focus = "yes"
        """)
        XCTAssertEqual(result.issues.map(\.line), [1, 3, 5])
        XCTAssertTrue(result.config.applyRulesAtLaunch, "invalid value: default stays")
        XCTAssertEqual(result.config.innerGap, 8)
        XCTAssertEqual(result.config.outerGap, 10, "a valid value next to invalid ones applies")
    }

    func testGapOutOfRangeIsRejected() {
        let result = parse("[tiling]\ninner_gap = 500\nouter_gap = -1")
        XCTAssertEqual(result.issues.count, 2)
        XCTAssertEqual(result.config.innerGap, 8)
    }

    func testOuterGapsTakeOneValuePerSide() {
        let result = parse("[tiling]\nouter_gap = [10, 20, 30, 40]\nstacked_outer_gap = [0, 60, 0, 60]")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.outerGap, EdgeGaps(top: 10, right: 20, bottom: 30, left: 40))
        XCTAssertEqual(result.config.layoutSettings.withGaps(of: .stacked).outerGap, EdgeGaps(top: 0, right: 60, bottom: 0, left: 60))
        let wrong = parse("[tiling]\nouter_gap = [10, 20]\nstacked_outer_gap = [0, 0, 0, 1200]")
        XCTAssertEqual(wrong.issues.map(\.line), [2, 3], "four values from 0 to 1000")
        XCTAssertEqual(wrong.config.outerGap, 8)
        let widgets = parse("[tiling]\nouter_gap = [8, 320, 8, 8]")
        XCTAssertTrue(widgets.issues.isEmpty, "a wide edge for widgets: \(widgets.issues)")
    }

    func testUnknownSectionsAndKeysAreReported() {
        let result = parse("""
        colour = "red"
        [tilling]
        gap = 1
        [tiling]
        inner_gapp = 3
        """)
        XCTAssertEqual(result.issues.map(\.message), [
            "unknown key colour",
            "unknown section [tilling]",
            "unknown key inner_gapp in [tiling]"
        ])
    }

    func testFeatureSectionsAreNotReportedAsUnknown() {
        let result = parse("""
        [shortcuts]
        "ctrl+1" = "space --focus 1"
        [[rule]]
        app = "Slack"
        space = 2
        [borders]
        width = 3
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
    }

    func testPerformanceKeys() {
        let result = parse("[performance]\ntitle_update_interval = 5\npoll_interval = 0.5\n")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.config.titleUpdateInterval, 5)
        XCTAssertEqual(result.config.pollInterval, 0.5)
        let bad = parse("[performance]\ntitle_update_interval = 999\npoll_interval = \"fast\"\n")
        XCTAssertEqual(bad.issues.count, 2)
        XCTAssertEqual(bad.config.titleUpdateInterval, 2)
        XCTAssertEqual(bad.config.pollInterval, 5)
    }

    func testASpaceSymbolIsAnSFSymbolOrOneEmoji() {
        XCTAssertEqual(SpaceIcon("briefcase"), .symbol("briefcase"))
        XCTAssertEqual(SpaceIcon("💶"), .emoji("💶"))
        XCTAssertEqual(SpaceIcon("👨‍💻"), .emoji("👨‍💻"), "joined scalars are one emoji")
        XCTAssertNil(SpaceIcon("no.such.symbol"))
        XCTAssertNil(SpaceIcon("💶💶"), "one emoji only")
        XCTAssertNil(SpaceIcon("7"), "a digit is no emoji")
        let result = parse("""
            [[space]]
            id = "A"
            icon = "💶"

            [[space]]
            id = "B"
            icon = "nothing"
            """)
        XCTAssertEqual(result.config.spaceEntries.first?.icon, .emoji("💶"))
        XCTAssertNil(result.config.spaceEntries.last?.icon)
        XCTAssertEqual(result.issues.compactMap(\.line), [7])
        XCTAssertEqual(result.config.spaceNaming.icon(of: spaceAt(1, id: "A")), .emoji("💶"))
        XCTAssertEqual(SpaceIcon.emoji("🚗").prefixing("Bosch"), "🚗 Bosch")
        XCTAssertTrue(SpaceIconPicker.emojis.allSatisfy { if case .emoji? = SpaceIcon($0) { true } else { false } },
                      "every emoji to click is taken as one")
    }

    func testSpaceEntriesAreReadByIdentifierAndMistakesReported() {
        let result = parse("""
            [[space]]
            id = "A"
            name = "Dev"
            layout = "stacked"

            [[space]]
            name = "no id"

            [[space]]
            id = "A"
            name = "second"

            [[space]]
            id = "C"
            layout = "tiles"
            colour = "red"
            """)
        XCTAssertEqual(result.config.spaceEntries, [SpaceEntry(id: "A", name: "Dev", layout: .stacked), SpaceEntry(id: "C")])
        XCTAssertEqual(result.issues.compactMap(\.line).sorted(), [6, 9, 15, 16])
        XCTAssertEqual(result.config.name(of: spaceAt(4, id: "A")), "Dev")
        XCTAssertEqual(result.config.layoutMode(of: spaceAt(4, id: "A")), .stacked)
        XCTAssertNil(result.config.name(of: spaceAt(1)), "a space without identifier has no entry")
    }

    func testTheLayoutCycleIsReadAndCheckedMode() {
        XCTAssertEqual(AppConfig().layoutCycle, [.bsp, .main, .stacked])
        XCTAssertEqual(parse("[tiling]\nlayout_cycle = [\"stacked\", \"bsp\"]\n").config.layoutCycle, [.stacked, .bsp])
        let wrong = parse("[tiling]\nlayout_cycle = [\"bsp\", \"tiles\"]\n")
        XCTAssertEqual(wrong.issues.compactMap(\.line), [2])
        XCTAssertEqual(wrong.config.layoutCycle, [.bsp, .main, .stacked], "the default stays")
    }

    @MainActor
    func testTheWidthStepsFieldReadsWholePercentages() {
        XCTAssertEqual(RatioStepsField.text(of: [0.5, 0.667, 0.333]), "50, 67, 33")
        XCTAssertEqual(RatioStepsField.parse("50, 67 %, 33"), [0.5, 0.67, 0.33])
        XCTAssertNil(RatioStepsField.parse("50, 95"), "above 90")
        XCTAssertNil(RatioStepsField.parse("50, half"))
        XCTAssertNil(RatioStepsField.parse(""))
    }

    func testTheRatioStepsAreReadAndChecked() {
        XCTAssertEqual(AppConfig().ratioSteps, [0.5, 0.667, 0.333])
        XCTAssertEqual(parse("[tiling]\nratio_steps = [0.5, 0.75]\n").config.ratioSteps, [0.5, 0.75])
        for wrong in ["[0.5, 1.2]", "[]", "[0.5, \"half\"]", "0.5"] {
            let result = parse("[tiling]\nratio_steps = \(wrong)\n")
            XCTAssertEqual(result.issues.compactMap(\.line), [2], wrong)
            XCTAssertEqual(result.config.ratioSteps, [0.5, 0.667, 0.333], "the default stays for \(wrong)")
        }
    }

    func testTheScrollOptionsAreReadAndChecked() {
        let config = parse("""
            [tiling]
            layout = "scroll"
            layout_cycle = ["bsp", "scroll"]
            scroll_width = 0.667
            scroll_widths = [0.333, 0.5, 1]
            scroll_reveal = "center"
            scroll_swipe_fingers = 3
            scroll_modifier = "option"
            scroll_outer_gap = 20
            """).config
        XCTAssertEqual(config.layout, .scroll)
        XCTAssertEqual(config.layoutCycle, [.bsp, .scroll])
        XCTAssertEqual(config.layoutSettings.scrollWidth, 0.667)
        XCTAssertEqual(config.layoutSettings.scrollWidths, [0.333, 0.5, 1])
        XCTAssertEqual(config.layoutSettings.scrollReveal, .center)
        XCTAssertEqual(config.scrollSwipeFingers, 3)
        XCTAssertEqual(config.scrollModifier, .option)
        XCTAssertEqual(config.layoutOuterGaps[.scroll], 20)

        for wrong in ["scroll_width = 1.5", "scroll_widths = [0.5, 0]", "scroll_reveal = \"left\"",
                      "scroll_swipe_fingers = 2", "scroll_modifier = \"alt\""] {
            let result = parse("[tiling]\n\(wrong)\n")
            XCTAssertEqual(result.issues.compactMap(\.line), [2], wrong)
            XCTAssertEqual(result.config.scrollWidth, 0.5, wrong)
            XCTAssertEqual(result.config.scrollSwipeFingers, 0, wrong)
            XCTAssertNil(result.config.scrollModifier, wrong)
        }
        XCTAssertNil(parse("[tiling]\nscroll_modifier = \"\"\n").config.scrollModifier)
    }

    func testASpaceNamesTheDisplaysItBelongsOn() {
        let result = parse("""
            [[space]]
            id = "A"
            display = "Monitor 27"

            [[space]]
            id = "B"
            display = ["Monitor 27", "main"]

            [[space]]
            id = "C"
            display = 2
            """)
        XCTAssertEqual(result.config.spaceEntries.map(\.displays), [["Monitor 27"], ["Monitor 27", "main"], []])
        XCTAssertEqual(result.issues.compactMap(\.line), [11])
    }

    /// Removing space 2 moves the spaces after it one position down; their names stay with them
    func testANameFollowsItsSpaceWhenASpaceBeforeItIsRemoved() {
        let config = parse("""
            [[space]]
            id = "A"
            name = "Dev"
            [[space]]
            id = "B"
            name = "Mail"
            [[space]]
            id = "C"
            name = "Web"
            layout = "off"
            """).config
        let before = [spaceAt(1, id: "A"), spaceAt(2, id: "B"), spaceAt(3, id: "C")]
        XCTAssertEqual(before.map { config.name(of: $0) }, ["Dev", "Mail", "Web"])
        let after = [spaceAt(1, id: "A"), spaceAt(2, id: "C")]
        XCTAssertEqual(after.map { config.name(of: $0) }, ["Dev", "Web"])
        XCTAssertEqual(config.layoutMode(of: after[1]), .off, "the layout moves with its space too")
    }

    func testEntriesOfSpacesThatNoLongerExistAreUnused() {
        let config = parse("[[space]]\nid = \"A\"\nname = \"Dev\"\n[[space]]\nid = \"gone\"\nname = \"Old\"\n").config
        XCTAssertEqual(config.unusedSpaceEntries(spaces: [spaceAt(1, id: "A"), spaceAt(2)]).map(\.id), ["gone"])
    }

    func testEntriesOfTheOtherSpaceModeAreNotUnused() {
        let entries = "[[space]]\nid = \"gone\"\n[[space]]\nid = \"workspace:1\"\n[[space]]\nid = \"workspace:7\"\n"
        let native = parse(entries).config
        XCTAssertEqual(native.unusedSpaceEntries(spaces: [spaceAt(1, id: "A")]).map(\.id), ["gone"])
        let virtual = parse("spaces = \"virtual\"\n" + entries).config
        XCTAssertEqual(virtual.unusedSpaceEntries(spaces: [spaceAt(1, id: "workspace:1")]).map(\.id), ["workspace:7"])
    }

    func testTheNumberedSpaceFormsOfEarlierVersionsAreUnknown() {
        let result = parse("[space_labels]\n1 = \"Dev\"\n[space.2]\nlayout = \"off\"\n")
        XCTAssertEqual(result.issues.map(\.description), ["line 1: unknown section [space_labels]", "line 3: unknown section [space.2]"])
    }
}

// MARK: - Writer

final class ConfigWriterTests: XCTestCase {

    func testDottedKeysAreWrittenDottedAndReadBackTheSame() {
        let written = ConfigWriter.appendingArrayTable("display_profile", entries: [
            (key: "when.kind", value: .string("sidecar")), (key: "space.My Space.layout", value: .string("stacked")),
            (key: "alt+.", value: .string("refresh")),
        ], to: "")
        XCTAssertTrue(written.contains("when.kind = \"sidecar\""), written)
        XCTAssertTrue(written.contains("space.\"My Space\".layout = \"stacked\""), written)
        XCTAssertTrue(written.contains("\"alt+.\" = "), "an empty part: the key is quoted as a whole")
        let keys = TOMLLite.parse(written).arrayTables("display_profile").first?.entries.map(\.key)
        XCTAssertEqual(keys, ["when.kind", "space.My Space.layout", "alt+."])
    }

    func testAValueIsSetInTheArrayTableOnALine() {
        let text = "[[display_profile]]\nname = \"old\"  # mine\nwhen.builtin = true\n\n[[display_profile]]\nname = \"other\"\n"
        let renamed = ConfigWriter.setting("name", to: .string("laptop"), inArrayTable: "display_profile", atLine: 1, of: text)
        XCTAssertTrue(renamed.contains("name = \"laptop\"  # mine"), renamed)
        XCTAssertTrue(renamed.contains("name = \"other\""), "the other profile stays")
        let added = ConfigWriter.setting("tiling.inner_gap", to: .integer(2), inArrayTable: "display_profile", atLine: 5, of: text)
        XCTAssertEqual(TOMLLite.parse(added).arrayTables("display_profile").last?.value("tiling.inner_gap"), .integer(2))
        XCTAssertEqual(ConfigWriter.setting("name", to: .string("x"), inArrayTable: "display_profile", atLine: 2, of: text), text,
                       "no table header on that line")
    }

    func testASpaceEntryIsAddedFoundByItsIdAndChangedInPlace() {
        var text = "[tiling]\nlayout = \"bsp\"\n"
        text = ConfigWriter.setting("name", to: .string("Mail"), inArrayTable: "space", where: "id", is: "B", headerComment: "space 2", of: text)
        text = ConfigWriter.setting("name", to: .string("Dev"), inArrayTable: "space", where: "id", is: "A", headerComment: "space 1", of: text)
        text = ConfigWriter.setting("layout", to: .string("off"), inArrayTable: "space", where: "id", is: "B", headerComment: "space 3", of: text)
        XCTAssertEqual(text, "[tiling]\nlayout = \"bsp\"\n\n[[space]]  # space 3\nid = \"B\"\nname = \"Mail\"\nlayout = \"off\"\n\n[[space]]  # space 1\nid = \"A\"\nname = \"Dev\"\n")
    }

    func testRemovingTheLastSettingOfASpaceRemovesItsEntry() {
        let text = "[[space]]  # space 1\nid = \"A\"\nname = \"Dev\"\nlayout = \"off\"\n\n[[space]]\nid = \"B\"\nname = \"Mail\"\n"
        let withoutLayout = ConfigWriter.removing("layout", inArrayTable: "space", where: "id", is: "A", of: text)
        XCTAssertEqual(withoutLayout, "[[space]]  # space 1\nid = \"A\"\nname = \"Dev\"\n\n[[space]]\nid = \"B\"\nname = \"Mail\"\n")
        let withoutEntry = ConfigWriter.removing("name", inArrayTable: "space", where: "id", is: "A", of: withoutLayout)
        XCTAssertEqual(withoutEntry, "[[space]]\nid = \"B\"\nname = \"Mail\"\n")
    }

    func testExistingValueIsReplacedInPlaceKeepingItsComment() {
        let text = "[tiling]\ninner_gap = 8   # gap between windows\nouter_gap = 8\n"
        let result = ConfigWriter.setting("inner_gap", to: .integer(12), inTable: "tiling", of: text)
        XCTAssertEqual(result, "[tiling]\ninner_gap = 12   # gap between windows\nouter_gap = 8\n")
    }

    func testCommentsBlankLinesAndOtherEntriesAreUntouched() {
        let text = """
        # my settings
        apply_rules_at_launch = true

        [tiling]
        # spacing
        inner_gap = 8
        layout_cycle = [ "bsp" ]   # odd spacing stays
        """
        let result = ConfigWriter.setting("inner_gap", to: .integer(3), inTable: "tiling", of: text)
        XCTAssertEqual(result, text.replacingOccurrences(of: "inner_gap = 8", with: "inner_gap = 3"))
    }

    func testMissingKeyIsAddedAfterTheLastEntryOfItsTable() {
        let text = "[tiling]\ninner_gap = 8\n# trailing comment\n\n[borders]\nwidth = 2\n"
        let result = ConfigWriter.setting("outer_gap", to: .integer(5), inTable: "tiling", of: text)
        XCTAssertEqual(result, "[tiling]\ninner_gap = 8\nouter_gap = 5\n# trailing comment\n\n[borders]\nwidth = 2\n")
    }

    func testMissingTableIsAppended() {
        let result = ConfigWriter.setting("width", to: .integer(2), inTable: "borders", of: "apply_rules_at_launch = true\n")
        XCTAssertEqual(result, "apply_rules_at_launch = true\n\n[borders]\nwidth = 2\n")
    }

    func testRootKeyIsAddedBeforeTheFirstTable() {
        let text = "# header\n[tiling]\ninner_gap = 8\n"
        let result = ConfigWriter.setting("apply_rules_at_launch", to: .bool(false), inTable: "", of: text)
        XCTAssertEqual(result, "# header\napply_rules_at_launch = false\n[tiling]\ninner_gap = 8\n")
    }

    func testValueOfTheSameNameInAnotherTableIsNotTouched() {
        let text = "[a]\npath = 1\n[b]\npath = 2\n"
        let result = ConfigWriter.setting("path", to: .integer(9), inTable: "b", of: text)
        XCTAssertEqual(result, "[a]\npath = 1\n[b]\npath = 9\n")
    }

    func testStringsAreEscaped() {
        XCTAssertEqual(ConfigWriter.serialize(.string("a\"b\\c")), #""a\"b\\c""#)
        let written = ConfigWriter.setting("x", to: .string("say \"hi\""), inTable: "", of: "")
        XCTAssertEqual(TOMLLite.parse(written).table("")?.value("x"), .string("say \"hi\""), "written text reads back")
    }

    func testListsAndNumbersSerialize() {
        XCTAssertEqual(ConfigWriter.serialize(.array([.string("A"), .string("B")])), #"["A", "B"]"#)
        XCTAssertEqual(ConfigWriter.serialize(.double(8)), "8")
        XCTAssertEqual(ConfigWriter.serialize(.double(2.5)), "2.5")
        XCTAssertEqual(ConfigWriter.serialize(.bool(true)), "true")
    }

    func testRemovingAnEntry() {
        let text = "[tiling]\ninner_gap = 8\nouter_gap = 3\n"
        XCTAssertEqual(ConfigWriter.removing("inner_gap", inTable: "tiling", of: text), "[tiling]\nouter_gap = 3\n")
        XCTAssertEqual(ConfigWriter.removing("nothing", inTable: "tiling", of: text), text)
    }

    func testQuotedKeysAreWrittenQuoted() {
        let written = ConfigWriter.setting("ctrl+alt+1", to: .string("space --focus 1"), inTable: "shortcuts", of: "[shortcuts]\n")
        XCTAssertEqual(TOMLLite.parse(written).table("shortcuts")?.value("ctrl+alt+1"), .string("space --focus 1"))
    }
}

// MARK: - Store

@MainActor
final class ConfigStoreTests: XCTestCase {

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testFirstStartCreatesTheCommentedDefaultFile() throws {
        let directory = makeDirectory().appendingPathComponent("nested/TilingBud")
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("# TilingBud configuration"))
        var config = store.config
        config.rules = []
        config.shortcuts = []
        XCTAssertEqual(config, AppConfig(), "the defaults, the rules and the shortcut the file starts with")
        XCTAssertTrue(store.issues.isEmpty)
        XCTAssertNotNil(store.lastReload)
    }

    func testExistingFileIsNotOverwritten() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "[tiling]\ninner_gap = 3\n".write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }
        XCTAssertEqual(store.config.innerGap, 3)
    }

    func testEditingTheFileAppliesWithoutRestartWhicheverWayAnEditorSavesIt() async throws {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }
        XCTAssertEqual(store.config.innerGap, 8)

        // Replaced by a rename, as most editors save
        try "[tiling]\ninner_gap = 20\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        await waitUntil { store.config.innerGap == 20 }
        XCTAssertEqual(store.config.innerGap, 20)

        // Written into the file itself
        let handle = try FileHandle(forWritingTo: store.fileURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("[tiling]\ninner_gap = 12\n".utf8))
        try handle.close()
        await waitUntil { store.config.innerGap == 12 }
        XCTAssertEqual(store.config.innerGap, 12)

        // Deleted, then created again
        try FileManager.default.removeItem(at: store.fileURL)
        try "[tiling]\ninner_gap = 4\n".write(to: store.fileURL, atomically: false, encoding: .utf8)
        await waitUntil { store.config.innerGap == 4 }
        XCTAssertEqual(store.config.innerGap, 4)
    }

    /// Waits up to three seconds for the file watcher to report
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<60 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func testOneMistakeIsReportedAndTheRestApplies() throws {
        let directory = makeDirectory()
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }

        try "[tiling]\ninner_gap = 6\nouter_gap = oops\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertEqual(store.config.innerGap, 6)
        XCTAssertEqual(store.issues.count, 1)
        XCTAssertEqual(store.issues.first?.line, 3)
        XCTAssertTrue(store.lastReloadSummary.contains("1 problem"))
    }

    func testCompletelyBrokenFileKeepsThePreviousConfiguration() throws {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }
        try "[tiling]\ninner_gap = 15\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertEqual(store.config.innerGap, 15)

        try "this is not toml at all\n???\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertEqual(store.config.innerGap, 15, "the last valid configuration stays active")
        XCTAssertFalse(store.issues.isEmpty)
        XCTAssertTrue(store.lastReloadSummary.contains("previous settings kept"))
    }

    func testEmptyFileMeansDefaults() throws {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }
        try "[tiling]\ninner_gap = 15\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        try "".write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertEqual(store.config.innerGap, 8)
    }

    func testSettingAValueWritesItIntoTheFileAndKeepsComments() throws {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }

        store.setValue(.integer(14), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.innerGap, 14)

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("inner_gap = 14"))
        XCTAssertTrue(text.contains("# TilingBud configuration"), "comments survive")
        XCTAssertTrue(text.contains("outer_gap = 8"), "other values survive")
    }

    func testARootValueCanBeChangedFromSettings() {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }
        store.setValue(.bool(false), forKey: "apply_rules_at_launch")
        XCTAssertFalse(store.config.applyRulesAtLaunch)
    }

    func testRemovingAnUnusedSpaceEntryKeepsTheOthers() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "[[space]]\nid = \"A\"\nname = \"Dev\"\n\n[[space]]\nid = \"gone\"\nname = \"Old\"\n\n[[space]]\nid = \"C\"\nname = \"Web\"\n"
            .write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }
        store.removeSpaceEntry(id: "gone")
        XCTAssertEqual(store.config.spaceEntries.map(\.id), ["A", "C"])
        XCTAssertEqual(try String(contentsOf: store.fileURL, encoding: .utf8),
                       "[[space]]\nid = \"A\"\nname = \"Dev\"\n\n[[space]]\nid = \"C\"\nname = \"Web\"\n")
    }

    func testRemovingAValueRestoresTheDefault() {
        let store = ConfigStore(directory: makeDirectory())
        store.start()
        defer { store.stop() }
        store.setValue(.integer(30), forKey: "inner_gap", inTable: "tiling")
        store.removeValue(forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.innerGap, 8)
    }
}

// MARK: - Documentation matches the schema

final class ConfigDocumentationTests: XCTestCase {

    /// The keys announced in the machine-readable comment of docs/configuration.md.
    private func documentedKeys() throws -> Set<String> {
        // #filePath is .../TilingBudTests/ConfigTests.swift, the docs folder is next to the tests folder
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("docs/configuration.md"), encoding: .utf8)
        let marker = try XCTUnwrap(text.range(of: "<!-- keys: "), "the keys comment is missing in docs/configuration.md")
        let end = try XCTUnwrap(text.range(of: " -->", range: marker.upperBound..<text.endIndex))
        return Set(text[marker.upperBound..<end.lowerBound].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    private func schemaKeys() -> Set<String> {
        var keys = Set<String>()
        for (table, names) in AppConfig.schema {
            if names.isEmpty {
                keys.insert("\(table).*")
            } else {
                for name in names { keys.insert(table.isEmpty ? name : "\(table).\(name)") }
            }
        }
        return keys
    }

    func testEveryDocumentedKeyExistsInTheSchemaAndViceVersa() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/configuration.md").path),
            "sources are not available next to the tests")
        XCTAssertEqual(try documentedKeys(), schemaKeys())
    }

    /// Every TOML example of docs/configuration.md with shortcuts reads without a problem
    func testEveryDocumentedShortcutTableReads() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("docs/configuration.md")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path.path), "sources are not available next to the tests")
        let text = try String(contentsOf: path, encoding: .utf8)
        let blocks = text.components(separatedBy: "```toml").dropFirst().map { $0.components(separatedBy: "```")[0] }
            .filter { $0.contains("[shortcuts]") }
        XCTAssertGreaterThanOrEqual(blocks.count, 2)
        for block in blocks {
            let result = AppConfig.from(TOMLLite.parse(block))
            XCTAssertEqual(result.issues.map(\.description), [], block)
        }
    }

    func testEveryKeyOfTheDefaultFileIsDocumented() {
        let document = TOMLLite.parse(ConfigDefaults.fileContents())
        // [[rule]] and [shortcuts] entries are read and documented by their own parsers, not the schema
        for table in document.tables where table.name != "rule" && table.name != "shortcuts" {
            for entry in table.entries {
                let key = table.name.isEmpty ? entry.key : "\(table.name).\(entry.key)"
                XCTAssertTrue(schemaKeys().contains(key) || schemaKeys().contains("\(table.name).*"), "\(key) is not in the schema")
            }
        }
    }
}

@MainActor
final class ConfigBackupTests: XCTestCase {

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testBackupsAreListedNewestFirstAndTheOldestGo() throws {
        let backups = ConfigBackups(directory: temporaryDirectory(), kept: 3)
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        for minute in 0..<5 {
            try backups.save("inner = \(minute)", occasion: minute == 4 ? .defaults : .restore, now: start.addingTimeInterval(Double(minute) * 60))
        }
        let list = backups.list()
        XCTAssertEqual(list.count, 3, "the newest three are kept")
        XCTAssertEqual(try String(contentsOf: list[0].url, encoding: .utf8), "inner = 4")
        XCTAssertEqual(list[0].occasion, .defaults)
        XCTAssertEqual(list[2].occasion, .restore)
        try backups.save("same second", occasion: .restore, now: start.addingTimeInterval(240))
        XCTAssertEqual(backups.list().count, 3, "a second copy in the same second gets its own name")
    }

    func testTheReviewListsWhatTheDefaultsWouldDiscard() {
        let defaults = "[tiling]\ninner_gap = 8\n\n[[rule]]\napp = \"TilingBud\"\nfloat = true\n"
        let text = """
        [tiling]
        inner_gap = 12
        outer_gap = 8

        [borders]
        width = 6

        [[rule]]
        app = "TilingBud"
        float = true

        [[rule]]
        app = "Slack"
        space = 3
        """
        let differences = ConfigDifferences.between(text, defaults: defaults)
        XCTAssertEqual(differences.options, ["tiling.inner_gap = 12", "borders.width = 6"],
                       "outer_gap = 8 is the default written out: nothing is lost")
        XCTAssertEqual(differences.entries["rule"], [#"app = "Slack", space = 3"#], "the default rule stays")
        XCTAssertTrue(ConfigDifferences.between(defaults, defaults: defaults).isEmpty)
    }

    func testRestoringTheDefaultsSavesTheFileAndABackupBringsItBack() throws {
        let directory = temporaryDirectory()
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }
        store.setValue(.integer(14), forKey: "inner_gap", inTable: "tiling")
        let changed = try String(contentsOf: store.fileURL, encoding: .utf8)

        try store.restoreDefaults()
        XCTAssertEqual(try String(contentsOf: store.fileURL, encoding: .utf8), store.defaultText)
        XCTAssertEqual(store.config.innerGap, AppConfig().innerGap)
        let saved = try XCTUnwrap(store.backupList.first)
        XCTAssertEqual(saved.occasion, .defaults)
        XCTAssertEqual(try String(contentsOf: saved.url, encoding: .utf8), changed)

        try store.restore(saved)
        XCTAssertEqual(store.config.innerGap, 14)
        XCTAssertEqual(store.backupList.first?.occasion, .restore, "the defaults were saved before the backup came back")
    }
}

final class ConfigDefaultsExampleTests: XCTestCase {

    /// The commented examples of the file TilingBud creates are the reference a user has: each of them, uncommented,
    /// has to be a valid setting
    func testEveryCommentedExampleOfTheDefaultFileIsValid() {
        // A table header alone on its line, or `key = value` with a bare or quoted key
        let example = try! NSRegularExpression(pattern: #"^# (\[\[?[a-z_.]+\]\]?\s*(#.*)?$|"[^"]+" = |[a-z_][a-z_0-9.]* = )"#)
        let lines = ConfigDefaults.fileContents().components(separatedBy: "\n").map { line -> String in
            let range = NSRange(line.startIndex..., in: line)
            return example.firstMatch(in: line, range: range) == nil ? line : String(line.dropFirst(2))
        }
        let uncommented = lines.joined(separator: "\n")
        XCTAssertNotEqual(uncommented, ConfigDefaults.fileContents(), "the file has commented examples")
        let result = AppConfig.from(TOMLLite.parse(uncommented))
        XCTAssertEqual(result.issues.map(\.message), [], "a commented example is out of date")
        XCTAssertFalse(ConfigDefaults.fileContents().contains("docs/"), "the shipped file names no file of the repository")
    }
}

final class SpaceNameReferenceTests: XCTestCase {

    private let text = """
    [[space]]  # space 2
    id = "A"
    name = "Chat"

    [[space]]
    id = "B"
    name = "Misc"

    [[space]]
    id = "C"
    name = "Misc"

    [shortcuts]
    "ctrl+alt+7" = "space --focus Chat"
    "ctrl+alt+8" = "space --focus Misc"

    [[rule]]
    app = "Messages"
    space = "Chat"  # chat

    [[rule]]
    app = "Mail"
    space = "Travel"

    [[display_profile]]
    name = "Laptop"
    when.builtin = true
    space.Chat.layout = "stacked"
    """

    func testReferencesToAMissingOrRepeatedNameAreReportedWithTheirLine() {
        let (_, issues) = AppConfig.from(TOMLLite.parse(text))
        let messages = issues.map { "\($0.line ?? 0): \($0.message)" }
        XCTAssertTrue(messages.contains("15: 2 spaces are named \"Misc\"; give them different names"), "\(messages)")
        XCTAssertTrue(messages.contains("21: no space is named \"Travel\""), "\(messages)")
        XCTAssertFalse(messages.contains { $0.contains("\"Chat\"") }, "\(messages)")
    }

    func testRenamingASpaceRewritesRulesShortcutsAndProfilesAndKeepsComments() {
        let (config, _) = AppConfig.from(TOMLLite.parse(text))
        let result = ConfigWriter.renamingSpaceReferences(from: "chat", to: "Chat Room", config: config, of: text)
        XCTAssertTrue(result.contains("\"ctrl+alt+7\" = \"space --focus \\\"Chat Room\\\"\""), result)
        XCTAssertTrue(result.contains("space = \"Chat Room\"  # chat"), result)
        XCTAssertTrue(result.contains("space.\"Chat Room\".layout = \"stacked\""), result)
        XCTAssertTrue(result.contains("space --focus Misc"), "other names stay")
        XCTAssertEqual(result.components(separatedBy: "\n").count, text.components(separatedBy: "\n").count)
        let (renamed, _) = AppConfig.from(TOMLLite.parse(result))
        XCTAssertEqual(renamed.rules.first?.space, .name("Chat Room"))
        XCTAssertEqual(renamed.shortcuts.first { $0.line == 14 }?.command, .focusSpace(.name("Chat Room")))
    }
}
