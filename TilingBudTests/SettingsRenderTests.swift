// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingsRenderTests.swift
//  TilingBudTests
//
//  Renders the requirements window and every Settings page in a hosting view (no window on screen),
//  in its states (Accessibility, layout modes in use), so their bodies are built at least once.
//

import XCTest
import SwiftUI
@testable import TilingBud

@MainActor
final class SettingsRenderTests: XCTestCase {

    private func monitor(accessibility: Bool) -> PermissionMonitor {
        PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { accessibility }, isScreenRecordingGranted: { false }, probeAccessibility: { .working },
            promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
    }

    /// Accessibility granted or not, Screen Recording missing, one shortcut off, one recommendation set
    private func model(accessibility: Bool) -> RequirementsModel {
        let needs = SystemRequirements.fixedNeeds + [
            SystemRequirements.Need(requirement: .systemShortcut(id: 79), feature: "Move windows", isRequired: true)
        ]
        return RequirementsModel(permissions: monitor(accessibility: accessibility), needs: { needs },
                                 isShortcutEnabled: { _ in false }, isSettingSet: { $0 == .fixedSpaceOrder })
    }

    @discardableResult
    private func render<Content: View>(_ view: Content) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        host.layoutSubtreeIfNeeded()
        return host
    }

    func testTheSavedLayoutsPageShowsEachLayoutAndAFileThatCannotBeRead() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("layouts-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let layouts = LayoutStore(directory: directory)
        try layouts.save(SavedLayout(variants: [.init(when: ["shape": .string("superwide")], plan: LayoutPlan(mode: .bsp, tree: .split(
            axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Mail")), second: .place(PlaceMatch(app: "Notes"))))),
            .init(plan: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail")]))]), named: "mail")
        try Data("{".utf8).write(to: directory.appendingPathComponent("broken.json"))
        layouts.reload()
        let store = SpaceStore(manager: SnapshotManager(snapshot: SpaceSnapshot(spaces: [], windows: [])), windowExists: { _ in false })
        let filled = render(SavedLayoutsPage(layouts: layouts, store: store)).fittingSize.height
        let empty = render(SavedLayoutsPage(layouts: LayoutStore(directory: directory.appendingPathComponent("none")), store: store))
            .fittingSize.height
        XCTAssertGreaterThan(filled, empty, "a row per layout and the broken file")
        let editor = SavedLayoutEditor(name: "mail", layout: try XCTUnwrap(layouts.layouts["mail"]), catalog: AppCatalog(urls: [:]),
                                       save: { _, _ in }, cancel: {})
        XCTAssertGreaterThan(render(editor).fittingSize.height, 0, "the editor with a field set per place of both variants")
        let plan = LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
                                                       second: .place(PlaceMatch(app: "Chrome", park: true))))
        let model = LayoutSaveModel(SpaceToSave(plan: plan, windowIDs: [11, 12],
                                                frames: [CGRect(x: 0, y: 25, width: 600, height: 600), CGRect(x: 600, y: 25, width: 400, height: 600)]))
        let saving = LayoutSaveView(layouts: layouts, spaceTitle: "Space 3", model: model, catalog: AppCatalog(urls: [:]),
                                    save: { _ in nil }, close: {})
        let closed = render(saving).fittingSize.height
        model.expanded = 12
        XCTAssertGreaterThan(render(saving).fittingSize.height, closed, "an open place shows its settings")
        XCTAssertGreaterThan(render(LayoutSaveOverlay(model: model, catalog: AppCatalog(urls: [:]))).fittingSize.width, 0, "a mark per place")
    }

    /// A window that opens while the save window is shown joins it; a place set up keeps its settings
    func testTheSaveWindowFollowsTheSpaceAndKeepsWhatWasSetUp() {
        let model = LayoutSaveModel(SpaceToSave(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail")]), windowIDs: [11],
                                                frames: [CGRect(x: 0, y: 25, width: 1000, height: 600)]))
        var mail = model.places[0]
        mail.title = "^Inbox"
        model.setPlace(mail, at: 0)
        model.expanded = 11
        model.update(SpaceToSave(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Chrome"), PlaceMatch(app: "Mail")]),
                                 windowIDs: [12, 11], frames: [CGRect(x: 0, y: 25, width: 500, height: 600), CGRect(x: 500, y: 25, width: 500, height: 600)]))
        XCTAssertEqual(model.places.map(\.app), ["Chrome", "Mail"])
        XCTAssertEqual(model.places[1].title, "^Inbox", "Mail keeps its title pattern in its new place")
        XCTAssertEqual(model.bounds, CGRect(x: 0, y: 25, width: 1000, height: 600))
        model.move(11, to: CGRect(x: 500, y: 25, width: 600, height: 600))
        XCTAssertEqual(model.space.frames[1], CGRect(x: 500, y: 25, width: 600, height: 600), "the mark follows the window")
        XCTAssertEqual(model.bounds, CGRect(x: 0, y: 25, width: 1100, height: 600))
        model.update(SpaceToSave(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Chrome")]), windowIDs: [12],
                                 frames: [CGRect(x: 0, y: 25, width: 1000, height: 600)]))
        XCTAssertNil(model.expanded, "the open place closed with its window")
    }

    func testTakingTheCurrentTitleMatchesExactlyThatTitle() throws {
        let pattern = PlaceFields.pattern(matching: "~/code (main) — zsh")
        let regex = try NSRegularExpression(pattern: pattern)
        func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        XCTAssertTrue(matches("~/code (main) — zsh"))
        XCTAssertFalse(matches("~/code (main) — zsh 2"))
    }

    func testThePlacesOfAPlanAreSketchedWhereTheyLie() {
        let area = CGRect(x: 0, y: 0, width: 100, height: 50)
        let bsp = LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
                                                      second: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Calendar")),
                                                                     second: .place(PlaceMatch(app: "Notes")))))
        XCTAssertEqual(PlanSketch.cells(of: bsp, in: area).map(\.frame), [CGRect(x: 0, y: 0, width: 60, height: 50),
                                                                       CGRect(x: 60, y: 0, width: 40, height: 25),
                                                                       CGRect(x: 60, y: 25, width: 40, height: 25)])
        let main = LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes"), PlaceMatch(app: "Calendar")], mainRatio: 0.7)
        XCTAssertEqual(PlanSketch.cells(of: main, in: area).map(\.frame.width), [70, 30, 30])
        XCTAssertEqual(PlanSketch.cells(of: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")]), in: area).count, 1)
    }

    func testRequirementsWindowShowsEveryKindOfRow() {
        for accessibility in [false, true] {
            let model = model(accessibility: accessibility)
            XCTAssertFalse(model.statuses.isEmpty)
            let host = render(RequirementsOverviewView(model: model, permissions: model.permissions))
            XCTAssertGreaterThan(host.fittingSize.height, 0)
            for status in model.statuses {
                render(RequirementRow(status: status, permissions: model.permissions, model: model))
            }
        }
    }

    private let capabilities: () -> [Capability: CapabilityStatus] = {
        [.windowMove: .available(mechanism: .moveDrag, verification: .verified),
         .spaceSwitching: .unavailable(code: .needsSpaceList)]
    }

    /// A configuration store on a temporary file with the given text
    private func configuration(_ text: String) throws -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let store = ConfigStore(directory: directory)
        store.start()
        addTeardownBlock { store.stop() }
        return store
    }

    private func spaceStore() async -> SpaceStore {
        let spaces = (1...4).map {
            Space(id: $0 * 10, index: $0, label: "", type: .float, display: 1, hasFocus: $0 == 1, isVisible: $0 == 1,
                  stableID: "S\($0)")
        }
        let store = SpaceStore(manager: SnapshotManager(snapshot: SpaceSnapshot(spaces: spaces, windows: [])), windowExists: { _ in false })
        await store.refresh()
        return store
    }

    func testEveryPageRendersThroughTheWindow() async {
        let navigation = SettingsNavigation()
        let store = await spaceStore()
        for accessibility in [false, true] {
            for page in SettingsPage.allCases {
                navigation.page = page
                let view = SettingsView(readCapabilities: capabilities,
                                        requirements: model(accessibility: accessibility), store: store, navigation: navigation)
                XCTAssertGreaterThan(render(view).fittingSize.width, 0, page.title)
            }
        }
    }

    /// Every page renders with the German locale, and the app carries German section headers. Whether the longer
    /// German texts fit is part of the live check: a hosting view off screen offers no text to read back.
    func testEveryPageRendersInGermanAndTheHeadersAreTranslated() async throws {
        let navigation = SettingsNavigation()
        let store = await spaceStore()
        for page in SettingsPage.allCases {
            navigation.page = page
            let view = SettingsView(readCapabilities: capabilities,
                                    requirements: model(accessibility: true), store: store, navigation: navigation)
                .environment(\.locale, Locale(identifier: "de"))
            XCTAssertGreaterThan(render(view).fittingSize.width, 0, page.title)
        }
        let german = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:)))
        let headers = ["Startup": "Start", "Appearance": "Erscheinungsbild", "Moving Windows": "Fenster bewegen",
                       "Switch to Space": "Zu Space wechseln", "Permissions": "Berechtigungen", "Menu Bar": "Menüleiste"]
        for (english, expected) in headers {
            XCTAssertEqual(german.localizedString(forKey: english, value: nil, table: nil), expected)
        }
    }

    func testFeaturesPage() {
        let page = FeaturesPage(readCapabilities: capabilities, requirements: model(accessibility: true), navigation: SettingsNavigation())
        XCTAssertGreaterThan(render(page).fittingSize.height, 0)
    }

    /// Every layout mode in use, so each mode's options section is built
    func testSpacesPageWithEveryLayoutModeInUse() async throws {
        let configuration = try configuration("""
            [tiling]
            layout = "bsp"
            [[space]]
            id = "S2"
            layout = "main"
            [[space]]
            id = "S3"
            layout = "stacked"
            name = "Web"
            [[space]]
            id = "S4"
            layout = "off"
            """)
        let store = await spaceStore()
        let spaces = SpacesPage(configuration: configuration, store: store, spaceActions: nil, navigation: SettingsNavigation())
        let layout = LayoutPage(configuration: configuration, store: store, navigation: SettingsNavigation())
        XCTAssertGreaterThan(render(spaces).fittingSize.height, 0)
        XCTAssertGreaterThan(render(layout).fittingSize.height, 0)
    }

    func testChoosingTheSpaceModeWritesItAndTheSectionRendersInBothModes() throws {
        let configuration = try configuration("")
        SpaceModeSection.choose(.virtual, in: configuration)
        XCTAssertEqual(configuration.config.spaces, .virtual)
        let text = try String(contentsOf: configuration.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("spaces = \"virtual\""), text)
        for running in SpaceMode.allCases {
            let section = SpaceModeSection(configuration: configuration, running: running, unused: [(display: "Monitor 27", count: 2)],
                                           recommended: running)
            XCTAssertGreaterThan(render(Form { section }).fittingSize.height, 0, running.rawValue)
        }
    }

    func testWorkspacesAreRecommendedWhereWindowsReachAnotherSpaceOnlyByDrag() {
        XCTAssertEqual(SpaceMode.recommended(for: .standard), .virtual, "27.3 and later: macOS refuses the direct move")
        XCTAssertEqual(SpaceMode.recommended(for: .profile(for: MacOSVersion(major: 27, minor: 2))), .native)
        XCTAssertEqual(SpaceMode.recommended(for: .profile(for: MacOSVersion(major: 26, minor: 6))), .native)
    }

    func testUnusedMissionControlSpacesAreNamedByDisplayInTheDisplaysOrder() {
        let laptop = DisplayFacts(name: "Built-in Retina Display", kind: .builtin, uuid: "b-1", usableSize: CGSize(width: 1512, height: 945),
                                  pixelWidth: 3024, scale: 2, diagonal: 14)
        let monitor = DisplayFacts(name: "Monitor 27", kind: .external, uuid: "S-2", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 2560, scale: 1, diagonal: 27)
        let unused = SpaceModeSection.unused(["S-2": 2, "B-1": 1, "GONE": 3], displays: [laptop, monitor])
        XCTAssertEqual(unused.map(\.display), ["Built-in Retina Display", "Monitor 27"], "main first; an unknown display is left out")
        XCTAssertEqual(unused.map(\.count), [1, 2])
    }

    func testTheSidebarGroupsEveryPageButGeneralInTheOrderOfThePages() {
        XCTAssertNil(SettingsPage.general.group, "General stands first, without a header")
        XCTAssertEqual(SettingsPageGroup.appearance.pages, [.menuBar, .controlBar, .borders])
        XCTAssertEqual(SettingsPageGroup.spacesAndWindows.pages, [.spaces, .layout, .savedLayouts, .apps])
        XCTAssertEqual(SettingsPageGroup.control.pages, [.keyboard, .shortcuts, .signals, .commandLine])
        XCTAssertEqual(SettingsPageGroup.system.pages, [.displays, .features, .configurationFile])
        XCTAssertEqual([SettingsPage.general] + SettingsPageGroup.allCases.flatMap(\.pages), SettingsPage.allCases,
                       "the sidebar lists every page once, in order")
    }

    func testEveryPageHasAnExplanationForItsHeader() {
        for page in SettingsPage.allCases {
            XCTAssertGreaterThan(String(localized: page.explanation).count, 40, page.title)
            render(Form { SettingsPageHeader(page: page) })
        }
    }

    func testPagesAndSectionsShownOnTheirOwn() {
        for page in [AnyView(Form { BorderSections() }), AnyView(Form { RulesSections(navigation: SettingsNavigation()) }), AnyView(ShortcutsPage()),
                     AnyView(MenuBarPage(navigation: SettingsNavigation())), AnyView(AppsPage(navigation: SettingsNavigation())),
                     AnyView(BordersPage(navigation: SettingsNavigation())), AnyView(CommandLinePage(navigation: SettingsNavigation())),
                     AnyView(DisplaysPage(navigation: SettingsNavigation())), AnyView(ConfigurationFilePage(navigation: SettingsNavigation()))] {
            XCTAssertGreaterThan(render(page).fittingSize.height, 0)
        }
        render(Form {
            ShortcutField(combos: [KeyCombo.parse("ctrl+f1")!, KeyCombo.parse("alt+left")!], isRecording: false, toggle: {})
            ShortcutField(combos: [], isRecording: true, toggle: {})
            ShortcutField(combos: [], isRecording: false, toggle: {})
        })
        var binding = ShortcutBinding(combo: KeyCombo.parse("ctrl+alt+s")!, action: .shell("~/bin/shot.sh"), line: 1, key: "ctrl+alt+s")
        binding.apps = ["Safari"]
        binding.passesKey = true
        let catalog = AppCatalog(urls: [:])
        render(Form {
            ShortcutBindingRow(binding: binding, table: "shortcuts", recorder: ShortcutRecording(), catalog: catalog, willRecord: {})
            ShortcutModesSection(recorder: ShortcutRecording(), catalog: catalog, willRecord: {})
            ShortcutAppsSection(catalog: catalog)
        })
        render(ShortcutActionEditor(kind: .list) { _ in })
        render(Form {
            SettingRow(title: "Changed", explanation: "With a reset", reset: SettingReset(key: "tiling.inner_gap", action: {})) { Text("value") }
            SettingToggle(title: "Default", isOn: .constant(true))
            SettingStepper(title: "Steps", explanation: nil, value: .constant(3), range: 1...5, step: 1, unit: .count)
            SettingStepper(title: "Radius", explanation: nil, value: .constant(16.0), range: 0...40, step: 1, unit: .points, isAutomatic: true)
            ReleaseSlider(value: 0.5, range: 0.1...0.9, step: 0.05, unit: .percent, commit: { _ in })
        })
    }

    func testDisplaysSectionWithTwoDisplays() {
        let displays = [
            DisplayFacts(name: "Superwide 57", kind: .external, uuid: "D1", usableSize: CGSize(width: 7680, height: 2129),
                         pixelWidth: 7680, scale: 1, diagonal: 57),
            DisplayFacts(name: "Sidecar Display (AirPlay)", kind: .sidecar, uuid: "D2", usableSize: CGSize(width: 1210, height: 756),
                         pixelWidth: 2420, scale: 2, diagonal: nil),
        ]
        XCTAssertGreaterThan(render(Form { DisplaysSection(readDisplays: { displays }) }).fittingSize.height, 0)
    }

    /// The note about an external main display beside a built-in one makes the section taller
    func testDisplaysSectionNotesAnExternalMainDisplayOnALaptop() {
        let builtin = DisplayFacts(name: "Built-in Retina Display", kind: .builtin, uuid: "B", usableSize: CGSize(width: 1512, height: 945),
                                   pixelWidth: 3024, scale: 2, diagonal: 14)
        let external = DisplayFacts(name: "DELL U2723QE", kind: .external, uuid: "E", usableSize: CGSize(width: 2560, height: 1415),
                                    pixelWidth: 2560, scale: 1, diagonal: 27)
        let noted = render(Form { DisplaysSection(readDisplays: { [external, builtin] }) }).fittingSize.height
        let plain = render(Form { DisplaysSection(readDisplays: { [builtin, external] }) }).fittingSize.height
        XCTAssertGreaterThan(noted, plain)
    }

    func testUnusedSpaceEntriesRender() {
        let host = render(Form { UnusedSpaceEntriesList(entries: [SpaceEntry(id: "X", name: "Old", layout: .off), SpaceEntry(id: "Y")], remove: { _ in }) })
        XCTAssertGreaterThan(host.fittingSize.height, 0)
    }

    func testTheRuleChoiceAndEditorRender() {
        render(Form { AppChoiceField(title: "App", name: .constant("Finder"), titlePattern: .constant(""), catalog: AppCatalog(urls: [:])) })
        render(Form { AppChoiceField(title: "App", name: .constant(""), titlePattern: .constant(""), catalog: AppCatalog(urls: [:])) })
        render(Form { RulesSections(navigation: SettingsNavigation()) })
        var rule = WindowRule(line: 1)
        rule.app = "Finder"
        rule.space = .index(2)
        render(RuleEditSheet(rule: rule, statuses: [.alwaysOnTop: .unavailable(code: .missingFrontProcess)], catalog: AppCatalog(urls: [:]), save: { _ in }, cancel: {}))
        let spaces = [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: true),
                      Space(id: 2, index: 2, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false)]
        render(RuleEditSheet(rule: rule, statuses: [:], catalog: AppCatalog(urls: [:]), spaces: spaces, save: { _ in }, cancel: {}))
        var absent = rule
        absent.space = .name("Work")
        render(RuleEditSheet(rule: absent, statuses: [:], catalog: AppCatalog(urls: [:]), spaces: spaces, save: { _ in }, cancel: {}))
        var docked = WindowRule(line: 1)
        docked.app = "iPhone Mirroring"
        docked.dock = .right
        render(RuleEditSheet(rule: docked, statuses: [:], catalog: AppCatalog(urls: [:]), save: { _ in }, cancel: {}))
        XCTAssertEqual(RuleText(rule: docked).explanation, "docked to the right edge")
    }

    /// The docked zone with its strip width (only with "always")
    func testLayoutPageWithTheDockedZoneAlways() async throws {
        let configuration = try configuration("""
            [tiling]
            dock_zone = "always"
            dock_size = 400
            """)
        let store = await spaceStore()
        let layout = LayoutPage(configuration: configuration, store: store, navigation: SettingsNavigation())
        XCTAssertGreaterThan(render(layout).fittingSize.height, 0)
        XCTAssertEqual(SettingsAnchor.dockedZone.page, .layout)
    }

    /// The scroll options with a swipe and a key for the wheel, and the preview of a row wider than the screen
    func testLayoutPageWithTheScrollOptions() async throws {
        let configuration = try configuration("""
            [tiling]
            layout = "scroll"
            scroll_widths = [0.5, 1]
            scroll_reveal = "center"
            scroll_swipe_fingers = 3
            scroll_modifier = "option"
            """)
        let store = await spaceStore()
        let layout = LayoutPage(configuration: configuration, store: store, navigation: SettingsNavigation())
        XCTAssertGreaterThan(render(layout).fittingSize.height, 0)
        XCTAssertEqual(SettingsAnchor.scrollOptions.page, .layout)
        let row = LayoutPreview.frames(.scroll, windowCount: 3, settings: configuration.config.layoutSettings)
        XCTAssertGreaterThan(row.last?.maxX ?? 0, LayoutPreview.screen.maxX, "the row goes on past the right edge")
        XCTAssertEqual(RatioStepsField.parse("50, 100", percents: 10...100), [0.5, 1])
        XCTAssertNil(RatioStepsField.parse("50, 100"), "a split step stays below 90")
    }

    /// The control bar's own page, after Layout, with its three sections
    func testControlBarPageWithEverySetting() throws {
        let configuration = try configuration("""
            [control_bar]
            show = "always"
            edge = "bottom"
            sections = ["actions", "layout"]
            actions = ["balance"]
            """)
        let page = ControlBarPage(configuration: configuration, navigation: SettingsNavigation())
        XCTAssertGreaterThan(render(page).fittingSize.height, 0)
        XCTAssertEqual(SettingsPage.controlBar.group, .appearance, "beside the menu bar: both are about the look")
        for anchor in [SettingsAnchor.controlBar, .controlBarSections, .controlBarActions] {
            XCTAssertEqual(anchor.page, .controlBar)
        }
    }

    func testThePreviewScreenKeepsTheWindowsBesideADockedBarAndUnderAFloatingOne() throws {
        let settings = LayoutSettings()
        for edge in ScreenEdge.allCases {
            let docked = ControlBarConfig(show: .docked, edge: edge)
            let bar = try XCTUnwrap(ControlBarPreview.model(config: docked, borders: BorderConfig(), area: ControlBarScreenPreview.screen,
                                                            outerGap: settings.outerGap)).frame
            let windows = ControlBarScreenPreview.windowFrames(config: docked, settings: settings)
            XCTAssertEqual(windows.count, 3)
            for window in windows {
                XCTAssertFalse(window.intersects(bar), "\(edge): a docked bar covers no window")
            }
            let floating = ControlBarConfig(show: .always, edge: edge)
            XCTAssertEqual(ControlBarScreenPreview.windowFrames(config: floating, settings: settings),
                           ControlBarScreenPreview.windowFrames(config: ControlBarConfig(show: .off), settings: settings),
                           "\(edge): a floating bar keeps no room")
        }
    }

    func testThePreviewIsTheBarsOwnModelSoItFollowsTheGrouping() throws {
        var config = ControlBarConfig(show: .always)
        config.iconGrouping = .perApp
        let model = try XCTUnwrap(ControlBarPreview.model(config: config, borders: BorderConfig(), area: ControlBarScreenPreview.screen,
                                                          outerGap: .zero))
        XCTAssertTrue(model.sections.contains { $0.kind == .windows }, "the example windows come through the bar's model")
        XCTAssertTrue(model.sections.contains { $0.kind == .floating } == config.placedSections.contains { $0.0 == .floating })
    }
}

@MainActor
final class AppCatalogTests: XCTestCase {

    func testCatalogUsesTheNameTheRunningAppReports() {
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        XCTAssertEqual(AppCatalog.name(ofAppAt: finder), "Finder")
        XCTAssertNil(AppCatalog.name(ofAppAt: URL(fileURLWithPath: "/nonexistent/Nothing.app")))
    }

    func testSliderCommitsValuesOnTheStepGrid() {
        XCTAssertEqual(ReleaseSlider.rounded(0.55000000001, step: 0.05), 0.55)
        XCTAssertEqual(ReleaseSlider.rounded(0.2999999, step: 0.05), 0.3)
        XCTAssertEqual(ReleaseSlider.rounded(207, step: 10), 210)
    }

    func testATypedNumberStaysInItsRangeAndPlaces() {
        XCTAssertEqual(NumberField.places(of: 0.25), 2)
        XCTAssertEqual(NumberField.places(of: 0.05 * 100), 0, "a share in steps of 5 % is typed without places")
        XCTAssertEqual(NumberField.places(of: 10), 0)
        XCTAssertEqual(NumberField.clamped(0.6, to: 0.1...0.9, places: 2), 0.6)
        XCTAssertEqual(NumberField.clamped(250, to: 0...100, places: 0), 100, "too large: the upper end")
        XCTAssertEqual(NumberField.clamped(-3, to: 0...100, places: 0), 0)
        XCTAssertEqual(NumberField.clamped(1.234, to: 0.25...10, places: 2), 1.23)
    }
}

@MainActor
final class SettingResetTests: XCTestCase {

    private func makeStore() -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        store.start()
        addTeardownBlock { store.stop() }
        return store
    }

    func testResetRemovesTheKeyAndTheDefaultApplies() throws {
        let store = makeStore()
        store.setValue(.double(20), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.innerGap, 20)

        let reset = store.reset("inner_gap", inTable: "tiling", value: store.config.innerGap, default: AppConfig().innerGap)
        XCTAssertEqual(reset.key, "tiling.inner_gap")
        try XCTUnwrap(reset.action)()
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertFalse(text.split(separator: "\n").contains { $0.hasPrefix("inner_gap") }, "the key is gone from the file")
        XCTAssertEqual(store.config.innerGap, AppConfig().innerGap)
    }

    func testNoResetWhileTheValueIsTheDefault() {
        let store = makeStore()
        XCTAssertNil(store.reset("inner_gap", inTable: "tiling", value: store.config.innerGap, default: AppConfig().innerGap).action)
    }

    private let laptop = DisplayFacts(name: "Built-in Retina Display", kind: .builtin, uuid: "B", usableSize: CGSize(width: 1512, height: 945),
                                      pixelWidth: 3024, scale: 2, diagonal: 14)
    private let external = DisplayFacts(name: "Monitor 27", kind: .external, uuid: "S", usableSize: CGSize(width: 3840, height: 2113),
                                        pixelWidth: 3840, scale: 1, diagonal: 49)

    /// A store with the given file, Settings editing the given display or all displays
    private func storeEditing(_ display: DisplayFacts?, file: String = "[tiling]\ninner_gap = 8\n") -> ConfigStore {
        let store = makeStore()
        store.edit { _ in file }
        store.settingsDisplay = display.map { ConfigStore.SettingsDisplay(display: $0, setup: [external, laptop]) }
        return store
    }

    func testAValueChangedForOneDisplayGoesIntoItsOwnProfile() throws {
        let store = storeEditing(laptop)
        XCTAssertEqual(store.editedDisplaySets("tiling.inner_gap"), false, "the display takes the value of all displays")

        store.setValue(.double(4), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.innerGap, 8, "the value of all displays stays")
        XCTAssertEqual(store.settingsConfig.innerGap, 4)
        let profile = try XCTUnwrap(store.ownProfile(of: laptop))
        XCTAssertEqual(profile.condition, DisplayCondition(display: laptop.name))
        XCTAssertEqual(store.editedDisplaySets("tiling.inner_gap"), true)

        store.setValue(.double(6), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.displayProfiles.count, 1, "the second change goes into the same profile")
        XCTAssertEqual(store.settingsConfig.innerGap, 6)
    }

    func testTakingBackADisplaysOwnValueShowsTheValueOfAllDisplays() throws {
        let store = storeEditing(laptop)
        store.setValue(.double(4), forKey: "inner_gap", inTable: "tiling")
        let reset = store.reset("inner_gap", inTable: "tiling", value: store.settingsConfig.innerGap, default: 0)
        try XCTUnwrap(reset.action)()
        XCTAssertEqual(store.settingsConfig.innerGap, 8)
        XCTAssertEqual(store.editedDisplaySets("tiling.inner_gap"), false)
        XCTAssertNil(store.reset("inner_gap", inTable: "tiling", value: 8.0, default: 0).action, "nothing left to take back")
    }

    func testOtherDisplaysAndTheFileKeepTheirValues() throws {
        let store = storeEditing(laptop)
        store.setValue(.double(4), forKey: "inner_gap", inTable: "tiling")
        store.settingsDisplay = ConfigStore.SettingsDisplay(display: external, setup: [external, laptop])
        XCTAssertEqual(store.settingsConfig.innerGap, 8)
        store.settingsDisplay = nil
        XCTAssertNil(store.editedDisplaySets("tiling.inner_gap"))
        store.setValue(.double(10), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.config.innerGap, 10, "all displays write the file")
    }

    func testTwoProfilesOfTheSameDisplayAreBothItsOwnValues() throws {
        let file = "[tiling]\ninner_gap = 8\n\n[[display_profile]]\nname = \"A\"\nwhen.display = \"\(laptop.name)\"\ntiling.inner_gap = 2\n\n"
            + "[[display_profile]]\nname = \"B\"\nwhen.display = \"\(laptop.name)\"\ntiling.outer_gap = 3\n"
        let store = storeEditing(laptop, file: file)
        XCTAssertEqual(store.editedDisplaySets("tiling.inner_gap"), true)
        store.removeValue(forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.settingsConfig.innerGap, 8, "the value goes from the first profile too")
        XCTAssertEqual(store.editedDisplaySets("tiling.outer_gap"), true, "the other profile keeps its value")
    }

    func testADisplayNotConnectedWithValuesOfItsOwnCanBeEdited() throws {
        let file = "[tiling]\ninner_gap = 8\n\n[[display_profile]]\nname = \"MacBook\"\nwhen.display = \"Built-in Retina Display\"\ntiling.inner_gap = 2\n"
        let store = storeEditing(nil, file: file)
        let absent = try XCTUnwrap(store.absentDisplays(besides: [external]).first)
        XCTAssertEqual(absent.name, "Built-in Retina Display")
        XCTAssertTrue(store.absentDisplays(besides: [external, laptop]).isEmpty, "a connected display is not offered twice")

        store.settingsDisplay = ConfigStore.SettingsDisplay(display: absent, setup: [external, absent])
        XCTAssertEqual(store.settingsConfig.innerGap, 2)
        store.setValue(.double(5), forKey: "inner_gap", inTable: "tiling")
        XCTAssertEqual(store.settingsConfig.innerGap, 5)
        XCTAssertEqual(store.config.displayProfiles.count, 1, "the value goes into its profile")
    }

    func testAValueNoDisplayCanHaveOnItsOwnIsWrittenToTheFile() throws {
        let store = storeEditing(laptop)
        XCTAssertNil(store.editedDisplaySets("keyboard.shortcut_hints"))
        store.setValue(.bool(false), forKey: "apply_rules_at_launch")
        XCTAssertTrue(store.config.displayProfiles.isEmpty)
    }
}

/// A backend that only reports a fixed snapshot
private final class SnapshotManager: TilingManagerProtocol {
    let snapshot: SpaceSnapshot
    init(snapshot: SpaceSnapshot) { self.snapshot = snapshot }

    var name: String { "snapshot" }
    var isAvailable: Bool { true }
    func querySnapshot() async throws -> SpaceSnapshot { snapshot }
    func switchToSpace(index: Int) async throws {}
    func focusWindow(id: Int) async throws {}
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
}

@MainActor
final class SettingsPageMapTests: XCTestCase {

    /// Keys of the configuration schema, written as in docs/configuration.md
    private var schemaKeys: Set<String> {
        var keys = Set<String>()
        for (name, names) in AppConfig.schema {
            if names.isEmpty { keys.insert("\(name).*") } else {
                for key in names { keys.insert(name.isEmpty ? key : "\(name).\(key)") }
            }
        }
        return keys
    }

    func testEveryOptionHasExactlyOneSection() {
        let mapped = SettingsAnchor.keys.values.flatMap { $0 }
        let counts = Dictionary(mapped.map { ($0, 1) }, uniquingKeysWith: +)
        XCTAssertEqual(counts.filter { $0.value > 1 }.keys.sorted(), [], "an option in two sections")
        XCTAssertEqual(schemaKeys.subtracting(mapped).subtracting(SettingsAnchor.fileOnlyKeys).sorted(), [],
                       "an option of the file that Settings does not offer")
        XCTAssertEqual(Set(mapped).subtracting(schemaKeys).sorted(), [], "a mapped key that the file does not know")
    }

    func testAProblemOpensTheSectionThatEditsItsKey() {
        let text = "apply_rules_at_launch = 1\n\n[borders]\nwidth = oops\n\n[tiling]\nmain_count = 99\n\n[[space]]\nid = \"A\"\nlayout = \"tiles\"\n[shortcuts]\n\"ctrl+x\" = \"nothing\"\n"
        func anchor(line: Int) -> SettingsAnchor { .editing(key: ConfigWriter.qualifiedKey(atLine: line, of: text)) }
        XCTAssertEqual(anchor(line: 1), .rules)
        XCTAssertEqual(anchor(line: 4), .borders)
        XCTAssertEqual(anchor(line: 7), .mainOptions)
        XCTAssertEqual(anchor(line: 11), .spaces)
        XCTAssertEqual(anchor(line: 13), .shortcuts)
        XCTAssertEqual(SettingsAnchor.mainOptions.page, .layout)
        XCTAssertEqual(SettingsAnchor.editing(key: "rule"), .rules, "everything per app is a rule on Apps")
    }

    func testMenuEntriesOpenWhatNeedsTheUser() {
        XCTAssertTrue(SettingsAnchor.attention(problems: 0, unavailableFeatures: 0).isEmpty, "nothing to show")
        let entries = SettingsAnchor.attention(problems: 2, unavailableFeatures: 1)
        XCTAssertEqual(entries.map(\.anchor), [.problems, .features])
        XCTAssertEqual(entries.map(\.title), ["2 problems in the configuration file…", "1 feature not available…"])
        XCTAssertEqual(SettingsAnchor.problems.page, .configurationFile)
        XCTAssertEqual(SettingsAnchor.features.page, .features)
    }

    func testOpeningASectionShowsItsPage() {
        let navigation = SettingsNavigation()
        navigation.open(.performance)
        XCTAssertEqual(navigation.page, .features)
        XCTAssertEqual(navigation.anchor, .performance)
    }
}

@MainActor
final class SettingsNavigationTests: XCTestCase {

    func testBackAndForwardStepThroughThePagesSeen() {
        let navigation = SettingsNavigation()
        navigation.page = .menuBar
        navigation.page = .apps
        navigation.goBack()
        XCTAssertEqual(navigation.page, .menuBar)
        navigation.goBack()
        XCTAssertEqual(navigation.page, .general)
        navigation.goForward()
        XCTAssertEqual(navigation.page, .menuBar)
        navigation.page = .displays
        XCTAssertTrue(navigation.forwardLocations.isEmpty, "a new page ends the way forward")
    }

    func testASectionOpensItsPage() {
        let navigation = SettingsNavigation()
        navigation.open(.problems)
        XCTAssertEqual(navigation.page, .configurationFile)
        XCTAssertEqual(navigation.anchor, .problems)
        navigation.open(SettingsAnchor.commandLine)
        XCTAssertEqual(navigation.page, .commandLine)
        navigation.open(SettingsAnchor.borders)
        XCTAssertEqual(navigation.page, .borders, "the borders left Windows for a page of their own")
        navigation.goBack()
        XCTAssertEqual(navigation.page, .commandLine)
    }

    /// The bluest pixel of a page icon drawn in the given appearance with the given icon style
    private func bluestPixel(of page: SettingsPage, scheme: ColorScheme, theme: String) throws -> (red: Double, green: Double, blue: Double) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TilingBudTests-\(UUID().uuidString)"))
        defaults.set(theme, forKey: SettingsIconStyle.themeKey)
        let renderer = ImageRenderer(content: SettingsIcon(page: page, size: 48)
            .environment(\.colorScheme, scheme)
            .defaultAppStorage(defaults))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        var best = (red: 0.0, green: 0.0, blue: 0.0)
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let (r, g, b) = (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
                if b - max(r, g) > best.blue - max(best.red, best.green) { best = (r, g, b) }
            }
        }
        return best
    }

    func testTheSymbolOnADarkTileIsAsLightInLightModeAsInDarkMode() throws {
        let light = try bluestPixel(of: .layout, scheme: .light, theme: "RegularDark")
        let dark = try bluestPixel(of: .layout, scheme: .dark, theme: "RegularDark")
        XCTAssertEqual(light.green, dark.green, accuracy: 0.03, "the dark appearance's blue in light mode too")
        XCTAssertEqual(light.blue, dark.blue, accuracy: 0.03)
    }

    func testTheIconStyleFollowsTheUsersChoice() {
        XCTAssertEqual(SettingsIconStyle.current(darkMode: true, theme: "Regular"), .standard)
        XCTAssertEqual(SettingsIconStyle.current(darkMode: false, theme: "RegularDark"), .dark)
        XCTAssertEqual(SettingsIconStyle.current(darkMode: false, theme: "RegularAutomatic"), .standard)
        XCTAssertEqual(SettingsIconStyle.current(darkMode: true, theme: "RegularAutomatic"), .dark)
    }
}

final class SidebarIssueTests: XCTestCase {

    func testOneRowPerIssueErrorsFirstEachLeadingToItsDetails() {
        XCTAssertTrue(SidebarIssue.issues(missingRequired: [], fileProblems: 0, skhdTaken: 0, notArriving: 0).isEmpty, "nothing to do, no rows")
        let issues = SidebarIssue.issues(missingRequired: ["Accessibility"], fileProblems: 2, skhdTaken: 3, notArriving: 2)
        XCTAssertEqual(issues.map(\.level), [.error, .warning, .warning, .warning], "only a missing permission is an error")
        XCTAssertEqual(issues.map(\.anchor), [.permissions, .problems, .keyboardReaders, .shortcuts])
        XCTAssertEqual(issues.first?.title, "Accessibility is required")
        XCTAssertEqual(issues[2].title, "skhd takes 3 shortcuts", "leads to the programs reading the keyboard first")
        XCTAssertEqual(issues.last?.title, "2 shortcuts do not reach TilingBud", "leads to the shortcuts")
    }

    func testTheFeaturesAreSummedUpWithTheMissingOnesUnderThem() {
        XCTAssertEqual(FeatureSummary(available: 10, total: 10).title, "All features available")
        XCTAssertNil(FeatureSummary(available: 10, total: 10).detail)
        let summary = FeatureSummary(available: 8, total: 10, unavailable: ["Space creation and removal", "Window borders"])
        XCTAssertEqual(summary.title, "8 of 10 features available")
        XCTAssertEqual(summary.detail, "Space creation and removal not available\nWindow borders not available")
    }
}

@MainActor
final class MenuBarAppLifetimeTests: XCTestCase {

    func testClosingTheSettingsWindowDoesNotQuitTheApp() {
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
}

@MainActor
final class SettingsSearchTests: XCTestCase {

    func testASearchFindsPagesAndSectionsByTheirRows() {
        XCTAssertEqual(SettingsSearch.results(for: "").count, 0)
        let gaps = SettingsSearch.results(for: "inner gaps")
        XCTAssertEqual(gaps.first?.anchor, .gaps, "a row's title finds its section")
        XCTAssertEqual(gaps.first?.path, "Layout & Tiling")
        XCTAssertEqual(SettingsSearch.results(for: "inner_gap").first?.anchor, .gaps, "the file's key finds it too")
        let file = SettingsSearch.results(for: "configuration file")
        XCTAssertEqual(file.first?.page, .configurationFile, "the page before its section")
        XCTAssertNil(file.first?.anchor)
        XCTAssertTrue(SettingsSearch.results(for: "no border").contains { $0.page == .apps })
        XCTAssertEqual(SettingsSearch.results(for: "Apps").first?.page, .apps, "pages first")
        XCTAssertEqual(SettingsSearch.results(for: "untile").first?.anchor, .floatToggle, "the word other tiling managers use")
    }

    func testEverySectionHasATitle() {
        for anchor in SettingsAnchor.allCases { XCTAssertFalse(anchor.title.isEmpty, anchor.rawValue) }
    }
}

final class AppPickerMatchTests: XCTestCase {
    private let catalog = AppCatalog(urls: ["Telegram": URL(fileURLWithPath: "/a"), "TextEdit": URL(fileURLWithPath: "/b"),
                                            "Mail": URL(fileURLWithPath: "/c"), "Code": URL(fileURLWithPath: "/d")],
                                     running: ["Telegram", "Code"],
                                     windowTitles: ["Code": ["main.swift — my-app", "index.html — website"]])

    func testRunningAppsComeFirstWithTheirWindowsAndTheChosenOnesAreLeftOut() {
        let all = catalog.matches("", excluding: ["telegram"])
        XCTAssertEqual(all.running, [.init(name: "Code", windows: ["main.swift — my-app", "index.html — website"])])
        XCTAssertEqual(all.installed, ["Mail", "TextEdit"])
        XCTAssertNil(all.typed, "nothing typed")
    }

    func testTypingFindsAppsAndWindowTitlesAndOffersTheTextAsAName() {
        let byTitle = catalog.matches("website", excluding: [])
        XCTAssertEqual(byTitle.running, [.init(name: "Code", windows: ["index.html — website"])], "only the window with the text")
        XCTAssertEqual(byTitle.installed, [])
        let byName = catalog.matches("te", excluding: [])
        XCTAssertEqual(byName.running.map(\.name), ["Code", "Telegram"], "Code by its window \"website\"")
        XCTAssertEqual(byName.installed, ["TextEdit"])
        XCTAssertEqual(byName.typed, "te")
        XCTAssertNil(catalog.matches("mail", excluding: []).typed, "an app has that name")
    }

    func testTheDistinguishingPartIsTheLastThatIsNotTheAppsName() {
        XCTAssertEqual(SpaceOpeningRules.distinguishingPart(of: "main.swift — my-app — Visual Studio Code", app: "Code"), "my-app")
        XCTAssertEqual(SpaceOpeningRules.distinguishingPart(of: "Inbox - work@example.com | Outlook", app: "Microsoft Outlook"), "work@example.com")
        XCTAssertEqual(SpaceOpeningRules.distinguishingPart(of: "Inbox", app: "Mail"), "Inbox")
        XCTAssertNil(SpaceOpeningRules.distinguishingPart(of: "Mail", app: "Mail"))
    }
}
