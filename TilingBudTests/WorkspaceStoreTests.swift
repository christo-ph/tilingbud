// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WorkspaceStoreTests.swift
//  TilingBudTests
//
//  The workspaces of the virtual space mode: numbering, showing, creating, removing, reordering and displays that go
//  away and come back.
//

import XCTest
@testable import TilingBud

final class WorkspaceStoreTests: XCTestCase {
    private let main = WorkspaceDisplay(identifier: "MAIN", number: 1, hasFocus: true)
    private let side = WorkspaceDisplay(identifier: "SIDE", number: 2)
    private var both: [WorkspaceDisplay] { [main, side] }

    /// Two workspaces on the main display, one on the side display, each display showing its first
    private func twoDisplays() -> WorkspaceStore {
        var store = WorkspaceStore()
        store.create(on: "MAIN")
        store.create(on: "SIDE")
        store.create(on: "MAIN")
        store.settle(displays: both)
        return store
    }

    func testWorkspacesAreSpacesNumberedPerDisplay() {
        let spaces = twoDisplays().spaces(on: both)
        XCTAssertEqual(spaces.map(\.id), [1_000_001, 1_000_003, 1_000_002], "main display first, in their order")
        XCTAssertEqual(spaces.map(\.index), [1, 2, 3])
        XCTAssertEqual(spaces.map(\.number), [1, 2, 1], "the number users type counts per display")
        XCTAssertEqual(spaces.map(\.display), [1, 1, 2])
        XCTAssertEqual(spaces.map(\.isVisible), [true, false, true])
        XCTAssertEqual(spaces.map(\.hasFocus), [true, false, false], "the shown workspace of the focused display")
        XCTAssertEqual(spaces.map(\.stableID), ["workspace:1", "workspace:3", "workspace:2"])
        XCTAssertEqual(WorkspaceStore.workspace(ofSpaceID: spaces[1].id), 3)
        XCTAssertNil(WorkspaceStore.workspace(ofSpaceID: 42), "a space of the window server")
    }

    func testTheDesktopsOfADisplayAreTakenOverOnceWithTheirIdentities() {
        var store = WorkspaceStore()
        store.takeOver([(display: "MAIN", identities: ["D1", "D2", "D3"], shown: "D2"), (display: "SIDE", identities: [], shown: nil)])
        store.settle(displays: both)
        let spaces = store.spaces(on: both)
        XCTAssertEqual(spaces.filter { $0.displayIdentifier == "MAIN" }.map(\.stableID), ["D1", "D2", "D3"],
                       "a workspace for each desktop, with its settings")
        XCTAssertEqual(spaces.filter { $0.displayIdentifier == "SIDE" }.map(\.stableID), ["workspace:4"],
                       "a listing without identities takes over nothing")
        XCTAssertEqual(spaces.first(where: \.isVisible)?.stableID, "D2", "the display shows the workspace of the desktop it showed")

        store.remove(1_000_002 - WorkspaceStore.spaceIDBase, among: both)
        store.takeOver([(display: "MAIN", identities: ["D1", "D2", "D3"], shown: "D1")])
        XCTAssertEqual(store.spaces(on: both).filter { $0.displayIdentifier == "MAIN" }.map(\.stableID), ["D1", "D3"],
                       "taken over once: a removed workspace does not come back")
    }

    /// A desktop standing in for a space of an unplugged display was taken over with its own identity, so the space's
    /// name was missing and naming it again made a second entry of that name
    func testAWorkspaceOfAStandInTakesTheIdentityItWasLent() {
        var store = WorkspaceStore()
        store.takeOver([(display: "MAIN", identities: ["D1", "STAND-IN"], shown: "D1")])
        store.adopt(["STAND-IN": "AWAY-FIRST"])
        store.settle(displays: both)
        XCTAssertEqual(store.spaces(on: both).filter { $0.displayIdentifier == "MAIN" }.map(\.stableID), ["D1", "AWAY-FIRST"])
    }

    func testWorkspacesADisplayHasTakeTheIdentitiesByPosition() {
        var store = twoDisplays()
        store.takeOver([(display: "MAIN", identities: ["D1", "D2", "D3"], shown: nil)])
        XCTAssertEqual(store.spaces(on: both).filter { $0.displayIdentifier == "MAIN" }.map(\.stableID), ["D1", "D2", "D3"])
        XCTAssertEqual(store.spaces(on: both).filter { $0.displayIdentifier == "MAIN" }.map(\.id), [1_000_001, 1_000_003, 1_000_004],
                       "the two it had keep their IDs, the third desktop gets a new workspace")
    }

    func testADisplayWithoutWorkspacesGetsOne() {
        var store = WorkspaceStore()
        store.settle(displays: both)
        XCTAssertEqual(store.spaces(on: both).count, 2)
        XCTAssertTrue(store.spaces(on: both).allSatisfy(\.isVisible))
    }

    func testShowingTellsWhatTheDisplayShowedBefore() {
        var store = twoDisplays()
        let shownBefore = store.show(3, among: both)
        XCTAssertEqual(shownBefore?.display, "MAIN")
        XCTAssertEqual(shownBefore?.before, 1)
        XCTAssertTrue(store.isShown(3, among: both))
        XCTAssertFalse(store.isShown(1, among: both))
        XCTAssertNil(store.show(3, among: both), "shown already")
        store.create(on: "SIDE")
        XCTAssertEqual(store.show(4, among: both)?.display, "SIDE", "a workspace shows on its own display")
    }

    func testRemovingGivesTheWindowsToTheShownWorkspace() {
        var store = twoDisplays()
        store.assign(10, to: 3)
        XCTAssertEqual(store.remove(3, among: both), 1)
        XCTAssertEqual(store.workspace(ofWindow: 10), 1)
        XCTAssertNil(store.remove(2, among: both), "the last workspace of a display stays")
    }

    func testRemovingTheShownWorkspaceShowsTheOneBeforeIt() {
        var store = twoDisplays()
        store.create(on: "MAIN")
        _ = store.show(3, among: both)
        store.assign(10, to: 3)
        XCTAssertEqual(store.remove(3, among: both), 1, "the one before it")
        XCTAssertTrue(store.isShown(1, among: both))
        XCTAssertEqual(store.workspace(ofWindow: 10), 1)

        _ = store.show(1, among: both)
        XCTAssertEqual(store.remove(1, among: both), 4, "the next one for the first")
        XCTAssertTrue(store.isShown(4, among: both))
    }

    func testMovingAWorkspaceWithinItsDisplay() {
        var store = twoDisplays()
        store.create(on: "MAIN")
        store.move(4, toPosition: 1, among: both)
        XCTAssertEqual(store.listed(on: "MAIN", among: both).map(\.id), [4, 1, 3])
        store.move(4, toPosition: 9, among: both)
        XCTAssertEqual(store.listed(on: "MAIN", among: both).map(\.id), [1, 3, 4], "past the end: last")
        XCTAssertEqual(store.listed(on: "SIDE", among: both).map(\.id), [2], "the other display is untouched")
    }

    func testMovingAWorkspaceToAnotherDisplay() {
        var store = twoDisplays()
        store.moveHome(of: 1, to: "SIDE")
        store.settle(displays: both)
        XCTAssertEqual(store.listed(on: "SIDE", among: both).map(\.id), [2, 1], "at the end of its new display")
        XCTAssertTrue(store.isShown(3, among: both), "the display it left shows another one")
        XCTAssertTrue(store.isShown(2, among: both), "the display it joins keeps what it shows")
    }

    func testWorkspacesOfAnUnpluggedDisplayWaitOnTheMainDisplayAndGoBack() {
        var store = twoDisplays()
        store.create(on: "SIDE")
        _ = store.show(4, among: both)
        store.assign(10, to: 4)

        store.settle(displays: [main])
        XCTAssertEqual(store.listed(on: "MAIN", among: [main]).map(\.id), [1, 3, 2, 4], "after the main display's own")
        XCTAssertEqual(store.spaces(on: [main]).map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(store.workspace(ofWindow: 10), 4, "windows stay with their workspace")
        _ = store.show(2, among: [main])

        store.settle(displays: both)
        XCTAssertEqual(store.listed(on: "SIDE", among: both).map(\.id), [2, 4], "back in their order")
        XCTAssertTrue(store.isShown(4, among: both), "the display shows what it showed before it went")
        XCTAssertTrue(store.isShown(1, among: both), "the main display shows one of its own again")
    }

    func testGoneWindowsAreForgotten() {
        var store = twoDisplays()
        store.assign(10, to: 1)
        store.assign(11, to: 3)
        store.keptFrames[11] = CGRect(x: 0, y: 0, width: 100, height: 100)
        store.assign(12, to: 99)
        XCTAssertNil(store.workspace(ofWindow: 12), "no such workspace")
        store.keepOnly(windows: [10])
        XCTAssertEqual(store.workspace(ofWindow: 10), 1)
        XCTAssertNil(store.workspace(ofWindow: 11))
        XCTAssertTrue(store.keptFrames.isEmpty)
    }
}
