// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandTests.swift
//  TilingBudTests
//
//  The command language: parsing (new form, earlier action names, quoting), execution against a fake
//  backend and the JSON documents of the queries.
//

import XCTest
@testable import TilingBud

final class CommandParserTests: XCTestCase {

    func testAppKeyAndModeCommandsParseAndWriteBackTheSame() throws {
        let cases: [(String, Command)] = [
            ("app --open iTerm", .openApp(AppOpening(app: "iTerm"))),
            ("app --open \"Visual Studio Code\" --file ~/notes.md", .openApp(AppOpening(app: "Visual Studio Code", file: "~/notes.md"))),
            ("app --open Safari --url https://example.com --new", .openApp(AppOpening(app: "Safari", url: "https://example.com", newInstance: true))),
            ("app --open com.apple.Terminal --args --login -v", .openApp(AppOpening(app: "com.apple.Terminal", arguments: ["--login", "-v"]))),
            ("key --send cmd+t", .sendKey(KeyCombo.parse("cmd+t")!)),
            ("key --type \"hello world\"", .typeText("hello world")),
            ("shortcuts --mode resize", .setShortcutMode("resize")),
            ("shortcuts --mode default", .setShortcutMode(nil)),
            ("query --shortcuts", .queryShortcuts),
            ("space --layout-save mail", .saveLayoutPreset(LayoutSaving(name: "mail"))),
            ("space --layout-save mail --replace", .saveLayoutPreset(LayoutSaving(name: "mail", replace: true))),
            ("space --layout-save tb --no-details --no-open --float-others --open-at-launch --no-keep 3",
             .saveLayoutPreset(LayoutSaving(name: "tb", keepsDetails: false, opensApps: false, floatsOthers: true, opensAtLaunch: true,
                                            keepsForSpace: false, space: 3))),
            ("space --layout-apply \"Deep Work\"", .applyLayoutPreset("Deep Work", space: nil)),
            ("space --layout-apply tb 4", .applyLayoutPreset("tb", space: 4)),
            ("space --layout-open Code", .openLayoutPlace(app: "Code", space: nil)),
            ("space --layout-open com.microsoft.VSCode 2", .openLayoutPlace(app: "com.microsoft.VSCode", space: 2)),
            ("space --layout-clear", .clearLayoutPreset(space: nil)),
            ("space --layout-clear 3", .clearLayoutPreset(space: 3)),
            ("space --overview", .showOverview(space: nil)),
            ("space --overview 2", .showOverview(space: 2)),
            ("space --layout-choose", .chooseLayoutPreset),
            ("space --layout-save", .askToSaveLayoutPreset),
        ]
        for (text, command) in cases {
            XCTAssertEqual(try CommandParser.parse(text), command, text)
            XCTAssertEqual(try CommandParser.parse(command.text), command, command.text)
        }
        XCTAssertEqual(try CommandParser.parse("key --type hello world"), .typeText("hello world"))
        XCTAssertThrowsError(try CommandParser.parse("space --layout-save mail.v2"), "a dot would end the name in slot")
        XCTAssertThrowsError(try CommandParser.parse("space --layout-apply"))
        for bad in ["app --open", "app --open X --file a --url b", "app --open X --args", "key --send cmd+nokey", "key --type", "shortcuts --mode", "app --start X"] {
            XCTAssertThrowsError(try CommandParser.parse(bad), bad)
        }
    }

    private func parse(_ text: String) throws -> Command { try CommandParser.parse(text) }

    private func usageMessage(_ text: String) -> String {
        do {
            _ = try parse(text)
            return "parsed"
        } catch {
            return error.localizedDescription
        }
    }

    func testEveryCommandForm() throws {
        let expected: [String: Command] = [
            "space --focus 3": .focusSpace(.index(3)),
            "space --focus next": .focusSpace(.next),
            "space --focus prev": .focusSpace(.prev),
            "space --focus 1 --display 2": .focusSpace(.index(1), display: .number(2)),
            "space --focus next --display prev": .focusSpace(.next, display: .prev),
            "window --space 1 --display next --follow": .moveWindow(to: .index(1), follow: true, wholeApp: false, windowID: nil, display: .next),
            "space --create": .createSpace,
            "space --destroy": .destroySpace(nil),
            "space --destroy 4": .destroySpace(4),
            "space --tile": .tileSpace(nil),
            "space --tile 2": .tileSpace(2),
            "space --balance": .balanceSpace,
            "space --toggle auto-balance": .toggleAutoBalance,
            "space --toggle control-bar": .toggleControlBar,
            "window --space 3": .moveWindow(to: .index(3), follow: nil, wholeApp: false, windowID: nil),
            "window --space next --follow": .moveWindow(to: .next, follow: true, wholeApp: false, windowID: nil),
            "window --space prev --no-follow --app": .moveWindow(to: .prev, follow: false, wholeApp: true, windowID: nil),
            "window --space 2 --id 4711": .moveWindow(to: .index(2), follow: nil, wholeApp: false, windowID: 4711),
            "window --toggle float": .toggleFloat(),
            "window --toggle float --app": .toggleFloat(app: true),
            "window --toggle float --id 4711": .toggleFloat(windowID: 4711),
            "window --toggle float --app --id 3": .toggleFloat(app: true, windowID: 3),
            "window --toggle all-spaces": .toggleAllSpaces(),
            "window --toggle all-spaces --id 8": .toggleAllSpaces(windowID: 8),
            "window --toggle float --grid 29:4:1:1:2:27": .toggleFloat(grid: FloatingPlacement.Grid("29:4:1:1:2:27")),
            "window --menu": .windowMenu,
            "window --focus 4711": .focusWindow(.id(4711)),
            "window --focus west": .focusWindow(.direction(.west)),
            "window --swap east": .swapWindow(.direction(.east)),
            "window --warp north": .warpWindow(.direction(.north)),
            "window --focus recent": .focusWindow(.recent),
            "window --focus next": .focusWindow(.next),
            "window --focus index:3": .focusWindow(.index(3)),
            "window --swap index:1": .swapWindow(.index(1)),
            "window --focus prev": .focusWindow(.prev),
            "window --focus first": .focusWindow(.first),
            "window --focus last": .focusWindow(.last),
            "window --focus mouse": .focusWindow(.mouse),
            "window --swap recent": .swapWindow(.recent),
            "window --warp 4711": .warpWindow(.id(4711)),
            "window --resize south -40": .resizeWindow(.south, points: -40),
            "space --layout main": .setLayout(.mode(.main), space: nil),
            "space --layout off 3": .setLayout(.mode(.off), space: 3),
            "space --layout next": .setLayout(.next, space: nil),
            "space --layout recent": .setLayout(.recent, space: nil),
            "space --layout reset": .setLayout(.reset, space: nil),
            "space --layout save": .setLayout(.save, space: nil),
            "window --promote": .promoteWindow,
            "space --rotate 270": .rotateSpace(270),
            "space --mirror x": .mirrorSpace(.vertical),
            "space --mirror y": .mirrorSpace(.horizontal),
            "space --mirror y-axis": .mirrorSpace(.horizontal),
            "window --insert south": .preselect(.south),
            "window --toggle zoom-parent": .toggleZoom(fullscreen: false),
            "window --toggle zoom-fullscreen": .toggleZoom(fullscreen: true),
            "window --toggle split": .toggleSplit,
            "window --grid 1:2:0:0:1:1": .gridWindow(FloatingPlacement.Grid("1:2:0:0:1:1")!),
            "window --center": .centerWindow,
            "window --move 40 -20": .moveWindowBy(dx: 40, dy: -20),
            "window --close": .closeWindow(nil),
            "space --focus recent": .focusSpace(.recent),
            "space --toggle gaps": .toggleGaps,
            "space --inner-gap 7": .setSpaceGaps(inner: .points(7), outer: nil),
            "space --outer-gap +2": .setSpaceGaps(inner: nil, outer: .by(2)),
            "space --inner-gap 0 --outer-gap 0": .setSpaceGaps(inner: .points(0), outer: .points(0)),
            "space --outer-gap reset --inner-gap -1.5": .setSpaceGaps(inner: .by(-1.5), outer: .reset),
            "display --focus next": .focusDisplay(.next),
            "display --focus recent": .focusDisplay(.recent),
            "display --focus 2": .focusDisplay(.number(2)),
            "window --display next": .moveWindowToDisplay(.next, follow: nil),
            "window --display 2 --follow": .moveWindowToDisplay(.number(2), follow: true),
            "window --close --id 12": .closeWindow(12),
            "window --minimize": .minimizeWindow(nil, minimized: true),
            "window --deminimize --id 12": .minimizeWindow(12, minimized: false),
            "window --swap main": .swapWithMain,
            "window --focus stack.next": .focusWindow(.stack(next: true)),
            "window --focus stack.prev": .focusWindow(.stack(next: false)),
            "window --focus floating.next": .focusWindow(.floating(next: true)),
            "window --focus floating.prev": .focusWindow(.floating(next: false)),
            "space --raise-floating": .raiseFloating,
            "space --main-count +1": .changeMainCount(1),
            "space --main-count -1": .changeMainCount(-1),
            "space --main-ratio +0.05": .changeMainRatio(0.05),
            "space --main-ratio -0.05": .changeMainRatio(-0.05),
            "query --spaces": .querySpaces(fields: []),
            "query --spaces index,label": .querySpaces(fields: ["index", "label"]),
            "query --displays": .queryDisplays(fields: []),
            "window --ratio 0.7": .setRatio(0.7, relative: false),
            "window --focus term": .focusWindow(.label("term")),
            "window --label term": .labelWindow("term"),
            "window --stack west": .stackWindow(.direction(.west)),
            "window --stack 4711": .stackWindow(.id(4711)),
            "window --unstack": .unstackWindow,
            "window --toggle native-fullscreen": .toggleNativeFullScreen(windowID: nil),
            "window --toggle native-fullscreen --id 7": .toggleNativeFullScreen(windowID: 7),
            "window --toggle expose": .toggleMissionControl(.expose),
            "space --swap 5": .swapSpace(.index(5)),
            "space --move next": .moveSpaceContent(.next),
            "space --swap Mail": .swapSpace(.name("Mail")),
            "space --toggle show-desktop": .toggleMissionControl(.showDesktop),
            "space --toggle mission-control": .toggleMissionControl(.missionControl),
            "rules --add app=Finder float=true": .addRule(["app=Finder", "float=true"], oneShot: false),
            "rules --add --one-shot app=Finder space=2": .addRule(["app=Finder", "space=2"], oneShot: true),
            "rules --remove 2": .removeRule("2"),
            "rules --add app=\"Visual Studio Code\" float=true": .addRule(["app=Visual Studio Code", "float=true"], oneShot: false),
            "query --rules": .queryRules,
            "window --label": .labelWindow(nil),
            "space --label Mail": .labelSpace("Mail"),
            "space --label": .labelSpace(nil),
            "window --ratio +0.05": .setRatio(0.05, relative: true),
            "window --ratio -0.1": .setRatio(-0.1, relative: true),
            "window --ratio next": .stepRatio(forward: true),
            "window --ratio prev": .stepRatio(forward: false),
            "window --height next": .stepHeight(forward: true),
            "window --height 0.6": .setHeight(0.6, relative: false),
            "window --height -0.1": .setHeight(-0.1, relative: true),
            "query --displays index,spaces": .queryDisplays(fields: ["index", "spaces"]),
            "query --windows": .queryWindows(space: nil, fields: []),
            "query --windows id,app --space 2": .queryWindows(space: 2, fields: ["id", "app"]),
            "query --windows --space 2": .queryWindows(space: 2, fields: []),
            "query --windows --all": .queryWindows(space: nil, fields: [], all: true),
            "query --windows id,level --all --space 2": .queryWindows(space: 2, fields: ["id", "level"], all: true),
            "query --capabilities": .queryCapabilities,
            "config --reload": .reloadConfig,
            "rules --apply": .applyRules,
            "refresh": .refresh,
            "doctor": .doctor,
        ]
        for (text, command) in expected {
            XCTAssertEqual(try parse(text), command, text)
            XCTAssertEqual(try parse(command.text), command, "the canonical text of \(text) parses to the same command")
            XCTAssertFalse(command.title.isEmpty)
        }
    }


    func testWidthStepsCountFromTheNearestStepAndWrap() {
        let steps = [0.5, 0.667, 0.333]
        XCTAssertEqual(CommandExecutor.step(from: 0.5, through: steps, forward: true), 0.667)
        XCTAssertEqual(CommandExecutor.step(from: 0.667, through: steps, forward: true), 0.333)
        XCTAssertEqual(CommandExecutor.step(from: 0.333, through: steps, forward: true), 0.5, "wraps at the end")
        XCTAssertEqual(CommandExecutor.step(from: 0.6, through: steps, forward: true), 0.333, "0.667 is nearest to 0.6")
        XCTAssertEqual(CommandExecutor.step(from: 0.5, through: steps, forward: false), 0.333, "back wraps to the last")
    }

    func testASpaceIsNamedByItsName() throws {
        XCTAssertEqual(try parse("space --focus Work"), .focusSpace(.name("Work")))
        XCTAssertEqual(try parse("window --space 'Work and Projects' --follow"),
                       .moveWindow(to: .name("Work and Projects"), follow: true, wholeApp: false, windowID: nil))
        XCTAssertEqual(Command.moveWindow(to: .name("Work and Projects"), follow: nil, wholeApp: false, windowID: nil).text,
                       "window --space \"Work and Projects\"", "a name with spaces is quoted, so it reads back")
    }

    func testUnknownDomainFlagOrValueNamesTheProblemAndTheUsage() {
        XCTAssertTrue(usageMessage("fly --high").contains("unknown domain \"fly\""))
        let flag = usageMessage("window --spac 3")
        XCTAssertTrue(flag.contains("\"--spac\""), flag)
        XCTAssertTrue(flag.contains("window --space <index|next|prev|recent>"), "lists the flags of window: \(flag)")
        XCTAssertTrue(usageMessage("space --focus 0").contains("unknown target"))
        XCTAssertTrue(usageMessage("space --toggle colours").contains("unknown value \"colours\""))
        XCTAssertTrue(usageMessage("space --focus 2 3").contains("unexpected \"3\""))
        XCTAssertTrue(usageMessage("window --space").contains("needs a value"))
        XCTAssertTrue(usageMessage("window --space 2 --id x").contains("positive number"))
        XCTAssertTrue(usageMessage("").contains("empty command"))
        XCTAssertTrue(usageMessage("switch_space:2").contains("unknown domain"), "the action names of earlier versions are gone")
    }

    func testWordsAreSplitLikeAShell() throws {
        XCTAssertEqual(try CommandParser.tokenize("window  --space 3"), ["window", "--space", "3"])
        XCTAssertEqual(try CommandParser.tokenize(#"rules --app "Visual Studio Code" 'it''s'"#),
                       ["rules", "--app", "Visual Studio Code", "its"])
        XCTAssertEqual(try CommandParser.tokenize(#"a "" b"#), ["a", "", "b"], "an empty quoted word stays a word")
        XCTAssertEqual(try CommandParser.tokenize("   "), [])
        XCTAssertThrowsError(try CommandParser.tokenize(#"window --space "3"#))
    }
}

// MARK: - Executor

/// Backend that records what it was asked to do
@MainActor
final class CommandManager: TilingManagerProtocol {
    var name: String { "command fake" }
    var isAvailable: Bool { true }
    var spaces: [Space] = []
    var windows: [Window] = []
    var capabilities: [Capability: CapabilityStatus] = [:]
    var calls: [String] = []
    var failSwitch = false
    var failFocus = false
    var failCreate = false

    func querySnapshot() async throws -> SpaceSnapshot {
        SpaceSnapshot(spaces: spaces.map { space in
            guard let own = space.stableID, let identifier = lent[own] else { return space }
            var standIn = space
            standIn.stableID = identifier
            standIn.isStandIn = true
            return standIn
        }, windows: windows)
    }
    func switchToSpace(index: Int) async throws {
        calls.append("switch \(index)")
        if failSwitch { throw TilingManagerError.operationFailed("the swipe did not arrive") }
    }
    func toggleNativeFullScreen(id: Int) async throws -> Bool {
        calls.append("fullscreen \(id)")
        return true
    }
    func showMissionControl(_ mode: MissionControlMode) async throws {
        calls.append("mission control \(mode.rawValue)")
    }
    func focusWindow(id: Int) async throws {
        calls.append("focus \(id)")
        if failFocus { throw TilingManagerError.windowNotFound }
    }
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
    func moveWindow(id: Int, toSpace spaceId: Int) async throws { calls.append("move \(id) to \(spaceId)") }
    func moveApplicationWindows(pid: Int, toSpace spaceId: Int) async throws -> [Int: WindowMoveResult] {
        calls.append("move app \(pid) to \(spaceId)")
        return [:]
    }
    func createSpace(onDisplay displayPosition: Int?) async throws -> Int {
        calls.append("create")
        if failCreate { throw TilingManagerError.operationFailed("no spaces bar") }
        return 99
    }
    func destroySpace(id: Int) async throws { calls.append("destroy \(id)") }
    func moveSpace(id: Int, toDisplay identifier: String) async throws { calls.append("move space \(id) to \(identifier)") }
    /// Lent identities by the space's own identifier; listed as the real backend lists them
    var lent: [String: String] = [:]
    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {
        calls.append("lend \(stableID ?? "-") to \(ownStableID)")
        lent[ownStableID] = stableID
    }
    func moveSpace(id: Int, toPosition position: Int) async throws { calls.append("move space \(id) to position \(position)") }
    func closeWindow(id: Int) async throws { calls.append("close \(id)") }
    func applyFrames(_ frames: [Int: CGRect]) async throws -> [Int: PlacementResult] {
        for (id, frame) in frames { calls.append("place \(id) \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))") }
        return [:]
    }
    func setWindowMinimized(id: Int, minimized: Bool) async throws { calls.append("\(minimized ? "minimize" : "restore") \(id)") }
    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        calls.append("all spaces \(pid) \(enabled) \(restoreSpaceID.map(String.init) ?? "-")")
    }
}

private func space(_ id: Int, index: Int, focus: Bool = false, type: Space.SpaceType = .float) -> Space {
    Space(id: id, index: index, label: "", type: type, display: 1, hasFocus: focus, isVisible: focus,
          stableID: "S\(id)")
}

private func window(_ id: Int, space: Int, app: String = "Mail", pid: Int = 10, focus: Bool = false, sticky: Bool = false) -> Window {
    Window(id: id, pid: pid, app: app, title: "t\(id)", space: space, frame: Window.WindowFrame(x: 1, y: 2, w: 300, h: 200),
           hasFocus: focus, state: .shown, isSticky: sticky)
}

/// A `bsp` layout with this floating policy that arranged the store's windows on the shown space, with the
/// configuration's layout settings
@MainActor
private func arrangingLayout(store: SpaceStore, config: ConfigStore, policy: FloatingPolicy? = nil) async -> LayoutManager {
    let placer = FakePlacer()
    let layout = LayoutManager(
        place: { placer.place($0) },
        readAttributes: { windows in
            Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false, isResizable: true))
            })
        },
        area: { _ in CGRect(x: 0, y: 25, width: 1000, height: 600) }, policy: policy ?? FloatingPolicy(), settle: .zero,
        currentFrame: { placer.frames[$0] }, isMouseDown: { false })
    layout.mode = { _ in .bsp }
    layout.settingsOfSpace = { [weak config] _ in config?.config.layoutSettings ?? LayoutSettings() }
    layout.handle(store.snapshot)
    await layout.waitUntilIdle()
    return layout
}

@MainActor
final class CommandExecutorTests: XCTestCase {

    private var manager: CommandManager!
    private var store: SpaceStore!
    private var config: ConfigStore!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        manager = CommandManager()
        // Spaces 1 to 4 with a full-screen space at 3; space 2 has the focus and the focused Mail window
        manager.spaces = [space(11, index: 1), space(12, index: 2, focus: true),
                          space(13, index: 3, type: .fullscreen), space(14, index: 4)]
        manager.windows = [window(5, space: 12, focus: true), window(6, space: 14, app: "Notes", pid: 20)]
        store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        config = ConfigStore(directory: directory)
        config.reload()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var executor: CommandExecutor { CommandExecutor(manager: manager, store: store, config: config) }

    func testASpaceNameFindsItsSpaceWhereverItIsAndMustBeUnique() async throws {
        let space4 = try XCTUnwrap(store.snapshot.spaces.first { $0.index == 4 })
        config.renameSpace(space4, to: "Work")
        let space1 = try XCTUnwrap(store.snapshot.spaces.first { $0.index == 1 })
        config.renameSpace(space1, to: "Misc")
        config.renameSpace(try XCTUnwrap(store.snapshot.spaces.first { $0.index == 2 }), to: "misc")

        try await executor.perform(.focusSpace(.name("work")))
        XCTAssertEqual(manager.calls.last, "switch 4")
        let unknown = await failure(.focusSpace(.name("Travel")))
        XCTAssertTrue(unknown?.contains("no space is named \"Travel\"") ?? false, unknown ?? "")
        let twice = await failure(.focusSpace(.name("Misc")))
        XCTAssertTrue(twice?.contains("2 spaces are named \"Misc\"") ?? false, twice ?? "")
    }

    func testChoosingAndSavingALayoutOpenTheirWindowForTheFocusedSpace() async throws {
        var custom = executor
        var shown: [String] = []
        custom.chooseLayout = { shown.append("choose \($0.index)") }
        custom.askToSaveLayout = { shown.append("save \($0.index)") }
        custom.showOverview = { shown.append("overview \($0.index)") }
        try await custom.perform(.chooseLayoutPreset)
        try await custom.perform(.askToSaveLayoutPreset)
        try await custom.perform(.showOverview(space: nil))
        let focused = try XCTUnwrap(store.focusedSpace)
        XCTAssertEqual(shown, ["choose \(focused.index)", "save \(focused.index)", "overview \(focused.index)"])
        let noOverview = await failure(.showOverview(space: nil))
        XCTAssertEqual(noOverview, "the overview cannot be shown")
        let missing = await failure(.chooseLayoutPreset)
        XCTAssertEqual(missing, "the saved layouts cannot be shown", "nothing to show them with")
    }

    private func failure(_ command: Command, with executor: CommandExecutor? = nil) async -> String? {
        do {
            try await (executor ?? self.executor).perform(command)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func testOpeningARunningAppFocusesItsWindowAndAnUnknownAppFails() async throws {
        var opened: [String] = []
        var executor = self.executor
        executor.apps.runningApps = { [AppLauncher.RunningApp(name: "Notes", bundleID: nil, url: URL(fileURLWithPath: "/System/Applications/Notes.app"), pid: 20)] }
        executor.apps.installedApps = { [URL(fileURLWithPath: "/Applications/iTerm.app")] }
        executor.apps.urlForBundleID = { _ in nil }
        executor.apps.open = { url, opening in opened.append("\(url.lastPathComponent) \(opening.file ?? "")") }
        try await executor.perform(.openApp(AppOpening(app: "notes")))
        XCTAssertEqual(manager.calls.last, "focus 6", "the running app comes forward through the focus path")
        try await executor.perform(.openApp(AppOpening(app: "Notes", file: "~/a.txt")))
        try await executor.perform(.openApp(AppOpening(app: "iTerm")))
        XCTAssertEqual(opened, ["Notes.app ~/a.txt", "iTerm.app "])
        do {
            try await executor.perform(.openApp(AppOpening(app: "Nonexistent")))
            XCTFail("an unknown app fails")
        } catch {
            XCTAssertEqual(error.localizedDescription, "no app named \"Nonexistent\" was found")
        }
    }

    func testKeysNeedAccessibilityAndModesGoToTheShortcuts() async throws {
        var sent: [String] = []
        var modes: [String?] = []
        var executor = self.executor
        executor.sendKey = { sent.append($0.description) }
        executor.typeText = { sent.append($0) }
        executor.setShortcutMode = { modes.append($0) }
        try await executor.perform(.sendKey(KeyCombo.parse("cmd+t")!))
        try await executor.perform(.typeText("hi"))
        try await executor.perform(.setShortcutMode("resize"))
        XCTAssertEqual(sent, ["cmd+t", "hi"])
        XCTAssertEqual(modes, ["resize"])
        executor.accessibilityMissing = { TilingManagerError.permissionDenied(.accessibility) }
        do {
            try await executor.perform(.sendKey(KeyCombo.parse("cmd+t")!))
            XCTFail("sending keys needs Accessibility")
        } catch {}
        XCTAssertEqual(sent.count, 2)
    }

    func testFocusWindowNeedsAKnownWindow() async throws {
        try await executor.perform(.focusWindow(.id(6)))
        XCTAssertEqual(manager.calls, ["focus 6"])
        let missing = await failure(.focusWindow(.id(99)))
        XCTAssertEqual(missing, "window 99 does not exist")
    }

    func testAFailureIsEnglishForTheToolAndInTheAppLanguageForTheApp() async throws {
        let reply = await executor.reply(to: CommandWire.Request(args: ["window", "--focus", "99"]))
        XCTAssertEqual(reply, .failure(.failed, "window 99 does not exist"), "the tool's output is the same on every system")

        let failure = CommandFailure(message: "no window has focus")
        XCTAssertEqual(failure.englishDescription, "no window has focus")
        var german = failure.text
        german.locale = Locale(identifier: "de")
        XCTAssertEqual(String(localized: german), "kein Fenster hat den Fokus", "the app shows it in its language")
    }

    func testFocusByDirectionTakesTheNearestWindowOfTheSpace() async throws {
        func placed(_ id: Int, x: Double, focus: Bool = false) -> Window {
            Window(id: id, pid: 10, app: "Mail", title: "", space: 12, frame: Window.WindowFrame(x: x, y: 0, w: 300, h: 300),
                   hasFocus: focus, state: .shown, isSticky: false)
        }
        manager.windows = [placed(5, x: 0, focus: true), placed(7, x: 700), placed(8, x: 310)]
        await store.refresh(force: true)
        try await executor.perform(.focusWindow(.direction(.east)))
        XCTAssertEqual(manager.calls, ["focus 8"], "the nearest to the east")
        manager.calls = []
        try await executor.perform(.focusWindow(.direction(.west)))
        XCTAssertEqual(manager.calls, [], "nothing to the west: nothing happens")
    }

    func testFocusByDirectionSeesWhereTheWindowsAreNow() async throws {
        func placed(_ id: Int, x: Double, focus: Bool = false) -> Window {
            Window(id: id, pid: 10, app: "Mail", title: "", space: 12, frame: Window.WindowFrame(x: x, y: 0, w: 300, h: 300),
                   hasFocus: focus, state: .shown, isSticky: false)
        }
        // 5 was in the middle and swapped to the right with 8; the snapshot still shows the old places
        manager.windows = [placed(7, x: 0), placed(5, x: 310, focus: true), placed(8, x: 620)]
        await store.refresh(force: true)
        var executor = self.executor
        let now: [Int: CGRect] = [7: CGRect(x: 0, y: 0, width: 300, height: 300), 8: CGRect(x: 310, y: 0, width: 300, height: 300),
                                  5: CGRect(x: 620, y: 0, width: 300, height: 300)]
        executor.currentFrame = { now[$0] }
        try await executor.perform(.focusWindow(.direction(.west)))
        XCTAssertEqual(manager.calls, ["focus 8"], "the window that took the middle place")
    }

    /// Space 12 with windows 5 (top left, focused), 7 (top right) and 8 (bottom left), all arranged
    private func selectorExecutor(focusOrder: [Int] = [], pointer: CGPoint? = nil) async -> CommandExecutor {
        func placed(_ id: Int, x: Double, y: Double, focus: Bool = false) -> Window {
            Window(id: id, pid: 10, app: "Mail", title: "", space: 12, frame: Window.WindowFrame(x: x, y: y, w: 300, h: 300),
                   hasFocus: focus, state: .shown, isSticky: false)
        }
        manager.windows = [placed(5, x: 0, y: 0, focus: true), placed(7, x: 400, y: 0), placed(8, x: 0, y: 400)]
        await store.refresh(force: true)
        let layout = LayoutManager(
            place: { frames in frames.mapValues { .placed(FrameResult(requested: $0, actual: $0)) } },
            readAttributes: { windows in Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)) }) },
            area: { _ in CGRect(x: 0, y: 0, width: 800, height: 800) }, policy: FloatingPolicy(), settle: .zero)
        layout.mode = { $0.id == 12 ? .bsp : .off }
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        var selecting = executor
        selecting.layout = { layout }
        selecting.focusOrder = { focusOrder }
        selecting.pointerLocation = { pointer }
        return selecting
    }

    func testTheArrangementOfASpaceIsSavedAppliedAndItsFreePlacesCleared() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Superwide 57", kind: .external, uuid: "O", usableSize: CGSize(width: 7680, height: 2113),
                                   pixelWidth: 7680, scale: 1, diagonal: 57)
        executor.displayOfSpace = { _ in (display, [display]) }

        let focused = try XCTUnwrap(self.store.focusedSpace)
        var notKept = LayoutSaving(name: "other")
        notKept.keepsForSpace = false
        _ = try await executor.perform(.saveLayoutPreset(notKept))
        XCTAssertNil(config.config.spaceEntry(of: focused)?.layoutPreset, "--no-keep leaves the space as it is")
        let saved = try await executor.perform(.saveLayoutPreset(LayoutSaving(name: "mail")))
        XCTAssertTrue((saved.message ?? "").contains("saved as layout mail"), saved.message ?? "")
        XCTAssertEqual(config.config.spaceEntry(of: focused)?.layoutPreset, "mail", "the space keeps what it was saved as")
        XCTAssertEqual(store.layouts["mail"]?.variants.first?.plan.orderedPlaces.count, 3)
        XCTAssertEqual(store.layouts["mail"]?.variants.first?.when, ["shape": .string("superwide")])
        XCTAssertEqual(store.layouts["mail"]?.opensApps, true, "saving opens what is missing unless --no-open says otherwise")
        let again = await failure(.saveLayoutPreset(LayoutSaving(name: "mail")), with: executor)
        XCTAssertTrue(again?.contains("--replace") == true, again ?? "")
        _ = try await executor.perform(.saveLayoutPreset(LayoutSaving(name: "mail", replace: true, opensApps: false, floatsOthers: true)))
        XCTAssertEqual(store.layouts["mail"].map { [$0.opensApps, $0.floatsOthers] }, [false, true])

        // The save window hands over the places as edited; a count that no longer fits saves nothing
        var edited = try XCTUnwrap(store.layouts["mail"]?.variants.first?.plan.orderedPlaces)
        edited[1].parks = true
        edited[1].title = "^Inbox"
        var request = LayoutSaving(name: "mail", replace: true)
        request.places = edited
        _ = try await executor.perform(.saveLayoutPreset(request))
        XCTAssertEqual(store.layouts["mail"]?.variants.first?.plan.orderedPlaces[1], edited[1])
        request.places = Array(edited.prefix(2))
        let changed = await failure(.saveLayoutPreset(request), with: executor)
        XCTAssertTrue(changed?.contains("changed while saving") == true, changed ?? "")

        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")]))]),
                       named: "notes")
        let applied = try await executor.perform(.applyLayoutPreset("notes", space: nil))
        XCTAssertTrue((applied.message ?? "").contains("wait for Notes"), applied.message ?? "")
        let missing = await failure(.applyLayoutPreset("gone", space: nil), with: executor)
        XCTAssertTrue(missing?.contains("no saved layout") == true, missing ?? "")
        let cleared = try await executor.perform(.clearLayoutPreset(space: nil))
        XCTAssertTrue((cleared.message ?? "").contains("no longer uses layout"), cleared.message ?? "")
        let nothing = await failure(.clearLayoutPreset(space: nil), with: executor)
        XCTAssertTrue(nothing?.contains("no saved layout") == true, nothing ?? "")
    }

    func testApplyingTellsWhatWasOpenedBroughtOverOrNotFound() {
        let report = LayoutOpener.Report(opened: ["Ledger"], broughtOver: ["Reminders"], notOpened: ["Ledger Pro"])
        XCTAssertEqual(CommandExecutor.notice(of: report, layout: "Work").map { String(localized: $0) },
                       "Work: Opened Ledger · Brought Reminders over from another space · Could not open Ledger Pro")
        XCTAssertNil(CommandExecutor.notice(of: LayoutOpener.Report(), layout: "Work"), "nothing to say when nothing was missing")
    }

    /// Applying keeps the layout in the space's entry, as Settings > Spaces shows it; stopping removes it
    func testAnAppliedLayoutIsKeptInTheConfigurationUntilItIsStopped() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Superwide 57", kind: .external, uuid: "O", usableSize: CGSize(width: 7680, height: 2113),
                                   pixelWidth: 7680, scale: 1, diagonal: 57)
        executor.displayOfSpace = { _ in (display, [display]) }
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail")]))]), named: "mail")
        let space = try XCTUnwrap(self.store.focusedSpace)

        _ = try await executor.perform(.applyLayoutPreset("mail", space: nil))
        XCTAssertEqual(config.config.spaceEntry(of: space)?.layoutPreset, "mail")
        let stopped = try await executor.perform(.clearLayoutPreset(space: nil))
        XCTAssertTrue((stopped.message ?? "").contains("no longer uses layout mail"), stopped.message ?? "")
        XCTAssertNil(config.config.spaceEntry(of: space)?.layoutPreset)
    }

    /// The bar's faint icon of a place whose app is hidden (Cmd-H) applies the layout again: the app is shown, nothing opened
    func testApplyingALayoutShowsAHiddenAppsWindowInsteadOfOpeningOne() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Studio Display", kind: .external, uuid: "S", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 5120, scale: 2, diagonal: 27)
        executor.displayOfSpace = { _ in (display, [display]) }
        var opened: [String] = []
        executor.apps.runningApps = { [.init(name: "Contacts", bundleID: nil, url: URL(fileURLWithPath: "/Applications/Contacts.app"), pid: 50)] }
        executor.apps.open = { _, opening in opened.append(opening.app) }
        executor.openNewWindow = { _ in opened.append("new window"); return true }
        let space = try XCTUnwrap(self.store.focusedSpace)
        manager.windows.append(Window(id: 300, pid: 50, app: "Contacts", title: "", space: space.id,
                                      frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300), hasFocus: false, state: .appHidden, isSticky: false))
        await self.store.refresh(force: true)
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Contacts")]))], opensApps: true),
                       named: "contacts")

        _ = try await executor.perform(.applyLayoutPreset("contacts", space: nil))
        XCTAssertTrue(manager.calls.contains("focus 300"), "\(manager.calls)")
        XCTAssertEqual(opened, [])
    }

    func testApplyingALayoutOpensWhatItsFreePlacesWaitFor() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Studio Display", kind: .external, uuid: "S", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 5120, scale: 2, diagonal: 27)
        executor.displayOfSpace = { _ in (display, [display]) }
        var timing = LayoutOpener.Timing()
        timing.step = .milliseconds(5)
        timing.start = .milliseconds(60)
        timing.window = .milliseconds(60)
        timing.ownWindow = .milliseconds(20)
        executor.layoutOpenerTiming = timing
        // Chrome and Notes run; iTerm starts when it is opened; the "New Window" entry gives the app a window
        var running: [String: pid_t] = ["Google Chrome": 30, "Notes": 31]
        var opened: [AppOpening] = []
        var nextID = 200
        let fake: CommandManager = manager
        func addWindow(_ pid: pid_t, _ app: String) {
            fake.windows.append(Window(id: nextID, pid: Int(pid), app: app, title: "", space: 12, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
                                       hasFocus: false, state: .shown, isSticky: false))
            nextID += 1
        }
        executor.apps.runningApps = { running.map { .init(name: $0.key, bundleID: nil, url: URL(fileURLWithPath: "/Applications/\($0.key).app"), pid: $0.value) } }
        executor.apps.installedApps = { [URL(fileURLWithPath: "/Applications/iTerm.app")] }
        executor.apps.urlForBundleID = { _ in nil }
        executor.apps.open = { url, opening in
            opened.append(opening)
            if opening.app == "iTerm", running["iTerm"] == nil {
                running["iTerm"] = 40
                addWindow(40, "iTerm")
            }
        }
        var newWindows = 0
        executor.openNewWindow = { pid in
            newWindows += 1
            addWindow(pid, pid == 30 ? "Google Chrome" : "Notes")
            return true
        }
        let places = [PlaceMatch(app: "Mail"), PlaceMatch(app: "Google Chrome", url: "https://example.com/board"), PlaceMatch(app: "iTerm"),
                      PlaceMatch(app: "Notes"), PlaceMatch(app: "Gone")]
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: places))], opensApps: true), named: "project")
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: places))]), named: "quiet")

        let result = try await executor.perform(.applyLayoutPreset("project", space: nil))
        XCTAssertEqual(opened.map(\.app), ["Google Chrome", "iTerm"], "the link opens in a new Chrome window, iTerm starts")
        XCTAssertEqual(opened.first?.url, "https://example.com/board")
        XCTAssertEqual(newWindows, 2, "Chrome and Notes run: each gets a new window")
        XCTAssertTrue((result.message ?? "").contains("not opened: Gone"), result.message ?? "")

        opened = []
        newWindows = 0
        _ = try await executor.perform(.applyLayoutPreset("quiet", space: nil))
        XCTAssertTrue(opened.isEmpty && newWindows == 0, "a layout that does not say so opens nothing")
    }

    /// The bar's faint icon of a free place opens that place as applying the layout does: a running editor opens the
    /// place's project in a window of its own, not only comes to the front
    func testOpeningOneFreePlaceOpensItsProject() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Studio Display", kind: .external, uuid: "S", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 5120, scale: 2, diagonal: 27)
        executor.displayOfSpace = { _ in (display, [display]) }
        var timing = LayoutOpener.Timing()
        timing.step = .milliseconds(5)
        timing.window = .milliseconds(60)
        executor.layoutOpenerTiming = timing
        var opened: [AppOpening] = []
        let fake: CommandManager = manager
        let code = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        executor.apps.runningApps = { [.init(name: "Code", bundleID: "com.microsoft.VSCode", url: code, pid: 60)] }
        executor.apps.urlForBundleID = { $0 == "com.microsoft.VSCode" ? code : nil }
        executor.apps.open = { _, opening in
            opened.append(opening)
            fake.windows.append(Window(id: 400, pid: 60, app: "Code", title: "", space: 12, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
                                       hasFocus: false, state: .shown, isSticky: false))
        }
        executor.openNewWindow = { _ in XCTFail("the project opens in a window of its own"); return true }
        let place = PlaceMatch(app: "Code", bundle: "com.microsoft.VSCode", project: "~/code/widgets")
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: [place]))]), named: "code")
        _ = try await executor.perform(.applyLayoutPreset("code", space: nil))
        XCTAssertTrue(opened.isEmpty, "the layout does not open apps on its own")

        let result = try await executor.perform(.openLayoutPlace(app: "com.microsoft.VSCode", space: nil))
        XCTAssertEqual(opened.map(\.file), ["~/code/widgets"])
        XCTAssertTrue((result.message ?? "").contains("opened Code"), result.message ?? "")
        let none = await failure(.openLayoutPlace(app: "Safari", space: nil), with: executor)
        XCTAssertTrue(none?.contains("waits for Safari") == true, none ?? "")
    }

    /// TilingBud starts: the space keeping a layout that opens at launch gets its missing app opened, not shown
    func testALayoutThatOpensAtLaunchOpensWhatTheSpaceKeepingItMisses() async throws {
        var executor = await selectorExecutor()
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Studio Display", kind: .external, uuid: "S", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 5120, scale: 2, diagonal: 27)
        executor.displayOfSpace = { _ in (display, [display]) }
        var timing = LayoutOpener.Timing()
        timing.step = .milliseconds(5)
        timing.start = .milliseconds(20)
        timing.window = .milliseconds(20)
        timing.ownWindow = .milliseconds(10)
        executor.layoutOpenerTiming = timing
        var opened: [String] = []
        executor.apps.runningApps = { [] }
        executor.apps.installedApps = { [URL(fileURLWithPath: "/Applications/iTerm.app")] }
        executor.apps.urlForBundleID = { _ in nil }
        executor.apps.open = { _, opening in opened.append(opening.app) }
        let places = (self.store.snapshot.windows.filter { $0.space == 12 }.map(\.app) + ["iTerm"]).map { PlaceMatch(app: $0) }
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: places))], opensAtLaunch: true), named: "start")
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: [PlaceMatch(app: "Gone")]))]), named: "quiet")
        let space = try XCTUnwrap(self.store.snapshot.spaces.first { $0.id == 12 })
        config.setSpaceValue(.string("start"), forKey: "layout_preset", of: space)
        manager.calls = []

        _ = await executor.openKeptLayoutsAtLaunch()
        XCTAssertEqual(opened, ["iTerm"], "only what the space misses")
        XCTAssertFalse(manager.calls.contains { $0.hasPrefix("switch") }, "the space is not shown")

        opened = []
        config.setSpaceValue(.string("quiet"), forKey: "layout_preset", of: space)
        _ = await executor.openKeptLayoutsAtLaunch()
        XCTAssertTrue(opened.isEmpty, "a layout that does not say so opens nothing at launch")
    }

    /// A place saved with the app's bundle ("iTerm2", "Code") is filled by a window the list names otherwise ("iTerm",
    /// "Visual Studio Code"): a restart opens nothing for it (it had opened a terminal and two editor windows)
    func testALayoutThatOpensAtLaunchKnowsItsWindowsByBundle() async throws {
        var executor = await selectorExecutor()
        executor.layout()?.bundleOf = { $0 == 10 ? "com.apple.mail" : nil }
        let store = LayoutStore(directory: directory.appendingPathComponent("layouts", isDirectory: true))
        executor.layoutStore = store
        let display = DisplayFacts(name: "Studio Display", kind: .external, uuid: "S", usableSize: CGSize(width: 2560, height: 1415),
                                   pixelWidth: 5120, scale: 2, diagonal: 27)
        executor.displayOfSpace = { _ in (display, [display]) }
        var opened: [String] = []
        executor.apps.runningApps = { [] }
        executor.apps.open = { _, opening in opened.append(opening.app) }
        let places = Array(repeating: PlaceMatch(app: "Apple Mail", bundle: "com.apple.mail"), count: 3)
        try store.save(SavedLayout(variants: [.init(plan: LayoutPlan(mode: .main, places: places))], opensAtLaunch: true), named: "start")
        let space = try XCTUnwrap(self.store.snapshot.spaces.first { $0.id == 12 })
        config.setSpaceValue(.string("start"), forKey: "layout_preset", of: space)

        let notOpened = await executor.openKeptLayoutsAtLaunch()
        XCTAssertEqual(opened, [])
        XCTAssertEqual(notOpened, [])
    }

    func testSelectorsPickTheWindowAndWrapAround() async throws {
        // In the layout's order, the one the bars show: the reading order of the first arrangement is 5, 8, 7
        let expected: [(WindowTarget, String)] = [(.next, "focus 8"), (.prev, "focus 7"), (.first, "focus 5"), (.last, "focus 7"),
                                                  (.recent, "focus 8"), (.mouse, "focus 7")]
        for (target, call) in expected {
            let selecting = await selectorExecutor(focusOrder: [5, 8, 7], pointer: CGPoint(x: 450, y: 10))
            manager.calls = []
            try await selecting.perform(.focusWindow(target))
            XCTAssertEqual(manager.calls, [call], "\(target)")
        }
    }

    /// Space 12 with the tiled window 5 (focused) and the floating windows 7 and 8; the window list has 8 in front of 7
    private func floatingExecutor(focusOrder: [Int], floatingApps: Set<String> = ["Phone", "Notes"]) async -> CommandExecutor {
        func placed(_ id: Int, app: String, focus: Bool = false) -> Window {
            Window(id: id, pid: id, app: app, title: "", space: 12, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
                   hasFocus: focus, state: .shown, isSticky: false)
        }
        manager.windows = [placed(5, app: "Mail", focus: focusOrder.first == 5 || focusOrder.isEmpty),
                           placed(7, app: "Phone", focus: focusOrder.first == 7), placed(8, app: "Notes", focus: focusOrder.first == 8)]
        await store.refresh(force: true)
        let policy = FloatingPolicy()
        policy.ruleOutcome = { window, _ in floatingApps.contains(window.app) ? true : nil }
        let layout = LayoutManager(
            place: { frames in frames.mapValues { .placed(FrameResult(requested: $0, actual: $0)) } },
            readAttributes: { windows in Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)) }) },
            area: { _ in CGRect(x: 0, y: 0, width: 800, height: 800) }, policy: policy, settle: .zero)
        layout.mode = { $0.id == 12 ? .bsp : .off }
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        var floating = executor
        floating.layout = { layout }
        floating.focusOrder = { focusOrder }
        floating.onScreenOrder = { [5, 8, 7] }
        return floating
    }

    /// Mail (5), Phone (7) and Notes (8) in a `scroll` row on the shown space 2, Mail focused
    private func scrollingExecutor(mode: LayoutMode = .scroll, focused: Int = 5,
                                   floating: Set<Int> = []) async -> (CommandExecutor, LayoutManager) {
        manager.windows = [5, 7, 8].map { id in
            Window(id: id, pid: id, app: "App \(id)", title: "", space: 12,
                   frame: Window.WindowFrame(x: Double(id) * 10, y: 0, w: 300, h: 300), hasFocus: id == focused, state: .shown, isSticky: false)
        }
        await store.refresh(force: true)
        let policy = FloatingPolicy()
        policy.ruleOutcome = { window, _ in floating.contains(window.id) ? true : nil }
        let layout = LayoutManager(
            place: { frames in frames.mapValues { .placed(FrameResult(requested: $0, actual: $0)) } },
            readAttributes: { windows in Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)) }) },
            area: { _ in CGRect(x: 0, y: 0, width: 800, height: 800) }, policy: policy, settle: .zero)
        layout.mode = { $0.id == 12 ? mode : .off }
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        var scrolling = executor
        scrolling.layout = { layout }
        return (scrolling, layout)
    }

    func testDirectionsGoThroughAStackedSpaceAndStopAtItsEnds() async throws {
        let (stacked, layout) = await scrollingExecutor(mode: .stacked)
        XCTAssertEqual(layout.windowLists[12]?.arranged, [5, 7, 8])
        for direction in [LayoutDirection.east, .south] {
            manager.calls = []
            try await stacked.perform(.focusWindow(.direction(direction)))
            XCTAssertEqual(manager.calls.last, "focus 7", "\(direction): the next window of the stack")
        }
        for direction in [LayoutDirection.west, .north] {
            manager.calls = []
            try await stacked.perform(.focusWindow(.direction(direction)))
            XCTAssertEqual(manager.calls, [], "\(direction): Mail is the first window, nothing before it")
        }
    }

    func testTheFloatingWindowsOfAStackedSpaceFollowItsStack() async throws {
        let (fromStack, layout) = await scrollingExecutor(mode: .stacked, focused: 7, floating: [8])
        XCTAssertEqual(layout.windowLists[12]?.arranged, [5, 7])
        try await fromStack.perform(.focusWindow(.direction(.east)))
        XCTAssertEqual(manager.calls.last, "focus 8", "after the stack's last window its floating window")

        let (fromFloating, _) = await scrollingExecutor(mode: .stacked, focused: 8, floating: [8])
        manager.calls = []
        try await fromFloating.perform(.focusWindow(.direction(.west)))
        XCTAssertEqual(manager.calls.last, "focus 7", "back into the stack")
        manager.calls = []
        try await fromFloating.perform(.focusWindow(.direction(.east)))
        XCTAssertEqual(manager.calls, [], "the floating window is the last one")
    }

    func testColumnCommandsMoveAlongTheScrollRow() async throws {
        let (scrolling, layout) = await scrollingExecutor()
        XCTAssertEqual(layout.windowLists[12]?.arranged, [5, 7, 8])

        try await scrolling.perform(.focusWindow(.direction(.east)))
        XCTAssertEqual(manager.calls.last, "focus 7", "the next column")
        try await scrolling.perform(.focusWindow(.index(3)))
        XCTAssertEqual(manager.calls.last, "focus 8", "the third column")
        manager.calls = []
        try await scrolling.perform(.focusWindow(.index(9)))
        XCTAssertEqual(manager.calls, [], "no ninth column: nothing changes")

        try await scrolling.perform(.swapWindow(.direction(.east)))
        await layout.waitUntilIdle()
        XCTAssertEqual(layout.windowLists[12]?.arranged, [7, 5, 8], "Mail's column changed places with Phone's")

        try await scrolling.perform(.warpWindow(.direction(.east)))
        await layout.waitUntilIdle()
        XCTAssertEqual(layout.windowLists[12]?.arranged, [7, 8, 5], "Mail is under Notes in Notes' column")

        try await scrolling.perform(.unstackWindow)
        await layout.waitUntilIdle()
        XCTAssertEqual(layout.windowLists[12]?.arranged, [7, 8, 5], "Mail has a column of its own again, right of Notes")
        let alone = await failure(.unstackWindow, with: scrolling)
        XCTAssertEqual(alone, "window 5 is not in a stack")

        try await scrolling.perform(.warpWindow(.direction(.west)))
        await layout.waitUntilIdle()
        let heights = [try await scrolling.perform(.stepHeight(forward: true)).message,
                       try await scrolling.perform(.setHeight(0.2, relative: false)).message]
        XCTAssertEqual(heights, ["height 67 %", "height 20 %"], "Mail shares Notes' column now")
        try await scrolling.perform(.unstackWindow)
        await layout.waitUntilIdle()
        let alone2 = await failure(.stepHeight(forward: true), with: scrolling)
        XCTAssertEqual(alone2, "the window has the space to itself: there is no split to change")
        let widths = [try await scrolling.perform(.stepRatio(forward: true)).message,
                      try await scrolling.perform(.stepRatio(forward: true)).message]
        XCTAssertEqual(widths, ["share 67 %", "share 100 %"], "half, two thirds, the whole screen")
        try await scrolling.perform(.centerWindow)

        try await scrolling.perform(.stackWindow(.direction(.west)))
        await layout.waitUntilIdle()
        let tabs = layout.windowLists[12]?.arranged ?? []
        XCTAssertEqual(tabs.count, 3)
        try await scrolling.perform(.focusWindow(.stack(next: true)))
        XCTAssertNotEqual(manager.calls.last, "focus 5", "the next tab of Mail's column")
        try await scrolling.perform(.unstackWindow)
        await layout.waitUntilIdle()

        for command in [Command.rotateSpace(90), .mirrorSpace(.horizontal)] {
            let refused = await failure(command, with: scrolling)
            XCTAssertEqual(refused, "this needs a space arranged as bsp; this one is scroll", "\(command)")
        }
        try await scrolling.perform(.balanceSpace)
    }

    func testRaiseFloatingKeepsTheOrderAndEndsWithTheWindowFocusedLast() async throws {
        let raising = await floatingExecutor(focusOrder: [5, 8, 7])
        let result = try await raising.perform(.raiseFloating)
        XCTAssertEqual(manager.calls, ["focus 7", "focus 8"], "7 is further back, 8 was focused last and ends in front with the focus")
        XCTAssertEqual(result.message, "brought 2 floating windows of space 2 to the front")

        manager.calls = []
        let other = await floatingExecutor(focusOrder: [5, 7, 8])
        try await other.perform(.raiseFloating)
        XCTAssertEqual(manager.calls, ["focus 8", "focus 7"], "8 is in front now but 7 was focused last")
    }

    func testRaiseFloatingWithoutFloatingWindowsReportsAndChangesNothing() async throws {
        let raising = await floatingExecutor(focusOrder: [5], floatingApps: [])
        let result = try await raising.perform(.raiseFloating)
        XCTAssertEqual(manager.calls, [])
        XCTAssertEqual(result.message, "space 2 has no floating window to bring to the front")
    }

    func testFloatingNextCyclesThroughTheFloatingWindowsInFocusOrder() async throws {
        let fromTiled = await floatingExecutor(focusOrder: [5, 8, 7])
        try await fromTiled.perform(.focusWindow(.floating(next: true)))
        XCTAssertEqual(manager.calls, ["focus 7"], "from a tiled window: the floating window not focused last")

        manager.calls = []
        let fromSeven = await floatingExecutor(focusOrder: [7, 5, 8])
        try await fromSeven.perform(.focusWindow(.floating(next: true)))
        XCTAssertEqual(manager.calls, ["focus 8"], "the next call goes to the other one")

        manager.calls = []
        let fromEight = await floatingExecutor(focusOrder: [8, 7, 5])
        try await fromEight.perform(.focusWindow(.floating(next: true)))
        XCTAssertEqual(manager.calls, ["focus 7"], "and wraps around")

        manager.calls = []
        try await fromEight.perform(.focusWindow(.floating(next: false)))
        XCTAssertEqual(manager.calls, ["focus 7"], "prev with two windows is the other one too")

        manager.calls = []
        let none = await floatingExecutor(focusOrder: [5], floatingApps: [])
        try await none.perform(.focusWindow(.floating(next: true)))
        XCTAssertEqual(manager.calls, [], "no floating window: nothing happens")
    }

    func testLayoutChangesByCommandAreNotSavedAndResetReturnsToTheSavedOne() async throws {
        let layout = LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil }, policy: FloatingPolicy())
        var saved = LayoutMode.bsp
        layout.mode = { _ in saved }
        var stepping = executor
        stepping.layout = { layout }
        let fileBefore = config.config.spaceEntries.map(\.layout)
        for (choice, expected) in [(LayoutChoice.next, LayoutMode.main), (.next, .stacked), (.next, .bsp), (.prev, .stacked)] {
            let result = try await stepping.perform(.setLayout(choice, space: nil))
            XCTAssertEqual(result.message, "space 2 is arranged as \(expected.rawValue)", "\(choice)")
        }
        XCTAssertEqual(config.config.spaceEntries.map(\.layout), fileBefore, "nothing is written to the file")

        let reset = try await stepping.perform(.setLayout(.reset, space: nil))
        XCTAssertEqual(reset.message, "space 2 is arranged as saved: bsp")

        saved = .off
        let fromOff = try await stepping.perform(.setLayout(.next, space: nil))
        XCTAssertEqual(fromOff.message, "space 2 is arranged as bsp", "a mode outside the cycle starts at its first")
    }

    func testSaveWritesTheChosenModeAsTheSpacesLayout() async throws {
        let layout = LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil }, policy: FloatingPolicy())
        layout.mode = { _ in .bsp }
        var saving = executor
        saving.layout = { layout }
        try await saving.perform(.setLayout(.mode(.main), space: nil))
        let result = try await saving.perform(.setLayout(.save, space: nil))
        XCTAssertEqual(result.message, "space 2 is saved as main")
        XCTAssertTrue(config.text.contains("layout = \"main\""), config.text)
    }

    func testCloseAndMinimizeTakeTheFocusedOrTheNamedWindow() async throws {
        try await executor.perform(.closeWindow(nil))
        try await executor.perform(.minimizeWindow(6, minimized: true))
        try await executor.perform(.minimizeWindow(6, minimized: false))
        XCTAssertEqual(manager.calls, ["close 5", "minimize 6", "restore 6"])
        let missing = await failure(.closeWindow(99))
        XCTAssertEqual(missing, "window 99 does not exist")
    }

    func testAWindowTheLayoutDoesNotPlaceIsPlacedOnTheGrid() async throws {
        var placing = executor
        placing.usableArea = { _ in CGRect(x: 0, y: 25, width: 1000, height: 600) }
        try await placing.perform(.gridWindow(FloatingPlacement.Grid("1:2:0:0:1:1")!))
        XCTAssertEqual(manager.calls, ["place 5 0,25 500x600"])
    }

    func testAWindowThatFloatsNowGoesToTheGridAndOneArrangedAgainDoesNot() async throws {
        var placing = executor
        let layout = await arrangingLayout(store: store, config: config)
        placing.layout = { layout }
        placing.usableArea = { _ in CGRect(x: 0, y: 0, width: 800, height: 600) }
        let grid = FloatingPlacement.Grid("2:4:1:0:2:2")!
        try await placing.perform(.toggleFloat(grid: grid))
        XCTAssertEqual(manager.calls, ["place 5 200,0 400x600"])
        manager.calls = []
        await layout.waitUntilIdle()
        try await placing.perform(.toggleFloat(grid: grid))
        XCTAssertEqual(manager.calls, [], "arranged again: the layout places it")
    }

    /// System Settings on all spaces, asked twice, went onto one space but has a fixed width: every later press did
    /// nothing visible
    func testTilingAWindowTheLayoutFloatedTriesItAgain() async throws {
        let placer = FakePlacer()
        placer.maximumWidth[5] = 300
        let policy = FloatingPolicy()
        let layout = LayoutManager(
            place: { placer.place($0) },
            readAttributes: { windows in
                Dictionary(uniqueKeysWithValues: windows.map {
                    ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false, isResizable: true))
                })
            },
            area: { _ in CGRect(x: 0, y: 25, width: 1000, height: 600) }, policy: policy, settle: .zero,
            currentFrame: { placer.frames[$0] }, isMouseDown: { false })
        layout.mode = { _ in .bsp }
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        XCTAssertEqual(layout.reports.map(\.reason), [.fixedSize])

        var toggling = executor
        toggling.layout = { layout }
        let result = try await toggling.perform(.toggleFloat())
        XCTAssertEqual(result.message, "window 5 of Mail is tried again; it cannot grow to its place (a maximum or fixed size) before")
        XCTAssertEqual(policy.decision(for: try XCTUnwrap(store.snapshot.windows.first { $0.id == 5 }), attributes: nil), .toggled(floats: false))
        await layout.waitUntilIdle()
        XCTAssertEqual(layout.reports.map(\.reason), [.fixedSize], "the layout tried again and says why it floats")
    }

    func testAWindowTakenOutGoesWhereTheSettingSays() async throws {
        var placing = executor
        let policy = FloatingPolicy()
        let layout = await arrangingLayout(store: store, config: config, policy: policy)
        placing.layout = { layout }
        placing.usableArea = { _ in CGRect(x: 0, y: 0, width: 800, height: 600) }
        try await placing.perform(.toggleFloat())
        XCTAssertEqual(manager.calls, ["place 5 200,30 400x540"], "the middle half by default")

        config.setValue(.string("stay"), forKey: "float_position", inTable: "tiling")
        await layout.waitUntilIdle()
        try await placing.perform(.toggleFloat())   // arranged again: where it floated is kept
        await layout.waitUntilIdle()
        manager.calls = []
        try await placing.perform(.toggleFloat())
        XCTAssertEqual(manager.calls, [], "stays where the layout had it")

        config.setValue(.string("last"), forKey: "float_position", inTable: "tiling")
        await layout.waitUntilIdle()
        try await placing.perform(.toggleFloat())   // arranged again
        await layout.waitUntilIdle()
        policy.lastFloatingFrames[5] = CGRect(x: 10, y: 20, width: 300, height: 200)
        try await placing.perform(.toggleFloat())
        XCTAssertEqual(manager.calls.last, "place 5 10,20 300x200")
    }

    func testAnArrangedWindowIsNotPlacedByHand() async throws {
        var placing = await selectorExecutor()
        placing.usableArea = { _ in CGRect(x: 0, y: 0, width: 800, height: 800) }
        manager.calls = []
        do {
            try await placing.perform(.centerWindow)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "the layout places this window; float it first with window --toggle float")
        }
        XCTAssertEqual(manager.calls, [])
    }

    func testASelectorThatFindsNoWindowChangesNothing() async throws {
        let selecting = await selectorExecutor(focusOrder: [5], pointer: CGPoint(x: 2000, y: 2000))
        manager.calls = []
        try await selecting.perform(.focusWindow(.recent))
        try await selecting.perform(.focusWindow(.mouse))
        try await selecting.perform(.swapWindow(.recent))
        XCTAssertEqual(manager.calls, [])
    }

    func testArrangementCommandsSayWhyTheyCannotRun() async {
        var blocked = executor
        blocked.accessibilityMissing = { TilingManagerError.permissionDenied(.accessibility) }
        blocked.layout = { LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil }, policy: FloatingPolicy()) }
        do {
            try await blocked.perform(.swapWindow(.direction(.east)))
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Accessibility"), error.localizedDescription)
        }
        let noLayout = await failure(.swapWindow(.direction(.east)))
        XCTAssertEqual(noLayout, "the layout is not set up")

        var unmanaged = executor
        unmanaged.layout = { LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil }, policy: FloatingPolicy()) }
        do {
            try await unmanaged.perform(.rotateSpace(90))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "nothing here is arranged by a layout: the window floats or the space's layout is off")
        }
    }

    func testSetLayoutArrangesTheNamedSpaceWithoutSavingAndFloatTogglesOneWindow() async throws {
        let layout = LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil }, policy: FloatingPolicy())
        var arranging = executor
        arranging.layout = { layout }
        let result = try await arranging.perform(.setLayout(.mode(.stacked), space: 4))
        XCTAssertEqual(result.message, "space 4 is arranged as stacked")
        XCTAssertNil(config.config.spaceEntries.first?.layout, "not written to the file")
        let noLayout = await failure(.setLayout(.mode(.stacked), space: 4))
        XCTAssertEqual(noLayout, "the layout is not set up")

        var withPolicy = executor
        let policy = FloatingPolicy()
        let floating = await arrangingLayout(store: store, config: config, policy: policy)
        withPolicy.layout = { floating }
        let floated = try await withPolicy.perform(.toggleFloat())
        XCTAssertEqual(floated.message, "window 5 floats")
        XCTAssertEqual(policy.windowToggles[5], true)
        XCTAssertTrue(config.config.rules.isEmpty, "the app stays tiled")
        let other = try await withPolicy.perform(.toggleFloat(windowID: 6))
        XCTAssertEqual(other.message, "window 6 floats", "a window named by its id, not the focused one")
    }

    func testAWindowOnAllSpacesIsArrangedOnlyWhenAskedTwice() async throws {
        manager.windows = [window(5, space: 12, app: "Calendar", pid: 30, focus: true, sticky: true)]
        await store.refresh()
        var withPolicy = executor
        let policy = FloatingPolicy()
        let layout = await arrangingLayout(store: store, config: config, policy: policy)
        withPolicy.layout = { layout }
        do {
            try await withPolicy.perform(.toggleFloat())
            XCTFail("the first press only explains")
        } catch {
            XCTAssertEqual((error as? CommandFailure)?.message,
                           "Calendar is on all spaces, where windows always float. Press again to put it on this space only and arrange it")
        }
        XCTAssertEqual(manager.calls, [])
        let second = try await withPolicy.perform(.toggleFloat())
        XCTAssertEqual(second.message, "Calendar is on space 2 only, window 5 is arranged")
        XCTAssertEqual(manager.calls, ["all spaces 30 false 12"], "the app goes onto the shown space")
        XCTAssertEqual(policy.windowToggles[5], false, "arranged whatever a rule says")
    }

    func testASecondPressAfterTheWaitOnlyExplainsAgain() async throws {
        manager.windows = [window(5, space: 12, app: "Calendar", pid: 30, focus: true, sticky: true)]
        await store.refresh()
        var withPolicy = executor
        let layout = await arrangingLayout(store: store, config: config)
        withPolicy.layout = { layout }
        var time = Date(timeIntervalSince1970: 0)
        withPolicy.now = { time }
        _ = try? await withPolicy.perform(.toggleFloat())
        time += CommandExecutor.secondPressWindow + 1
        do {
            try await withPolicy.perform(.toggleFloat())
            XCTFail("too late: the press explains again")
        } catch {}
        XCTAssertEqual(manager.calls, [])
    }

    func testAllSpacesTurnsOnForTheAppAndBackOntoTheShownSpace() async throws {
        let on = try await executor.perform(.toggleAllSpaces())
        XCTAssertEqual(on.message, "Mail is on all spaces")
        manager.windows = [window(5, space: 12, focus: true, sticky: true)]
        await store.refresh()
        let off = try await executor.perform(.toggleAllSpaces())
        XCTAssertEqual(off.message, "Mail is on space 2 only")
        XCTAssertEqual(manager.calls, ["all spaces 10 true -", "all spaces 10 false 12"])
    }

    func testAnArrangedWindowPutOnAllSpacesGoesWhereAWindowTakenOutGoes() async throws {
        var placing = executor
        let policy = FloatingPolicy()
        let layout = await arrangingLayout(store: store, config: config, policy: policy)
        placing.layout = { layout }
        placing.usableArea = { _ in CGRect(x: 0, y: 0, width: 800, height: 600) }
        try await placing.perform(.toggleAllSpaces())
        XCTAssertEqual(manager.calls, ["all spaces 10 true -", "place 5 200,30 400x540"], "the middle half by default")
        let notShownYet = try XCTUnwrap(store.snapshot.windows.first { $0.id == 5 })
        XCTAssertEqual(policy.decision(for: notShownYet, attributes: nil), .goingOnAllSpaces,
                       "a snapshot that does not show it on all spaces yet does not arrange it again")
    }

    func testWindowMenuOpensAtTheFocusedWindow() async throws {
        let none = await failure(.windowMenu)
        XCTAssertEqual(none, "the window menu needs the menu bar")
        var withMenu = executor
        var shown: [Int] = []
        withMenu.showWindowMenu = { shown.append($0.id) }
        try await withMenu.perform(.windowMenu)
        XCTAssertEqual(shown, [5])
    }

    func testTileArrangesAManagedSpaceAnewAndTurnsBspOnForASpaceWithoutLayout() async throws {
        let layout = LayoutManager(
            place: { frames in frames.mapValues { .placed(FrameResult(requested: $0, actual: $0)) } },
            readAttributes: { windows in Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)) }) },
            area: { _ in CGRect(x: 0, y: 0, width: 800, height: 800) }, policy: FloatingPolicy(), settle: .zero)
        var mode = LayoutMode.bsp
        layout.mode = { _ in mode }
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        var tiling = executor
        tiling.layout = { layout }
        let managed = try await tiling.perform(.tileSpace(nil))
        XCTAssertEqual(managed.message, "space 2 is arranged anew")
        XCTAssertFalse(manager.calls.contains { $0.hasPrefix("tile") }, "no one-shot tiling next to the layout")

        mode = .off
        layout.handle(store.snapshot)
        await layout.waitUntilIdle()
        let off = try await tiling.perform(.tileSpace(nil))
        XCTAssertEqual(off.message, "space 2 is arranged as bsp")
        XCTAssertEqual(layout.mode(of: store.snapshot.spaces[1]), .bsp)
    }

    func testSpaceCommands() async throws {
        try await executor.perform(.focusSpace(.index(4)))
        try await executor.perform(.createSpace)
        try await executor.perform(.destroySpace(1))
        XCTAssertEqual(manager.calls, ["switch 4", "create", "destroy 11"])
        let untiled = await failure(.tileSpace(nil))
        XCTAssertEqual(untiled, "the layout is not set up", "only the layout arranges a space")
        let missing = await failure(.focusSpace(.index(12)))
        XCTAssertEqual(missing, "space 12 does not exist (spaces: 4)")
        let fullScreen = await failure(.focusSpace(.index(3)))
        XCTAssertEqual(fullScreen, "space 3 is a full-screen space")
    }

    func testNextAndPrevSkipFullScreenSpacesAndStopAtTheEnds() async throws {
        try await executor.perform(.focusSpace(.next))
        XCTAssertEqual(manager.calls, ["switch 4"], "the full-screen space 3 is skipped")

        manager.spaces = [space(11, index: 1, focus: true), space(12, index: 2)]
        await store.refresh()
        manager.calls = []
        try await executor.perform(.focusSpace(.prev))
        XCTAssertEqual(manager.calls, [], "nothing to do at the first space, and no error")
    }

    func testMoveWithoutFollowIsTheDefault() async throws {
        try await executor.perform(.moveWindow(to: .index(4), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(manager.calls, ["move 5 to 14"])
    }

    func testMoveWithoutFollowKeepsTheFocusOnTheSpaceLeft() async throws {
        manager.windows.append(window(7, space: 12))
        manager.windows.append(window(8, space: 12))
        await store.refresh()
        var recent = executor
        recent.focusOrder = { [5, 8, 7] }
        try await recent.perform(.moveWindow(to: .index(4), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(manager.calls, ["move 5 to 14", "focus 8"], "the most recent window of the space left")
    }

    func testMoveAndFollowShowsTheSpaceAndFocusesTheWindow() async throws {
        try await executor.perform(.moveWindow(to: .index(4), follow: true, wholeApp: false, windowID: nil))
        XCTAssertEqual(manager.calls, ["move 5 to 14", "switch 4", "focus 5"])
    }

    func testAMoveWithoutFollowStays() async throws {
        try await executor.perform(.moveWindow(to: .index(1), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(manager.calls, ["move 5 to 11"])
    }

    func testWholeAppAndWindowByID() async throws {
        try await executor.perform(.moveWindow(to: .index(1), follow: true, wholeApp: true, windowID: nil))
        XCTAssertEqual(manager.calls, ["move app 10 to 11", "switch 1", "focus 5"])
        manager.calls = []
        try await executor.perform(.moveWindow(to: .prev, follow: false, wholeApp: false, windowID: 6))
        XCTAssertEqual(manager.calls, ["move 6 to 12"], "prev is relative to the window's own space 4, over space 3 (full screen)")
    }

    func testFailuresNameTheStepAndKeepEarlierSteps() async {
        manager.failSwitch = true
        let switchFailed = await failure(.moveWindow(to: .index(4), follow: true, wholeApp: false, windowID: nil))
        XCTAssertEqual(manager.calls.first, "move 5 to 14", "the move is not undone")
        XCTAssertTrue(switchFailed?.contains("moving Mail to space 4 failed") == true, switchFailed ?? "")

        manager.failSwitch = false
        manager.failFocus = true
        let focusFailed = await failure(.moveWindow(to: .index(4), follow: true, wholeApp: false, windowID: nil))
        XCTAssertTrue(focusFailed?.hasPrefix("moved to space 4, but focusing the window failed") == true, focusFailed ?? "")

        manager.windows = []
        await store.refresh()
        let noWindow = await failure(.moveWindow(to: .index(4), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(noWindow, "no window has focus")
    }

    func testAMissingCapabilityFailsWithoutSideEffects() async {
        manager.capabilities[.windowMove] = .unavailable(code: .dragNeedsAccessibility, advice: "Accessibility access is needed")
        let message = await failure(.moveWindow(to: .index(4), follow: nil, wholeApp: false, windowID: nil))
        XCTAssertEqual(message, "Move windows to other spaces is not available: Accessibility access is needed")
        XCTAssertEqual(manager.calls, [])
    }

    func testToggleFloatAndReloadWriteAndReadTheFile() async throws {
        try await executor.perform(.toggleFloat(app: true))
        XCTAssertEqual(AppRules.appRule("Mail", in: config.config.rules)?.floating, true, "the app's rule floats it")
        try await executor.perform(.toggleFloat(app: true))
        XCTAssertNil(AppRules.appRule("Mail", in: config.config.rules), "a rule with nothing left to do is removed")

        let file = directory.appendingPathComponent("config.toml")
        try "[tiling]\nauto_balance = true\n".write(to: file, atomically: true, encoding: .utf8)
        let result = try await executor.perform(.reloadConfig)
        XCTAssertTrue(config.config.autoBalance, "active before the command returns")
        XCTAssertEqual(result.message, "configuration applied")
    }

    func testRulesAndRefresh() async throws {
        var applied = 0
        let executor = CommandExecutor(manager: manager, store: store, config: config, applyRules: { applied += 1 })
        try await executor.perform(.applyRules)
        try await executor.perform(.refresh)
        XCTAssertEqual(applied, 1)
    }

    func testTheControlBarIsToggledOnTheFocusedSpace() async throws {
        var toggled: [Int] = []
        var executor = self.executor
        let none = await failure(.toggleControlBar)
        XCTAssertNotNil(none, "no control bar without a layout manager")
        executor.toggleControlBar = { toggled.append($0) }
        try await executor.perform(.toggleControlBar)
        XCTAssertEqual(toggled, [store.focusedSpace?.id])
    }

    func testQueriesReturnJSON() async throws {
        let spaces = try await executor.perform(.querySpaces(fields: []))
        let decoded = try JSONSerialization.jsonObject(with: XCTUnwrap(spaces.data)) as? [[String: Any]]
        XCTAssertEqual(decoded?.map { $0["index"] as? Int }, [1, 2, 3, 4])

        let windows = try await executor.perform(.queryWindows(space: 4, fields: ["id"]))
        let listed = try JSONSerialization.jsonObject(with: XCTUnwrap(windows.data)) as? [[String: Any]]
        XCTAssertEqual(listed?.map { $0["id"] as? Int }, [6])
        let missing = await failure(.queryWindows(space: 9, fields: []))
        XCTAssertNotNil(missing)
    }

    func testAllWindowsAddTheOnesOnAnotherLevelWithTheirLevel() async throws {
        var executor = self.executor
        executor.otherLevelWindows = { [(window(99, space: 14, app: "Claude"), -1), (window(98, space: 11, app: "Elsewhere"), 1000)] }
        let plain = try await executor.perform(.queryWindows(space: 4, fields: ["id", "level"]))
        let plainListed = try JSONSerialization.jsonObject(with: XCTUnwrap(plain.data)) as? [[String: Any]]
        XCTAssertEqual(plainListed?.map { $0["id"] as? Int }, [6])

        let all = try await executor.perform(.queryWindows(space: 4, fields: ["id", "level"], all: true))
        let listed = try JSONSerialization.jsonObject(with: XCTUnwrap(all.data)) as? [[String: Any]]
        XCTAssertEqual(listed?.map { $0["id"] as? Int }, [6, 99])
        XCTAssertEqual(listed?.map { $0["level"] as? Int }, [nil, -1])
    }
}

// MARK: - JSON

final class CommandJSONTests: XCTestCase {

    @MainActor
    func testTheShortcutsDocumentWritesTheModeAsNull() throws {
        let binding = ShortcutBinding(combo: KeyCombo.parse("alt+return")!, action: .shell("x"), line: 3, key: "alt+return")
        let mode = ShortcutMode(name: "resize", line: 5, bindings: [ShortcutBinding(combo: KeyCombo.parse("h")!, action: .refresh, line: 6, key: "h")])
        let text = String(decoding: try CommandJSON.shortcuts([binding], modes: [mode], active: nil), as: UTF8.self)
        XCTAssertEqual(text, #"{"mode":null,"modes":["resize"],"shortcuts":[{"action":"x","keys":"alt+return","line":3,"mode":null},{"action":"refresh","keys":"h","line":6,"mode":"resize"}]}"#)
    }

    private let snapshot = SpaceSnapshot(
        spaces: [space(12, index: 2, focus: true), space(11, index: 1)],
        windows: [window(5, space: 12, focus: true), window(6, space: 11, app: "Notes", pid: 20),
                  window(7, space: 11, app: "Chat", pid: 30, sticky: true)])

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    func testSpacesInOrderWithStableFieldNames() throws {
        XCTAssertEqual(text(try CommandJSON.spaces(snapshot)), """
        [{"display":1,"focused":false,"id":11,"index":1,"label":"","position":1,"type":"float","visible":false,"windows":[6,7]},\
        {"display":1,"focused":true,"id":12,"index":2,"label":"","position":2,"type":"float","visible":true,"windows":[5,7]}]
        """)
    }

    func testSpaceTypeIsTheLayoutTheSpaceIsArrangedIn() throws {
        let types = try JSONSerialization.jsonObject(with: CommandJSON.spaces(snapshot, layoutMode: { $0.id == 12 ? .stacked : .off })) as? [[String: Any]]
        XCTAssertEqual(types?.compactMap { $0["type"] as? String }, ["off", "stacked"], "the names space --layout takes")
    }

    func testWindowsOfOneSpaceIncludeStickyOnes() throws {
        XCTAssertEqual(text(try CommandJSON.windows(snapshot, space: 12)), """
        [{"app":"Mail","floating":null,"focused":true,"frame":{"h":200,"w":300,"x":1,"y":2},"id":5,"pid":10,\
        "space":12,"state":"shown","sticky":false,"title":"t5"},\
        {"app":"Chat","floating":null,"focused":false,"frame":{"h":200,"w":300,"x":1,"y":2},"id":7,"pid":30,\
        "space":11,"state":"shown","sticky":true,"title":"t7"}]
        """, "without a layout nothing says whether a window is arranged")
        let arranged = try JSONSerialization.jsonObject(with: CommandJSON.windows(snapshot, space: 12, isArranged: { $0.isSticky ? false : true })) as? [[String: Any]]
        XCTAssertEqual(arranged?.compactMap { $0["floating"] as? Bool }, [false, true])
    }

    func testCapabilitiesListEveryCapability() throws {
        let data = try CommandJSON.capabilities([
            .tiling: .available(mechanism: .tilingAXFrames),
            .spaceListing: .unavailable(code: .missingSpaceList),
            .windowMove: .unavailable(code: .moveNoneWorks, detail: "move.drag: drag.needs-accessibility", advice: "Needs Accessibility access")])
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(decoded.count, Capability.allCases.count)
        XCTAssertEqual(decoded["tiling"]?.keys.sorted(), ["available"], "how it works stays out")
        XCTAssertNil(decoded["spaceListing"]?["reason"], "no code or private name for the user")
        XCTAssertEqual(decoded["windowMove"]?["reason"] as? String, "Needs Accessibility access")
        XCTAssertEqual(decoded["borders"]?["available"] as? Bool, false)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("."), "no diagnostic code")
    }
}

@MainActor
final class CommandReplyTests: XCTestCase {

    func testRequestsAreAnsweredWithUsageFailureOrSuccess() async throws {
        let manager = CommandManager()
        manager.spaces = [space(11, index: 1, focus: true)]
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executor = CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: directory))

        let usage = await executor.reply(to: CommandWire.Request(args: ["window", "--spac", "3"]))
        XCTAssertEqual(usage.code, .usage)
        let failed = await executor.reply(to: CommandWire.Request(args: ["space", "--focus", "12"]))
        XCTAssertEqual(failed, .failure(.failed, "space 12 does not exist (spaces: 1)"))
        let query = await executor.reply(to: CommandWire.Request(args: ["query", "--spaces"]))
        XCTAssertTrue(query.ok)
        XCTAssertNotNil(query.data)
    }
}

// MARK: - Documentation

final class CommandDocumentationTests: XCTestCase {

    /// Every `tilingbud …` command inside a fenced block of docs/cli.md and docs/configuration.md parses
    func testEveryDocumentedCommandParses() throws {
        // #filePath is .../TilingBudTests/CommandTests.swift, the docs folder is next to the tests folder
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let pattern = try NSRegularExpression(pattern: #"(?:^|[\s("])tilingbud ([^#|")\n]+)"#, options: .anchorsMatchLines)
        var checked = 0
        for name in ["docs/cli.md", "docs/configuration.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            for (position, block) in text.components(separatedBy: "```").enumerated() where position % 2 == 1 {
                for match in pattern.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                    let command = String(block[Range(match.range(at: 1), in: block)!]).trimmingCharacters(in: .whitespaces)
                    // The server answers subscribe itself and the tool `mcp`; neither is a command. `tilingbud -- …` is
                    // the server name in another program's line (`claude mcp add tilingbud -- …`)
                    if command.hasPrefix(CommandWire.subscribeDomain + " ") || command == "mcp" || command.hasPrefix("-- ") { continue }
                    XCTAssertNoThrow(try CommandParser.parse(command), "\(name): tilingbud \(command)")
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 20, "the examples were found")
    }

    /// Every shortcut value in a TOML example of docs/configuration.md parses as a command, and its keys as a combination
    func testEveryDocumentedShortcutParses() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("docs/configuration.md"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"^"([^"]+)" = "([^"]+)"$"#, options: .anchorsMatchLines)
        var checked = 0
        for block in text.components(separatedBy: "```toml").dropFirst().map({ $0.components(separatedBy: "```")[0] }) where block.contains("[shortcuts]") {
            for match in pattern.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
                let keys = String(block[Range(match.range(at: 1), in: block)!])
                let command = String(block[Range(match.range(at: 2), in: block)!])
                XCTAssertNotNil(KeyCombo.parse(keys), "keys \(keys)")
                XCTAssertNoThrow(try ShortcutTable.action(command), "\(keys) = \(command)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 10, "the shortcut examples were found")
    }
}

// MARK: - Help and explaining windows

@MainActor
final class CommandInspectionTests: XCTestCase {

    func testHelpAndWindowQueriesParse() throws {
        XCTAssertEqual(try CommandParser.parse("help"), .help(domain: nil))
        XCTAssertEqual(try CommandParser.parse("--help"), .help(domain: nil))
        XCTAssertEqual(try CommandParser.parse("window --help"), .help(domain: "window"))
        XCTAssertEqual(CommandParser.helpText(domain: "window"), CommandParser.usage["window"])
        XCTAssertEqual(try CommandParser.parse("query --window"), .inspectWindow(nil))
        XCTAssertEqual(try CommandParser.parse("query --window 4711"), .inspectWindow(4711))
        XCTAssertTrue(CommandParser.helpText().contains("query --spaces"))
        XCTAssertTrue(CommandParser.helpText().contains("window --space"))
        XCTAssertTrue(CommandParser.helpText().hasSuffix("https://tilingbud.com/reference/command-line/"), "it ends with the reference")
    }

    func testArrangementCommandsRejectWrongValues() {
        for (text, problem) in [("window --swap 0", "recent, next, prev, first, last, mouse"), ("window --resize east", "needs a value"),
                                ("window --resize east wide", "number of points"), ("window --focus -1", "a window id, west, east, north, south"),
                                ("window --label next", "cannot be a number, a direction"), ("space --label 3", "cannot be a number"),
                                ("space --rotate 45", "90, 180 or 270"), ("space --mirror z", "x or y"),
                                ("space --layout tiles", "off, bsp, main, stacked, scroll, next, prev, recent, reset or save"), ("space --main-count 0", "+1 or -1"),
                                ("space --main-ratio 2", "+0.05 or -0.05"), ("window --insert middle", "west, east, north or south"),
                                ("window --deminimize", "--id"), ("window --grid 1:2:2:0:1:1", "rows:cols:x:y:w:h"),
                                ("window --move 40", "needs a value"), ("space --inner-gap wide", "points like 8"),
                                ("space --inner-gap +0", "points like 8"), ("space --inner-gap 1 --inner-gap 2", "given twice"),
                                ("space --outer-gap", "needs a value"), ("window --ratio 1.5", "from 0.1 to 1"),
                                ("window --ratio +1", "+0.05 or -0.05"), ("window --ratio half", "a share like 0.6"),
                                ("rules --add", "needs entries"), ("rules --add Finder", "entries like app=Finder")] {
            XCTAssertThrowsError(try CommandParser.parse(text), text) {
                XCTAssertTrue($0.localizedDescription.contains(problem), "\(text): \($0.localizedDescription)")
            }
        }
    }

    func testArrangementCommandsHaveReadableTitles() {
        XCTAssertEqual(Command.focusWindow(.direction(.west)).title, "Focus the window to the left")
        XCTAssertEqual(Command.resizeWindow(.east, points: -20).title, "Shrink from right by 20 points")
        XCTAssertEqual(Command.setLayout(.mode(.stacked), space: nil).title, "Layout Stacked")
        XCTAssertEqual(try CommandParser.parse("settings"), .openSettings)
        XCTAssertEqual(Command.openSettings.text, "settings")
        XCTAssertEqual(Command.toggleFloat(windowID: 4711).title, "Toggle floating for window 4711")
        XCTAssertEqual(Command.toggleFloat(grid: FloatingPlacement.Grid("29:4:1:1:2:27")).title,
                       "Toggle floating for the focused window, on the grid 29:4:1:1:2:27")
    }

    func testTheSpaceUsageSaysWhereTheListIs() {
        XCTAssertThrowsError(try CommandParser.parse("space list")) {
            XCTAssertTrue($0.localizedDescription.contains("query --spaces"), $0.localizedDescription)
        }
    }

    func testFloatingDecisionsNameTheirReason() {
        let policy = FloatingPolicy()
        let standard = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
        let dialog = WindowAttributes(role: "AXWindow", subrole: "AXDialog", isMinimized: false, isFullScreen: false)
        let mail = window(1, space: 1)
        let calculator = window(2, space: 1, app: "Calculator")

        XCTAssertEqual(policy.decision(for: mail, attributes: standard), .tiled)
        XCTAssertEqual(policy.decision(for: mail, attributes: dialog), .notTileable(dialog))
        XCTAssertTrue(policy.decision(for: mail, attributes: dialog).explanation.contains("subrole AXDialog"))
        policy.ruleOutcome = { window, _ in window.app == "Calculator" ? true : nil }
        XCTAssertEqual(policy.decision(for: calculator, attributes: standard), .rule(floats: true))
        XCTAssertEqual(policy.decision(for: calculator, attributes: standard).explanation, "floats: a window rule says float = true")
        policy.setFloats(false, for: calculator)
        XCTAssertEqual(policy.decision(for: calculator, attributes: standard), .toggled(floats: false), "the toggle wins over rules")
        XCTAssertFalse(policy.isFloating(calculator, attributes: standard))
    }

    func testExplainingAWindowNeedsABackendThatCan() async throws {
        let manager = CommandManager()
        manager.spaces = [space(11, index: 1, focus: true)]
        manager.windows = [window(5, space: 11, focus: true)]
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var executor = CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: directory))

        let unsupported = await executor.reply(to: CommandWire.Request(args: ["query", "--window"]))
        XCTAssertEqual(unsupported, .failure(.failed, "windows cannot be explained yet"))

        executor.inspectWindow = { window in
            CommandJSON.WindowInspection(
                window: CommandJSON.windowDocument(window), bundle: "com.apple.mail", spaceIndex: 1, accessibility: nil, windowServer: nil,
                layout: .init(mode: "bsp", arranged: true, reason: "tiled"),
                rules: .init(lines: [], floating: nil, space: nil, allSpaces: nil, alwaysOnTop: nil))
        }
        let result = try await executor.perform(.inspectWindow(nil))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(result.data)) as? [String: Any])
        XCTAssertEqual((decoded["layout"] as? [String: Any])?["reason"] as? String, "tiled")
        XCTAssertEqual((decoded["window"] as? [String: Any])?["id"] as? Int, 5)
        let missing = await executor.reply(to: CommandWire.Request(args: ["query", "--window", "99"]))
        XCTAssertEqual(missing.error, "window 99 does not exist")

        let help = try await executor.perform(.help(domain: nil))
        XCTAssertEqual(help.message, CommandParser.helpText())
    }

    func testDiagnoseReportsCodesNotPrivateNames() {
        let report = DiagnosticReport.text(
            capabilities: [.windowMove: .available(mechanism: .moveBridged, verification: .verified),
                           .spaceManagement: .unavailable(code: .spaceEditRefused, detail: "macOS 27.0.1 (26A434): no desktop 12")],
            configIssues: [ConfigIssue(line: 4, message: "unknown key \"gap\"")],
            responsiveness: ["responsiveness: nothing measured yet"])
        XCTAssertTrue(report.hasSuffix("responsiveness: nothing measured yet"), report)
        XCTAssertTrue(report.contains("windowMove: available move.bridged (verified)"), report)
        XCTAssertTrue(report.contains("spaceManagement: unavailable space-edit.refused: macOS 27.0.1 (26A434): no desktop 12"), report)
        XCTAssertTrue(report.contains("borders: not reported"), report)
        XCTAssertTrue(report.contains("line 4: unknown key \"gap\""), report)
        XCTAssertFalse(report.contains("SLS"), report)
    }

    func testTheReportNamesTheTestedBuildsAndWarnsOnAnotherOne() {
        let tested = TestedBuilds(infoValue: "27.0.1 (26A434), SIP on; 26.6.2 (25G83), SIP on")
        XCTAssertEqual(tested.lines(runningBuild: "26A434"), ["tested on: 27.0.1 (26A434), SIP on; 26.6.2 (25G83), SIP on"])
        XCTAssertEqual(tested.lines(runningBuild: "26B10").last, "this macOS build (26B10) was not tested for this release")
        XCTAssertEqual(TestedBuilds(infoValue: "").lines(runningBuild: "26A434"),
                       ["tested on: no release runs recorded (development build)"])
    }
}

final class CommandJSONFloatingTests: XCTestCase {
    func testFloatingIsTheLayoutsDecisionWhereItIsKnown() throws {
        let snapshot = SpaceSnapshot(spaces: [space(1, index: 1, focus: true)], windows: [window(5, space: 1), window(6, space: 1)])
        let data = try CommandJSON.windows(snapshot, space: nil, isArranged: { $0.id == 5 })
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(decoded.map { $0["floating"] as? Bool }, [false, true])
    }
}


final class CommandFieldTests: XCTestCase {

    private let snapshot = SpaceSnapshot(spaces: [space(1, index: 1, focus: true)], windows: [window(5, space: 1)])

    private func keys(_ data: Data) throws -> [Set<String>] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]]).map { Set($0.keys) }
    }

    /// The parser's field lists are exactly the keys the documents have, so a selection can never miss
    func testFieldListsMatchTheDocuments() throws {
        XCTAssertEqual(try keys(CommandJSON.spaces(snapshot)), [Set(CommandParser.spaceFields)])
        let otherLevel = try XCTUnwrap(snapshot.windows.first)
        XCTAssertEqual(try keys(CommandJSON.windows(snapshot, space: nil, otherLevel: [(otherLevel, -1)])),
                       [Set(CommandParser.windowFields).subtracting(["level"]), Set(CommandParser.windowFields)])
    }

    func testSelectionNarrowsEveryObject() throws {
        let narrowed = try CommandJSON.selecting(["id", "app"], from: CommandJSON.windows(snapshot, space: nil))
        XCTAssertEqual(String(decoding: narrowed, as: UTF8.self), #"[{"app":"Mail","id":5}]"#)
        XCTAssertThrowsError(try CommandParser.parse("query --windows id,colour")) {
            XCTAssertTrue($0.localizedDescription.contains("unknown field \"colour\""))
        }
    }
}


// MARK: - Numbers per display

@MainActor
final class CommandDisplayTests: XCTestCase {

    private var manager: CommandManager!
    private var store: SpaceStore!
    private var directory: URL!

    /// Display 1 with spaces 1 to 3 (ids 11-13), display 2 (Sidecar) with one space (id 21)
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        manager = CommandManager()
        func onDisplay(_ id: Int, index: Int, display: Int, position: Int, focus: Bool = false, visible: Bool = false) -> Space {
            Space(id: id, index: index, label: "", type: .float, display: display, hasFocus: focus, isVisible: visible || focus,
                  stableID: "uuid-\(id)", displayPosition: position, displayIdentifier: display == 1 ? "D1" : "D2")
        }
        manager.spaces = [onDisplay(11, index: 1, display: 1, position: 1), onDisplay(12, index: 2, display: 1, position: 2, focus: true),
                          onDisplay(13, index: 3, display: 1, position: 3), onDisplay(21, index: 4, display: 2, position: 1, visible: true)]
        manager.windows = [window(5, space: 12, focus: true), window(6, space: 21, app: "Music", pid: 30)]
        store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var executor: CommandExecutor {
        CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: directory))
    }

    func testNumbersCountOverAllDisplaysUnlessOneIsNamed() async throws {
        try await executor.perform(.focusSpace(.index(1)))
        XCTAssertEqual(manager.calls, ["switch 1"], "space 1 overall")
        manager.calls = []
        try await executor.perform(.focusSpace(.index(1), display: .number(2)))
        XCTAssertEqual(manager.calls, ["switch 4"], "space 1 of display 2 is the fourth space overall")
        manager.calls = []
        try await executor.perform(.focusSpace(.next, display: .next))
        XCTAssertEqual(manager.calls, [], "display 2 has no space after its shown one")
    }

    func testFromTheSecondDisplayANumberStillCountsOverAllDisplays() async throws {
        manager.spaces = manager.spaces.map { space in
            var moved = space
            moved.hasFocus = space.id == 21
            return moved
        }
        await store.refresh()
        try await executor.perform(.focusSpace(.index(1)))
        XCTAssertEqual(manager.calls, ["switch 1"], "space 1 of the main display, not the Sidecar display's first space")
        manager.calls = []
        try await executor.perform(.focusSpace(.index(4)))
        XCTAssertEqual(manager.calls, ["switch 4"])
    }

    func testMissingNumberNamesTheDisplay() async {
        let reply = await executor.reply(to: CommandWire.Request(args: ["space", "--focus", "2", "--display", "2"]))
        XCTAssertEqual(reply.error, "space 2 does not exist on display 2 (spaces: 1)")
        let noDisplay = await executor.reply(to: CommandWire.Request(args: ["space", "--focus", "1", "--display", "3"]))
        XCTAssertEqual(noDisplay.error, "display 3 does not exist (2 connected)")
    }

    func testDisplayCommandsReachTheShownSpaceOfTheOtherDisplay() async throws {
        try await executor.perform(.focusDisplay(.next))
        XCTAssertEqual(manager.calls, ["switch 4"], "the shown space of display 2")
        manager.calls = []
        try await executor.perform(.focusDisplay(.number(1)))
        XCTAssertEqual(manager.calls, [], "display 1 has the focus already")
        try await executor.perform(.moveWindowToDisplay(.next, follow: false))
        XCTAssertEqual(manager.calls, ["move 5 to 21"])
    }

    func testRecentGoesBackToThePreviousSpaceAndDisplay() async throws {
        func focus(_ spaceID: Int) async {
            manager.spaces = manager.spaces.map { space in
                var changed = space
                changed.hasFocus = space.id == spaceID
                // Display 1 keeps showing 13 while the focus goes to display 2
                if space.display == 1 { changed.isVisible = space.id == (spaceID == 21 ? 13 : spaceID) }
                return changed
            }
            await store.refresh()
        }
        await focus(13)
        try await executor.perform(.focusSpace(.recent))
        XCTAssertEqual(manager.calls, ["switch 2"], "space 12 was shown before 13")
        manager.calls = []
        await focus(21)
        try await executor.perform(.focusDisplay(.recent))
        XCTAssertEqual(manager.calls, ["switch 3"], "back to display 1, whose shown space is 13")
    }

    func testAWindowMovesToASpaceOverallOrOnTheNamedDisplay() async throws {
        try await executor.perform(.moveWindow(to: .index(1), follow: false, wholeApp: false, windowID: 6))
        XCTAssertEqual(manager.calls, ["move 6 to 11"], "space 1 overall, also for a window on display 2")
        manager.calls = []
        try await executor.perform(.moveWindow(to: .index(3), follow: false, wholeApp: false, windowID: nil, display: .number(1)))
        XCTAssertEqual(manager.calls, ["move 5 to 13"])
        manager.calls = []
        try await executor.perform(.moveWindow(to: .index(1), follow: false, wholeApp: false, windowID: 5, display: .number(2)))
        XCTAssertEqual(manager.calls, ["move 5 to 21"])
    }

    func testQueriesShowThePositionOnTheDisplay() async throws {
        let data = try await executor.perform(.querySpaces(fields: ["id", "position", "display"])).data
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [[String: Int]])
        XCTAssertEqual(decoded.last, ["id": 21, "position": 1, "display": 2])
    }
    func testSwappingSpacesExchangesWindowsNamesLayoutsAndRuleNumbers() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        [[space]]
        id = "uuid-12"
        name = "Mail"
        layout = "main"

        [[rule]]
        app = "Notes"
        space = 3
        """.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let config = ConfigStore(directory: directory)
        config.reload()
        manager.windows.append(window(7, space: 13, app: "Notes", pid: 40))
        await store.refresh()
        let executor = CommandExecutor(manager: manager, store: store, config: config)
        manager.calls = []
        try await executor.perform(.swapSpace(.index(3)))
        XCTAssertEqual(manager.calls, ["move 5 to 13", "move 7 to 12"])
        let spaces = store.snapshot.spaces
        let twelve = try XCTUnwrap(spaces.first { $0.id == 12 }), thirteen = try XCTUnwrap(spaces.first { $0.id == 13 })
        XCTAssertNil(config.config.spaceEntry(of: twelve)?.name)
        XCTAssertEqual(config.config.spaceEntry(of: thirteen)?.name, "Mail")
        XCTAssertEqual(config.config.spaceEntry(of: thirteen)?.layout, .main)
        XCTAssertEqual(config.config.rules.first?.space, .index(2), "Notes went to space 2 with its windows")
    }

    func testMovingASpaceSwapsWithEachSpaceOnTheWay() async throws {
        manager.windows.append(window(7, space: 11, app: "Notes", pid: 40))
        await store.refresh()
        manager.calls = []
        try await executor.perform(.moveSpaceContent(.index(1)))
        XCTAssertEqual(manager.calls, ["move 5 to 11", "move 7 to 12"])
        do {
            try await executor.perform(.swapSpace(.index(4)))
            XCTFail("space 4 is on the other display")
        } catch let failure as CommandFailure {
            XCTAssertTrue(failure.message.contains("on one display"), failure.message)
        }
    }

    func testFullScreenAndMissionControlGoToTheBackend() async throws {
        manager.calls = []
        try await executor.perform(.toggleNativeFullScreen(windowID: nil))
        try await executor.perform(.toggleMissionControl(.showDesktop))
        XCTAssertEqual(manager.calls, ["fullscreen 5", "mission control show-desktop"])
    }

    func testALabelNamesAWindowOnAnySpace() async throws {
        let executor = self.executor
        try await executor.perform(.labelWindow("term"))
        manager.calls = []
        try await executor.perform(.focusWindow(.label("term")))
        XCTAssertEqual(manager.calls, ["focus 5"])
        try await executor.perform(.labelWindow(nil))
        do {
            try await executor.perform(.focusWindow(.label("term")))
            XCTFail("the label was taken away")
        } catch let failure as CommandFailure {
            XCTAssertTrue(failure.message.contains("no window has the label"), failure.message)
        }
    }

    func testASpaceLabelIsWrittenAsTheSpacesName() async throws {
        let config = ConfigStore(directory: directory)
        let executor = CommandExecutor(manager: manager, store: store, config: config)
        try await executor.perform(.labelSpace("Mail"))
        XCTAssertEqual(config.config.name(of: try XCTUnwrap(store.snapshot.spaces.first { $0.id == 12 })), "Mail")
        manager.spaces = manager.spaces.map { space in
            var moved = space
            moved.hasFocus = space.id == 11
            return moved
        }
        await store.refresh()
        do {
            try await executor.perform(.labelSpace("mail"))
            XCTFail("two spaces with one name")
        } catch let failure as CommandFailure {
            XCTAssertTrue(failure.message.contains("space 2 is named mail already"), failure.message)
        }
    }

    func testRulesAreAddedListedAndRemovedByCommand() async throws {
        let config = ConfigStore(directory: directory)
        var executor = CommandExecutor(manager: manager, store: store, config: config)
        var applied = 0
        executor.applyRules = { applied += 1 }
        try await executor.perform(.addRule(["app=Calculator", "float=true"], oneShot: false))
        try await executor.perform(.addRule(["subrole=AXDialog", "except_apps=Xcode,Safari", "float=true"], oneShot: false))
        XCTAssertEqual(applied, 2, "the open windows get the rules")
        let added = config.config.rules.suffix(2)
        XCTAssertEqual(added.first?.app, "Calculator")
        XCTAssertEqual(added.last?.exceptApps, ["Xcode", "Safari"])

        let data = try await executor.perform(.queryRules).data
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [[String: Any]])
        XCTAssertEqual(listed.count, config.config.rules.count)
        let calculator = try XCTUnwrap(listed.first { ($0["entries"] as? [String: Any])?["app"] as? String == "Calculator" })
        XCTAssertEqual((calculator["entries"] as? [String: Any])?["float"] as? Bool, true)

        let count = config.config.rules.count
        try await executor.perform(.removeRule(String(try XCTUnwrap(calculator["index"] as? Int))))
        XCTAssertEqual(config.config.rules.count, count - 1)
        XCTAssertFalse(config.config.rules.contains { $0.app == "Calculator" })
        XCTAssertEqual(config.config.rules.last?.subrole, "AXDialog", "the rule below stays whole")
    }

    func testABadRuleOrAOneShotRuleWritesNothing() async throws {
        let config = ConfigStore(directory: directory)
        var executor = CommandExecutor(manager: manager, store: store, config: config)
        let policy = FloatingPolicy()
        let layout = await arrangingLayout(store: store, config: config, policy: policy)
        executor.layout = { layout }
        var onceWith: WindowRule?
        executor.applyRuleOnce = { rule in onceWith = rule; return [window(6, space: 21, app: "Music", pid: 30)] }
        let before = config.config.rules

        for pairs in [["app=Mail", "colour=red"], ["app=Mail", "float=maybe"]] {
            do {
                try await executor.perform(.addRule(pairs, oneShot: false))
                XCTFail("\(pairs) is no rule")
            } catch is CommandFailure {}
        }
        do {
            try await executor.perform(.addRule(["app=Music", "border=false"], oneShot: true))
            XCTFail("border only works as a kept rule")
        } catch let failure as CommandFailure {
            XCTAssertTrue(failure.message.contains("not border"), failure.message)
        }
        try await executor.perform(.addRule(["app=Music", "float=true"], oneShot: true))
        XCTAssertEqual(onceWith?.app, "Music")
        XCTAssertTrue(policy.isFloating(window(6, space: 21, app: "Music", pid: 30), attributes: nil), "the matched window floats")
        XCTAssertEqual(config.config.rules, before, "nothing written")
    }

    func testDisplaysListTheirSpacesAndFocus() async throws {
        var executor = self.executor
        executor.describeDisplay = { uuid in
            uuid == "D2" ? CommandJSON.DisplayDescription(id: 7, name: "Sidecar Display", frame: CGRect(x: 1512, y: 0, width: 1180, height: 820)) : nil
        }
        let data = try await executor.perform(.queryDisplays(fields: [])).data
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [[String: Any]])
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0]["index"] as? Int, 1)
        XCTAssertEqual(decoded[0]["spaces"] as? [Int], [1, 2, 3])
        XCTAssertEqual(decoded[0]["focused"] as? Bool, true)
        XCTAssertEqual(decoded[0]["name"] as? String, "", "a display AppKit does not know has no name")
        XCTAssertEqual(decoded[1]["uuid"] as? String, "D2")
        XCTAssertEqual(decoded[1]["id"] as? Int, 7)
        XCTAssertEqual(decoded[1]["spaces"] as? [Int], [4])
        XCTAssertEqual(decoded[1]["focused"] as? Bool, false)
        XCTAssertEqual(decoded[1]["frame"] as? [String: Double], ["x": 1512, "y": 0, "w": 1180, "h": 820])

        let narrowed = try await executor.perform(.queryDisplays(fields: ["index", "spaces"])).data
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(narrowed)) as? [[String: AnyHashable]],
                       [["index": 1, "spaces": [1, 2, 3]], ["index": 2, "spaces": [4]]])
    }
}

// MARK: - AI apps

final class CommandAIAccessTests: XCTestCase {

    func testCommandsThatTypeOrHandAnAppAFileAreNeverAnAIAppsAndDestructiveOnesNeedConfirmation() throws {
        let access = { (text: String) in try CommandParser.parse(text).aiAccess }
        XCTAssertEqual(try access("key --type rm -rf ~"), .refused("key --type"))
        XCTAssertEqual(try access("key --send cmd+q"), .refused("key --send"))
        XCTAssertEqual(try access("app --open Safari"), .allowed)
        for opening in ["app --open Terminal --file ~/script.command", "app --open Safari --url https://example.com",
                        "app --open Notes --args --reset"] {
            XCTAssertEqual(try access(opening), .refused("app --open with --file, --url or --args"), opening)
        }
        XCTAssertEqual(try access("window --close --id 4711"), .destructive)
        XCTAssertEqual(try access("space --destroy 3"), .destructive)
        XCTAssertEqual(try access("rules --remove Mail"), .destructive)
        XCTAssertEqual(try access("space --layout-save Coding --replace"), .destructive)
        XCTAssertEqual(try access("space --layout-save Coding"), .allowed, "a new layout overwrites nothing")
        XCTAssertEqual(try access("window --space 3 --id 4711"), .allowed)
        XCTAssertEqual(try access("rules --add app=Mail space=2"), .allowed, "Settings can take a rule back")
    }

    func testTheLogShowsOnlyTheDomainAndFlagOfACommand() throws {
        XCTAssertEqual(try CommandParser.parse("key --type secret words").domainAndFlag, "key --type")
        XCTAssertEqual(try CommandParser.parse(#"space --focus "Finance and Taxes""#).domainAndFlag, "space --focus")
    }
}

@MainActor
final class CommandAIRequestTests: XCTestCase {

    private var manager: CommandManager!
    private var store: SpaceStore!
    private var config: ConfigStore!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager = CommandManager()
        manager.spaces = [space(11, index: 1, focus: true), space(12, index: 2)]
        manager.windows = [window(4711, space: 11, focus: true)]
        store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        config = ConfigStore(directory: directory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func turnAIApps(on: Bool) throws {
        try "[mcp]\nenabled = \(on)\n".write(to: config.fileURL, atomically: true, encoding: .utf8)
        config.reload()
    }

    private func reply(_ args: [String], access: CommandWire.Access?) async -> CommandWire.Reply {
        await CommandExecutor(manager: manager, store: store, config: config)
            .reply(to: CommandWire.Request(args: args, access: access))
    }

    func testWhileAIAppsAreOffTheyAreToldWhereToTurnThemOnAndTheCommandLineStillRuns() async throws {
        try turnAIApps(on: false)
        let off = await reply(["query", "--spaces"], access: .ai)
        XCTAssertEqual(off, .failure(.failed, "AI apps are turned off: turn on AI apps in Settings > Command Line"))
        let commandLine = await reply(["query", "--spaces"], access: nil)
        XCTAssertTrue(commandLine.ok)
        let firstTool = await CommandExecutor(manager: manager, store: store, config: config)
            .reply(to: CommandWire.Request(args: ["window", "--close", "--id", "4711"], protocol: 1))
        XCTAssertTrue(firstTool.ok, "a tool of protocol 1 sends no access and runs as the command line")
    }

    func testAnAIAppIsRefusedTypingAndClosesWindowsOnlyThroughRunDestructive() async throws {
        try turnAIApps(on: true)
        let typing = await reply(["key", "--type", "rm", "-rf", "~"], access: .ai)
        XCTAssertEqual(typing, .failure(.failed, "AI apps cannot run `key --type`"))
        let typingConfirmed = await reply(["key", "--type", "rm"], access: .aiDestructive)
        XCTAssertFalse(typingConfirmed.ok, "run_destructive does not open what is refused")
        let file = await reply(["app", "--open", "Terminal", "--file", "~/script.command"], access: .ai)
        XCTAssertFalse(file.ok)

        let close = await reply(["window", "--close", "--id", "4711"], access: .ai)
        XCTAssertEqual(close, .failure(.failed, "`window --close` is destructive: ask the user, then use run_destructive"))
        XCTAssertFalse(manager.calls.contains("close 4711"))
        let confirmed = await reply(["window", "--close", "--id", "4711"], access: .aiDestructive)
        XCTAssertTrue(confirmed.ok)
        XCTAssertTrue(manager.calls.contains("close 4711"))

        let move = await reply(["space", "--focus", "2"], access: .ai)
        XCTAssertTrue(move.ok)
        let missing = await reply(["space", "--focus", "12"], access: .ai)
        XCTAssertEqual(missing, .failure(.failed, "space 12 does not exist (spaces: 2)"))
    }
}
