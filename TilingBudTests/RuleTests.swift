// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RuleTests.swift
//  TilingBudTests
//
//  Tests for window rules: matching, precedence, parsing with validation, the engine
//  (baseline, new windows, later titles, unsupported properties) and editing rules in the file.
//

import XCTest
@testable import TilingBud

private func context(_ app: String, bundle: String? = nil, title: String = "", main: Bool? = nil) -> RuleContext {
    RuleContext(app: app, bundleID: bundle, title: title, isMainWindow: main)
}

final class WindowRuleMatchingTests: XCTestCase {

    private func rule(app: String? = nil, bundle: String? = nil, title: String? = nil) -> WindowRule {
        var rule = WindowRule(line: 1)
        rule.app = app; rule.bundle = bundle; rule.titlePattern = title; rule.space = .index(1)
        return rule
    }

    func testRoleAndSubroleMatchOnlyWhenKnown() {
        var dialogs = rule(); dialogs.subrole = "AXDialog"
        var dialog = context("Xcode"); dialog.subrole = "AXDialog"
        XCTAssertTrue(dialogs.matches(dialog))
        XCTAssertTrue(dialogs.matches({ var c = dialog; c.subrole = "axdialog"; return c }()), "case does not matter")
        XCTAssertFalse(dialogs.matches(context("Xcode")), "an unknown subrole does not match")
        var windows = rule(); windows.role = "AXWindow"
        var standard = context("Mail"); standard.role = "AXWindow"
        XCTAssertTrue(windows.matches(standard))
    }

    func testExceptKeysLeaveAppsAndTitlesOut() {
        var dialogs = rule(); dialogs.subrole = "AXDialog"; dialogs.exceptApps = ["Xcode", "com.apple.Safari"]
        var xcode = context("Xcode"); xcode.subrole = "AXDialog"
        var safari = context("Safari", bundle: "com.apple.Safari"); safari.subrole = "AXDialog"
        var mail = context("Mail"); mail.subrole = "AXDialog"
        XCTAssertFalse(dialogs.matches(xcode), "by name")
        XCTAssertFalse(dialogs.matches(safari), "by bundle identifier")
        XCTAssertTrue(dialogs.matches(mail))
        var safariWindows = rule(app: "Safari"); safariWindows.exceptTitle = "^Preferences"
        XCTAssertFalse(safariWindows.matches(context("Safari", title: "Preferences – General")))
        XCTAssertTrue(safariWindows.matches(context("Safari", title: "Apple")))
    }

    func testAppNameMatchesCaseInsensitively() {
        XCTAssertTrue(rule(app: "Slack").matches(context("slack")))
        XCTAssertFalse(rule(app: "Slack").matches(context("Mail")))
    }

    func testBundleIdentifierMatchesAndMissingBundleDoesNot() {
        XCTAssertTrue(rule(bundle: "com.tinyspeck.slackmacgap").matches(context("Slack", bundle: "com.tinyspeck.slackmacgap")))
        XCTAssertFalse(rule(bundle: "com.tinyspeck.slackmacgap").matches(context("Slack", bundle: nil)))
    }

    func testTitleIsARegularExpression() {
        XCTAssertTrue(rule(title: "^Huddle").matches(context("Slack", title: "Huddle with Sam")))
        XCTAssertFalse(rule(title: "^Huddle").matches(context("Slack", title: "General")))
        XCTAssertTrue(rule(title: "inbox").matches(context("Mail", title: "All Inboxes")), "case insensitive, anywhere")
    }

    func testMainMatcherNeedsToKnowWhetherTheWindowIsTheMainWindow() {
        var others = rule(app: "Ledger")
        others.mainWindow = false
        XCTAssertTrue(others.matches(context("Ledger", main: false)), "another window of the app")
        XCTAssertFalse(others.matches(context("Ledger", main: true)), "the main window is not matched")
        XCTAssertFalse(others.matches(context("Ledger", main: nil)), "not known: no match, so a first window is never floated by mistake")

        var main = rule(app: "Ledger")
        main.mainWindow = true
        XCTAssertTrue(main.matches(context("Ledger", main: true)))
        XCTAssertFalse(main.matches(context("Ledger", main: false)))

        XCTAssertTrue(rule(app: "Ledger").matches(context("Ledger", main: nil)), "a rule without main does not care")
    }

    func testAllGivenMatchersMustMatch() {
        let both = rule(app: "Safari", title: "GitHub")
        XCTAssertTrue(both.matches(context("Safari", title: "GitHub - Home")))
        XCTAssertFalse(both.matches(context("Safari", title: "News")))
        XCTAssertFalse(both.matches(context("Chrome", title: "GitHub")))
    }

    func testLaterRulesOverrideEarlierOnesPerProperty() {
        var first = WindowRule(line: 3); first.app = "Slack"; first.space = .index(2); first.floating = true
        var second = WindowRule(line: 9); second.app = "Slack"; second.space = .index(5)
        var unrelated = WindowRule(line: 12); unrelated.app = "Mail"; unrelated.space = .index(7)
        let outcome = RuleOutcome.combine([first, second, unrelated], for: context("Slack"))
        XCTAssertEqual(outcome.space, .index(5), "later rule wins")
        XCTAssertEqual(outcome.floating, true, "a property the later rule does not set stays")
        XCTAssertEqual(outcome.matchedLines, [3, 9])
    }

    func testNoMatchGivesAnEmptyOutcome() {
        var only = WindowRule(line: 1); only.app = "Mail"; only.space = .index(2)
        XCTAssertTrue(RuleOutcome.combine([only], for: context("Safari")).isEmpty)
    }
}

final class WindowRuleParsingTests: XCTestCase {

    private func parse(_ text: String) -> (rules: [WindowRule], issues: [ConfigIssue]) {
        WindowRuleParser.parse(TOMLLite.parse(text))
    }

    func testValidRulesAreRead() {
        let result = parse("""
        [[rule]]
        app = "Slack"
        space = 3
        all_spaces = true
        [[rule]]
        title = "^Preferences"
        float = true
        [[rule]]
        bundle = "com.apple.finder"
        always_on_top = true
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.rules.count, 3)
        XCTAssertEqual(result.rules[0].space, .index(3))
        XCTAssertEqual(result.rules[0].allSpaces, true)
        XCTAssertEqual(result.rules[1].floating, true)
        XCTAssertEqual(result.rules[2].alwaysOnTop, true)
        XCTAssertEqual(result.rules.map(\.line), [1, 5, 8], "each rule remembers its header line")
    }

    func testRoleSubroleAndExceptKeysAreReadAndKeptByTheSettingsForm() {
        let text = "[[rule]]\nsubrole = \"AXDialog\"\nexcept_apps = [\"Xcode\", \"Safari\"]\nexcept_title = \"^Save\"\nfloat = true\n"
        let result = parse(text)
        XCTAssertTrue(result.issues.isEmpty, "a subrole alone says which windows: \(result.issues)")
        let rule = try! XCTUnwrap(result.rules.first)
        XCTAssertEqual(rule.subrole, "AXDialog")
        XCTAssertEqual(rule.exceptApps, ["Xcode", "Safari"])
        XCTAssertEqual(rule.exceptTitle, "^Save")
        guard case .success(let entries) = RuleDraft(rule: rule).entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(ConfigWriter.replacingArrayTable("rule", atLine: 1, entries: entries, in: text), text, "written back unchanged")
    }

    func testBadRoleAndExceptValuesAreReported() {
        let result = parse("[[rule]]\napp = \"Mail\"\nrole = \"\"\nfloat = true\n[[rule]]\napp = \"Mail\"\nexcept_apps = \"Xcode\"\nfloat = true\n[[rule]]\napp = \"Mail\"\nexcept_title = \"(\"\nfloat = true\n")
        XCTAssertTrue(result.rules.isEmpty)
        XCTAssertEqual(result.issues.map(\.line), [3, 7, 11])
    }

    func testTheMainMatcherIsReadAndKeptByTheSettingsForm() {
        let text = "[[rule]]\napp = \"Ledger\"\nmain = false\nfloat = true\n"
        let result = parse(text)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.rules.first?.mainWindow, false)
        XCTAssertEqual(result.rules.first?.floating, true)
        XCTAssertTrue(result.rules[0].summary.contains("other windows"), result.rules[0].summary)

        // Changing the rule in Settings writes it back with `main`
        let draft = RuleDraft(rule: result.rules[0])
        guard case .success(let entries) = draft.entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(ConfigWriter.replacingArrayTable("rule", atLine: 1, entries: entries, in: text), text)

        let bad = parse("[[rule]]\napp = \"Ledger\"\nmain = \"no\"\nfloat = true\n")
        XCTAssertTrue(bad.rules.isEmpty)
        XCTAssertEqual(bad.issues.first?.line, 3)
    }

    func testInvalidRulesAreReportedWithLineAndTheOthersSurvive() {
        let result = parse("""
        [[rule]]
        space = 2
        [[rule]]
        app = "Mail"
        [[rule]]
        app = "Notes"
        space = 0
        [[rule]]
        title = "(unclosed"
        float = true
        [[rule]]
        app = "Safari"
        colour = "red"
        space = 1
        [[rule]]
        app = "Good"
        space = 4
        """)
        XCTAssertEqual(result.rules.map(\.app), ["Good"])
        XCTAssertEqual(result.issues.map(\.line), [1, 3, 7, 9, 13])
        XCTAssertTrue(result.issues[0].message.contains("needs app, bundle, title, role or subrole"))
        XCTAssertTrue(result.issues[1].message.contains("at least one of"))
    }

    func testDockIsReadForEveryEdgeAndFloatsTheWindow() {
        for edge in ScreenEdge.allCases {
            let result = parse("[[rule]]\napp = \"iPhone Mirroring\"\ndock = \"\(edge.rawValue)\"\n")
            XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
            XCTAssertEqual(result.rules.first?.dock, edge)
            let outcome = RuleOutcome.combine(result.rules, for: context("iPhone Mirroring"))
            XCTAssertEqual(outcome.dock, edge)
            XCTAssertEqual(outcome.floating, true, "dock implies float")
        }
        let rule = parse("[[rule]]\napp = \"iPhone Mirroring\"\ndock = \"right\"\n").rules[0]
        XCTAssertEqual(rule.summary, "app \"iPhone Mirroring\" → docked right")
    }

    func testAnInvalidDockIsReportedWithItsLine() {
        let wrong = parse("[[rule]]\napp = \"Phone\"\ndock = \"middle\"\n")
        XCTAssertTrue(wrong.rules.isEmpty)
        XCTAssertEqual(wrong.issues.map(\.line), [3])
        XCTAssertTrue(wrong.issues[0].message.contains("dock must be"))

        let tiled = parse("[[rule]]\napp = \"Phone\"\ndock = \"left\"\nfloat = false\n")
        XCTAssertTrue(tiled.rules.isEmpty, "a docked window floats")
        XCTAssertEqual(tiled.issues.map(\.line), [1])
    }

    func testALaterTiledRuleEndsTheDock() {
        var docked = WindowRule(line: 1); docked.app = "Phone"; docked.dock = .right
        var tiled = WindowRule(line: 5); tiled.app = "Phone"; tiled.floating = false
        let outcome = RuleOutcome.combine([docked, tiled], for: context("Phone"))
        XCTAssertNil(outcome.dock)
        XCTAssertEqual(outcome.floating, false)
    }

    func testTheSettingsFormKeepsTheDock() {
        let text = "[[rule]]\napp = \"iPhone Mirroring\"\ndock = \"right\"\nall_spaces = true\n"
        let rule = parse(text).rules[0]
        let draft = RuleDraft(rule: rule)
        XCTAssertEqual(draft.dock, .right)
        guard case .success(let entries) = draft.entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(entries.map(\.key), ["app", "dock", "all_spaces"], "float = true is not written next to dock")
    }

    func testRulesAreReadThroughTheAppConfig() {
        let result = AppConfig.from(TOMLLite.parse("[[rule]]\napp = \"Slack\"\nspace = 3\n"))
        XCTAssertEqual(result.config.rules.count, 1)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testSummary() {
        var rule = WindowRule(line: 1)
        rule.app = "Slack"; rule.space = .index(3); rule.allSpaces = true
        XCTAssertEqual(rule.summary, "app \"Slack\" → space 3, all spaces")
    }
}

// MARK: - Engine

@MainActor
private final class RuleManager: TilingManagerProtocol {
    var name: String { "rules" }
    var isAvailable: Bool { true }
    var snapshot = SpaceSnapshot(spaces: [], windows: [])
    var moves: [(window: Int, space: Int)] = []
    var moveError: Error?
    var allSpacesCalls: [(pid: Int, enabled: Bool, restore: Int?)] = []
    var onAllSpacesStatus: CapabilityStatus = .available(mechanism: .propertiesProcessAssignment)
    var topStatus: CapabilityStatus = .unavailable(code: .missingFrontProcess)

    var windowPropertyStatuses: [WindowProperty: CapabilityStatus] { [.onAllSpaces: onAllSpacesStatus, .alwaysOnTop: topStatus] }

    func querySnapshot() async throws -> SpaceSnapshot { snapshot }
    func switchToSpace(index: Int) async throws {}
    func focusWindow(id: Int) async throws {}
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
    func moveWindow(id: Int, toSpace spaceId: Int) async throws {
        if let moveError { throw moveError }
        moves.append((id, spaceId))
    }
    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        allSpacesCalls.append((pid, enabled, restoreSpaceID))
    }
}

@MainActor
final class RuleEngineTests: XCTestCase {

    private func space(_ index: Int) -> Space {
        Space(id: index * 10, index: index, label: "", type: .float, display: 1, hasFocus: index == 1, isVisible: index == 1)
    }

    private func window(_ id: Int, app: String, pid: Int = 100, title: String = "", space: Int = 10) -> Window {
        Window(id: id, pid: pid, app: app, title: title, space: space, frame: Window.WindowFrame(x: 0, y: 0, w: 100, h: 100),
               hasFocus: false, state: .shown, isSticky: false)
    }

    private func rule(_ line: Int = 1, app: String? = nil, title: String? = nil, configure: (inout WindowRule) -> Void) -> WindowRule {
        var rule = WindowRule(line: line)
        rule.app = app; rule.titlePattern = title
        configure(&rule)
        return rule
    }

    func testFloatRuleReachesTheFloatingPolicy() {
        let engine = makeEngine(RuleManager(), rules: [rule(app: "Calculator") { $0.floating = true }])
        let policy = FloatingPolicy()
        policy.ruleOutcome = { window, attributes in engine.isFloating(window, attributes: attributes) }
        let standard = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
        XCTAssertTrue(policy.isFloating(window(1, app: "Calculator"), attributes: standard))
        XCTAssertFalse(policy.isFloating(window(2, app: "Editor"), attributes: standard))
    }

    private func makeEngine(_ manager: RuleManager, rules: [WindowRule], launchDate: @escaping (Int) -> Date? = { _ in Date() }) -> RuleEngine {
        manager.snapshot = SpaceSnapshot(spaces: [space(1), space(2), space(3)], windows: [])
        let engine = RuleEngine(manager: manager, store: SpaceStore(manager: manager, windowExists: { _ in false }), bundleID: { _ in nil },
                                launchDate: launchDate)
        engine.setRules(rules)
        return engine
    }

    private func snapshot(_ windows: [Window]) -> SpaceSnapshot {
        SpaceSnapshot(spaces: [space(1), space(2), space(3)], windows: windows)
    }

    func testWindowsOpenAtStartAreMovedToo() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Messages") { $0.space = .index(3) }])
        await engine.handle(snapshot([window(1, app: "Messages")]))
        await engine.handle(snapshot([window(1, app: "Messages")]))
        XCTAssertEqual(manager.moves.map(\.window), [1], "the Messages window already open at launch lands on space 3, once")
    }

    func testWindowsOpenAtStartAreLeftAloneWhenSwitchedOff() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(3) }])
        engine.appliesAtLaunch = false
        await engine.handle(snapshot([window(1, app: "Slack")]))
        await engine.handle(snapshot([window(1, app: "Slack")]))
        XCTAssertTrue(manager.moves.isEmpty)
    }

    func testAFailedMoveIsTriedAgainLaterAFewTimes() async {
        let manager = RuleManager()
        var clock = Date(timeIntervalSince1970: 0)
        let engine = RuleEngine(manager: manager, store: SpaceStore(manager: manager, windowExists: { _ in false }), bundleID: { _ in nil }, now: { clock })
        manager.snapshot = SpaceSnapshot(spaces: [space(1), space(2), space(3)], windows: [])
        engine.setRules([rule(app: "Messages") { $0.space = .index(3) }])
        manager.moveError = TilingManagerError.operationFailed("busy")
        let teams = snapshot([window(1, app: "Messages")])

        await engine.handle(teams)                     // first try fails
        await engine.handle(teams)                     // too soon: no new try
        clock += RuleEngine.moveRetryDelay
        manager.moveError = nil
        await engine.handle(teams)                     // second try works
        XCTAssertEqual(manager.moves.map(\.window), [1])

        // A window that never moves is given up after the limit
        manager.moveError = TilingManagerError.operationFailed("busy")
        let mail = snapshot([window(2, app: "Messages")])
        for _ in 0..<6 {
            await engine.handle(mail)
            clock += RuleEngine.moveRetryDelay
        }
        XCTAssertEqual(engine.reports.filter { $0.message.contains("could not move") }.count, 1, "reported once")
        manager.moveError = nil
        await engine.handle(mail)
        XCTAssertEqual(manager.moves.map(\.window), [1], "no more tries after \(RuleEngine.moveRetryLimit)")
    }

    func testNewWindowIsMovedToTheRuleSpaceOnce() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(3) }])
        await engine.handle(snapshot([]))                                    // baseline
        await engine.handle(snapshot([window(7, app: "Slack")]))
        await engine.handle(snapshot([window(7, app: "Slack")]))            // seen again: no second move
        XCTAssertEqual(manager.moves.map(\.window), [7])
        XCTAssertEqual(manager.moves.first?.space, 30, "space number 3 is the space with ID 30")
        XCTAssertTrue(engine.reports.contains { $0.message.contains("moved to space 3") && !$0.isProblem })
    }

    /// Reminders with a rule for space 3 opened on space 2: the layout made room for it and closed the gap again
    /// once the rule had moved it
    func testANewWindowARuleSendsAwayIsNotArrangedWhereItOpened() async {
        let manager = RuleManager()
        manager.snapshot = snapshot([])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        let engine = RuleEngine(manager: manager, store: store, bundleID: { _ in nil })
        engine.setRules([rule(app: "Reminders") { $0.space = .index(3) }])
        await engine.handle(snapshot([]))                                    // baseline
        let reminders = window(7, app: "Reminders")
        XCTAssertEqual(engine.isFloating(reminders), true, "waits for its move")
        await engine.handle(snapshot([reminders]))
        XCTAssertEqual(engine.isFloating(reminders), true, "moved, but the snapshot still lists it where it opened")
        let arrived = window(7, app: "Reminders", space: 30)
        await engine.handle(snapshot([arrived]))
        XCTAssertNil(engine.isFloating(arrived), "on its space: arranged there")
        XCTAssertNil(engine.isFloating(reminders), "moved back by hand later: arranged where the user put it")
    }

    /// Reminders opened for a place of the layout applied to space 2 went on to its rule's space
    func testAWindowAPlaceWaitsForStaysOnItsSpace() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Reminders") { $0.space = .index(3) }])
        engine.isKeptByLayout = { $0.app == "Reminders" }
        await engine.handle(snapshot([]))
        let reminders = window(7, app: "Reminders")
        XCTAssertNil(engine.isFloating(reminders), "arranged where it opened, not held for a move")
        await engine.handle(snapshot([reminders]))
        XCTAssertTrue(manager.moves.isEmpty)
        XCTAssertTrue(engine.reports.contains { $0.message.contains("the saved layout there keeps it in its place") })
    }

    /// An app started while space 1 is shown, space 7 keeps a layout with a place for it
    func testAWindowOpeningElsewhereGoesToTheSpaceWhoseLayoutWaitsForItBeforeItsRule() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Reminders") { $0.space = .index(3) }])
        engine.spaceWaitingForWindow = { $0.app == "Reminders" ? .init(space: 20, source: .keptLayout) : nil }
        await engine.handle(snapshot([]))
        let reminders = window(7, app: "Reminders")
        await engine.handle(snapshot([reminders]))
        await engine.handle(snapshot([reminders]))
        XCTAssertEqual(manager.moves.map(\.space), [20], "once, to the layout's space, not to the rule's")
    }

    /// After a macOS restart an app reopened on another space than the one it was on before
    func testAWindowGoesBackToItsRememberedSpaceOnce() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [])
        engine.spaceWaitingForWindow = { $0.app == "Docker" ? .init(space: 2, source: .remembered) : nil }
        let docker = window(7, app: "Docker")
        await engine.handle(snapshot([docker]))
        await engine.handle(snapshot([docker]))
        XCTAssertEqual(manager.moves.map(\.space), [2], "moved once")
    }

    /// The CLI live test moved a window to the next space and TilingBud sent it straight back: its remembered place on
    /// the space it left was free again
    func testAWindowMovedLaterIsNotSentBackToItsRememberedSpace() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [])
        var remembered: LayoutManager.WaitingSpace?
        engine.spaceWaitingForWindow = { _ in remembered }
        await engine.handle(snapshot([window(7, app: "Activity Monitor")]))
        remembered = .init(space: 10, source: .remembered)
        await engine.handle(snapshot([window(7, app: "Activity Monitor", space: 20)]))
        XCTAssertTrue(manager.moves.isEmpty, "only on its first sight")
    }

    func testARuleNamingASpaceGoesBeforeARememberedPlace() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Chrome") { $0.space = .index(3) }])
        engine.spaceWaitingForWindow = { $0.app == "Chrome" ? .init(space: 2, source: .remembered) : nil }
        await engine.handle(snapshot([window(7, app: "Chrome")]))
        XCTAssertEqual(manager.moves.map(\.space), [30], "the rule's space 3, not the remembered space")
    }

    func testAnAppStartedLaterStaysWhereItOpened() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [], launchDate: { _ in Date().addingTimeInterval(RuleEngine.restoreWindow + 60) })
        engine.spaceWaitingForWindow = { _ in .init(space: 2, source: .remembered) }
        await engine.handle(snapshot([window(7, app: "Chrome")]))
        XCTAssertTrue(manager.moves.isEmpty)
    }

    /// After TilingBud alone started again a terminal went to another space that remembered a terminal of its title:
    /// iTerm had run for hours, its windows were where they belonged
    func testAnAppThatRanLongBeforeTilingBudStartedKeepsItsWindowsWhereTheyAre() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [], launchDate: { _ in Date().addingTimeInterval(-RuleEngine.restoreWindow - 3600) })
        engine.spaceWaitingForWindow = { _ in .init(space: 2, source: .remembered) }
        await engine.handle(snapshot([window(7, app: "iTerm")]))
        XCTAssertTrue(manager.moves.isEmpty)
    }

    func testApplyingTheRulesNowLeavesAWindowInItsPlace() async {
        let manager = RuleManager()
        manager.snapshot = snapshot([window(7, app: "Reminders")])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        let engine = RuleEngine(manager: manager, store: store, bundleID: { _ in nil })
        engine.setRules([rule(app: "Reminders") { $0.space = .index(3) }])
        engine.isKeptByLayout = { $0.id == 7 }
        await engine.applyNow()
        XCTAssertTrue(manager.moves.isEmpty, "the layout keeps it where it took its place")
    }

    func testASlotStillSendsAWindowALayoutKeepsElsewhere() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Mail") { $0.space = .index(3); $0.slot = LayoutSlot("mail.1") }])
        engine.isKeptByLayout = { _ in true }
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Mail")]))
        XCTAssertEqual(manager.moves.first?.space, 30, "the rule names the place it is for")
    }

    func testASlotMovesTheWindowToTheSpaceThatKeepsTheLayoutAndHandsItToItsPlace() async throws {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Mail") { $0.slot = LayoutSlot("mail.1") }])
        engine.spaceKeeping = { name, snapshot in name == "mail" ? snapshot.spaces.first { $0.id == 30 } : nil }
        var handed: [(Int, LayoutSlot)] = []
        engine.placeInSlot = { handed.append(($0, $1)) }
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Mail")]))
        XCTAssertEqual(manager.moves.first?.space, 30)
        XCTAssertEqual(handed.map(\.0), [7])
        XCTAssertEqual(handed.first?.1, LayoutSlot("mail.1"))
    }

    func testARuleSpaceGoesBeforeTheSpaceThatKeepsTheLayout() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Mail") { $0.space = .index(3); $0.slot = LayoutSlot("mail.1") }])
        engine.spaceKeeping = { _, snapshot in snapshot.spaces.first { $0.id == 20 } }
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Mail")]))
        XCTAssertEqual(manager.moves.first?.space, 30, "space 3 of the rule")
    }

    func testWindowAlreadyOnTheTargetSpaceIsNotMoved() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(3) }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack", space: 30)]))
        XCTAssertTrue(manager.moves.isEmpty)
    }

    func testTitleRuleApplyesWhenTheTitleArrivesLater() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack", title: "^Huddle") { $0.space = .index(2) }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack", title: "")]))
        XCTAssertTrue(manager.moves.isEmpty, "no title yet, no match")
        await engine.handle(snapshot([window(7, app: "Slack", title: "Huddle with Sam")]))
        XCTAssertEqual(manager.moves.map(\.window), [7])
    }

    func testAllSpacesIsAppliedOncePerAppAndReportedWhenUnsupported() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Notes") { $0.allSpaces = true }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(1, app: "Notes", pid: 500), window(2, app: "Notes", pid: 500)]))
        XCTAssertEqual(manager.allSpacesCalls.count, 1, "the whole app is switched once, not per window")
        XCTAssertEqual(manager.allSpacesCalls.first?.pid, 500)
        XCTAssertEqual(manager.allSpacesCalls.first?.enabled, true)

        let unsupported = RuleManager()
        unsupported.onAllSpacesStatus = .unavailable(code: .missingProcessAssignment)
        let second = makeEngine(unsupported, rules: [rule(app: "Notes") { $0.allSpaces = true }])
        await second.handle(snapshot([]))
        await second.handle(snapshot([window(1, app: "Notes", pid: 500)]))
        XCTAssertTrue(unsupported.allSpacesCalls.isEmpty)
        XCTAssertTrue(second.reports.contains { $0.isProblem && $0.message.contains("missing.process-assignment") })
    }

    func testAlwaysOnTopIsReportedAsUnsupportedButOtherActionsStillApply() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(2); $0.alwaysOnTop = true }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertEqual(manager.moves.map(\.window), [7], "the move still happens")
        XCTAssertTrue(engine.reports.contains { $0.isProblem && $0.message.contains("always on top not applied") })
    }

    func testAlwaysOnTopIsNotReportedWhenTheMechanismIsAvailable() async {
        let manager = RuleManager()
        manager.topStatus = .available()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.alwaysOnTop = true }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertFalse(engine.reports.contains { $0.message.contains("always on top") })
        XCTAssertEqual(engine.outcome(for: window(7, app: "Slack")).alwaysOnTop, true)
    }

    func testMoveFailureAndUnknownSpaceAreReported() async {
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        let manager = RuleManager()
        manager.moveError = Boom()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(2) }, rule(2, app: "Mail") { $0.space = .index(9) }])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(1, app: "Slack"), window(2, app: "Mail", pid: 200)]))
        XCTAssertTrue(engine.reports.contains { $0.isProblem && $0.message.contains("boom") })
        XCTAssertTrue(engine.reports.contains { $0.isProblem && $0.message.contains("space 9 does not exist") })
    }

    func testApplyNowAlsoActsOnExistingWindows() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Slack") { $0.space = .index(3) }])
        manager.snapshot = snapshot([window(1, app: "Slack")])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let engineWithWindows = RuleEngine(manager: manager, store: store, bundleID: { _ in nil })
        engineWithWindows.setRules(engine.rules)
        await store.refresh()
        await engineWithWindows.applyNow()
        XCTAssertEqual(manager.moves.map(\.window), [1])
    }

    func testFloatingOutcomeIsProvidedForTiling() {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "Calculator") { $0.floating = true }, rule(2, app: "Terminal") { $0.floating = false }])
        XCTAssertEqual(engine.isFloating(window(1, app: "Calculator")), true)
        XCTAssertEqual(engine.isFloating(window(2, app: "Terminal")), false)
        XCTAssertNil(engine.isFloating(window(3, app: "Safari")))
    }

    func testAWindowForAllSpacesFloatsBeforeMacOSPutItThere() {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [rule(app: "System Settings") { $0.allSpaces = true }])
        XCTAssertEqual(engine.isFloating(window(1, app: "System Settings")), true, "not arranged while it is still on one space")
    }

    func testNewRulesAreAppliedToWindowsThatOpenedAfterTheStart() async {
        let manager = RuleManager()
        let engine = makeEngine(manager, rules: [])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertTrue(manager.moves.isEmpty)
        engine.setRules([rule(app: "Slack") { $0.space = .index(2) }])
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertEqual(manager.moves.map(\.window), [7])
    }

    /// A rule sends Slack to space 3, the user drags it to space 1, then edits a rule for another app
    func testEditingAnotherRuleLeavesAWindowTheUserMovedWhereItIs() async {
        let manager = RuleManager()
        let slack = rule(app: "Slack") { $0.space = .index(3) }
        let engine = makeEngine(manager, rules: [slack])
        await engine.handle(snapshot([]))
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertEqual(manager.moves.map(\.window), [7])
        engine.setRules([slack, rule(app: "Mail") { $0.space = .index(2) }])
        await engine.handle(snapshot([window(7, app: "Slack")]))
        XCTAssertEqual(manager.moves.map(\.window), [7], "not moved back to space 3")
    }
}

// MARK: - Editing rules in the file

final class ConfigWriterRuleTests: XCTestCase {

    func testAppendingARuleAddsAnArrayTableAtTheEnd() {
        let result = ConfigWriter.appendingArrayTable("rule", entries: [("app", .string("Slack")), ("space", .integer(3))], to: "apply_rules_at_launch = true\n")
        XCTAssertEqual(result, "apply_rules_at_launch = true\n\n[[rule]]\napp = \"Slack\"\nspace = 3\n")
        let parsed = WindowRuleParser.parse(TOMLLite.parse(result))
        XCTAssertEqual(parsed.rules.first?.app, "Slack")
        XCTAssertEqual(parsed.rules.first?.space, .index(3))
    }

    func testRemovingARuleKeepsTheOthersAndComments() {
        let text = """
        # rules
        [[rule]]
        app = "Slack"
        space = 3

        # my second rule
        [[rule]]
        app = "Mail"
        space = 2

        [tiling]
        inner_gap = 4
        """
        let removed = ConfigWriter.removingArrayTable("rule", atLine: 2, from: text)
        XCTAssertEqual(removed, "# rules\n\n# my second rule\n[[rule]]\napp = \"Mail\"\nspace = 2\n\n[tiling]\ninner_gap = 4")
        XCTAssertEqual(WindowRuleParser.parse(TOMLLite.parse(removed)).rules.map(\.app), ["Mail"])
    }

    func testRemovingTheLastRule() {
        let text = "[tiling]\ninner_gap = 4\n\n[[rule]]\napp = \"Slack\"\nspace = 3\n"
        let removed = ConfigWriter.removingArrayTable("rule", atLine: 4, from: text)
        XCTAssertTrue(WindowRuleParser.parse(TOMLLite.parse(removed)).rules.isEmpty)
        XCTAssertTrue(removed.contains("inner_gap = 4"))
    }

    func testWrongLineOrNameChangesNothing() {
        let text = "[[rule]]\napp = \"Slack\"\nspace = 3\n"
        XCTAssertEqual(ConfigWriter.removingArrayTable("rule", atLine: 2, from: text), text)
        XCTAssertEqual(ConfigWriter.removingArrayTable("shortcut", atLine: 1, from: text), text)
        XCTAssertEqual(ConfigWriter.removingArrayTable("rule", atLine: 99, from: text), text)
    }
}

@MainActor
final class RuleDraftTests: XCTestCase {

    private func entries(_ draft: RuleDraft) -> [String] {
        if case .success(let entries) = draft.entries() {
            return entries.map { "\($0.key)=\(ConfigWriter.serialize($0.value))" }
        }
        return []
    }

    func testFormBecomesTheEntriesOfARule() {
        var draft = RuleDraft()
        draft.app = " Slack "
        draft.title = "^Huddle"
        draft.moveToSpace = true
        draft.spaceNumber = 3
        draft.floatChoice = .floating
        draft.allSpaces = true
        XCTAssertEqual(entries(draft), ["app=\"Slack\"", "title=\"^Huddle\"", "space=3", "float=true", "all_spaces=true"])
    }

    func testTheRuleWrittenFromTheFormReadsBackAsTheSameRule() {
        var draft = RuleDraft()
        draft.app = "Notes"
        draft.floatChoice = .tiled
        guard case .success(let entries) = draft.entries() else { return XCTFail("valid draft") }
        let text = ConfigWriter.appendingArrayTable("rule", entries: entries, to: "")
        let parsed = WindowRuleParser.parse(TOMLLite.parse(text))
        XCTAssertTrue(parsed.issues.isEmpty)
        XCTAssertEqual(parsed.rules.first?.app, "Notes")
        XCTAssertEqual(parsed.rules.first?.floating, false)
    }

    func testMissingPartsAreRejectedWithAMessage() {
        var noMatcher = RuleDraft(); noMatcher.allSpaces = true
        XCTAssertEqual(noMatcher.entries().failureValue, .noMatcher)

        var noAction = RuleDraft(); noAction.app = "Slack"
        XCTAssertEqual(noAction.entries().failureValue, .noAction)

        var badTitle = RuleDraft(); badTitle.app = "Slack"; badTitle.title = "(oops"; badTitle.allSpaces = true
        XCTAssertEqual(badTitle.entries().failureValue, .invalidTitle)
        XCTAssertFalse(RuleDraftError.invalidTitle.message.isEmpty)
    }

    /// Changing a rule in Settings starts from its fields and writes the same rule back when nothing changed
    func testAnExistingRuleOpensWithItsFieldsAndIsWrittenBackUnchanged() {
        let text = "[[rule]]\napp = \"Slack\"\nbundle = \"com.tinyspeck.slackmacgap\"\ntitle = \"^Huddle\"\nspace = 3\nfloat = false\nalways_on_top = true\n"
        let rule = WindowRuleParser.parse(TOMLLite.parse(text)).rules[0]
        let draft = RuleDraft(rule: rule)
        XCTAssertEqual(draft.app, "Slack")
        XCTAssertEqual(draft.bundle, "com.tinyspeck.slackmacgap")
        XCTAssertTrue(draft.moveToSpace)
        XCTAssertEqual(draft.spaceNumber, 3)
        XCTAssertEqual(draft.floatChoice, .tiled)
        XCTAssertTrue(draft.alwaysOnTop)
        guard case .success(let entries) = draft.entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(ConfigWriter.replacingArrayTable("rule", atLine: 1, entries: entries, in: text), text)
    }

    func testAChangedRuleReplacesItsEntryInPlace() {
        let text = "# rules\n[[rule]]  # chat\napp = \"Slack\"\nspace = 3\n\n[[rule]]\napp = \"Mail\"\nspace = 2\n"
        let changed = ConfigWriter.replacingArrayTable("rule", atLine: 2, entries: [("app", .string("Slack")), ("float", .bool(true))], in: text)
        XCTAssertEqual(changed, "# rules\n[[rule]]  # chat\napp = \"Slack\"\nfloat = true\n\n[[rule]]\napp = \"Mail\"\nspace = 2\n")
        XCTAssertEqual(ConfigWriter.replacingArrayTable("rule", atLine: 3, entries: [], in: text), text, "not a header: unchanged")
    }

    func testARuleReadsAsItsAppAndWhatItDoes() {
        var rule = WindowRule(line: 1)
        rule.app = "Slack"
        rule.titlePattern = "^Huddle"
        rule.space = .index(3)
        rule.floating = true
        rule.allSpaces = true
        let text = RuleText(rule: rule)
        XCTAssertEqual(text.title, "Slack")
        XCTAssertEqual(text.explanation, "titled /^Huddle/ · opens on space 3 · outside the layout (floating) · assigned to all spaces")
        var byTitle = WindowRule(line: 1)
        byTitle.titlePattern = "Picture in Picture"
        byTitle.alwaysOnTop = true
        XCTAssertEqual(RuleText(rule: byTitle).title, "Windows titled /Picture in Picture/")
        XCTAssertEqual(RuleText(rule: byTitle).explanation, "always on top")
    }
}

private extension Result {
    var failureValue: Failure? { if case .failure(let error) = self { return error }; return nil }
}

/// Rules that name a space on a display
final class RuleSpaceChoiceTests: XCTestCase {
    private let config = AppConfig.from(TOMLLite.parse(
        "[[space]]\nid = \"CHAT\"\nname = \"Chat\"\n\n[[space]]\nid = \"FIN\"\nname = \"Work\"\n")).config

    private func space(_ id: Int, _ stableID: String, display: Int, position: Int, type: Space.SpaceType = .bsp) -> Space {
        var space = Space(id: id, index: id, label: "", type: type, display: display, hasFocus: false, isVisible: false)
        space.stableID = stableID
        space.displayPosition = position
        return space
    }

    /// The second display is unplugged: Chat hangs on the main display, Work is gone and offered by its name
    func testTheFormOffersThePresentSpacesAndTheNamesOfAbsentOnes() {
        let spaces = [space(1, "A", display: 1, position: 1), space(2, "CHAT", display: 1, position: 2),
                      space(3, "FULL", display: 1, position: 3, type: .fullscreen)]
        let choices = RuleSpaceChoice.choices(spaces: spaces, config: config)
        XCTAssertEqual(choices.map(\.id), ["space:1", "space:2", "name:Work"], "full-screen spaces are left out")
        XCTAssertEqual(choices.map(\.name), [nil, "Chat", "Work"])
        XCTAssertEqual(choices[0].entries.map(\.value), [.integer(1), .integer(1)], "no name: number and display")
    }

    func testChoosingASpaceWritesWhatTheChoiceNames() {
        let choices = RuleSpaceChoice.choices(spaces: [space(1, "A", display: 1, position: 1), space(9, "B", display: 2, position: 3)], config: config)
        var draft = RuleDraft()
        draft.app = "Mail"
        draft.moveToSpace = true
        draft.send(to: choices[1].entries)
        XCTAssertEqual(draft.spaceNumber, 3)
        XCTAssertEqual(draft.display, .number(2))
        XCTAssertTrue(draft.sends(to: choices[1].entries))
        XCTAssertFalse(draft.sends(to: choices[0].entries))
        draft.send(to: choices[3].entries)
        XCTAssertEqual(draft.spaceName, "Work")
        XCTAssertNil(draft.display)
        XCTAssertTrue(draft.sends(to: [("space", .string("work"))]), "names compare without case")
    }

    func testARuleFromTheFileWithoutADisplayCountsOnTheMainDisplay() {
        var draft = RuleDraft()
        draft.spaceNumber = 1
        XCTAssertTrue(draft.sends(to: [("space", .integer(1)), ("display", .integer(1))]))
        XCTAssertFalse(draft.sends(to: [("space", .integer(1)), ("display", .integer(2))]))
    }
}

@MainActor
final class RuleDisplayTests: XCTestCase {

    private let studio = DisplayFacts(name: "Superwide 57", kind: .external, uuid: "D1", usableSize: CGSize(width: 7680, height: 2129),
                                      pixelWidth: 7680, scale: 1, diagonal: 57)
    private let ipad = DisplayFacts(name: "Sidecar Display (AirPlay)", kind: .sidecar, uuid: "D2", usableSize: CGSize(width: 1210, height: 756),
                                    pixelWidth: 2420, scale: 2, diagonal: 11)

    private func space(_ id: Int, index: Int, display: Int, position: Int) -> Space {
        Space(id: id, index: index, label: "", type: .float, display: display, hasFocus: id == 11, isVisible: id == 11 || id == 21,
              stableID: "uuid-\(id)", displayPosition: position, displayIdentifier: display == 1 ? "D1" : "D2")
    }

    private var twoDisplays: SpaceSnapshot {
        SpaceSnapshot(spaces: [space(11, index: 1, display: 1, position: 1), space(12, index: 2, display: 1, position: 2),
                               space(21, index: 3, display: 2, position: 1)], windows: [])
    }

    func testTheDisplayIsFoundByNumberOrNameAndIsTheMainOneOtherwise() {
        let manager = RuleManager()
        let connected = [studio, ipad]
        let engine = RuleEngine(manager: manager, store: SpaceStore(manager: manager, windowExists: { _ in false }), bundleID: { _ in nil }, displays: { connected })
        XCTAssertEqual(engine.displayNumber(for: nil, in: twoDisplays), 1, "the main display")
        XCTAssertEqual(engine.displayNumber(for: .number(2), in: twoDisplays), 2)
        XCTAssertEqual(engine.displayNumber(for: .name("sidecar display (airplay)"), in: twoDisplays), 2)
        XCTAssertEqual(engine.displayNumber(for: .name("LG UltraFine"), in: twoDisplays), 1, "not connected: the main display")
        XCTAssertEqual(engine.displayNumber(for: .number(5), in: twoDisplays), 1)
        XCTAssertEqual(twoDisplays.space(number: 1, onDisplay: 2)?.id, 21)
    }

    func testARuleNamesItsSpaceAndFindsItAfterTheNumbersShifted() {
        let manager = RuleManager()
        let names = ["uuid-21": "Chat"]
        let engine = RuleEngine(manager: manager, store: SpaceStore(manager: manager, windowExists: { _ in false }), bundleID: { _ in nil },
                                displays: { [self.studio, self.ipad] }, spaceName: { $0.stableID.flatMap { names[$0] } })
        XCTAssertEqual(try engine.targetSpace(.name("chat"), display: nil, in: twoDisplays).get().id, 21)
        // The second display's space came up on the main display after a restart: the name still finds it
        let moved = SpaceSnapshot(spaces: [space(11, index: 1, display: 1, position: 1), space(21, index: 2, display: 1, position: 2),
                                           space(12, index: 3, display: 2, position: 1)], windows: [])
        XCTAssertEqual(try engine.targetSpace(.name("Chat"), display: nil, in: moved).get().id, 21)
        XCTAssertThrowsError(try engine.targetSpace(.name("Travel"), display: nil, in: moved).get()) {
            XCTAssertEqual($0 as? RuleEngine.MissingSpace, .name("Travel", count: 0))
        }
        XCTAssertThrowsError(try engine.targetSpace(.index(3), display: .number(2), in: twoDisplays).get()) {
            XCTAssertEqual($0 as? RuleEngine.MissingSpace, .number(3))
        }
    }

    func testASpaceNameIsReadAndTakesNoDisplay() {
        let parsed = WindowRuleParser.parse(TOMLLite.parse("""
        [[rule]]
        app = "Messages"
        space = "Chat"

        [[rule]]
        app = "Mail"
        space = "Chat"
        display = 2
        """))
        XCTAssertEqual(parsed.rules.first?.space, .name("Chat"))
        XCTAssertEqual(parsed.issues.map(\.line), [5])
        XCTAssertTrue(parsed.issues.first?.message.contains("display only goes with a space number") ?? false)
        let draft = RuleDraft(rule: parsed.rules[0])
        XCTAssertEqual(draft.spaceName, "Chat", "Settings keeps the name")
        XCTAssertTrue(((try? draft.entries().get()) ?? []).contains { $0.key == "space" && $0.value == .string("Chat") })
    }

    func testDisplayIsReadAndNeedsASpace() {
        let parsed = WindowRuleParser.parse(TOMLLite.parse("""
        [[rule]]
        app = "Music"
        space = 1
        display = "Sidecar Display (AirPlay)"

        [[rule]]
        app = "Notes"
        display = 2
        float = true
        """))
        XCTAssertEqual(parsed.rules.first?.display, .name("Sidecar Display (AirPlay)"))
        XCTAssertEqual(parsed.issues.count, 1)
        XCTAssertTrue(parsed.issues[0].message.contains("needs space as well"))
        XCTAssertEqual(RuleDraft(rule: parsed.rules[0]).display, .name("Sidecar Display (AirPlay)"), "Settings keeps the display")
    }
}

@MainActor
final class OwnWindowRulesTests: XCTestCase {

    func testRulesForTilingBudSetItsWindowsLevelAndSpaces() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        var rule = WindowRule(line: 1)
        rule.app = "TilingBud"
        rule.alwaysOnTop = true
        rule.allSpaces = true
        OwnWindowRules.apply(OwnWindowRules.outcome(for: window, rules: [rule]), to: window)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))

        OwnWindowRules.apply(OwnWindowRules.outcome(for: window, rules: []), to: window)
        XCTAssertEqual(window.level, .normal, "without the rule the window is normal again")
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
    }

    func testRulesForOtherAppsLeaveItAlone() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        var rule = WindowRule(line: 1)
        rule.app = "Safari"
        rule.alwaysOnTop = true
        XCTAssertTrue(OwnWindowRules.outcome(for: window, rules: [rule]).isEmpty)
    }
}

final class AppRulesTests: XCTestCase {

    func testRemovingTheLastOptionRemovesTheRule() {
        let text = "[[rule]]\napp = \"Mail\"\nfloat = true\n\n[[rule]]\napp = \"Notes\"\nfloat = true\nborder = false\n"
        let withoutMail = AppRules.removing("float", forApp: "Mail", in: text)
        XCTAssertEqual(WindowRuleParser.parse(TOMLLite.parse(withoutMail)).rules.map(\.app), ["Notes"])
        let notes = AppRules.removing("float", forApp: "Notes", in: withoutMail)
        XCTAssertEqual(AppRules.appRule("Notes", in: WindowRuleParser.parse(TOMLLite.parse(notes)).rules)?.border, false)
    }

    func testARuleWithoutBorderIsValidAndCombines() {
        let parsed = WindowRuleParser.parse(TOMLLite.parse("[[rule]]\napp = \"Zoom\"\nborder = false\n"))
        XCTAssertTrue(parsed.issues.isEmpty, "\(parsed.issues)")
        let outcome = RuleOutcome.combine(parsed.rules, for: RuleContext(app: "zoom", bundleID: nil, title: ""))
        XCTAssertEqual(outcome.border, false)
    }
}

final class RuleProgramPathTests: XCTestCase {
    private func context(_ path: String?) -> RuleContext {
        RuleContext(app: "LuLu", bundleID: nil, title: "", executablePath: path)
    }

    func testAnAppGivenAsAPathMatchesTheWindowsOfThatProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let program = folder.appendingPathComponent("lulu")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: program.path, contents: Data())
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertTrue(WindowRule.app(program.path, matches: context(program.path)))
        XCTAssertTrue(WindowRule.app(link.path, matches: context(program.path)), "a link is followed")
        XCTAssertTrue(WindowRule.app("/Applications/Foo.app", matches: context("/Applications/Foo.app/Contents/MacOS/Foo")),
                      "a program inside the bundle")
        XCTAssertFalse(WindowRule.app("/Applications/Foo", matches: context("/Applications/Foobar/x")), "not a prefix of a name")
        XCTAssertFalse(WindowRule.app(program.path, matches: context(nil)), "the program is not known")
        XCTAssertTrue(WindowRule.app("lulu", matches: context(nil)), "a name compares with the app's name")
        XCTAssertEqual(WindowRule.isPath("~/bin/lulu"), true)
    }
}

final class RuleListOrderTests: XCTestCase {
    func testAnAppsRulesStandTogetherAlphabeticallyWithTheOthersLast() {
        var mail = WindowRule(line: 1); mail.app = "Mail"
        var money = WindowRule(line: 5); money.app = "Numbers"
        var titled = WindowRule(line: 9); titled.titlePattern = "Zoom"
        var moneyAgain = WindowRule(line: 12); moneyAgain.app = "numbers"
        var calendar = WindowRule(line: 20); calendar.app = "Calendar"
        let ordered = WindowRule.listOrder([mail, money, titled, moneyAgain, calendar])
        XCTAssertEqual(ordered.map(\.line), [20, 1, 5, 12, 9], "both spellings together in the file's order, the rule without an app last")
    }
}
