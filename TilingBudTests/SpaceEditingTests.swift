// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceEditingTests.swift
//  TilingBudTests
//
//  Tests for creating and removing spaces: the native backend's checks and verification with a
//  simulated Mission Control, plus an opt-in live test that adds a space and removes it again.
//

import XCTest
import ApplicationServices
@testable import TilingBud

private func rawSpace(_ id: Int, type: Int = 0) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": type] }

/// A window server whose list of spaces the simulated Mission Control changes.
private final class EditableSource: WindowServerSource {
    var spaceIDs = [1, 4, 5]
    var fullscreenIDs: [Int] = []
    /// Mission Control shows the full-screen spaces before the desktops (an app made full screen from space 1)
    var fullscreenInFront = false
    /// Spaces of a second display "D2", nil without one
    var secondDisplaySpaceIDs: [Int]?
    var active = 1
    func displaySpaces() -> [[String: Any]]? {
        let first: [String: Any] = ["Display Identifier": "D1", "Current Space": rawSpace(active),
                                    "Spaces": fullscreenInFront
                                        ? fullscreenIDs.map { rawSpace($0, type: 4) } + spaceIDs.map { rawSpace($0) }
                                        : spaceIDs.map { rawSpace($0) } + fullscreenIDs.map { rawSpace($0, type: 4) }]
        guard let second = secondDisplaySpaceIDs, let shown = second.first else { return [first] }
        return [first, ["Display Identifier": "D2", "Current Space": rawSpace(shown), "Spaces": second.map { rawSpace($0) }]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { active }
    func focusedDisplayIdentifier() -> String? { "D1" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { [:] }
    func allWindowInfos() -> [[String: Any]] { [] }
    func onScreenWindowInfos() -> [[String: Any]] { [] }
    func frontmostPid() -> Int? { nil }
    func isRegularApplication(pid: Int) -> Bool { true }
}

@MainActor
private final class SimulatedMissionControl: SpaceEditing {
    let source: EditableSource
    var works = true
    /// Mission Control refuses with this message (it shows no spaces bar, the press is not accepted)
    var refusal: String?
    /// How many presses Mission Control refuses before it works; nil refuses every one
    var refusals: Int?
    var adds: [String] = []
    var removals: [(position: Int, display: String)] = []
    var nextID = 20
    init(_ source: EditableSource) { self.source = source }

    func addSpace(onDisplay display: String) async throws {
        adds.append(display)
        if let refusal, refusals.map({ adds.count <= $0 }) ?? true { throw TilingManagerError.operationFailed(.verbatim(refusal)) }
        if works { source.spaceIDs.append(nextID); nextID += 1 }
    }
    func removeSpace(atPosition position: Int, onDisplay display: String) async throws {
        removals.append((position, display))
        let desktopIndex = position - 1 - (source.fullscreenInFront ? source.fullscreenIDs.count : 0)
        if works { source.spaceIDs.remove(at: desktopIndex) }
    }
    var moves: [(position: Int, display: String, target: String)] = []
    func moveSpace(atPosition position: Int, onDisplay display: String, toDisplay target: String) async throws {
        moves.append((position, display, target))
        guard works, display == "D1", target == "D2" else { return }
        source.secondDisplaySpaceIDs?.append(source.spaceIDs.remove(at: position - 1))
    }
}

@MainActor
private func trustedMonitor() -> PermissionMonitor {
    PermissionMonitor(system: PermissionMonitor.System(
        isAccessibilityGranted: { true }, isScreenRecordingGranted: { false },
        probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
}

@MainActor
final class SpaceEditingLogicTests: XCTestCase {

    /// Failures of the Mission Control way, kept apart from the app's own defaults
    private var failures: UserDefaults!

    override func setUp() async throws {
        let suite = "TilingBudTests-\(UUID().uuidString)"
        failures = UserDefaults(suiteName: suite)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    /// - Parameter directMove: The window server's direct space move; nil leaves only Mission Control
    private func make(directMove: NativeManager.DirectSpaceMove? = nil,
                      _ configure: (EditableSource, SimulatedMissionControl) -> Void = { _, _ in }) throws -> (NativeManager, EditableSource, SimulatedMissionControl) {
        let source = EditableSource()
        let editor = SimulatedMissionControl(source)
        configure(source, editor)
        let manager = NativeManager(api: .system, source: source, spaceEditor: editor, permissions: trustedMonitor(),
                                    spaceEditingRecord: failures, directSpaceMove: directMove)
        try XCTSkipIf(manager.capabilities[.spaceManagement]?.isAvailable != true, "space management unavailable")
        return (manager, source, editor)
    }

    func testCreateReturnsTheIDOfTheNewSpace() async throws {
        let (manager, source, editor) = try make()
        let id = try await manager.createSpace(onDisplay: nil)
        XCTAssertEqual(id, 20)
        XCTAssertEqual(source.spaceIDs, [1, 4, 5, 20])
        XCTAssertEqual(editor.adds, ["D1"], "the focused display")
    }

    func testCreateOnAnUnknownDisplayIsRejectedWithoutTouchingMissionControl() async throws {
        let (manager, _, editor) = try make()
        do {
            _ = try await manager.createSpace(onDisplay: 5)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertTrue(editor.adds.isEmpty)
    }

    func testCreateThatMissionControlIgnoredIsReportedAsFailure() async throws {
        let (manager, _, _) = try make { _, editor in editor.works = false }
        do {
            _ = try await manager.createSpace(onDisplay: nil)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testASuccessfulEditVerifiesTheWay() async throws {
        let (manager, _, _) = try make()
        XCTAssertEqual(manager.capabilities[.spaceManagement]?.verification, .unverified, "not tried yet")
        _ = try await manager.createSpace(onDisplay: nil)
        XCTAssertEqual(manager.capabilities[.spaceManagement]?.verification, .verified)
    }

    /// Mission Control refused twice (26.6.2 refused every press): the way is off, also for the next launch on this build, until tried again
    func testARefusalByMissionControlTurnsTheWayOffForThisBuild() async throws {
        let (manager, source, editor) = try make { _, editor in editor.refusal = "Mission Control did not show its spaces bar" }
        _ = try? await manager.createSpace(onDisplay: nil)
        XCTAssertEqual(editor.adds.count, 2, "turned off after the second refusal")
        XCTAssertFalse(manager.capabilities[.spaceManagement]?.isAvailable ?? true)
        XCTAssertTrue(manager.capabilities[.spaceManagement]?.reason?.contains("did not show its spaces bar") ?? false)

        let nextLaunch = NativeManager(api: .system, source: source, spaceEditor: editor, permissions: trustedMonitor(),
                                       spaceEditingRecord: failures)
        XCTAssertFalse(nextLaunch.capabilities[.spaceManagement]?.isAvailable ?? true, "shown before any press")

        nextLaunch.retrySpaceEditing()
        XCTAssertEqual(nextLaunch.capabilities[.spaceManagement]?.verification, .unverified)
        let afterRetry = NativeManager(api: .system, source: source, spaceEditor: editor, permissions: trustedMonitor(),
                                       spaceEditingRecord: failures)
        XCTAssertEqual(afterRetry.capabilities[.spaceManagement]?.isAvailable, true, "offered again on the next launch too")
    }

    /// A display that just went away left Mission Control without a spaces bar once: the second try works
    func testOneRefusalIsTriedAgainAndKeepsTheWay() async throws {
        let (manager, source, editor) = try make { _, editor in
            editor.refusal = "Mission Control shows no spaces bar on display D1"
            editor.refusals = 1
        }
        let id = try await manager.createSpace(onDisplay: nil)
        XCTAssertEqual(editor.adds.count, 2, "tried twice")
        XCTAssertEqual(source.spaceIDs.last, id)
        XCTAssertEqual(manager.capabilities[.spaceManagement]?.verification, .verified)
        XCTAssertNil(failures.dictionaryRepresentation().keys.first { $0.hasPrefix("spaceManagementFailed") }, "nothing kept for the next launch")
    }

    /// A display that just came back left Mission Control without a spaces bar twice after the way had worked
    func testRefusalsAfterTheWayWorkedOnThisBuildFailOnlyThatEdit() async throws {
        let (manager, _, editor) = try make()
        _ = try await manager.createSpace(onDisplay: nil)
        editor.refusal = "Mission Control shows no spaces bar on display D1"
        do {
            _ = try await manager.createSpace(onDisplay: nil)
            XCTFail("refused")
        } catch {}
        XCTAssertEqual(manager.capabilities[.spaceManagement]?.isAvailable, true)
        XCTAssertNil(failures.dictionaryRepresentation().keys.first { $0.hasPrefix("spaceManagementFailed") }, "nothing kept for the next launch")
    }

    func testAWrongTargetDoesNotTurnTheWayOff() async throws {
        let (manager, _, _) = try make()
        _ = try? await manager.createSpace(onDisplay: 5)
        XCTAssertTrue(manager.capabilities[.spaceManagement]?.isAvailable ?? false, "checked before Mission Control is asked")
    }

    func testDestroyRemovesTheSpaceAtItsPosition() async throws {
        let (manager, source, editor) = try make()
        try await manager.destroySpace(id: 4)
        XCTAssertEqual(source.spaceIDs, [1, 5])
        XCTAssertEqual(editor.removals.map(\.position), [2], "space 4 is the second desktop")
        XCTAssertEqual(editor.removals.map(\.display), ["D1"])
    }

    func testAFullScreenSpaceInTheBarCountsForThePosition() async throws {
        let (manager, source, editor) = try make { source, _ in source.fullscreenIDs = [9]; source.fullscreenInFront = true }
        try await manager.destroySpace(id: 4)
        XCTAssertEqual(source.spaceIDs, [1, 5])
        XCTAssertEqual(editor.removals.map(\.position), [3], "Mission Control shows the full-screen space first")
    }

    func testTheLastSpaceOfADisplayIsRefused() async throws {
        let (manager, _, editor) = try make { source, _ in source.spaceIDs = [1] }
        do {
            try await manager.destroySpace(id: 1)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertTrue(editor.removals.isEmpty)
    }

    func testFullscreenAndUnknownSpacesAreRefused() async throws {
        let (manager, _, editor) = try make { source, _ in source.fullscreenIDs = [90] }
        for id in [90, 12345] {
            do {
                try await manager.destroySpace(id: id)
                XCTFail("space \(id) must be refused")
            } catch let error as TilingManagerError {
                guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
            }
        }
        XCTAssertTrue(editor.removals.isEmpty)
    }

    func testDestroyThatMissionControlIgnoredIsReportedAsFailure() async throws {
        let (manager, _, _) = try make { _, editor in editor.works = false }
        do {
            try await manager.destroySpace(id: 4)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testMoveTakesTheSpaceToTheEndOfTheOtherDisplay() async throws {
        let (manager, source, editor) = try make { source, _ in source.secondDisplaySpaceIDs = [30] }
        try await manager.moveSpace(id: 4, toDisplay: "d2")
        XCTAssertEqual(source.spaceIDs, [1, 5])
        XCTAssertEqual(source.secondDisplaySpaceIDs, [30, 4])
        XCTAssertEqual(editor.moves.map(\.position), [2])
        XCTAssertEqual(editor.moves.map(\.target), ["D2"])
    }

    /// The stand-in for a dropped first space was moved but reported as not moved after 5 s: positions are 1-based
    func testAMoveToAPositionOnTheSameDisplayIsVerifiedAtThatPosition() async throws {
        var requests: [Int] = []
        var source: EditableSource!
        let (manager, _, _) = try make(directMove: { space, _, index in
            requests.append(index)
            source.spaceIDs.insert(source.spaceIDs.remove(at: source.spaceIDs.firstIndex(of: space)!), at: index)
            return true
        }) { editable, _ in source = editable }
        try await manager.moveSpace(id: 5, toPosition: 1)
        XCTAssertEqual(source.spaceIDs, [5, 1, 4])
        XCTAssertEqual(requests, [0], "the window server counts from 0")
    }

    func testTheWindowServerMovesTheSpaceDirectlyWithoutMissionControl() async throws {
        var requests: [(space: Int, display: String, index: Int)] = []
        var source: EditableSource!
        let (manager, _, editor) = try make(directMove: { space, display, index in
            requests.append((space, display, index))
            source.secondDisplaySpaceIDs?.insert(source.spaceIDs.remove(at: source.spaceIDs.firstIndex(of: space)!), at: index)
            return true
        }) { editable, _ in editable.secondDisplaySpaceIDs = [30]; source = editable }
        try await manager.moveSpace(id: 4, toDisplay: "d2")
        XCTAssertEqual(source.secondDisplaySpaceIDs, [30, 4])
        XCTAssertEqual(requests.map(\.display), ["D2"], "the display's own identifier")
        XCTAssertEqual(requests.map(\.index), [1], "at the end of the display")
        XCTAssertTrue(editor.moves.isEmpty, "Mission Control stays closed")
    }

    func testADirectMoveWithoutEffectFallsBackToMissionControlForTheSession() async throws {
        var requests = 0
        let (manager, source, editor) = try make(directMove: { _, _, _ in requests += 1; return true }) { source, _ in
            source.spaceIDs = [1, 4, 5, 6]
            source.secondDisplaySpaceIDs = [30]
        }
        try await manager.moveSpace(id: 4, toDisplay: "D2")
        XCTAssertEqual(source.secondDisplaySpaceIDs, [30, 4], "moved by Mission Control")
        try await manager.moveSpace(id: 5, toDisplay: "D2")
        XCTAssertEqual(requests, 1, "not tried again in this session")
        XCTAssertEqual(editor.moves.count, 2)
    }

    func testMoveIsRefusedForTheLastSpaceAndAMissingDisplayAndSkippedOnItsOwnDisplay() async throws {
        let (manager, _, editor) = try make { source, _ in source.spaceIDs = [1]; source.secondDisplaySpaceIDs = [30] }
        for display in ["D2", "D9"] {
            do {
                try await manager.moveSpace(id: 1, toDisplay: display)
                XCTFail("expected an error for \(display)")
            } catch let error as TilingManagerError {
                guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
            }
        }
        try await manager.moveSpace(id: 1, toDisplay: "D1")
        XCTAssertTrue(editor.moves.isEmpty)
    }

    func testMissingAccessibilityIsReportedBeforeMissionControlIsOpened() async throws {
        let source = EditableSource()
        let editor = SimulatedMissionControl(source)
        let denied = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { false }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let manager = NativeManager(api: .system, source: source, spaceEditor: editor, permissions: denied)
        do {
            _ = try await manager.createSpace(onDisplay: nil)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .permissionDenied(.accessibility) = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertTrue(editor.adds.isEmpty)
    }

    func testTheCreateCommandCreatesASpace() async throws {
        let source = EditableSource()
        let editor = SimulatedMissionControl(source)
        let manager = NativeManager(api: .system, source: source, spaceEditor: editor, permissions: trustedMonitor())
        try XCTSkipIf(manager.capabilities[.spaceManagement]?.isAvailable != true, "space management unavailable")
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let executor = CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        try await executor.perform(.createSpace)
        XCTAssertEqual(source.spaceIDs.count, 4)
    }
}

/// Opening and closing Mission Control around an edit, with the desktop replaced by fakes
@MainActor
final class MissionControlEditorTests: XCTestCase {

    /// What the fake desktop shows: Mission Control open or not, how often it was opened and closed
    @MainActor
    private final class FakeMissionControl {
        var isOpen: Bool
        var opened = 0
        var closed = 0
        /// Answers of the window list while Mission Control closes after Escape: still "open" this many times
        var closingReads = 0

        init(isOpen: Bool) { self.isOpen = isOpen }

        func editor() -> MissionControlEditor {
            var editor = MissionControlEditor()
            editor.openTimeout = .milliseconds(600)
            editor.isMissionControlOpen = { [self] in
                if closingReads > 0 { closingReads -= 1; return true }
                return isOpen
            }
            editor.showMissionControl = { [self] in opened += 1; isOpen = true }
            editor.hideMissionControl = { [self] in closed += 1; isOpen = false }
            editor.findSpacesBarRoot = { [self] in isOpen ? AXUIElementCreateApplication(getpid()) : nil }
            return editor
        }
    }

    /// The display is unknown, so reaching the work inside Mission Control ends with this error
    private func assertReachedMissionControl(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case TilingManagerError.invalidTarget = error else {
            return XCTFail("expected the edit to reach Mission Control, got \(error)", file: file, line: line)
        }
    }

    func testOpensMissionControlAndClosesItAfterwards() async {
        let missionControl = FakeMissionControl(isOpen: false)
        do {
            try await missionControl.editor().addSpace(onDisplay: "unknown display")
            XCTFail("an unknown display has no spaces bar")
        } catch { assertReachedMissionControl(error) }
        XCTAssertEqual(missionControl.opened, 1)
        XCTAssertEqual(missionControl.closed, 1)
    }

    func testLeavesMissionControlOpenThatTheUserOpened() async {
        let missionControl = FakeMissionControl(isOpen: true)
        do {
            try await missionControl.editor().addSpace(onDisplay: "unknown display")
            XCTFail("an unknown display has no spaces bar")
        } catch { assertReachedMissionControl(error) }
        XCTAssertEqual(missionControl.opened, 0)
        XCTAssertEqual(missionControl.closed, 0)
    }

    /// An edit right after another one: the window list still shows the closing Mission Control
    func testOpensMissionControlAgainWhenItWasClosing() async {
        let missionControl = FakeMissionControl(isOpen: false)
        missionControl.closingReads = 1
        do {
            try await missionControl.editor().removeSpace(atPosition: 2, onDisplay: "unknown display")
            XCTFail("an unknown display has no spaces bar")
        } catch { assertReachedMissionControl(error) }
        XCTAssertEqual(missionControl.opened, 1, "Mission Control closed while the edit waited for it")
        XCTAssertEqual(missionControl.closed, 1)
    }
}

/// Opt in (TEST_RUNNER_TILINGBUD_LIVE_SPACE_EDIT=1): adds a space through the real Mission Control and removes it again;
/// TEST_RUNNER_TILINGBUD_LIVE_SPACE_TO_DISPLAY=1 moves one to the other display the direct way and back.
@MainActor
final class LiveSpaceEditTests: XCTestCase {
    func testLiveCreateAndDestroyASpace() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SPACE_EDIT"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_SPACE_EDIT=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        // The test host is TilingBud.app: a failure kept in its standard defaults would switch space editing off in
        // the user's app, and one kept from earlier would skip this test
        let suite = "TilingBudLiveSpaceEdit-\(UUID().uuidString)"
        let failures = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { failures.removePersistentDomain(forName: suite) }
        let manager = NativeManager(spaceEditingRecord: failures)
        try XCTSkipIf(manager.capabilities[.spaceManagement]?.isAvailable != true, "space management unavailable")

        let before = try await manager.querySnapshot().spaces
        var report = "spaces before: \(before.count); "
        let newID: Int
        do {
            newID = try await manager.createSpace(onDisplay: nil)
        } catch {
            report += "create failed: \(error.localizedDescription)"
            try LiveReport.write(report, to: "/tmp/tilingbud_space_edit_live.txt")
            return XCTFail(report)
        }
        let duringSnapshot = try await manager.querySnapshot()
        let during = duringSnapshot.spaces
        report += "after create: \(during.count), new space \(newID) present: \(during.contains { $0.id == newID }), windows on it: \(duringSnapshot.windows.filter { $0.space == newID }.count); "

        do {
            try await manager.destroySpace(id: newID)
        } catch {
            report += "destroy failed: \(error.localizedDescription)"
            try LiveReport.write(report, to: "/tmp/tilingbud_space_edit_live.txt")
            return XCTFail(report)
        }
        let after = try await manager.querySnapshot().spaces
        report += "after destroy: \(after.count), original list restored: \(Set(after.map(\.id)) == Set(before.map(\.id)))"
        try LiveReport.write(report, to: "/tmp/tilingbud_space_edit_live.txt")
        XCTAssertEqual(during.count, before.count + 1, report)
        XCTAssertEqual(Set(after.map(\.id)), Set(before.map(\.id)), report)
    }

    /// Opt in (TEST_RUNNER_TILINGBUD_LIVE_SPACE_TO_DISPLAY=1): the last empty desktop of the main display, not shown, goes
    /// to the other display the direct way (Mission Control may not take over) and back to its position; it keeps its
    /// identifier
    func testLiveMoveASpaceToTheOtherDisplayDirectly() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SPACE_TO_DISPLAY"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_SPACE_TO_DISPLAY=1")
        var directMoves = 0
        let manager = NativeManager(spaceEditor: NoMissionControl(), directSpaceMove: { space, display, index in
            directMoves += 1
            return SkyLightAPI.system.performBridgedSpaceMove(spaceID: space, toDisplay: display, index: index)
        })
        let before = try await manager.querySnapshot()
        let mainSpaces = before.regularSpaces(onDisplay: 1)
        guard let other = before.regularSpaces(onDisplay: 2).first?.displayIdentifier else { throw XCTSkip("needs a second display") }
        // An empty desktop that is not shown, so no window of the user moves and the display keeps its shown space
        let space = try XCTUnwrap(mainSpaces.last { candidate in
            !candidate.isVisible && before.windows(forSpace: candidate.id).allSatisfy(\.isSticky)
        }, "needs an empty desktop on the main display that is not shown")
        let mainDisplay = try XCTUnwrap(space.displayIdentifier)
        let formerIndex = try XCTUnwrap(mainSpaces.firstIndex { $0.id == space.id })
        func listed() async throws -> Space? { try await manager.querySnapshot().spaces.first { $0.id == space.id } }

        var report = "space \(space.id), uuid \(space.stableID ?? "-"): "
        do {
            try await manager.moveSpace(id: space.id, toDisplay: other)
        } catch {
            report += "move failed: \(error.localizedDescription)"
        }
        let moved = try await listed()
        report += "on display \(moved?.display ?? -1), uuid \(moved?.stableID ?? "-"), direct moves \(directMoves); "
        if moved?.display == 2 {
            _ = SkyLightAPI.system.performBridgedSpaceMove(spaceID: space.id, toDisplay: mainDisplay, index: formerIndex)
            try await Task.sleep(for: .seconds(1.5))
        }
        let back = try await listed()
        report += "back on display \(back?.display ?? -1), position \(back?.number ?? -1)"
        try LiveReport.write(report, to: "/tmp/tilingbud_space_to_display_live.txt")
        XCTAssertEqual(moved?.display, 2, report)
        XCTAssertEqual(moved?.stableID, space.stableID, report)
        XCTAssertEqual(directMoves, 1, report)
        XCTAssertEqual(back?.display, 1, "the test left space \(space.id) on another display")
    }
}

/// Mission Control that refuses every edit: a live test of the direct way may not fall back to it
private struct NoMissionControl: SpaceEditing {
    func addSpace(onDisplay display: String) async throws { throw TilingManagerError.unsupported }
    func removeSpace(atPosition position: Int, onDisplay display: String) async throws { throw TilingManagerError.unsupported }
    func moveSpace(atPosition position: Int, onDisplay display: String, toDisplay target: String) async throws {
        throw TilingManagerError.unsupported
    }
}
