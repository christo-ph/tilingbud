// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceEditingTests.swift
//  TilingBudTests
//
//  Tests for adding and removing spaces: the native backend's checks on its workspaces, and opening and closing
//  Mission Control around an edit with the desktop replaced by fakes.
//

import XCTest
import ApplicationServices
@testable import TilingBud

private func rawSpace(_ id: Int, type: Int = 0) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": type] }

/// A window server with a fixed list of spaces.
private final class EditableSource: WindowServerSource {
    var spaceIDs = [1, 4, 5]
    var fullscreenIDs: [Int] = []
    var active = 1
    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": "D1", "Current Space": rawSpace(active),
          "Spaces": spaceIDs.map { rawSpace($0) } + fullscreenIDs.map { rawSpace($0, type: 4) }]]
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
private func trustedMonitor() -> PermissionMonitor {
    PermissionMonitor(system: PermissionMonitor.System(
        isAccessibilityGranted: { true }, isScreenRecordingGranted: { false },
        probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
}

@MainActor
final class SpaceEditingLogicTests: XCTestCase {

    private func make(_ configure: (EditableSource) -> Void = { _ in }) throws -> NativeManager {
        let source = EditableSource()
        configure(source)
        let manager = NativeManager(api: .system, source: source, permissions: trustedMonitor())
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        return manager
    }

    private func assertRefused(_ edit: () async throws -> Void, _ message: String) async {
        do {
            try await edit()
            XCTFail(message)
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("wrong error \(error)")
        }
    }

    func testAWorkspaceIsAddedAndRemovedWithoutMissionControl() async throws {
        let manager = try make()
        let before = try await manager.querySnapshot().spaces.map(\.id)
        let added = try await manager.createSpace(onDisplay: nil)
        let during = try await manager.querySnapshot().spaces.map(\.id)
        XCTAssertEqual(during, before + [added])
        try await manager.destroySpace(id: added)
        let after = try await manager.querySnapshot().spaces.map(\.id)
        XCTAssertEqual(after, before)
    }

    func testAnUnknownDisplayIsRefused() async throws {
        let manager = try make()
        _ = try await manager.querySnapshot()
        await assertRefused({ _ = try await manager.createSpace(onDisplay: 5) }, "display 5 must be refused")
    }

    func testTheLastSpaceIsRefused() async throws {
        let manager = try make { $0.spaceIDs = [1] }
        let snapshot = try await manager.querySnapshot()
        let only = try XCTUnwrap(snapshot.spaces.first?.id)
        await assertRefused({ try await manager.destroySpace(id: only) }, "the last space must stay")
    }

    func testFullscreenAndUnknownSpacesAreRefused() async throws {
        let manager = try make { $0.fullscreenIDs = [90] }
        _ = try await manager.querySnapshot()
        for id in [90, 12345] {
            await assertRefused({ try await manager.destroySpace(id: id) }, "space \(id) must be refused")
        }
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
