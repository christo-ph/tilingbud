// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpacePlacementTests.swift
//  TilingBudTests
//
//  Where spaces with a preferred display go: the first connected display of their list, else the main display; a
//  display keeps at least one space; the empty space macOS gives a newly connected display is removed once a
//  preferred space arrived there; the first space macOS drops with its display gets a stand-in until the display returns.
//

import XCTest
@testable import TilingBud

private func display(_ name: String, _ uuid: String) -> DisplayFacts {
    DisplayFacts(name: name, kind: .external, uuid: uuid, usableSize: CGSize(width: 1000, height: 800), pixelWidth: 1000,
                 scale: 1, diagonal: nil)
}

private let main = display("Superwide 57", "M")
private let second = display("Monitor 27", "S")

private func space(_ id: Int, on display: String, stable: String? = nil, position: Int? = nil) -> Space {
    var space = Space(id: id, index: id, label: "", type: .float, display: display == "M" ? 1 : 2, hasFocus: false,
                      isVisible: false, stableID: stable ?? "uuid-\(id)", displayIdentifier: display)
    space.displayPosition = position
    return space
}

/// The snapshot's windows: window IDs by space ID; `sticky` ones are on all spaces
private func windows(_ bySpace: [Int: [Int]], sticky: Set<Int> = []) -> [Window] {
    bySpace.sorted { $0.key < $1.key }.flatMap { space, ids in
        ids.map { Window(id: $0, pid: 1, app: "", title: "", space: space, frame: Window.WindowFrame(x: 0, y: 0, w: 100, h: 100),
                         hasFocus: false, state: .shown, isSticky: sticky.contains($0)) }
    }
}

private func entry(_ id: Int, displays: [String]) -> SpaceEntry {
    var entry = SpaceEntry(id: "uuid-\(id)")
    entry.displays = displays
    return entry
}

final class SpacePlacementTests: XCTestCase {

    func testTheFirstConnectedDisplayOfTheListWinsElseMain() {
        XCTAssertEqual(SpacePlacement.display(for: ["monitor 27"], in: [main, second])?.uuid, "S", "case is ignored")
        XCTAssertEqual(SpacePlacement.display(for: ["Dell", "Monitor 27"], in: [main, second])?.uuid, "S")
        XCTAssertEqual(SpacePlacement.display(for: ["main", "Monitor 27"], in: [main, second])?.uuid, "M")
        XCTAssertEqual(SpacePlacement.display(for: ["Monitor 27"], in: [main])?.uuid, "M", "not connected: main")
    }

    func testASpaceGoesToItsDisplayAndTheEmptySpaceMacOSCreatedThereIsRemoved() {
        let spaces = [space(1, on: "M"), space(2, on: "M"), space(3, on: "M"), space(68, on: "S", stable: "display:S")]
        let plan = SpacePlacement.plan(entries: [entry(2, displays: ["Monitor 27"])], spaces: spaces, windows: windows([2: [7]]),
                                       displays: [main, second])
        XCTAssertEqual(plan.moves, [SpacePlacement.Move(spaceID: 2, display: "S")])
        XCTAssertEqual(plan.removals, [68])
    }

    func testAWindowOnAllSpacesLeavesTheFreshSpaceEmpty() {
        let spaces = [space(1, on: "M"), space(2, on: "M"), space(68, on: "S", stable: "display:S")]
        let plan = SpacePlacement.plan(entries: [entry(2, displays: ["Monitor 27"])], spaces: spaces,
                                       windows: windows([68: [110]], sticky: [110]), displays: [main, second])
        XCTAssertEqual(plan.removals, [68], "a window on all spaces does not keep the space")
    }

    func testNothingHappensWhenEverySpaceIsOnItsDisplay() {
        let spaces = [space(1, on: "M"), space(2, on: "S")]
        let plan = SpacePlacement.plan(entries: [entry(2, displays: ["Monitor 27"]), entry(1, displays: ["main"])],
                                       spaces: spaces, windows: [], displays: [main, second])
        XCTAssertTrue(plan.isEmpty)
    }

    func testWithoutItsDisplayASpaceReturnsToMainButADisplayKeepsItsLastSpace() {
        let alone = [space(1, on: "M"), space(2, on: "S")]
        XCTAssertTrue(SpacePlacement.plan(entries: [entry(2, displays: ["Dell"])], spaces: alone, windows: [], displays: [main, second]).isEmpty,
                      "the second display's only space stays")

        let two = [space(1, on: "M"), space(2, on: "S"), space(3, on: "S")]
        let plan = SpacePlacement.plan(entries: [entry(2, displays: ["Dell"])], spaces: two, windows: windows([3: [9]]), displays: [main, second])
        XCTAssertEqual(plan.moves, [SpacePlacement.Move(spaceID: 2, display: "M")])
        XCTAssertEqual(plan.removals, [], "an empty space on the main display is the user's, never removed")
    }

    func testTheFirstSpacesAreThoseOfTheOtherDisplaysWithoutWindowsOnAllSpaces() {
        let spaces = [space(1, on: "M"), space(50, on: "S", stable: "F"), space(51, on: "S")]
        XCTAssertEqual(SpacePlacement.firstSpaces(of: spaces, windows: windows([1: [3], 50: [7, 110, 8], 51: [9]], sticky: [110]), mainDisplay: "M"),
                       ["S": SpacePlacement.FirstSpace(stableID: "F", windows: [7, 8], followers: ["uuid-51"])])
    }

    func testAStandInGoesBeforeTheOtherSpacesOfItsDisplay() {
        let dropped = SpacePlacement.FirstSpace(stableID: "F", windows: [7], followers: ["uuid-51", "uuid-52"])
        let gathered = [space(1, on: "M", position: 1), space(51, on: "M", position: 2), space(52, on: "M", position: 3), space(99, on: "M", position: 4)]
        XCTAssertEqual(SpacePlacement.standInPosition(for: dropped, standIn: 99, spaces: gathered), 2)
        XCTAssertNil(SpacePlacement.standInPosition(for: SpacePlacement.FirstSpace(stableID: "F", windows: [7]), standIn: 99, spaces: gathered),
                     "a display with one space: the stand-in stays last")
        let addedBefore = [space(1, on: "M", position: 1), space(99, on: "M", position: 2), space(51, on: "M", position: 3), space(52, on: "M", position: 4)]
        XCTAssertNil(SpacePlacement.standInPosition(for: dropped, standIn: 99, spaces: addedBefore),
                     "macOS added it after the main display's own desktops, before the gathered ones")
    }

    func testAStandInIsNeededOnlyForADroppedFirstSpaceWhoseWindowsAreStillThere() {
        let work = ["S": SpacePlacement.FirstSpace(stableID: "F", windows: [7, 8])]
        let gathered = [space(1, on: "M"), space(51, on: "M")]
        let open = windows([1: [3, 7], 51: [9]])
        XCTAssertEqual(SpacePlacement.standInsNeeded(firstSpaces: work, standIns: [], spaces: gathered, windows: open),
                       ["S": SpacePlacement.FirstSpace(stableID: "F", windows: [7])], "window 8 was closed")
        XCTAssertTrue(SpacePlacement.standInsNeeded(firstSpaces: work, standIns: ["S"], spaces: gathered, windows: open).isEmpty, "already tried")
        XCTAssertTrue(SpacePlacement.standInsNeeded(firstSpaces: work, standIns: [], spaces: gathered + [space(60, on: "S")], windows: open).isEmpty,
                      "the display is still there")
        XCTAssertTrue(SpacePlacement.standInsNeeded(firstSpaces: work, standIns: [], spaces: [space(1, on: "M"), space(50, on: "M", stable: "F")],
                                                    windows: windows([1: [3], 50: [7]])).isEmpty,
                      "macOS kept the space")
        XCTAssertTrue(SpacePlacement.standInsNeeded(firstSpaces: work, standIns: [], spaces: [space(1, on: "M")], windows: windows([1: [3]])).isEmpty,
                      "no window left")
    }

    func testAReleasedStandInSendsWindowsBackAndStaysOnlyWithAWindowOfTheUser() {
        let dropped = SpacePlacement.FirstSpace(stableID: "F", windows: [7, 8])
        let recreated = space(60, on: "S", stable: "F")
        let standIn = space(99, on: "M")
        XCTAssertEqual(SpacePlacement.release(standIn: standIn, dropped: dropped, spaces: [recreated], windows: windows([60: [8], 99: [110]], sticky: [110])),
                       SpacePlacement.Release(sendBack: [], target: 60, removesStandIn: true), "macOS took the windows back; 110 is on all spaces")
        XCTAssertEqual(SpacePlacement.release(standIn: standIn, dropped: dropped, spaces: [recreated], windows: windows([60: [8], 99: [7]])),
                       SpacePlacement.Release(sendBack: [7], target: 60, removesStandIn: true))
        XCTAssertEqual(SpacePlacement.release(standIn: standIn, dropped: dropped, spaces: [recreated], windows: windows([60: [8], 99: [7, 4]])),
                       SpacePlacement.Release(sendBack: [7], target: 60, removesStandIn: false), "window 4 was put there by the user")
        XCTAssertEqual(SpacePlacement.release(standIn: standIn, dropped: dropped, spaces: [], windows: windows([99: [7]])),
                       SpacePlacement.Release(sendBack: [], target: nil, removesStandIn: false), "not re-created: the windows stay")
        XCTAssertEqual(SpacePlacement.release(standIn: nil, dropped: dropped, spaces: [recreated], windows: []), SpacePlacement.Release(), "removed by the user")
    }

    func testOnlyTheOnlySpaceOfAFreshDisplayIsRemoved() {
        let used = [space(1, on: "M"), space(2, on: "M"), space(68, on: "S")]
        XCTAssertEqual(SpacePlacement.plan(entries: [entry(2, displays: ["Monitor 27"])], spaces: used, windows: windows([68: [4]]),
                                           displays: [main, second]).removals, [],
                       "it has a window")
        let several = [space(1, on: "M"), space(2, on: "M"), space(68, on: "S"), space(69, on: "S")]
        XCTAssertEqual(SpacePlacement.plan(entries: [entry(2, displays: ["Monitor 27"])], spaces: several, windows: [], displays: [main, second]).removals, [],
                       "a display with several spaces was set up by the user")
    }
}

@MainActor
final class SpacePlacerTests: XCTestCase {
    private var memory: UserDefaults!

    override func setUp() {
        memory = UserDefaults(suiteName: "SpacePlacerTests-\(UUID().uuidString)")
    }

    func testThePlanIsCarriedOutMovesFirstThenTheRemoval() async {
        let manager = CommandManager()
        manager.spaces = [space(1, on: "M"), space(2, on: "M"), space(68, on: "S", stable: "display:S")]
        manager.windows = []
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let placer = SpacePlacer(manager: manager, store: store, entries: { [entry(2, displays: ["Monitor 27"])] },
                                 readDisplays: { [main, second] }, memory: memory)
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, ["move space 2 to S", "destroy 68"])
    }

    func testADroppedFirstSpaceGetsAStandInUntilItsDisplayReturns() async {
        let manager = CommandManager()
        manager.spaces = [space(1, on: "M"), space(50, on: "S", stable: "F"), space(51, on: "S")]
        manager.windows = windows([1: [3], 50: [7, 8]])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let placer = SpacePlacer(manager: manager, store: store, entries: { [] }, readDisplays: { [main, second] }, memory: memory)
        await store.refresh(force: true)

        manager.spaces = [space(1, on: "M", position: 1), space(51, on: "M", position: 2), space(99, on: "M", position: 3)]
        manager.windows = windows([1: [3, 7, 8]])
        await store.refresh(force: true)
        XCTAssertEqual(placer.heldWindows, [7, 8], "left alone by the layout until the stand-in exists")
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, ["create", "lend F to uuid-99", "move space 99 to position 2", "move 7 to 99", "move 8 to 99"])
        XCTAssertEqual(placer.heldWindows, [])

        manager.calls = []
        manager.spaces = [space(1, on: "M"), space(99, on: "M"), space(60, on: "S", stable: "F"), space(51, on: "S")]
        manager.windows = windows([1: [3], 60: [7, 8]])
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, ["lend - to uuid-99", "destroy 99"])
    }

    func testAStandInMacOSRefusedIsTriedAgain() async {
        let manager = CommandManager()
        manager.spaces = [space(1, on: "M"), space(50, on: "S", stable: "F"), space(51, on: "S")]
        manager.windows = windows([1: [3], 50: [7, 8]])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let placer = SpacePlacer(manager: manager, store: store, entries: { [] }, readDisplays: { [main, second] }, memory: memory)
        await store.refresh(force: true)
        manager.spaces = [space(1, on: "M", position: 1), space(51, on: "M", position: 2), space(99, on: "M", position: 3)]
        manager.windows = windows([1: [3, 7, 8]])

        manager.failCreate = true   // the screen was locked
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, ["create"])

        manager.calls = []
        manager.failCreate = false
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, ["create", "lend F to uuid-99", "move space 99 to position 2", "move 7 to 99", "move 8 to 99"])
    }

    func testAStandInMadeBeforeARestartIsNamedAndRemovedAfterIt() async {
        let manager = CommandManager()
        manager.spaces = [space(1, on: "M"), space(50, on: "S", stable: "F"), space(51, on: "S")]
        manager.windows = windows([1: [3], 50: [7, 8]])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let placer = SpacePlacer(manager: manager, store: store, entries: { [] }, readDisplays: { [main, second] }, memory: memory)
        await store.refresh(force: true)
        manager.spaces = [space(1, on: "M", position: 1), space(51, on: "M", position: 2), space(99, on: "M", position: 3)]
        manager.windows = windows([1: [3, 7, 8]])
        await store.refresh(force: true)
        await placer.placeSpaces()
        withExtendedLifetime(placer) {}

        // The restart gives the spaces new IDs; the stand-in keeps its own identifier, and space 99 is another one now
        manager.calls = []
        manager.lent = [:]
        manager.spaces = [space(1, on: "M"), space(4, on: "M", stable: "uuid-99"), space(99, on: "M", stable: "other")]
        manager.windows = windows([1: [3], 4: [17, 18]])
        let afterRestart = SpacePlacer(manager: manager, store: SpaceStore(manager: manager, windowExists: { _ in false }), entries: { [] },
                                       readDisplays: { [main, second] }, memory: memory)
        XCTAssertEqual(manager.calls, ["lend F to uuid-99"], "named again at launch")
        await afterRestart.placeSpaces()
        XCTAssertEqual(manager.calls, ["lend F to uuid-99"], "kept, though its ID changed")

        manager.calls = []
        manager.spaces = [space(1, on: "M"), space(4, on: "M", stable: "uuid-99"), space(60, on: "S", stable: "F")]
        manager.windows = windows([1: [3], 60: [17, 18]])
        await afterRestart.placeSpaces()
        XCTAssertEqual(manager.calls, ["lend - to uuid-99", "destroy 4"])
    }

    func testNoStandInWhileTheSettingIsOff() async {
        let manager = CommandManager()
        manager.spaces = [space(1, on: "M"), space(50, on: "S", stable: "F"), space(51, on: "S")]
        manager.windows = windows([1: [3], 50: [7, 8]])
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let placer = SpacePlacer(manager: manager, store: store, entries: { [] }, standsIn: { false }, readDisplays: { [main, second] }, memory: memory)
        await store.refresh(force: true)

        manager.spaces = [space(1, on: "M", position: 1), space(51, on: "M", position: 2), space(99, on: "M", position: 3)]
        manager.windows = windows([1: [3, 7, 8]])
        await store.refresh(force: true)
        XCTAssertEqual(placer.heldWindows, [], "the layout arranges them on the main display")
        await placer.placeSpaces()
        XCTAssertEqual(manager.calls, [])
    }
}

final class SpaceGroupsTests: XCTestCase {

    func testTheSpacesOfAnAwayDisplayStayInItsGroupWithTheDisplayThatHoldsThem() {
        let entries = [SpaceEntry(id: "F", displays: ["Monitor 27"]), SpaceEntry(id: "uuid-11", displays: ["Monitor 27", "main"]),
                       SpaceEntry(id: "uuid-12", displays: ["main", "Monitor 27"])]
        var standIn = space(99, on: "M", stable: "F", position: 2)
        standIn.isStandIn = true
        let gathered = [space(1, on: "M", position: 1), standIn, space(11, on: "M", position: 3), space(12, on: "M", position: 4)]
        let groups = SpaceGroups.groups(spaces: gathered, displays: [main], entries: entries)
        XCTAssertEqual(groups.map(\.name), ["Superwide 57", "Monitor 27"])
        XCTAssertEqual(groups.map { $0.spaces.map(\.id) }, [[1, 12], [99, 11]], "12 prefers the main display first")
        XCTAssertEqual(groups.map(\.awayOn), [nil, "Superwide 57"])
        XCTAssertEqual(groups.map(\.isMain), [true, false])
    }

    func testAConnectedDisplayShowsItsOwnSpaces() {
        let groups = SpaceGroups.groups(spaces: [space(1, on: "M"), space(50, on: "S", stable: "F")], displays: [main, second],
                                        entries: [SpaceEntry(id: "F", displays: ["Monitor 27"])])
        XCTAssertEqual(groups.map(\.name), ["Superwide 57", "Monitor 27"])
        XCTAssertEqual(groups.map(\.awayOn), [nil, nil])
    }
}
