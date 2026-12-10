// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceStoreTests.swift
//  TilingBudTests
//
//  Tests for the shared store (change detection, refresh coalescing, errors) and the
//  capability-derived status text.
//

import XCTest
import Combine
@testable import TilingBud

private func aSpace(id: Int, focus: Bool = false) -> Space {
    Space(id: id, index: id, label: "", type: .float, display: 1, hasFocus: focus, isVisible: focus)
}

private func aWindow(id: Int, space: Int, focus: Bool = false, title: String = "") -> Window {
    Window(
        id: id, pid: 1, app: "App", title: title, space: space,
        frame: Window.WindowFrame(x: 0, y: 0, w: 100, h: 100),
        hasFocus: focus, state: .shown, isSticky: false)
}

/// Backend returning scripted snapshots, optionally suspending inside the read.
@MainActor
private final class ScriptedManager: TilingManagerProtocol {
    var name: String { "scripted" }
    var isAvailable: Bool { true }
    var next = SpaceSnapshot(spaces: [], windows: [])
    var failure: Error?
    var reads = 0
    var onRead: (() async -> Void)?

    func querySnapshot() async throws -> SpaceSnapshot {
        reads += 1
        await onRead?()
        if let failure { throw failure }
        return next
    }
    func switchToSpace(index: Int) async throws {}
    func focusWindow(id: Int) async throws {}
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
}

@MainActor
final class SpaceStoreTests: XCTestCase {

    func testAnOpenWindowLeftOutOfOneReadKeepsItsPlaceForAMoment() async {
        let manager = ScriptedManager()
        let all = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true), aSpace(id: 2)],
                                windows: [aWindow(id: 5, space: 1, focus: true), aWindow(id: 6, space: 2), aWindow(id: 7, space: 2)])
        manager.next = all
        var clock: TimeInterval = 0
        let store = SpaceStore(manager: manager, now: { clock }, windowExists: { $0 != 7 })
        store.vanishGrace = .seconds(60)   // the recheck must not run during the test
        await store.refresh()

        manager.next = SpaceSnapshot(spaces: all.spaces, windows: [aWindow(id: 5, space: 1, focus: true)])
        await store.refresh()
        XCTAssertEqual(store.snapshot.windows.map(\.id).sorted(), [5, 6], "6 is still open and stays; 7 was closed")

        clock = 61
        await store.refresh()
        XCTAssertEqual(store.snapshot.windows.map(\.id), [5], "after the grace a window still missing is gone")
    }

    func testWindowsStayWhileReadsLeaveOutMostOfThem() async {
        let manager = ScriptedManager()
        let all = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true)],
                                windows: [aWindow(id: 5, space: 1, focus: true), aWindow(id: 6, space: 1),
                                          aWindow(id: 7, space: 1), aWindow(id: 8, space: 1)])
        manager.next = all
        var clock: TimeInterval = 0
        let store = SpaceStore(manager: manager, now: { clock }, windowExists: { _ in true })
        store.vanishGrace = .seconds(60)
        await store.refresh()

        manager.next = SpaceSnapshot(spaces: all.spaces, windows: [aWindow(id: 5, space: 1, focus: true)])
        await store.refresh()
        clock = 61
        await store.refresh()
        XCTAssertEqual(store.snapshot.windows.map(\.id).sorted(), [5, 6, 7, 8], "three of four missing: no picture of the desktop")
    }

    /// After a switch to a workspace, a read left out its windows: kept as they were before, waiting on another space,
    /// they left the layout of the space now shown and joined it again in another order
    func testAWindowKeptAfterASwitchIsShownWithItsSpace() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true), aSpace(id: 2)],
                                     windows: [aWindow(id: 5, space: 1, focus: true), aWindow(id: 6, space: 2).withState(.otherSpace)])
        let store = SpaceStore(manager: manager, now: { 0 }, windowExists: { _ in true })
        store.vanishGrace = .seconds(60)
        await store.refresh()

        // Space 2 is shown now; the read leaves out window 6
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1), aSpace(id: 2, focus: true)],
                                     windows: [aWindow(id: 5, space: 1).withState(.otherSpace)])
        await store.refresh()
        XCTAssertEqual(store.snapshot.windows.first { $0.id == 6 }?.state, .shown)
    }

    func testFirstRefreshPublishesAndEndsLoading() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true)], windows: [aWindow(id: 5, space: 1, focus: true)])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        XCTAssertTrue(store.isLoading)

        await store.refresh()
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(store.snapshot.spaces.map(\.id), [1])
        XCTAssertEqual(store.focusedSpace?.id, 1)
        XCTAssertEqual(store.focusedWindow?.id, 5)
    }

    func testASwitchIsShownAtOnceAndHeldUntilItIsOver() async {
        let manager = ScriptedManager()
        let before = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true), aSpace(id: 2)],
                                   windows: [aWindow(id: 5, space: 1, focus: true), aWindow(id: 6, space: 2)])
        manager.next = before
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()

        store.showSwitch(toSpace: 2, focusing: 6)
        XCTAssertEqual(store.focusedSpace?.id, 2)
        XCTAssertEqual(store.snapshot.spaces.filter(\.isVisible).map(\.id), [2])
        XCTAssertEqual(store.snapshot.windows.filter(\.hasFocus).map(\.id), [6])

        await store.refresh()   // an event while macOS still reports space 1
        XCTAssertEqual(store.focusedSpace?.id, 2, "a read during the switch does not take it back")

        await store.endShownSwitch()   // the switch failed: macOS still shows space 1
        XCTAssertEqual(store.focusedSpace?.id, 1)
        XCTAssertEqual(store.focusedWindow?.id, 5)
    }

    func testAReadStartedBeforeTheSwitchIsNotPublishedOverIt() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true), aSpace(id: 2)], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()

        manager.onRead = { [weak store] in
            manager.onRead = nil
            store?.showSwitch(toSpace: 2, focusing: nil)   // the switch starts while this read runs
        }
        await store.refresh()
        XCTAssertEqual(store.focusedSpace?.id, 2)
    }

    func testOwnWindowsAreAddedApartAndTheirFocusIsPublished() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1, focus: true)], windows: [aWindow(id: 5, space: 1, focus: false)])
        var settingsFocused = false
        let store = SpaceStore(manager: manager, readOwnWindows: { [aWindow(id: 90, space: 1, focus: settingsFocused)] }, windowExists: { _ in false })

        await store.refresh()
        XCTAssertEqual(store.snapshot.windows.map(\.id), [5], "arranging and moving never see the own window")
        XCTAssertEqual(store.snapshot.ownWindows.map(\.id), [90])

        settingsFocused = true
        await store.refresh()
        XCTAssertEqual(store.snapshot.windowsIncludingOwn.map(\.id), [90, 5], "a focused own window is in front")
        XCTAssertEqual(store.snapshot.ownWindows.first?.hasFocus, true, "its focus change is published")
        XCTAssertEqual(store.snapshot.listedWindows(forSpace: 1).map(\.id), [90, 5], "the menu bar lists Settings with its icon")
        XCTAssertEqual(store.snapshot.listedFocusedWindow?.id, 90, "and shows it as the focused window")
        XCTAssertNil(store.snapshot.focusedWindow, "shortcuts that move the focused window do not act on Settings")
    }

    func testTitleOnlyChangesAreThrottledButStructuralChangesAreNot() async {
        let manager = ScriptedManager()
        var clock = 100.0
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1, title: "◐ working")])
        let store = SpaceStore(manager: manager, titleInterval: 2, now: { clock }, windowExists: { _ in false })
        var publishes = 0
        let cancellable = store.$snapshot.dropFirst().sink { _ in publishes += 1 }

        await store.refresh()                      // first data
        XCTAssertEqual(publishes, 1)

        // A spinner in the title changes it four times within a second: nothing is published
        for frame in ["◑", "◒", "◓", "◐"] {
            clock += 0.25
            manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1, title: "\(frame) working")])
            await store.refresh()
        }
        XCTAssertEqual(publishes, 1, "title changes inside the interval are held back")

        // A different window count is structural and shows at once
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1, title: "◑ working"), aWindow(id: 6, space: 1)])
        await store.refresh()
        XCTAssertEqual(publishes, 2)

        // After the interval a title change goes through, with the newest title
        clock += 2.5
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1, title: "◒ working"), aWindow(id: 6, space: 1)])
        await store.refresh()
        XCTAssertEqual(publishes, 3)
        XCTAssertEqual(store.snapshot.windows.first?.title, "◒ working")
        cancellable.cancel()
    }

    func testUnchangedDataIsNotRepublished() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1)])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        var publishes = 0
        let cancellable = store.$snapshot.dropFirst().sink { _ in publishes += 1 }

        await store.refresh()
        await store.refresh()
        await store.refresh()
        XCTAssertEqual(publishes, 1)

        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1, title: "changed")])
        await store.refresh()
        XCTAssertEqual(publishes, 1, "a title change right after a publish waits for the interval")

        await store.refresh(force: true)
        XCTAssertEqual(publishes, 2, "force publishes even while a title change is held back")
        await store.refresh(force: true)
        XCTAssertEqual(publishes, 3, "and also when nothing changed at all")
        cancellable.cancel()
    }

    func testAnUnchangedReadDoesNotRedrawTheViewsWatchingTheStore() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [aWindow(id: 5, space: 1)])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        var changes = 0
        let cancellable = store.objectWillChange.sink { _ in changes += 1 }

        await store.refresh()
        await store.refresh()
        XCTAssertEqual(changes, 0)
        cancellable.cancel()
    }

    func testRefreshCalledWhileBusyRunsExactlyOneFollowUp() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        var injected = false
        manager.onRead = {
            if !injected {
                injected = true
                // Three requests arrive while the first read is in flight
                await store.refresh()
                await store.refresh()
                await store.refresh()
            }
        }

        await store.refresh()
        XCTAssertEqual(manager.reads, 2, "one read plus one coalesced follow-up")
    }

    func testFailureKeepsPreviousSnapshotAndReportsError() async {
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1)], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()

        manager.failure = Boom()
        await store.refresh()
        XCTAssertEqual(store.error, "boom")
        XCTAssertEqual(store.snapshot.spaces.count, 1, "the last good data stays visible")

        manager.failure = nil
        await store.refresh()
        XCTAssertNil(store.error)
    }

    func testFirstRefreshFailureEndsLoading() async {
        struct Boom: Error {}
        let manager = ScriptedManager()
        manager.failure = Boom()
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        XCTAssertFalse(store.isLoading)
        XCTAssertNotNil(store.error)
    }

    func testWindowsForSpaceIncludeStickyWindows() async {
        let manager = ScriptedManager()
        var sticky = aWindow(id: 9, space: 3)
        sticky = Window(
            id: 9, pid: 1, app: "App", title: "", space: 3, frame: sticky.frame, hasFocus: false,
            state: .shown, isSticky: true)
        manager.next = SpaceSnapshot(spaces: [aSpace(id: 1), aSpace(id: 3)], windows: [aWindow(id: 1, space: 1), sticky])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        XCTAssertEqual(store.windows(forSpace: 1).map(\.id), [1, 9])
    }
}

final class ManagerStatusTests: XCTestCase {

    func testUnavailableBackend() {
        let status = ManagerStatus.make(name: "native", isAvailable: false, capabilities: [:])
        XCTAssertEqual(status.text, "native not found")
        XCTAssertFalse(status.isHealthy)
    }

    func testBackendWithoutCapabilityInfoIsConnected() {
        let status = ManagerStatus.make(name: "native", isAvailable: true, capabilities: [:])
        XCTAssertEqual(status.text, "native connected")
        XCTAssertTrue(status.isHealthy)
    }

    func testNativeStatusCountsAvailableCapabilitiesAndListsReasons() {
        var capabilities: [Capability: CapabilityStatus] = [:]
        for capability in Capability.allCases { capabilities[capability] = .unavailable(code: .notEvaluated) }
        capabilities[.spaceListing] = .available(mechanism: .spacesManagedDisplay)
        capabilities[.windowSpaceMapping] = .available()

        let status = ManagerStatus.make(name: "native", isAvailable: true, capabilities: capabilities)
        XCTAssertEqual(status.text, "native: 2 of \(Capability.allCases.count) features available")
        XCTAssertTrue(status.isHealthy)
        XCTAssertEqual(status.unavailableDetails.count, Capability.allCases.count - 2)
        XCTAssertTrue(status.unavailableDetails.contains("Switch spaces not available"))
    }
}

@MainActor
final class SpaceLabelTests: XCTestCase {

    private func space(_ index: Int, label: String = "") -> Space {
        var space = Space(id: index * 10, index: index, label: label, type: .float, display: 1, hasFocus: false, isVisible: false)
        space.stableID = "S\(index)"
        return space
    }

    func testConfiguredLabelsReplaceBackendLabels() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [space(1), space(2, label: "backend"), space(3)], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        store.setSpaceNames(SpaceNaming(byID: ["S1": "Dev", "S2": "Mail"]))
        await store.refresh()
        XCTAssertEqual(store.snapshot.spaces.map(\.label), ["Dev", "Mail", ""])
    }

    func testLabelChangeIsAppliedToTheCurrentDataAtOnce() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [space(1), space(2)], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        await store.refresh()
        XCTAssertEqual(store.snapshot.spaces.map(\.label), ["", ""])

        var publishes = 0
        let cancellable = store.$snapshot.dropFirst().sink { _ in publishes += 1 }
        store.setSpaceNames(SpaceNaming(byID: ["S2": "Later"]))
        XCTAssertEqual(publishes, 1)
        XCTAssertEqual(store.snapshot.spaces.map(\.label), ["", "Later"])

        store.setSpaceNames(SpaceNaming(byID: ["S2": "Later"]))
        XCTAssertEqual(publishes, 1, "the same labels change nothing")
        cancellable.cancel()
    }

    func testRemovingALabelRestoresTheBackendOne() async {
        let manager = ScriptedManager()
        manager.next = SpaceSnapshot(spaces: [space(1, label: "Mission Control name")], windows: [])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        store.setSpaceNames(SpaceNaming(byID: ["S1": "Mine"]))
        await store.refresh()
        XCTAssertEqual(store.snapshot.spaces.first?.label, "Mine")
        store.setSpaceNames(SpaceNaming(byID: [:]))
        await store.refresh(force: true)
        XCTAssertEqual(store.snapshot.spaces.first?.label, "Mission Control name")
    }
}
