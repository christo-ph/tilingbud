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

/// Assigns an app to a space in the fake window server: every window of the process goes there, space 0 releases.
private final class FakeAssigner: ProcessSpaceAssigning {
    var isSupported = true
    /// Result code of an assignment (space 0 always answers 0)
    var result: Int32 = 0
    var effective = true
    let source: MutableSource
    var calls: [(pid: Int, space: Int)] = []
    init(_ source: MutableSource) { self.source = source }

    func assign(pid: Int, toSpace spaceID: Int) -> Int32? {
        calls.append((pid, spaceID))
        guard spaceID != 0 else { return 0 }
        guard result == 0 else { return result }
        if effective {
            for info in source.windows where info[kCGWindowOwnerPID as String] as? Int == pid {
                if let id = info[kCGWindowNumber as String] as? Int { source.windowSpaces[id] = [spaceID] }
            }
        }
        return 0
    }
}

@MainActor
final class ProcessAssignmentMoveTests: XCTestCase {

    private var source = MutableSource()
    private lazy var assigner = FakeAssigner(source)
    private lazy var drag = FakeStrategy(.dragDuringSwitch, effective: true, source: source)

    private func makeManager() throws -> NativeManager {
        let manager = NativeManager(
            api: .system, source: source, moveStrategies: [drag],
            appMoveStrategy: ProcessAssignmentStrategy(assigner: assigner, source: source, arrivalTimeout: .milliseconds(100)),
            switchDriver: FakeSwitchDriver(source), moveVerificationTimeout: .milliseconds(100))
        try XCTSkipIf(manager.capabilities[.windowMove]?.isAvailable != true, "window move unavailable on this system")
        return manager
    }

    private func target(_ id: Int = 4) -> ListedSpace {
        ListedSpace(space: Space(id: id, index: 2, label: "", type: .float, display: 1, hasFocus: false, isVisible: false),
                    displayIdentifier: "D1", displayLocalIndex: 2)
    }

    private func window(_ id: Int, pid: Int) -> Window {
        Window(id: id, pid: pid, app: "App", title: "", space: 1, frame: .init(x: 0, y: 0, w: 300, h: 200),
               hasFocus: false, state: .shown, isSticky: false)
    }

    func testTheStrategyAssignsWaitsForTheWindowsAndReleases() async throws {
        let strategy = ProcessAssignmentStrategy(assigner: assigner, source: source, arrivalTimeout: .milliseconds(100))
        try await strategy.move([window(10, pid: 100), window(11, pid: 100)], to: target(), spaces: [], returnToOrigin: true)
        XCTAssertEqual(assigner.calls.map(\.pid), [100, 100])
        XCTAssertEqual(assigner.calls.map(\.space), [4, 0], "assigned to the target, then released")
        XCTAssertEqual(source.windowSpaces[10], [4])
        XCTAssertEqual(source.windowSpaces[11], [4])
    }

    func testARefusedAssignmentThrowsAndIsReleased() async throws {
        assigner.result = 1000
        let strategy = ProcessAssignmentStrategy(assigner: assigner, source: source, arrivalTimeout: .milliseconds(100))
        do {
            try await strategy.move([window(12, pid: 200)], to: target(), spaces: [], returnToOrigin: true)
            XCTFail("a refused assignment must throw")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertEqual(assigner.calls.map(\.space), [4, 0])
        XCTAssertEqual(source.windowSpaces[12], [1])
    }

    func testWindowsOfSeveralAppsAreNotAssigned() async throws {
        let strategy = ProcessAssignmentStrategy(assigner: assigner, source: source)
        do {
            try await strategy.move([window(10, pid: 100), window(12, pid: 200)], to: target(), spaces: [], returnToOrigin: true)
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(assigner.calls.isEmpty)
    }

    func testUnavailableWithoutTheFunction() {
        assigner.isSupported = false
        let strategy = ProcessAssignmentStrategy(assigner: assigner, source: source)
        XCTAssertEqual(strategy.unavailability()?.code, .missingProcessAssignment)
    }

    func testAllWindowsOfAnAppMoveByAssignmentWithoutADrag() async throws {
        let manager = try makeManager()
        let results = try await manager.moveApplicationWindows(pid: 100, toSpace: 4)
        XCTAssertEqual(results, [10: .moved, 11: .moved])
        XCTAssertEqual(assigner.calls.map(\.space), [4, 0])
        XCTAssertEqual(drag.calls, 0)
        XCTAssertEqual(manager.capabilities[.windowMove]?.code, .moveDrag,
                       "the single-window strategy stays the one shown")
    }

    func testTheOnlyWindowOfAnAppMovesByAssignment() async throws {
        let manager = try makeManager()
        try await manager.moveWindow(id: 12, toSpace: 4)
        XCTAssertEqual(assigner.calls.map(\.pid), [200, 200])
        XCTAssertEqual(drag.calls, 0)
        XCTAssertEqual(source.windowSpaces[12], [4])
    }

    func testOneOfSeveralWindowsOfAnAppMovesByTheProfileOrder() async throws {
        let manager = try makeManager()
        try await manager.moveWindow(id: 10, toSpace: 4)
        XCTAssertTrue(assigner.calls.isEmpty, "the assignment would take the app's other window along")
        XCTAssertEqual(drag.calls, 1)
        XCTAssertEqual(source.windowSpaces[10], [4])
        XCTAssertEqual(source.windowSpaces[11], [1])
    }

    func testAnAssignmentWithoutEffectFallsBackToTheDragAndIsDroppedForTheSession() async throws {
        assigner.effective = false
        let manager = try makeManager()
        let results = try await manager.moveApplicationWindows(pid: 100, toSpace: 4)
        XCTAssertEqual(results, [10: .moved, 11: .moved])
        XCTAssertEqual(assigner.calls.map(\.space), [4, 0], "released although nothing moved")
        XCTAssertEqual(drag.calls, 1)

        try await manager.moveWindow(id: 12, toSpace: 4)
        XCTAssertEqual(assigner.calls.count, 2, "not tried again in this session")
        XCTAssertEqual(drag.calls, 2)
    }

    func testARefusedAssignmentIsDroppedForTheSession() async throws {
        assigner.result = 1000
        let manager = try makeManager()
        try await manager.moveWindow(id: 12, toSpace: 4)
        XCTAssertEqual(drag.calls, 1)
        _ = try await manager.moveApplicationWindows(pid: 100, toSpace: 4)
        XCTAssertEqual(assigner.calls.filter { $0.space != 0 }.count, 1, "not tried again in this session")
    }

    func testAFailedMoveNamesTheDesktopNotTheSpaceID() async throws {
        assigner.effective = false
        drag.effective = false
        let manager = try makeManager()
        do {
            try await manager.moveWindow(id: 12, toSpace: 4)
            XCTFail("nothing moved the window")
        } catch let error as TilingManagerError {
            guard case .operationFailed(let message) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertEqual(message.english, "The system did not move window 12 to desktop 2")
        }
    }
}

/// Opt in (TEST_RUNNER_TILINGBUD_LIVE_MOVE=1). Moves a window of another app with each single-window move strategy on
/// its own, to a neighboring space and back, and fails when the first mechanism of the version profile did not move it.
/// A second case does the same with an Electron window (VS Code or Cursor, whose title bar the app draws itself) when
/// one runs; a third moves all windows of a TextEdit instance by the process assignment and checks that the assignment
/// was released. Each writes the macOS build, the SIP state and the result per strategy to a report in /tmp.
///
/// The window belongs to a separate Activity Monitor instance started from the shell before the test
/// (Calculator does not work: its title bar area is its display, the drag cannot hold it there)
/// (`just live MOVE` does that): apps started by the test process get no usable Accessibility tree,
/// and a move of the test's own window proves nothing for other apps' windows. The strategies are injected, so the
/// process assignment (tried first when all windows of an app go) stays out of the first two cases.
@MainActor
final class WindowMoveLiveTests: XCTestCase {

    private static let electronApps = ["com.microsoft.VSCode": "Visual Studio Code", "com.todesktop.230313mzl4w4u92": "Cursor"]

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MOVE"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_MOVE=1 (see just live MOVE)")
    }

    /// The single-window strategy the version profile tries first on this build
    private var firstMechanism: WindowMoveStrategyKind {
        MacOSVersionProfile.current.moveStrategyOrder.first { WindowMoveStrategyKind.singleWindowKinds.contains($0) } ?? .dragDuringSwitch
    }

    func testLiveMoveOfAnotherAppsWindowWithEachStrategy() async throws {
        let appName = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MOVE_APP"] ?? "Activity Monitor"
        let instance = try XCTUnwrap(
            NSWorkspace.shared.runningApplications
                .filter { $0.localizedName == appName }
                .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) },
            "start a separate instance first: open -n -a \(appName)")
        try await moveWithEachStrategy(pid: Int(instance.processIdentifier), appName: appName, report: "/tmp/tilingbud_move_live.txt")
    }

    /// An app that draws its own title bar starts dragging only after about 10 pt and has a button in the middle of it
    func testLiveMoveOfAnElectronWindow() async throws {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { Self.electronApps[$0.bundleIdentifier ?? ""] != nil }) else {
            try LiveReport.write("skipped: neither VS Code nor Cursor runs", to: "/tmp/tilingbud_move_electron_live.txt")
            throw XCTSkip("no Electron window: neither VS Code nor Cursor runs")
        }
        let name = Self.electronApps[app.bundleIdentifier ?? ""] ?? "Electron app"
        try await moveWithEachStrategy(pid: Int(app.processIdentifier), appName: name, report: "/tmp/tilingbud_move_electron_live.txt",
                                       skipWithoutWindow: true)
    }

    /// The process assignment moves every window of an app and is released afterwards: a window opened after the move
    /// appears on the desktop shown, not on the target
    func testLiveMoveOfAllWindowsOfAnAppByProcessAssignment() async throws {
        try XCTSkipIf(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first != nil,
                      "TextEdit runs; quit it first")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud-move-live")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ["first", "second", "later"].map { name in
            let file = folder.appendingPathComponent("\(name).txt")
            try name.write(to: file, atomically: true, encoding: .utf8)
            return file
        }
        let textEdit = try XCTUnwrap(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        let app = try await NSWorkspace.shared.open(Array(files.prefix(2)), withApplicationAt: textEdit, configuration: configuration)
        defer { if !app.isTerminated { app.forceTerminate() } }
        let pid = Int(app.processIdentifier)

        let api = SkyLightAPI.system
        let source = SystemWindowServer(api: api)
        let manager = NativeManager()
        var windows: [Window] = []
        for _ in 0..<50 where windows.count < 2 {
            try await Task.sleep(for: .milliseconds(100))
            windows = try await manager.querySnapshot().windows.filter { $0.pid == pid && !$0.isMinimized && !$0.isSticky }
        }
        try XCTSkipIf(windows.count < 2, "TextEdit showed \(windows.count) of its two documents")
        let snapshot = try await manager.querySnapshot()
        guard let origin = snapshot.spaces.first(where: { $0.id == windows[0].space }), origin.isVisible,
              let display = origin.displayIdentifier,
              let target = snapshot.spaces.first(where: {
                  $0.display == origin.display && $0.type != .fullscreen && abs($0.index - origin.index) == 1
              }) else {
            throw XCTSkip("TextEdit's documents are not on a shown desktop with a neighbor")
        }
        let listedTarget = ListedSpace(space: target, displayIdentifier: display,
                                       displayLocalIndex: snapshot.regularSpaces(onDisplay: target.display).firstIndex { $0.id == target.id }.map { $0 + 1 })
        let strategy = ProcessAssignmentStrategy(assigner: SystemProcessSpaceAssigner(api: api), source: source)
        var lines = ["TextEdit \(pid), windows \(windows.map(\.id)) on space \(origin.id)"]
        var moveError: Error?
        do {
            try await strategy.move(windows, to: listedTarget, spaces: [], returnToOrigin: true)
        } catch {
            moveError = error
        }
        let locations = source.spaceIDs(forWindows: windows.map(\.id))
        let allMoved = windows.allSatisfy { locations[$0.id] == [target.id] }
        lines.append("assigned to space \(target.id) and released: \(moveError.map { "failed: \($0.localizedDescription)" } ?? "ok"); "
                     + "windows now \(windows.map { "\($0.id) on \(locations[$0.id] ?? [])" })")

        // A document opened in the same instance after the release
        let later = NSWorkspace.OpenConfiguration()
        later.activates = false
        _ = try await NSWorkspace.shared.open([files[2]], withApplicationAt: textEdit, configuration: later)
        var newWindow: Window?
        for _ in 0..<50 where newWindow == nil {
            try await Task.sleep(for: .milliseconds(100))
            newWindow = try await manager.querySnapshot().windows.first { $0.pid == pid && !windows.map(\.id).contains($0.id) }
        }
        let newSpace = newWindow.flatMap { source.spaceIDs(forWindows: [$0.id])[$0.id] }
        lines.append("new document: \(newWindow.map { "window \($0.id) on \(newSpace ?? [])" } ?? "no window") (shown: \(origin.id))")

        app.forceTerminate()
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_move_app_live.txt")
        let report = lines.joined(separator: "\n")
        XCTAssertTrue(allMoved, "the process assignment did not move every TextEdit window:\n\(report)")
        XCTAssertEqual(newSpace, [origin.id], "the assignment was not released: the new document did not open on the shown desktop:\n\(report)")
    }

    /// Moves a window of the app to a neighboring space and back with each single-window strategy, writes the report
    /// and fails when the profile's first mechanism did not move the window (skips without a window to move when asked)
    private func moveWithEachStrategy(pid: Int, appName: String, report path: String, skipWithoutWindow: Bool = false) async throws {
        // One desktop per display (TilingBud's workspaces): a second one is added for the move
        try await LiveDesktops.withSecondDesktop {
            var lines = ["Accessibility for the test host: \(AXIsProcessTrusted()); profile's first mechanism: \(firstMechanism.rawValue)"]
            var moved: [WindowMoveStrategyKind: Bool] = [:]

            for kind in WindowMoveStrategyKind.singleWindowKinds {
                let manager = NativeManager(moveStrategies: [liveStrategy(kind)])
                let snapshot = try await manager.querySnapshot()
                let candidates = snapshot.windows.filter { $0.pid == pid && !$0.isMinimized && !$0.isSticky }
                // A window on the desktop shown first: the drag grabs it there
                let shown = Set(snapshot.spaces.filter(\.isVisible).map(\.id))
                guard let window = candidates.first(where: { shown.contains($0.space) }) ?? candidates.first,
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
                    moved[kind] = true
                    result = "\(appName) window \(window.id) moved \(origin.id) -> \(target.id)"
                    try await manager.moveWindow(id: window.id, toSpace: origin.id)
                    result += ", back"
                } catch {
                    moved[kind] = moved[kind] ?? false
                    result = "failed: \(error.localizedDescription)"
                }
                lines.append("\(kind.rawValue): \(result); status: \(manager.capabilities[.windowMove]?.summary ?? "-")")
                try await Task.sleep(for: .milliseconds(500))
            }

            let report = lines.joined(separator: "\n")
            try LiveReport.write(report, to: path)
            try XCTSkipIf(skipWithoutWindow && moved.isEmpty, "no \(appName) window to move:\n\(report)")
            XCTAssertEqual(moved[firstMechanism], true,
                           "the profile's first mechanism, \(firstMechanism.rawValue), did not move the \(appName) window:\n\(report)")
        }
    }

    private func liveStrategy(_ kind: WindowMoveStrategyKind) -> WindowMoveStrategy {
        let api = SkyLightAPI.system
        switch kind {
        case .bridgedOperation:
            return BridgedMoveStrategy(mover: SystemWindowMover(api: api))
        case .processAssignment:
            return ProcessAssignmentStrategy(assigner: SystemProcessSpaceAssigner(api: api), source: SystemWindowServer(api: api))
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
