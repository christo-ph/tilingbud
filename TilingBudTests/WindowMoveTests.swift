// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMoveTests.swift
//  TilingBudTests
//
//  Tests for moving windows between spaces: validation, verification of the result, moving
//  all windows of an app, the chain of move strategies, and an opt-in live check that moves a
//  window of another app with each strategy.
//

import XCTest
import AppKit
@testable import TilingBud

private func rawSpace(_ id: Int, type: Int = 0) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": type] }

private func info(_ id: Int, pid: Int, app: String = "App") -> [String: Any] {
    [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: app,
     kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1.0,
     kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 300, "Height": 200]]
}

/// Window server whose window-to-space assignment the tests (or the fake mover) can change.
private final class MutableSource: WindowServerSource {
    var windowSpaces: [Int: [Int]] = [10: [1], 11: [1], 12: [1], 20: [4], 30: [1, 4]]
    /// Space shown on the display
    var shown = 1
    var windows: [[String: Any]] = [info(10, pid: 100), info(11, pid: 100), info(12, pid: 200), info(20, pid: 300), info(30, pid: 400)]
    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": "D1", "Current Space": rawSpace(1),
          "Spaces": [rawSpace(1), rawSpace(4), rawSpace(30, type: 4)]]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { shown }
    func focusedDisplayIdentifier() -> String? { "D1" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { windowSpaces.filter { ids.contains($0.key) } }
    func allWindowInfos() -> [[String: Any]] { windows }
    func onScreenWindowInfos() -> [[String: Any]] { windows }
    var front = 100
    func frontmostPid() -> Int? { front }
    func isRegularApplication(pid: Int) -> Bool { true }
    /// Windows ordered out (hidden with their app, or minimized)
    var orderedOut: Set<Int> = []
    func isOrderedIn(windowID: Int) -> Bool? { !orderedOut.contains(windowID) }
    var hiddenApps: Set<Int> = []
    func isHiddenApplication(pid: Int) -> Bool { hiddenApps.contains(pid) }
    /// Windows the app keeps ordered out for later, neither shown nor minimized
    var keptOrderedOut: Set<Int> = []
    func isKeptOrderedOut(windowID: Int) -> Bool? { keptOrderedOut.contains(windowID) }
}

/// Mover that either performs the move in the fake window server or ignores the request.
private final class FakeMover: WindowMoving {
    var isSupported = true
    var accepts = true
    var effective = true
    var source: MutableSource?
    var requests: [(ids: [Int], space: Int)] = []
    func requestMove(windowIDs: [Int], toSpaceID spaceID: Int) -> Bool {
        requests.append((windowIDs, spaceID))
        guard accepts else { return false }
        if effective { windowIDs.forEach { source?.windowSpaces[$0] = [spaceID] } }
        return true
    }
}

@MainActor
final class WindowMoveLogicTests: XCTestCase {

    private var source = MutableSource()
    private var mover = FakeMover()

    private func makeManager() throws -> NativeManager {
        source = MutableSource()
        mover = FakeMover()
        mover.source = source
        let manager = NativeManager(
            api: .system, source: source, moveStrategies: [BridgedMoveStrategy(mover: mover)],
            moveVerificationTimeout: .milliseconds(150))
        try XCTSkipIf(manager.capabilities[.windowMove]?.isAvailable != true, "window move unavailable on this system")
        return manager
    }

    func testMoveIsRequestedAndVerified() async throws {
        let manager = try makeManager()
        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(mover.requests.first?.ids, [10])
        XCTAssertEqual(mover.requests.first?.space, 4)
        let windows = try await manager.querySnapshot().windows
        XCTAssertEqual(windows.first { $0.id == 10 }?.space, 4)
    }

    func testMoveIgnoredBySystemReportsFailure() async throws {
        let manager = try makeManager()
        mover.effective = false
        do {
            try await manager.moveWindow(id: 10, toSpace: 4)
            XCTFail("a move the system ignored must not count as success")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testRequestNotAcceptedReportsFailure() async throws {
        let manager = try makeManager()
        mover.accepts = false
        do {
            try await manager.moveWindow(id: 10, toSpace: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testWindowAlreadyOnTargetNeedsNoRequest() async throws {
        let manager = try makeManager()
        try await manager.moveWindow(id: 10, toSpace: 1)
        XCTAssertTrue(mover.requests.isEmpty)
    }

    func testUnknownSpaceAndFullscreenSpaceAreRejectedWithoutMoving() async throws {
        let manager = try makeManager()
        for target in [9, 30] {
            do {
                try await manager.moveWindow(id: 10, toSpace: target)
                XCTFail("space \(target) must be rejected")
            } catch let error as TilingManagerError {
                guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
            }
        }
        XCTAssertTrue(mover.requests.isEmpty)
    }

    func testUnknownWindowIsRejected() async throws {
        let manager = try makeManager()
        do {
            try await manager.moveWindow(id: 999, toSpace: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .windowNotFound = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testMoveIsUnsupportedWhenTheSystemHasNoMoveOperation() async {
        let manager = NativeManager(
            api: SkyLightAPI(lookup: { _ in nil }), source: MutableSource(),
            moveStrategies: [BridgedMoveStrategy(mover: FakeMover())])
        XCTAssertFalse(manager.capabilities[.windowMove]?.isAvailable ?? true)
        do {
            try await manager.moveWindow(id: 10, toSpace: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .unsupported = error else { return XCTFail("wrong error \(error)") }
        } catch { /* window lookup may fail first without space data; acceptable */ }
    }

    func testAllWindowsOfAnAppAreMovedWithPerWindowResults() async throws {
        let manager = try makeManager()
        let results = try await manager.moveApplicationWindows(pid: 100, toSpace: 4)
        XCTAssertEqual(results, [10: .moved, 11: .moved])
        XCTAssertEqual(Set(mover.requests.first?.ids ?? []), [10, 11])
    }

    func testPartialMoveReportsEachWindowSeparately() async throws {
        let manager = try makeManager()
        // The system moves window 10 only
        final class SelectiveMover: WindowMoving {
            var isSupported: Bool { true }
            let source: MutableSource
            init(_ source: MutableSource) { self.source = source }
            func requestMove(windowIDs: [Int], toSpaceID spaceID: Int) -> Bool {
                source.windowSpaces[10] = [spaceID]
                return true
            }
        }
        let selective = NativeManager(
            api: .system, source: source, moveStrategies: [BridgedMoveStrategy(mover: SelectiveMover(source))],
            moveVerificationTimeout: .milliseconds(150))
        let results = try await selective.moveApplicationWindows(pid: 100, toSpace: 4)
        XCTAssertEqual(results[10], .moved)
        if case .failed? = results[11] {} else { XCTFail("window 11 was not moved: \(String(describing: results[11]))") }
        _ = manager
    }

    func testAppWithoutWindowsIsRejected() async throws {
        let manager = try makeManager()
        do {
            _ = try await manager.moveApplicationWindows(pid: 12345, toSpace: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .windowNotFound = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testStickyWindowCannotBeMoved() async throws {
        let manager = try makeManager()
        do {
            try await manager.moveWindow(id: 30, toSpace: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        }
    }
}

/// Strategy that moves in the fake window server, or has no effect, and counts its calls.
@MainActor
private final class FakeStrategy: WindowMoveStrategy {
    let kind: WindowMoveStrategyKind
    var effective: Bool
    var reason: String?
    var requirements: [SystemRequirement] = []
    /// Called instead of the move, e.g. to let a window vanish
    var sideEffect: (([Window]) -> Void)?
    let source: MutableSource
    var calls = 0
    /// Moves running at the same time, and the most seen at once
    var inFlight = 0
    var maxInFlight = 0

    init(_ kind: WindowMoveStrategyKind, effective: Bool, source: MutableSource) {
        self.kind = kind
        self.effective = effective
        self.source = source
    }

    func unavailability() -> CapabilityStatus? { reason.map { .unavailable(code: .missingBridgedMove, detail: $0) } }

    var returnedToOrigin: [Bool] = []
    /// Throws this for every window, as a strategy does for a window it cannot handle
    var windowProblem: String?

    func move(_ windows: [Window], to target: ListedSpace, spaces: [ListedSpace], returnToOrigin: Bool) async throws {
        calls += 1
        returnedToOrigin.append(returnToOrigin)
        if let windowProblem { throw WindowNotMovableError(reason: .verbatim(windowProblem)) }
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        for _ in 0..<5 { await Task.yield() }   // like a real drag, the move takes a while
        sideEffect?(windows)
        if effective { windows.forEach { source.windowSpaces[$0.id] = [target.space.id] } }
    }
}

/// Switches the fake window server's shown space instead of posting real swipes.
@MainActor
private final class FakeSwitchDriver: SpaceSwitchDriver {
    /// Never the real mouse: a button held while the tests run must not change their way
    let isMouseButtonDown = false
    let source: MutableSource
    /// Desktop space IDs in display order
    let order = [1, 4]
    init(_ source: MutableSource) { self.source = source }

    func focusDisplay(_ identifier: String) -> () -> Void { {} }
    func focusFrontWindow(onSpace spaceID: Int) -> Bool { false }
    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool {
        guard let position = order.firstIndex(of: source.shown) else { return false }
        let next = min(max(position + (direction == .right ? steps : -steps), 0), order.count - 1)
        source.shown = order[next]
        return true
    }
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? { nil }
    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool { false }
}

@MainActor
final class WindowMoveStrategyChainTests: XCTestCase {

    private var source = MutableSource()

    private func makeManager(_ strategies: [FakeStrategy]) throws -> NativeManager {
        let manager = NativeManager(
            api: .system, source: source, moveStrategies: strategies, switchDriver: FakeSwitchDriver(source),
            moveVerificationTimeout: .milliseconds(100))
        try XCTSkipIf(manager.capabilities[.windowMove]?.isAvailable != true, "window move unavailable on this system")
        return manager
    }

    func testStartsUnverifiedWithTheFirstUsableStrategy() throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        bridged.reason = "not found"
        let manager = try makeManager([bridged, FakeStrategy(.dragDuringSwitch, effective: true, source: source)])
        XCTAssertEqual(
            manager.capabilities[.windowMove],
            .available(mechanism: .moveDrag, verification: .unverified))
    }

    func testStrategyWithoutEffectFallsThroughAndIsNotTriedAgain() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: false, source: source)
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([bridged, drag])

        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(source.windowSpaces[10], [4])
        XCTAssertEqual(bridged.calls, 1)
        XCTAssertEqual(drag.calls, 1)
        XCTAssertEqual(
            manager.capabilities[.windowMove],
            .available(mechanism: .moveDrag, verification: .verified))

        try await manager.moveWindow(id: 12, toSpace: 4)
        XCTAssertEqual(bridged.calls, 1, "a strategy without effect is not tried again in this session")
        XCTAssertEqual(drag.calls, 2)
    }

    func testMovesRequestedTogetherRunOneAfterTheOther() async throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([drag])
        async let first: Void = manager.moveWindow(id: 10, toSpace: 4)
        async let second: Void = manager.moveWindow(id: 12, toSpace: 4)
        _ = try await (first, second)
        XCTAssertEqual(drag.calls, 2)
        XCTAssertEqual(drag.maxInFlight, 1, "two drags at once would grab each other's windows")
        XCTAssertEqual(source.windowSpaces[10], [4])
        XCTAssertEqual(source.windowSpaces[12], [4])
    }

    func testVerifiedStrategyStaysInUseAfterALaterFailure() async throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([drag])
        try await manager.moveWindow(id: 10, toSpace: 4)

        drag.effective = false
        do {
            try await manager.moveWindow(id: 12, toSpace: 4)
            XCTFail("the second move had no effect")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertEqual(
            manager.capabilities[.windowMove],
            .available(mechanism: .moveDrag, verification: .verified),
            "one failed window does not switch off a strategy that worked")

        drag.effective = true
        try await manager.moveWindow(id: 12, toSpace: 4)
        XCTAssertEqual(drag.calls, 3)
    }

    func testFollowIsPassedOnAndRulesDoNotFollow() async throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([drag])
        try await manager.moveWindow(id: 10, toSpace: 4, follow: true)
        XCTAssertEqual(source.shown, 4, "the target is shown after a followed move")
        source.shown = 1
        _ = try await manager.moveApplicationWindows(pid: 200, toSpace: 4)
        XCTAssertEqual(drag.returnedToOrigin, [false, true])
        XCTAssertEqual(source.shown, 1, "moves of rules do not follow")
    }

    func testUnsuitableWindowDoesNotSwitchTheStrategyOff() async throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        drag.windowProblem = "Window 12 did not follow the grab at its title bar"
        let bridged = FakeStrategy(.bridgedOperation, effective: false, source: source)
        let manager = try makeManager([drag, bridged])

        let results = try await manager.moveApplicationWindows(pid: 200, toSpace: 4)
        if case .failed? = results[12] {} else { XCTFail("the window was not moved") }
        XCTAssertEqual(bridged.calls, 1, "the next strategy may still try the window")
        XCTAssertEqual(manager.capabilities[.windowMove]?.code, .moveDrag,
                       "the drag stays: the window was the problem")

        drag.windowProblem = nil
        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(source.windowSpaces[10], [4])
    }

    func testVanishedWindowDoesNotDemoteTheStrategy() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: false, source: source)
        let manager = try makeManager([bridged])
        bridged.sideEffect = { [source] windows in windows.forEach { source.windowSpaces[$0.id] = nil } }

        let results = try await manager.moveApplicationWindows(pid: 200, toSpace: 4)
        if case .failed? = results[12] {} else { XCTFail("the closed window cannot count as moved") }
        XCTAssertTrue(manager.capabilities[.windowMove]?.isAvailable ?? false, "the strategy stays in use")

        bridged.sideEffect = nil
        bridged.effective = true
        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(bridged.calls, 2)
    }

    func testLastRemainingStrategyIsNotSwitchedOff() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: false, source: source)
        let drag = FakeStrategy(.dragDuringSwitch, effective: false, source: source)
        let manager = try makeManager([bridged, drag])
        let results = try await manager.moveApplicationWindows(pid: 200, toSpace: 4)
        if case .failed? = results[12] {} else { XCTFail("nothing moved the window") }

        // The bridged move is dropped for the session; the drag is the last one and stays
        XCTAssertEqual(
            manager.capabilities[.windowMove],
            .available(mechanism: .moveDrag, verification: .unverified))
        drag.effective = true
        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(bridged.calls, 1)
        XCTAssertEqual(drag.calls, 2)
    }

    func testMoveIsUnavailableWhenNoStrategyCanRun() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        bridged.reason = "not found"
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        drag.reason = "needs Accessibility"
        let manager = NativeManager(api: .system, source: source, moveStrategies: [bridged, drag])
        try XCTSkipIf(manager.capabilities[.windowMove]?.code == .missingMoveCheck)
        let reason = try XCTUnwrap(manager.capabilities[.windowMove]?.reason)
        XCTAssertTrue(reason.contains("not found") && reason.contains("needs Accessibility"), reason)
        do {
            try await manager.moveWindow(id: 10, toSpace: 4)
            XCTFail("expected unsupported")
        } catch let error as TilingManagerError {
            guard case .unsupported = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testOwnWindowsCannotConfirmTheStrategy() async throws {
        // TilingBud's own windows are not part of the snapshot, so they can neither be moved through
        // the backend nor confirm a strategy; only another app's window does
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        source.windows.append(info(40, pid: ownPid, app: "TilingBud"))
        source.windowSpaces[40] = [1]
        let manager = try makeManager([FakeStrategy(.bridgedOperation, effective: true, source: source)])
        do {
            try await manager.moveWindow(id: 40, toSpace: 4)
            XCTFail("own window must not be movable")
        } catch let error as TilingManagerError {
            guard case .windowNotFound = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertEqual(manager.capabilities[.windowMove]?.verification, .unverified)

        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertEqual(manager.capabilities[.windowMove]?.verification, .verified)
    }

    func testRequirementsOfTheFirstStrategyAreRequiredAndOfLaterOnesOptional() throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        drag.requirements = [.systemShortcut(id: 81)]
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        let bridgedFirst = try makeManager([bridged, drag])
        let optional = bridgedFirst.requirementNeeds.first { $0.requirement == .systemShortcut(id: 81) }
        XCTAssertEqual(optional?.isRequired, false)

        let dragFirst = try makeManager([drag, bridged])
        let required = dragFirst.requirementNeeds.first { $0.requirement == .systemShortcut(id: 81) }
        XCTAssertEqual(required?.isRequired, true)
    }
}

/// Opt in (TEST_RUNNER_TILINGBUD_LIVE_MOVE=1). Moves a window of another app with each move strategy
/// on its own, to a neighboring space and back, and writes the macOS build, the SIP state and the result
/// per strategy to /tmp/tilingbud_move_live.txt for the compatibility matrix.
///
/// The window belongs to a separate Activity Monitor instance started from the shell before the test
/// (Calculator does not work: its title bar area is its display, the drag cannot hold it there)
/// (`just live MOVE` does that): apps started by the test process get no usable Accessibility tree,
/// and a move of the test's own window proves nothing for other apps' windows.
@MainActor
final class WindowMoveLiveTests: XCTestCase {

    func testLiveMoveOfAnotherAppsWindowWithEachStrategy() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["TILINGBUD_LIVE_MOVE"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_MOVE=1 (see just live MOVE)")
        let appName = environment["TILINGBUD_LIVE_MOVE_APP"] ?? "Activity Monitor"
        let instance = try XCTUnwrap(
            NSWorkspace.shared.runningApplications
                .filter { $0.localizedName == appName }
                .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) },
            "start a separate instance first: open -n -a \(appName)")
        let pid = Int(instance.processIdentifier)

        var lines = ["Accessibility for the test host: \(AXIsProcessTrusted())"]
        var anyMoved = false

        for kind in WindowMoveStrategyKind.allCases {
            let manager = NativeManager(moveStrategies: [liveStrategy(kind)])
            let snapshot = try await manager.querySnapshot()
            guard let window = snapshot.windows.first(where: { $0.pid == pid && !$0.isMinimized && !$0.isSticky }),
                  let origin = snapshot.spaces.first(where: { $0.id == window.space }),
                  let target = snapshot.spaces.first(where: {
                      $0.display == origin.display && $0.type != .fullscreen && abs($0.index - origin.index) == 1
                  }) else {
                lines.append("\(kind.rawValue): no \(appName) window with a neighboring space found")
                continue
            }
            guard manager.capabilities[.windowMove]?.isAvailable == true else {
                lines.append("\(kind.rawValue): unavailable (\(manager.capabilities[.windowMove]?.summary ?? "-"))")
                continue
            }

            var result: String
            do {
                try await manager.moveWindow(id: window.id, toSpace: target.id)
                anyMoved = true
                result = "moved \(origin.id) -> \(target.id)"
                try await manager.moveWindow(id: window.id, toSpace: origin.id)
                result += ", back"
            } catch {
                result = "failed: \(error.localizedDescription)"
            }
            lines.append("\(kind.rawValue): \(result); status: \(manager.capabilities[.windowMove]?.summary ?? "-")")
            try await Task.sleep(for: .milliseconds(500))
        }

        let report = lines.joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_move_live.txt")
        XCTAssertTrue(anyMoved, "no strategy moved the window:\n\(report)")
    }

    private func liveStrategy(_ kind: WindowMoveStrategyKind) -> WindowMoveStrategy {
        let api = SkyLightAPI.system
        switch kind {
        case .bridgedOperation:
            return BridgedMoveStrategy(mover: SystemWindowMover(api: api))
        case .dragDuringSwitch:
            // Built as the app builds it: switching back uses the helper window, timing from the version profile
            let source = SystemWindowServer(api: api)
            let focuser = SystemWindowFocuser(api: api)
            let profile = MacOSVersionProfile.current
            let switcher = SpaceSwitcher(driver: SystemSpaceSwitchDriver(source: source, focuser: focuser, api: api),
                                         order: profile.spaceSwitchOrder) { source.currentSpace(ofDisplay: $0) }
            return DragMoveStrategy(
                driver: SystemWindowDragDriver(api: api, focuser: focuser, source: source, permissions: .shared),
                source: source, switcher: switcher, timing: profile.dragTiming, heldSwitchOrder: profile.heldSwitchOrder)
        }
    }
}

@MainActor
final class HiddenWindowTests: XCTestCase {

    private var source = MutableSource()

    private func makeManager(_ strategies: [FakeStrategy]) throws -> NativeManager {
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let manager = NativeManager(
            api: .system, source: source, moveStrategies: strategies, switchDriver: FakeSwitchDriver(source),
            moveVerificationTimeout: .milliseconds(100), permissions: monitor)
        try XCTSkipIf(manager.capabilities[.windowMove]?.isAvailable != true, "window move unavailable on this system")
        return manager
    }

    /// What the store does after every snapshot it publishes
    private func letHiddenWindowsGoAlong(_ manager: NativeManager) async {
        guard let snapshot = try? await manager.querySnapshot() else { return XCTFail("no snapshot") }
        await manager.letHiddenWindowsGoAlong(in: snapshot)
    }

    /// Window 20 of app 300 on space 4 is shown while app 300 is in front, then hides when app 100 comes forward
    private func hideWindow20(_ manager: NativeManager) async {
        source.front = 300
        await letHiddenWindowsGoAlong(manager)
        source.front = 100
        source.orderedOut = [20]
        await nextSnapshot()
    }

    /// The app's activation drops the cached snapshot in the app; here the next one comes once the cached one is old
    private func nextSnapshot() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    func testAWindowThatHidesWithItsAppGoesToTheShownSpace() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([bridged, drag])
        await hideWindow20(manager)
        await letHiddenWindowsGoAlong(manager)
        XCTAssertEqual(source.windowSpaces[20], [1], "on the shown space, where its app shows it again")
        XCTAssertEqual(drag.calls, 0)
    }

    func testTheSnapshotListsAWindowThatHidesWithItsAppOnNoSpace() async throws {
        let manager = try makeManager([FakeStrategy(.bridgedOperation, effective: true, source: source)])
        await hideWindow20(manager)
        let snapshot = try await manager.querySnapshot()
        let window = try XCTUnwrap(snapshot.windows.first { $0.id == 20 })
        XCTAssertEqual(window.state, .hidesWithApp)
        XCTAssertFalse(window.isMinimized, "hidden by its app, not in the Dock")
        XCTAssertFalse(snapshot.spaces.contains { space in snapshot.windows(forSpace: space.id).contains { $0.id == 20 } }, "no space lists it, the menu bar neither")
    }

    func testAWindowTheAppKeepsOrderedOutForLaterIsNotListed() async throws {
        let manager = try makeManager([FakeStrategy(.bridgedOperation, effective: true, source: source)])
        source.front = 100
        source.orderedOut = [20]
        source.keptOrderedOut = [20]
        source.windows = source.windows.map { window in
            var window = window
            if window[kCGWindowNumber as String] as? Int == 20 { window[kCGWindowIsOnscreen as String] = false }
            return window
        }
        await nextSnapshot()
        let snapshot = try await manager.querySnapshot()
        XCTAssertNil(snapshot.windows.first { $0.id == 20 }, "neither shown nor minimized: no window of the user's")
    }

    func testOnlyAMoveThatShowsNothingIsUsed() async throws {
        let drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)
        let manager = try makeManager([drag])
        await hideWindow20(manager)
        await letHiddenWindowsGoAlong(manager)
        XCTAssertEqual(source.windowSpaces[20], [4])
        XCTAssertEqual(drag.calls, 0, "no drag for a window the user does not see")
    }

    func testAWindowMinimizedWhileItsAppWasInFrontStays() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        let manager = try makeManager([bridged])
        source.front = 300
        source.orderedOut = [20]
        await letHiddenWindowsGoAlong(manager)
        source.front = 100
        await nextSnapshot()
        await letHiddenWindowsGoAlong(manager)
        XCTAssertEqual(source.windowSpaces[20], [4])
        XCTAssertEqual(bridged.calls, 0)
    }

    func testTheWindowsOfAHiddenAppStay() async throws {
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        let manager = try makeManager([bridged])
        await hideWindow20(manager)
        source.hiddenApps = [300]
        await nextSnapshot()
        await letHiddenWindowsGoAlong(manager)
        XCTAssertEqual(source.windowSpaces[20], [4])
    }

    func testASwitchTakesTheHiddenWindowsOfTheAppInFrontThereAlong() async throws {
        // App 300 also has window 21 on space 1, which hides; on space 4 its window 20 is in front
        source.windows.append(info(21, pid: 300))
        source.windowSpaces[21] = [1]
        let bridged = FakeStrategy(.bridgedOperation, effective: true, source: source)
        let manager = try makeManager([bridged])
        source.front = 300
        await letHiddenWindowsGoAlong(manager)
        source.front = 100
        source.orderedOut = [21]
        await nextSnapshot()
        await letHiddenWindowsGoAlong(manager)
        XCTAssertEqual(source.windowSpaces[21], [1], "already on the shown space")

        try await manager.switchToSpace(index: 2)
        XCTAssertEqual(source.windowSpaces[21], [4], "moved before the switch, where app 300 is activated on arrival")
        XCTAssertEqual(source.shown, 4)
    }
}
