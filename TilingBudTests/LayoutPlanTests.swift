// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutPlanTests.swift
//  TilingBudTests
//
//  Tests for saved layouts: plans from live arrangements in each mode, the variant for a display, matching windows to
//  places, and the JSON file format.
//

import XCTest
@testable import TilingBud

final class LayoutPlanTests: XCTestCase {

    /// Updating a layout while an editor shows its welcome page keeps the project the place had (the update had
    /// emptied the folder and file of a VS Code place)
    func testUpdatingKeepsTheDetailsAWindowDoesNotShowNow() {
        let code = "com.microsoft.VSCode"
        let earlier = [PlaceMatch(app: "Code", bundle: code, project: "~/code/acme"),
                       PlaceMatch(app: "Code", bundle: code, file: "~/code/widgets/main.go", project: "~/code/widgets"),
                       PlaceMatch(app: "Google Chrome", url: "https://example.com")]
        let now = [PlaceMatch(app: "Code", bundle: code, file: "~/code/widgets/main.go", project: "~/code/widgets"),
                   PlaceMatch(app: "Code", bundle: code),
                   PlaceMatch(app: "iTerm2"),
                   PlaceMatch(app: "Google Chrome", url: "https://example.com/other")]
        let kept = PlaceMatching.keepingDetails(now, from: earlier)
        XCTAssertEqual(kept[0], now[0], "a document read now stays")
        XCTAssertEqual(kept[1].project, "~/code/acme", "the empty place takes the project the other place does not already have")
        XCTAssertEqual(kept[2], now[2])
        XCTAssertEqual(kept[3].url, "https://example.com/other", "a link read now is not replaced")
    }

    /// The layout menu shows each mode with the space's windows as that mode would arrange them
    func testThePreviewOfAModeArrangesThePlacesAsTheModeWould() {
        let places = ["iTerm2", "Safari", "Code"].map { PlaceMatch(app: $0) }
        XCTAssertEqual(LayoutPlan.preview(of: places, in: .bsp).tree,
                       .split(axis: .horizontal, ratio: 0.5, first: .place(places[0]),
                              second: .split(axis: .vertical, ratio: 0.5, first: .place(places[1]), second: .place(places[2]))),
                       "each new place splits the last one, turning the split")
        XCTAssertEqual(LayoutPlan.preview(of: places, in: .main), LayoutPlan(mode: .main, places: places, mainRatio: 0.5, mainCount: 1))
        XCTAssertEqual(LayoutPlan.preview(of: places, in: .stacked).orderedPlaces, places)
        XCTAssertNil(LayoutPlan.preview(of: [], in: .bsp).tree)
    }


    func testRulesThatSendAnAppOfTheLayoutElsewhereAreFound() {
        let layout = SavedLayout(variants: [.init(plan: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Reminders"), PlaceMatch(app: "Finder")]))])
        var away = WindowRule(line: 287)
        away.app = "Reminders"
        away.space = .name("Bosch")
        var floats = WindowRule(line: 12)
        floats.app = "Finder"
        floats.floating = true
        var other = WindowRule(line: 40)
        other.app = "Mail"
        other.space = .index(3)
        let found = layout.rulesSendingAway([away, floats, other])
        XCTAssertEqual(found.map(\.rule.line), [287], "only a rule with a space for an app of the layout")
        XCTAssertEqual(found.first?.app, "Reminders")
    }

    func testAPlaceKeepsTheDocumentOrTheLinkAWindowShows() {
        let code = PlaceMatch(app: "Code").showing("file://\(NSHomeDirectory())/code/demo/notes.md")
        XCTAssertEqual(code.file, "~/code/demo/notes.md")
        XCTAssertTrue(code.opensDocument)
        XCTAssertEqual(PlaceMatch(app: "Google Chrome").showing("https://example.com/board").url, "https://example.com/board")
        XCTAssertEqual(PlaceMatch(app: "Notes").showing("not a link"), PlaceMatch(app: "Notes"))
        XCTAssertEqual(PlaceMatch(app: "iTerm", file: "~/code/demo", arguments: ["-v"]).opening,
                       AppOpening(app: "iTerm", file: "~/code/demo", arguments: ["-v"]))
    }

    func testTheChoicesAndHowPlacesOpenSurviveTheFile() throws {
        let layout = SavedLayout(variants: [.init(plan: LayoutPlan(mode: .bsp, tree: .split(
            axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Code", title: "demo", file: "~/code/demo")),
            second: .place(PlaceMatch(app: "Google Chrome", url: "https://example.com", arguments: ["--incognito"])))))],
            opensApps: true, floatsOthers: true, opensAtLaunch: true)
        let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(decoded, layout)
        let plain = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"variants": [{"mode": "main", "places": [{"app": "Mail"}]}]}"#.utf8))
        XCTAssertFalse(plain.opensApps, "a file that does not say so opens nothing")
        XCTAssertFalse(plain.floatsOthers)
        XCTAssertFalse(plain.opensAtLaunch)
        XCTAssertEqual(layout.plan(for: DisplayFacts(name: "X", kind: .external, uuid: "X", usableSize: CGSize(width: 1600, height: 1000),
                                                     pixelWidth: 1600, scale: 1, diagonal: nil), in: [])?.floatsOthers, true)
    }

    func testAPlaceIsReplacedAtItsPositionInReadingOrder() {
        var plan = LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Mail")),
                                                       second: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Calendar")),
                                                                      second: .place(PlaceMatch(app: "Notes")))))
        plan.replacePlace(at: 2, with: PlaceMatch(app: "Notes", title: "^Ideas"))
        XCTAssertEqual(plan.orderedPlaces.map(\.title), [nil, nil, "^Ideas"])
        var main = LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail")])
        main.replacePlace(at: 0, with: PlaceMatch(app: "Mail", url: "message:"))
        XCTAssertEqual(main.places.first?.url, "message:")
    }


    private let apps = [1: "Mail", 2: "Calendar", 3: "Notes"]
    private func describe(_ id: Int) -> PlaceMatch? { apps[id].map { PlaceMatch(app: $0) } }

    // MARK: Plans from live arrangements

    func testABspPlanKeepsTheSplitsAndRatiosWithTheAppsInTheirPlaces() {
        let live = LayoutNode.split(axis: .horizontal, ratio: 0.6, first: .window(1),
                                    second: .split(axis: .vertical, ratio: 0.5, first: .window(2), second: .window(3)))
        let plan = LayoutPlan(mode: .bsp, tree: live, order: [], mainRatio: nil, mainCount: nil, describe: describe)
        XCTAssertEqual(plan.tree, .split(axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
                                         second: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Calendar")),
                                                        second: .place(PlaceMatch(app: "Notes")))))
        XCTAssertEqual(plan.orderedPlaces.map(\.app), ["Mail", "Calendar", "Notes"])
    }

    func testAWindowWithoutDescriptionLeavesThePlanWithItsSplit() {
        let live = LayoutNode.split(axis: .horizontal, ratio: 0.6, first: .window(1),
                                    second: .split(axis: .vertical, ratio: 0.5, first: .window(9), second: .window(3)))
        let plan = LayoutPlan(mode: .bsp, tree: live, order: [], mainRatio: nil, mainCount: nil, describe: describe)
        XCTAssertEqual(plan.tree, .split(axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
                                         second: .place(PlaceMatch(app: "Notes"))))
    }

    func testMainAndStackedPlansKeepTheOrder() {
        let main = LayoutPlan(mode: .main, tree: nil, order: [3, 1, 2], mainRatio: 0.6, mainCount: 1, describe: describe)
        XCTAssertEqual(main.places.map(\.app), ["Notes", "Mail", "Calendar"])
        XCTAssertEqual(main.mainRatio, 0.6)
        XCTAssertEqual(main.mainCount, 1)
        let stacked = LayoutPlan(mode: .stacked, tree: nil, order: [2, 1], mainRatio: 0.6, mainCount: 1, describe: describe)
        XCTAssertEqual(stacked.orderedPlaces.map(\.app), ["Calendar", "Mail"])
        XCTAssertNil(stacked.mainRatio, "only main has a main area")
    }

    func testAScrollPlanKeepsItsColumnsAndWidthsAndSurvivesTheFile() throws {
        let row = ScrollLayout(columns: [.init(windows: [1, 2], width: 0.5), .init(windows: [9], width: 0.8), .init(windows: [3], width: 1)])
        let plan = LayoutPlan(mode: .scroll, tree: nil, order: [], row: row, mainRatio: nil, mainCount: nil, describe: describe)
        XCTAssertEqual(plan.places.map(\.app), ["Mail", "Calendar", "Notes"])
        XCTAssertEqual(plan.columns, [PlanColumn(count: 2, width: 0.5), PlanColumn(count: 1, width: 1)],
                       "a window without description leaves the plan with its column")
        let saved = SavedLayout(variants: [.init(plan: plan)])
        XCTAssertEqual(try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(saved)), saved)
        let mismatched = LayoutPlan(mode: .scroll, places: plan.places, columns: [PlanColumn(count: 5, width: 0.5)])
        XCTAssertEqual(mismatched.placeColumns.map(\.width), [0.5, 0.5, 0.5], "columns that do not add up: one per place")
    }

    // MARK: Variants

    private let laptop = DisplayFacts(name: "Built-in Retina Display", kind: .builtin, uuid: "B",
                                      usableSize: CGSize(width: 1512, height: 945), pixelWidth: 3024, scale: 2, diagonal: 14)
    private let wide = DisplayFacts(name: "Superwide 57", kind: .external, uuid: "O",
                                    usableSize: CGSize(width: 7680, height: 2113), pixelWidth: 7680, scale: 1, diagonal: 57)

    private func layout(_ variants: [([String: TOMLValue], LayoutMode)]) -> SavedLayout {
        SavedLayout(variants: variants.map { SavedLayout.Variant(when: $0.0, plan: LayoutPlan(mode: $0.1)) })
    }

    func testTheFirstVariantWhoseConditionHoldsIsUsed() {
        let saved = layout([(["shape": .string("superwide")], .bsp), (["builtin": .bool(true)], .main), ([:], .stacked)])
        XCTAssertEqual(saved.plan(for: wide, in: [wide])?.mode, .bsp)
        XCTAssertEqual(saved.plan(for: laptop, in: [laptop])?.mode, .main)
        let ipad = DisplayFacts(name: "iPad", kind: .sidecar, uuid: "I", usableSize: CGSize(width: 1180, height: 820),
                                pixelWidth: 2360, scale: 2, diagonal: 11)
        XCTAssertEqual(saved.plan(for: ipad, in: [ipad])?.mode, .stacked, "the variant without condition holds everywhere")
    }

    func testOrderDecidesAndNoMatchGivesNoPlan() {
        XCTAssertEqual(layout([([:], .stacked), (["builtin": .bool(true)], .main)]).plan(for: laptop, in: [laptop])?.mode, .stacked,
                       "a fallback in front wins")
        XCTAssertNil(layout([(["builtin": .bool(true)], .main)]).plan(for: wide, in: [wide]))
        XCTAssertEqual(layout([(["displays": .integer(2)], .main)]).plan(for: wide, in: [wide, laptop])?.mode, .main,
                       "conditions on the setup hold as in display profiles")
    }

    func testSavingOnAnotherDisplayAddsAVariantAndKeepsTheOthers() {
        let wideOnly = layout([(["shape": .string("superwide")], .bsp)])
        let saved = wideOnly.saving(LayoutPlan(mode: .stacked), for: laptop, in: [laptop])
        XCTAssertEqual(saved.variants.map(\.plan.mode), [.bsp, .stacked])
        XCTAssertEqual(saved.variants.last?.when, ["shape": .string("landscape")])
        XCTAssertEqual(saved.saving(LayoutPlan(mode: .main), for: wide, in: [wide]).variants.map(\.plan.mode), [.main, .stacked],
                       "the variant that holds is replaced")
        let withFallback = layout([([:], .stacked)]).saving(LayoutPlan(mode: .main), for: laptop, in: [laptop])
        XCTAssertEqual(withFallback.variants.map(\.plan.mode), [.main], "the fallback holds on the laptop and is replaced")
        let ahead = layout([(["builtin": .bool(true)], .main), ([:], .stacked)]).saving(LayoutPlan(mode: .bsp), for: wide, in: [wide])
        XCTAssertEqual(ahead.variants.map(\.plan.mode), [.main, .bsp], "the fallback held: it is replaced, the laptop variant stays")
    }

    func testANewVariantArrangesThePlacesOfAnotherInFrontOfTheFallback() {
        var saved = SavedLayout(variants: [
            .init(when: ["shape": .string("superwide")], plan: LayoutPlan.preview(of: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")], in: .bsp)),
            .init(plan: LayoutPlan(mode: .main))
        ])
        XCTAssertFalse(saved.newVariantConditions.contains(["shape": .string("superwide")]), "a display that has a variant is not offered")
        XCTAssertFalse(saved.newVariantConditions.contains([:]))
        let index = saved.addVariant(when: ["builtin": .bool(true)], mode: .stacked, placesOf: 0)
        XCTAssertEqual(index, 1)
        XCTAssertEqual(saved.variants[1].plan, LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")]))
        XCTAssertEqual(saved.variantIndex(for: laptop, in: [laptop]), 1, "the laptop takes it, not the fallback behind it")
        XCTAssertEqual(saved.variants[1].title, "built-in display")
        XCTAssertEqual(saved.variants[2].title, "every display")
        XCTAssertEqual(saved.variants[0].title, "super wide")
    }

    func testTheProjectIsTheFolderAboveTheFileThatTheTitleNames() {
        let file = "~/code/demo-workspace/releases/demo/1.5.0/description.md"
        XCTAssertEqual(PlaceMatch.project(of: file, title: "description.md — demo-workspace"), "~/code/demo-workspace")
        XCTAssertEqual(PlaceMatch.project(of: "~/a/widgets/x.md", title: "● x.md - widgets - Visual Studio Code"), "~/a/widgets",
                       "the nearest folder, whatever else the title says")
        XCTAssertNil(PlaceMatch.project(of: file, title: "description.md"), "no folder in the title")
        XCTAssertNil(PlaceMatch.project(of: file, title: "description.md — elsewhere"))
    }

    // MARK: Matching

    private func candidate(_ id: Int, _ app: String, _ title: String = "") -> PlaceMatch.Candidate {
        PlaceMatch.Candidate(id: id, app: app, title: title)
    }

    /// The place of the demo-workspace project had taken the window of another project of Code, focused last, and the
    /// demo-workspace window floated
    func testAPlaceWithAProjectTakesOnlyAWindowOfThatProject() {
        let place = PlaceMatch(app: "Code", project: "~/code/demo-workspace")
        XCTAssertTrue(place.matches(candidate(1, "Code", ".dockerignore (Working Tree) (.dockerignore) — demo-workspace")),
                      "the title names the project after the dash")
        XCTAssertFalse(place.matches(candidate(2, "Code", "widget.dart — other-app")), "another project")
        var inside = candidate(3, "Code", "Welcome")
        inside.document = NSString(string: "~/code/demo-workspace/README.md").expandingTildeInPath
        XCTAssertTrue(place.matches(inside), "its document lies in the project")
        XCTAssertTrue(PlaceMatch(app: "Code").matches(candidate(2, "Code", "widget.dart — other-app")), "a place without a project takes any")
    }

    func testAPlaceWithABundleIdentifierMatchesAndOpensByIt() throws {
        let place = PlaceMatch(app: "Ledger Pro", bundle: "com.example.ledger")
        XCTAssertTrue(place.matches(PlaceMatch.Candidate(id: 1, app: "LedgerPro", bundle: "com.example.ledger", title: "")),
                      "a window listed under another name")
        XCTAssertEqual(place.appKey, "com.example.ledger")
        XCTAssertEqual(PlaceMatch(app: "Mail").appKey, "Mail")
        let data = try JSONEncoder().encode(place)
        XCTAssertEqual(try JSONDecoder().decode(PlaceMatch.self, from: data), place)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(PlaceMatch(app: "Mail")), as: UTF8.self).contains("bundle"),
                       "left out where it is not known")
    }

    func testTheWindowFocusedLastTakesThePlaceAndTheOtherJoinsAsUsual() {
        let result = PlaceMatching.assign([PlaceMatch(app: "Safari")], windows: [candidate(1, "Safari"), candidate(2, "Safari")],
                                          focusOrder: [2, 1])
        XCTAssertEqual(result.filled, [2])
        XCTAssertEqual(result.unmatched, [1])
    }

    func testTwoWindowsOfOneAppTakeThePlacesOfThePagesTheyShowWhateverWasFocusedLast() {
        var a = candidate(1, "Safari"), b = candidate(2, "Safari")
        a.document = "https://a.example"
        b.document = "https://b.example"
        let places = [PlaceMatch(app: "Safari", url: "https://a.example"), PlaceMatch(app: "Safari", url: "https://b.example")]
        XCTAssertEqual(PlaceMatching.assign(places, windows: [a, b], focusOrder: [2, 1]).filled, [1, 2])
        let file = PlaceMatch(app: "Code", file: "~/code/demo")
        var code = candidate(3, "Code")
        code.document = "file://\(NSHomeDirectory())/code/demo"
        XCTAssertTrue(file.isShown(by: code), "a file URL shows the place's folder written with ~")
        XCTAssertEqual(PlaceMatching.assign([PlaceMatch(app: "Safari"), places[1]], windows: [a, b], focusOrder: [2, 1]).filled, [1, 2],
                       "the place with a page takes its window before a place without one takes the window focused last")
    }

    func testATitlePatternPicksItsWindow() {
        let result = PlaceMatching.assign([PlaceMatch(app: "Terminal", title: "^build")],
                                          windows: [candidate(1, "Terminal", "logs"), candidate(2, "Terminal", "build")],
                                          focusOrder: [1, 2])
        XCTAssertEqual(result.filled, [2])
    }

    func testATitlePlaceWithoutDocumentTakesAWindowOfItsAppThatNoPlaceTook() {
        let places = [PlaceMatch(app: "Finder", title: "^Projects$"), PlaceMatch(app: "Code", title: "^main")]
        let result = PlaceMatching.assign(places, windows: [candidate(1, "Finder", "Documents"), candidate(2, "Code", "notes")],
                                          focusOrder: [])
        XCTAssertEqual(result.filled, [1, 2])
        let document = PlaceMatch(app: "Code", title: "^main", file: "/tmp/main.swift")
        XCTAssertEqual(PlaceMatching.assign([document], windows: [candidate(2, "Code", "notes")], focusOrder: []).filled, [nil],
                       "a place with a document opens it")
    }

    func testAWindowMatchingTwoPlacesTakesTheFirstAndAPlaceWithoutWindowStaysFree() {
        let result = PlaceMatching.assign([PlaceMatch(app: "Mail"), PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")],
                                          windows: [candidate(1, "Mail"), candidate(4, "Safari")], focusOrder: [])
        XCTAssertEqual(result.filled, [1, nil, nil])
        XCTAssertEqual(result.unmatched, [4])
    }

    func testABundleIdentifierNamesTheApp() {
        var window = candidate(1, "Mail")
        window.bundle = "com.apple.mail"
        XCTAssertTrue(PlaceMatch(app: "com.apple.mail").matches(window))
        XCTAssertFalse(PlaceMatch(app: "com.apple.Notes").matches(window))
    }

    // MARK: File format

    func testAFileReadsBackAsItWasWritten() throws {
        let saved = SavedLayout(variants: [
            .init(when: ["shape": .string("superwide")],
                  plan: LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Mail")),
                                                            second: .place(PlaceMatch(app: "Terminal", title: "^build"))))),
            .init(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail")], mainRatio: 0.6, mainCount: 1)),
        ])
        let data = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(SavedLayout.self, from: data), saved)
    }

    func testAHandWrittenFileReads() throws {
        let json = """
        {"variants": [
          {"when": {"builtin": true, "displays": ">=2"}, "mode": "stacked", "places": [{"app": "Mail"}, {"app": "Notes"}]},
          {"mode": "bsp", "tree": {"split": "v", "ratio": 0.3, "first": {"app": "Mail"}, "second": {"app": "Notes"}}}
        ]}
        """
        let saved = try JSONDecoder().decode(SavedLayout.self, from: Data(json.utf8))
        XCTAssertEqual(saved.variants.first?.condition.condition, DisplayCondition(builtin: true, displays: .atLeast(2)))
        XCTAssertEqual(saved.variants.last?.plan.tree?.places.map(\.app), ["Mail", "Notes"])
        XCTAssertThrowsError(try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"variants": [{"mode": "grid"}]}"#.utf8)))
    }
}

@MainActor
final class LayoutStoreTests: XCTestCase {

    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("layouts-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ text: String, to file: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.appendingPathComponent(file))
    }

    func testReadsTheLayoutsByFileNameAndReportsABrokenFileWhileTheOthersStayUsable() throws {
        try write(#"{"variants": [{"mode": "stacked", "places": [{"app": "Mail"}]}]}"#, to: "mail.json")
        try write(#"{"variants": [{"mode": "bsp", "tree": {"split": "x"}}]}"#, to: "broken.json")
        try write("not a layout", to: "notes.txt")
        let store = LayoutStore(directory: directory)
        store.reload()
        XCTAssertEqual(Array(store.layouts.keys), ["mail"])
        XCTAssertEqual(store.problems.map(\.file), ["broken.json"])
        XCTAssertTrue(store.problems.first?.message.contains("variants.0.tree") == true, store.problems.first?.message ?? "")
    }

    func testAChangedFileIsPickedUp() throws {
        try write(#"{"variants": [{"mode": "stacked", "places": []}]}"#, to: "mail.json")
        let store = LayoutStore(directory: directory)
        store.reload()
        try write(#"{"variants": [{"mode": "main", "places": [], "mainRatio": 0.7}]}"#, to: "mail.json")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: directory.appendingPathComponent("mail.json").path)
        store.reloadIfChanged()
        XCTAssertEqual(store.layouts["mail"]?.variants.first?.plan.mainRatio, 0.7)
    }

    func testAStartedStoreSeesANewLayoutFileWithoutPolling() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = LayoutStore(directory: directory)
        store.start()
        defer { store.stop() }
        try write(#"{"variants": [{"mode": "stacked", "places": []}]}"#, to: "mail.json")
        for _ in 0..<60 where store.layouts["mail"] == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(store.layouts["mail"])
    }

    func testSavesAndRemovesALayout() throws {
        let store = LayoutStore(directory: directory)
        let layout = SavedLayout(variants: [.init(plan: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail")]))])
        try store.save(layout, named: "mail")
        XCTAssertEqual(store.layouts["mail"], layout)
        try store.remove(named: "mail")
        XCTAssertTrue(store.layouts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(ofLayout: "mail").path))
    }
}

final class LayoutPresetConfigTests: XCTestCase {

    private let mail = SavedLayout(variants: [.init(plan: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")]))])

    private func config(_ text: String) -> (config: AppConfig, issues: [ConfigIssue]) {
        let result = AppConfig.from(TOMLLite.parse(text))
        return (result.config, result.issues)
    }

    func testAValidFileHasNoProblems() {
        let read = config("[[space]]\nid = \"A\"\nlayout_preset = \"mail\"\n\n[[rule]]\napp = \"Mail\"\nslot = \"mail.1\"\n\n[[rule]]\napp = \"Notes\"\nslot = \"mail.Notes\"\n")
        XCTAssertEqual(read.issues, [])
        XCTAssertEqual(read.config.spaceEntries.first?.layoutPreset, "mail")
        XCTAssertEqual(read.config.rules.map(\.slot), [LayoutSlot("mail.1"), LayoutSlot("mail.Notes")])
        XCTAssertEqual(read.config.layoutIssues(layouts: ["mail": mail]), [])
    }

    func testAnUnknownLayoutIsReportedWithItsLine() {
        let read = config("[[space]]\nid = \"A\"\nlayout_preset = \"gone\"\n")
        XCTAssertEqual(read.config.layoutIssues(layouts: ["mail": mail]).map(\.line), [3])
    }

    func testAnUnknownPlaceAndASlotNoSpaceKeepsAreReported() {
        let read = config("[[rule]]\napp = \"Mail\"\nslot = \"mail.3\"\n\n[[rule]]\napp = \"Mail\"\nslot = \"mail.1\"\n\n[[rule]]\napp = \"Mail\"\nslot = \"gone.1\"\n")
        let issues = read.config.layoutIssues(layouts: ["mail": mail])
        XCTAssertEqual(issues.map(\.line), [1, 5, 9])
        XCTAssertTrue(issues[0].message.contains("no such place"))
        XCTAssertTrue(issues[1].message.contains("no space keeps"))
    }

    func testAWrongSlotIsAProblemOfTheRule() {
        XCTAssertEqual(config("[[rule]]\napp = \"Mail\"\nslot = \"mail\"\n").issues.map(\.line), [3])
        XCTAssertNil(LayoutSlot("mail.0"))
        XCTAssertNil(LayoutSlot(".1"))
    }
}

@MainActor
final class ArrangementMemoryTests: XCTestCase {

    func testArrangementsAreWrittenAndReadBack() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arrangements-\(UUID().uuidString)/arrangements.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let plan = LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail")], mainRatio: 0.6, mainCount: 1)
        let memory = ArrangementMemory(file: file)
        memory.remember(plan, for: "A|Superwide 57|superwide")
        memory.write()
        XCTAssertEqual(ArrangementMemory(file: file).plan(for: "A|Superwide 57|superwide"), plan)
        XCTAssertNil(ArrangementMemory(file: file).plan(for: "A|Built-in Retina Display|landscape"))
    }

    func testARememberedPlaceKeepsTheTitleItsWindowHad() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arrangements-\(UUID().uuidString)/arrangements.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var place = PlaceMatch(app: "Code")
        place.seenTitle = "justfile — widgets"
        let plan = LayoutPlan(mode: .bsp, tree: .place(place))
        let memory = ArrangementMemory(file: file)
        memory.remember(plan, for: "A|wide")
        memory.write()
        XCTAssertEqual(ArrangementMemory(file: file).plan(for: "A|wide")?.orderedPlaces.first?.seenTitle, "justfile — widgets")
    }
}

@MainActor
final class LayoutPresetReferenceTests: XCTestCase {

    private func store(_ text: String) -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        store.edit { _ in text }
        return store
    }

    private let file = "[[space]]\nid = \"A\"\nlayout_preset = \"mail\"\n\n[[rule]]\napp = \"Mail\"\nslot = \"mail.1\"\n\n"
        + "[[rule]]\napp = \"Notes\"\nfloat = true\nslot = \"mail.Notes\"\n\n[[rule]]\napp = \"Safari\"\nslot = \"web.1\"\n"

    func testRemovingALayoutRemovesItsLayoutPresetAndSlots() {
        let config = store(file)
        config.removeLayoutPresetReferences(to: "mail")
        XCTAssertNil(config.config.spaceEntries.first?.layoutPreset)
        XCTAssertEqual(config.config.rules.compactMap(\.slot), [LayoutSlot("web.1")], "the slot of another layout stays")
        XCTAssertEqual(config.config.rules.first { $0.app == "Notes" }?.floating, true, "the rule's other actions stay")
    }

    func testRenamingALayoutRenamesItsReferences() {
        let config = store(file)
        config.renameLayoutPresetReferences(from: "mail", to: "post")
        XCTAssertEqual(config.config.spaceEntries.first?.layoutPreset, "post")
        XCTAssertEqual(config.config.rules.compactMap(\.slot), [LayoutSlot("post.1"), LayoutSlot("post.Notes"), LayoutSlot("web.1")])
    }
}
