// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayProfileTests.swift
//  TilingBudTests
//
//  Display conditions, `[[display_profile]]` entries and the values that apply per display.
//

import XCTest
@testable import TilingBud

private let studio = DisplayFacts(name: "Superwide 57", kind: .external, uuid: "E1", usableSize: CGSize(width: 7680, height: 2129),
                                  pixelWidth: 7680, scale: 1, diagonal: 57.4)
private let laptop = DisplayFacts(name: "Built-in Retina Display", kind: .builtin, uuid: "B1", usableSize: CGSize(width: 1512, height: 944),
                                  pixelWidth: 3024, scale: 2, diagonal: 14.2)
private let ipad = DisplayFacts(name: "Sidecar Display (AirPlay)", kind: .sidecar, uuid: "988D2DF9", usableSize: CGSize(width: 1210, height: 756),
                                pixelWidth: 2420, scale: 2, diagonal: 10.8)

final class MainDisplayTests: XCTestCase {
    func testOnlyAnExternalMainDisplayBesideABuiltInOneIsNoted() {
        XCTAssertTrue([studio, laptop].hasExternalMainDisplayBesideBuiltin, "laptop with the external display as main")
        XCTAssertFalse([laptop, studio].hasExternalMainDisplayBesideBuiltin, "the built-in display is main")
        XCTAssertFalse([studio, ipad].hasExternalMainDisplayBesideBuiltin, "a desktop Mac has no built-in display")
        XCTAssertFalse([laptop].hasExternalMainDisplayBesideBuiltin)
        XCTAssertFalse([DisplayFacts]().hasExternalMainDisplayBesideBuiltin)
    }
}

final class DisplayConditionTests: XCTestCase {

    private func condition(_ text: String) -> (condition: DisplayCondition, issues: [ConfigIssue]) {
        let entries = TOMLLite.parse("[[display_profile]]\n" + text).arrayTables("display_profile").first?.entries ?? []
        return DisplayCondition.parse(entries)
    }

    private func holds(_ text: String, _ display: DisplayFacts, _ setup: [DisplayFacts]) -> Bool {
        condition(text).condition.holds(for: display, in: setup)
    }

    func testDottedKeysAreRead() {
        let document = TOMLLite.parse("""
        [[display_profile]]
        when.builtin = true
        space."My Space".layout = "stacked"
        """)
        XCTAssertEqual(document.arrayTables("display_profile").first?.entries.map(\.key), ["when.builtin", "space.My Space.layout"])
        XCTAssertFalse(TOMLLite.parse("[x]\na..b = 1\n").issues.isEmpty, "an empty part is not a key")
    }

    func testEveryPart() {
        XCTAssertTrue(holds("when.display = \"superwide 57\"", studio, [studio]), "names compare without case")
        XCTAssertTrue(holds("when.kind = \"sidecar\"", ipad, [studio, ipad]))
        XCTAssertFalse(holds("when.kind = \"sidecar\"", studio, [studio, ipad]))
        XCTAssertTrue(holds("when.builtin = true", laptop, [laptop]))
        XCTAssertTrue(holds("when.uuid = \"988d2df9\"", ipad, [ipad]))
        XCTAssertTrue(holds("when.shape = \"superwide\"", studio, [studio]))
        XCTAssertTrue(holds("when.shape = \"landscape\"", ipad, [ipad]))
        XCTAssertTrue(holds("when.max_width = 1300", ipad, [ipad]))
        XCTAssertFalse(holds("when.min_width = 1300", ipad, [ipad]))
        XCTAssertTrue(holds("when.min_pixels = 7000", studio, [studio]))
        XCTAssertTrue(holds("when.scale = 2", ipad, [ipad]))
        XCTAssertTrue(holds("when.max_diagonal = 13", ipad, [ipad]))
        XCTAssertFalse(holds("when.min_diagonal = 20", laptop, [laptop]))
        XCTAssertTrue(holds("when.connected = \"Superwide 57\"", ipad, [studio, ipad]))
        XCTAssertFalse(holds("when.connected = [\"Superwide 57\", \"LG\"]", ipad, [studio, ipad]))
        XCTAssertTrue(holds("", ipad, [ipad]), "no part holds always")
    }

    func testShapesFollowTheAspectRatioOfTheUsableArea() {
        func shape(_ width: CGFloat, _ height: CGFloat) -> DisplayFacts.Shape {
            DisplayFacts(name: "D", kind: .external, uuid: "D", usableSize: CGSize(width: width, height: height),
                         pixelWidth: Int(width), scale: 1, diagonal: nil).shape
        }
        XCTAssertEqual(shape(7680, 2129), .superwide, "32:9")
        XCTAssertEqual(shape(3840, 1570), .ultrawide, "38 inch 24:10")
        XCTAssertEqual(shape(3440, 1410), .ultrawide, "34 inch 21:9")
        XCTAssertEqual(shape(3008, 1692), .landscape, "16:9")
        XCTAssertEqual(shape(1024, 738), .landscape, "4:3")
        XCTAssertEqual(shape(2560, 2850), .square, "16:18")
        XCTAssertEqual(shape(1080, 1890), .portrait, "16:9 upright")
        XCTAssertEqual(shape(1440, 3410), .tall, "21:9 upright")
    }

    func testLaptopAloneAndAtTheDesk() {
        let alone = "when.builtin = true\nwhen.displays = 1"
        XCTAssertTrue(holds(alone, laptop, [laptop]))
        XCTAssertFalse(holds(alone, laptop, [laptop, studio]), "two displays are connected")
        XCTAssertTrue(holds("when.displays = \">=2\"", laptop, [laptop, studio]))
        XCTAssertTrue(holds("when.displays = \"<2\"", laptop, [laptop]))
        XCTAssertFalse(holds("when.displays = \">2\"", laptop, [laptop, studio]))
    }

    func testUnknownPartsAndValuesNameTheirLine() {
        let parsed = condition("when.colour = \"red\"\nwhen.kind = \"tv\"\nwhen.displays = \"many\"\nwhen.scale = \"x\"")
        XCTAssertEqual(parsed.issues.map(\.line), [2, 3, 4, 5])
        XCTAssertTrue(parsed.issues[0].message.contains("unknown condition when.colour"))
        XCTAssertTrue(parsed.issues[1].message.contains("\"sidecar\""))
    }

    func testKindFromWhatMacOSReports() {
        XCTAssertEqual(DisplayFacts.kind(builtin: true, vendor: 1552, model: 41010, name: "Built-in Retina Display"), .builtin)
        XCTAssertEqual(DisplayFacts.kind(builtin: false, vendor: 1633775724, model: 1766875492, name: "Sidecar Display (AirPlay)"), .sidecar,
                       "the codes measured with an iPad on 26.6.2")
        XCTAssertEqual(DisplayFacts.kind(builtin: false, vendor: 0, model: 0, name: "Living Room (AirPlay)"), .airplay)
        XCTAssertEqual(DisplayFacts.kind(builtin: false, vendor: 4321, model: 5678, name: "Superwide 57"), .external)
    }
}

final class DisplayProfileTests: XCTestCase {

    private let file = """
    [tiling]
    inner_gap = 8
    layout = "bsp"

    [menu_bar]
    title_width = 160

    [[display_profile]]
    name = "everywhere"
    menu_bar.title_width = 120

    [[display_profile]]
    name = "small"
    when.max_width = 1600
    tiling.inner_gap = 2
    menu_bar.title_width = 80
    all_spaces.layout = "stacked"
    space.Code.layout = "bsp"

    [[display_profile]]
    name = "desk"
    when.displays = ">=2"
    when.kind = "external"
    tiling.inner_gap = 12
    """

    private var document: TOMLDocument { TOMLLite.parse(file) }
    private var profiles: [DisplayProfile] { AppConfig.from(document).config.displayProfiles }

    private func effective(_ display: DisplayFacts, _ setup: [DisplayFacts]) -> (config: AppConfig, applied: [String]) {
        ProfileResolver.effective(document, profiles: profiles, for: display, in: setup)
    }

    func testProfilesAreReadWithoutProblems() {
        let result = AppConfig.from(document)
        XCTAssertEqual(result.issues, [])
        XCTAssertEqual(result.config.displayProfiles.map(\.name), ["everywhere", "small", "desk"])
        XCTAssertEqual(result.config.innerGap, 8, "the file's own values stay as written")
    }

    func testLaterProfilesWinPerKeyAndOnlyMatchingOnesApply() {
        let onIpad = effective(ipad, [studio, ipad])
        XCTAssertEqual(onIpad.applied, ["everywhere", "small"])
        XCTAssertEqual(onIpad.config.innerGap, 2)
        XCTAssertEqual(onIpad.config.menuBar.titleWidth, 80, "the later profile wins")

        let onStudio = effective(studio, [studio, ipad])
        XCTAssertEqual(onStudio.applied, ["everywhere", "desk"])
        XCTAssertEqual(onStudio.config.innerGap, 12)
        XCTAssertEqual(onStudio.config.menuBar.titleWidth, 120)

        let studioAlone = effective(studio, [studio])
        XCTAssertEqual(studioAlone.applied, ["everywhere"], "the desk profile needs two displays")
        XCTAssertEqual(studioAlone.config.innerGap, 8)
    }

    func testWithoutProfilesEveryDisplayUsesTheFile() {
        let plain = TOMLLite.parse("[tiling]\ninner_gap = 5\n")
        let config = ProfileResolver.effective(plain, profiles: [], for: ipad, in: [ipad]).config
        XCTAssertEqual(config.innerGap, 5)
    }

    func testSpaceLayoutsOfAProfileWinOverTheSpacesOwn() {
        let config = effective(ipad, [ipad]).config
        let mail = Space(id: 1, index: 1, label: "", type: .float, display: 1, hasFocus: true, isVisible: true, stableID: "uuid-mail")
        let code = Space(id: 2, index: 2, label: "", type: .float, display: 1, hasFocus: false, isVisible: false, stableID: "uuid-code")
        var withNames = config
        withNames.spaceEntries = [SpaceEntry(id: "uuid-mail", name: "Mail", layout: .main), SpaceEntry(id: "uuid-code", name: "Code", layout: .off)]
        XCTAssertEqual(withNames.layoutMode(of: mail), .stacked, "all_spaces.layout wins over the space's entry")
        XCTAssertEqual(withNames.layoutMode(of: code), .bsp, "space.<name>.layout wins over all_spaces.layout")

        withNames.profileSpaceLayouts = [:]
        withNames.profileAllSpacesLayout = nil
        XCTAssertEqual(withNames.layoutMode(of: mail), .main, "without the profile the space's own layout returns")
    }

    /// Measured: an unplugged display's only space is dropped and comes back with a new ID and number; its
    /// entry is keyed by the display (`display:<UUID>`), so name and layout come back with it
    func testNameAndLayoutFollowTheSpaceAcrossReconnectAndRenumbering() {
        var config = AppConfig()
        config.spaceEntries = [SpaceEntry(id: "display:988D2DF9", name: "iPad", layout: .stacked)]
        let before = Space(id: 70, index: 11, label: "", type: .float, display: 2, hasFocus: false, isVisible: true,
                           stableID: "display:988D2DF9", displayPosition: 1, displayIdentifier: "988D2DF9")
        let after = Space(id: 117, index: 12, label: "", type: .float, display: 3, hasFocus: false, isVisible: true,
                          stableID: "display:988D2DF9", displayPosition: 1, displayIdentifier: "988D2DF9")
        for space in [before, after] {
            XCTAssertEqual(config.name(of: space), "iPad")
            XCTAssertEqual(config.layoutMode(of: space), .stacked)
        }
    }

    func testKeysAndValuesAProfileMayNotSetAreReportedAndTheRestApplies() {
        let result = AppConfig.from(TOMLLite.parse("""
        [[display_profile]]
        name = "odd"
        shortcuts.alt-h = "space --focus 1"
        tiling.inner_gap = "wide"
        all_spaces.layout = "tiles"
        menu_bar.title_width = 90
        """))
        XCTAssertEqual(result.issues.map(\.line), [3, 4, 5])
        XCTAssertTrue(result.issues[0].message.contains("not allowed in a display profile"))
        XCTAssertTrue(result.issues[1].message.contains("inner_gap"))
        let profile = result.config.displayProfiles[0]
        XCTAssertEqual(profile.overrides.map(\.key), ["tiling.inner_gap", "all_spaces.layout", "menu_bar.title_width"])
        let applied = ProfileResolver.effective(TOMLLite.parse(""), profiles: [profile], for: ipad, in: [ipad]).config
        XCTAssertEqual(applied.menuBar.titleWidth, 90)
        XCTAssertEqual(applied.innerGap, 8, "a wrong value keeps the file's")
    }
}

@MainActor
final class DisplayConfigurationsTests: XCTestCase {

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        [tiling]
        inner_gap = 8

        [[display_profile]]
        name = "ipad"
        when.kind = "sidecar"
        tiling.inner_gap = 2
        """.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAKeyWithOneValueForTheWholeMacIsRefusedInAProfile() {
        XCTAssertFalse(DisplayProfile.isOverridable("tiling.focus_follows_mouse"))
        XCTAssertFalse(DisplayProfile.isOverridable("menu_bar.show"))
        XCTAssertTrue(DisplayProfile.isOverridable("menu_bar.icon_grouping"), "read per display")
        XCTAssertTrue(DisplayProfile.isOverridable("tiling.float_position"))
    }

    func testValuesPerDisplayAndAfterTheDisplaysChanged() {
        let store = ConfigStore(directory: directory)
        store.reload()
        var connected = [studio, ipad]
        let configurations = DisplayConfigurations(store: store, readDisplays: { connected })

        XCTAssertEqual(configurations.config(forDisplay: "988d2df9").innerGap, 2, "the iPad's profile, UUIDs compared without case")
        XCTAssertEqual(configurations.appliedProfiles(forDisplay: "988D2DF9"), ["ipad"])
        XCTAssertEqual(configurations.config(forDisplay: "E1").innerGap, 8)
        XCTAssertEqual(configurations.config(forDisplay: nil).innerGap, 8, "a space without display takes the file's values")

        connected = [studio]
        configurations.displaysChanged()
        XCTAssertEqual(configurations.config(forDisplay: "988D2DF9").innerGap, 8, "a display that is gone has no profile")

        try? "[tiling]\ninner_gap = 8\n".write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        store.reload()
        connected = [studio, ipad]
        configurations.displaysChanged()
        XCTAssertEqual(configurations.config(forDisplay: "988D2DF9").innerGap, 8, "without profiles every display uses the file")
    }

    func testAChangeOfTheScreensIsWorkedOutAndReported() {
        let store = ConfigStore(directory: directory)
        store.reload()
        var connected = [studio]
        var reports = 0
        let configurations = DisplayConfigurations(store: store, readDisplays: { connected }, onDisplaysChanged: { reports += 1 })
        XCTAssertEqual(configurations.config(forDisplay: "988D2DF9").innerGap, 8)

        connected = [studio, ipad]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(reports, 1)
        XCTAssertEqual(configurations.config(forDisplay: "988D2DF9").innerGap, 2, "the connected iPad gets its profile")
    }
}
