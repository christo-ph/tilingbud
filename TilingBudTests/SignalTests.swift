// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SignalTests.swift
//  TilingBudTests
//
//  Tests for signals: reading `[[signal]]` entries, the events between two snapshots, the filters, the variables and
//  running the commands (baseline at the start, one waiting run per signal).
//

import XCTest
@testable import TilingBud

private func window(_ id: Int, space: Int = 1, app: String = "Mail", x: Double = 0, w: Double = 300, focus: Bool = false,
                    minimized: Bool = false, title: String = "Inbox") -> Window {
    Window(id: id, pid: id * 10, app: app, title: title, space: space, frame: Window.WindowFrame(x: x, y: 25, w: w, h: 300),
           hasFocus: focus, state: minimized ? .minimized : .shown, isSticky: false)
}

private func space(_ id: Int, index: Int, focus: Bool = false, display: Int = 1, uuid: String = "D1") -> Space {
    Space(id: id, index: index, label: "", type: .bsp, display: display, hasFocus: focus, isVisible: focus,
          displayIdentifier: uuid)
}

final class SignalParsingTests: XCTestCase {

    func testEntriesAreReadAndBadOnesReportedWithTheirLine() {
        let parsed = SignalParser.parse(TOMLLite.parse("""
        [[signal]]
        event = "space_changed"
        action = "sketchybar --trigger space"
        [[signal]]
        event = "window_creatd"
        action = "echo"
        [[signal]]
        event = "window_focused"
        app = "iTerm"
        except_title = "^vim"
        action = "echo focus"
        label = "focus"
        [[signal]]
        event = "app_launched"
        """))
        XCTAssertEqual(parsed.signals.map(\.event), [.spaceChanged, .windowFocused])
        XCTAssertEqual(parsed.signals[1].app, "iTerm")
        XCTAssertEqual(parsed.signals[1].exceptTitle, "^vim")
        XCTAssertEqual(parsed.signals[1].label, "focus")
        XCTAssertEqual(parsed.issues.map(\.line), [5, 13])
        XCTAssertTrue(parsed.issues[1].message.contains("needs an action"), parsed.issues[1].message)
    }

    func testTheSettingsFormWritesASignalBackUnchanged() {
        let text = "[[signal]]\nevent = \"window_focused\"\naction = \"echo focus\"\nlabel = \"focus\"\napp = \"iTerm\"\nexcept_apps = [\"Xcode\"]\nexcept_title = \"^vim\"\n"
        let signal = SignalParser.parse(TOMLLite.parse(text)).signals[0]
        guard case .success(let entries) = SignalDraft(signal: signal).entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(ConfigWriter.replacingArrayTable("signal", atLine: 1, entries: entries, in: text), text)

        var spaces = SignalDraft()
        spaces.action = "sketchybar --trigger space"
        spaces.app = "iTerm"
        guard case .success(let spaceEntries) = spaces.entries() else { return XCTFail("valid draft") }
        XCTAssertEqual(spaceEntries.map(\.key), ["event", "action"], "a space event takes no app filter")
        guard case .failure(let problem) = SignalDraft().entries() else { return XCTFail("a signal needs a command") }
        XCTAssertEqual(problem, .noAction)
    }

    func testTheConfigurationKnowsTheSignalTable() {
        let parsed = AppConfig.from(TOMLLite.parse("[[signal]]\nevent = \"system_woke\"\naction = \"echo\"\n"))
        XCTAssertTrue(parsed.issues.isEmpty, "\(parsed.issues)")
        XCTAssertEqual(parsed.config.signals.count, 1)
    }
}

final class SignalOccurrenceTests: XCTestCase {

    private func snapshot(_ windows: [Window], focusedSpace: Int = 1, spaces: [Int] = [1, 2]) -> SpaceSnapshot {
        SpaceSnapshot(spaces: spaces.enumerated().map { space($1, index: $0 + 1, focus: $1 == focusedSpace) }, windows: windows)
    }

    func testWindowEventsBetweenTwoSnapshots() {
        let before = snapshot([window(1, focus: true), window(2, space: 1, x: 400), window(3)])
        let after = snapshot([window(1), window(2, space: 1, x: 500, w: 200, focus: true), window(4), window(3, minimized: true)])
        let events = SignalOccurrence.between(before, after)
        XCTAssertEqual(events.filter { $0.event == .windowCreated }.map(\.windowID), [4])
        XCTAssertEqual(events.filter { $0.event == .windowMinimized }.map(\.windowID), [3])
        XCTAssertFalse(events.contains { $0.event == .windowMoved || $0.event == .windowResized }, "from the frame events")
        XCTAssertEqual(events.filter { $0.event == .windowFocused }.map(\.windowID), [2])
        XCTAssertTrue(SignalOccurrence.between(after, after).isEmpty, "no change, no event")
        XCTAssertEqual(SignalOccurrence.between(after, before).filter { $0.event == .windowDestroyed }.map(\.windowID), [4])
    }

    func testOnlyTheDockCountsAsMinimized() {
        let shown = snapshot([window(1), window(2, minimized: true)])
        let hiddenAndSwitched = snapshot([window(1).withState(.appHidden), window(2).withState(.otherSpace)])
        let events = SignalOccurrence.between(shown, hiddenAndSwitched).map(\.event)
        XCTAssertFalse(events.contains(.windowMinimized), "Cmd-H is not the Dock")
        XCTAssertFalse(events.contains(.windowDeminimized), "a switch of spaces does not bring a window back from the Dock")
        let back = SignalOccurrence.between(snapshot([window(2, minimized: true)]), snapshot([window(2)]))
        XCTAssertEqual(back.map(\.event), [.windowDeminimized])
    }

    func testSpaceAndDisplayEvents() {
        let before = snapshot([], focusedSpace: 1, spaces: [1, 2])
        let switched = snapshot([], focusedSpace: 2, spaces: [1, 2, 3])
        let events = SignalOccurrence.between(before, switched)
        let changed = events.first { $0.event == .spaceChanged }
        XCTAssertEqual(changed?.spaceIndex, 2)
        XCTAssertEqual(changed?.recentSpaceIndex, 1)
        XCTAssertEqual(events.filter { $0.event == .spaceCreated }.map(\.spaceID), [3])

        let withSecond = SpaceSnapshot(spaces: switched.spaces + [space(21, index: 4, display: 2, uuid: "D2")], windows: [])
        XCTAssertEqual(SignalOccurrence.between(switched, withSecond).filter { $0.event == .displayAdded }.map(\.displayID), ["D2"])
    }

    func testTheCommandGetsIdsButNoTitle() {
        let created = SignalOccurrence.between(snapshot([]), snapshot([window(7, title: "Secret plans")]))[0]
        XCTAssertEqual(created.environment["TILINGBUD_WINDOW_ID"], "7")
        XCTAssertEqual(created.environment["TILINGBUD_PROCESS_ID"], "70")
        XCTAssertEqual(created.environment["TILINGBUD_SPACE_INDEX"], "1")
        XCTAssertEqual(created.environment["TILINGBUD_EVENT"], "window_created")
        XCTAssertFalse(created.environment.values.contains("Secret plans"))
    }

    func testFiltersOnlyLimitWindowAndAppEvents() {
        var signal = Signal(event: .windowFocused, action: "echo", line: 1)
        signal.app = "iTerm"
        signal.exceptTitle = "^vim"
        XCTAssertTrue(signal.matches(SignalOccurrence(event: .windowFocused, app: "iTerm", title: "zsh")))
        XCTAssertFalse(signal.matches(SignalOccurrence(event: .windowFocused, app: "iTerm", title: "vim notes")))
        XCTAssertFalse(signal.matches(SignalOccurrence(event: .windowFocused, app: "Mail", title: "zsh")))
        var spaces = Signal(event: .spaceChanged, action: "echo", line: 2)
        spaces.app = "iTerm"
        XCTAssertTrue(spaces.matches(SignalOccurrence(event: .spaceChanged)), "a space event has no app to filter")
    }
}

@MainActor
final class SignalControllerTests: XCTestCase {

    private var started: [(line: String, environment: [String: String], end: @Sendable (Int32) -> Void)] = []

    private func makeController(_ signals: [Signal]) -> SignalController {
        var shell = ShellRunner()
        shell.loginShell = { "/bin/zsh" }
        shell.launch = { [unowned self] _, arguments, environment, onExit in
            MainActor.assumeIsolated { self.started.append((arguments.last ?? "", environment, onExit)) }
        }
        let controller = SignalController(shell: shell)
        controller.signals = signals
        return controller
    }

    private func snapshot(_ windows: [Window]) -> SpaceSnapshot {
        SpaceSnapshot(spaces: [space(1, index: 1, focus: true)], windows: windows)
    }

    func testAFrameEventTellsAMoveFromAChangeOfSize() {
        let controller = makeController([Signal(event: .windowMoved, action: "echo moved", line: 1),
                                         Signal(event: .windowResized, action: "echo resized", line: 2)])
        let shown = snapshot([window(1)])
        controller.handle(shown)
        let start = shown.windows[0].cgFrame
        controller.windowFrameChanged(1, frame: start.offsetBy(dx: 40, dy: 0), in: shown)
        XCTAssertEqual(started.map(\.line), ["echo moved"])
        controller.windowFrameChanged(1, frame: CGRect(origin: start.offsetBy(dx: 40, dy: 0).origin, size: CGSize(width: 900, height: 500)), in: shown)
        XCTAssertEqual(started.map(\.line), ["echo moved", "echo resized"])
        XCTAssertEqual(started.last?.environment["TILINGBUD_WINDOW_ID"], "1")
    }

    func testFramesAreReadOnlyWhileASignalListensForThem() {
        XCTAssertFalse(makeController([Signal(event: .windowCreated, action: "echo new", line: 1)]).listensForFrameChanges)
        XCTAssertTrue(makeController([Signal(event: .windowResized, action: "echo resized", line: 1)]).listensForFrameChanges)
    }

    func testTheFirstSnapshotIsNoEventAndANewWindowIs() {
        let controller = makeController([Signal(event: .windowCreated, action: "echo new", line: 1)])
        controller.handle(snapshot([window(1), window(2)]))
        XCTAssertTrue(started.isEmpty, "the windows open at the start are no events")
        controller.handle(snapshot([window(1), window(2), window(3)]))
        XCTAssertEqual(started.map(\.line), ["echo new"])
        XCTAssertEqual(started.first?.environment["TILINGBUD_WINDOW_ID"], "3")
    }

    func testARunningSignalRunsOnceMoreForTheNewestOccurrence() async {
        let controller = makeController([Signal(event: .systemWoke, action: "echo woke", line: 1)])
        controller.report(SignalOccurrence(event: .systemWoke))
        controller.report(SignalOccurrence(event: .systemWoke))
        controller.report(SignalOccurrence(event: .systemWoke))
        XCTAssertEqual(started.count, 1, "still running: the others wait")
        started[0].end(0)
        for _ in 0..<20 where started.count < 2 { await Task.yield() }
        XCTAssertEqual(started.count, 2, "one waiting run, not two")
    }

    func testTheToolCanListButNotAddSignals() throws {
        XCTAssertEqual(try CommandParser.parse("query --signals"), .querySignals)
        XCTAssertThrowsError(try CommandParser.parse("signal --add event=window_created action=echo"))
        let data = try CommandJSON.signals([Signal(event: .spaceChanged, action: "sketchybar --trigger space", line: 4)])
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(listed.first?["event"] as? String, "space_changed")
        XCTAssertEqual(listed.first?["action"] as? String, "sketchybar --trigger space")
        XCTAssertEqual(listed.first?["index"] as? Int, 1)
    }
}
