// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ScrollLayoutTests.swift
//  TilingBudTests
//
//  Tests for the `scroll` layout's row: column widths, windows on top of each other, a row wider than the screen,
//  scrolling to a column, and columns out of view parked at a free edge of the display.
//

import XCTest
@testable import TilingBud

final class ScrollLayoutTests: XCTestCase {

    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)
    private let strip = ScrollLayout.parkedStrip

    private func frames(_ layout: ScrollLayout, gap: CGFloat = 0, neighbours: Set<ScreenEdge> = []) -> [Int: CGRect] {
        layout.frames(in: screen, gap: gap, screen: screen, neighbours: neighbours)
    }

    func testThreeHalfWidthColumnsMakeARowOneAndAHalfScreensWideWithTwoInView() {
        let layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        XCTAssertEqual(layout.rowWidth(in: screen, gap: 0), 1500)
        let frames = frames(layout)
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 500, height: 600))
        XCTAssertEqual(frames[2], CGRect(x: 500, y: 0, width: 500, height: 600))
        XCTAssertEqual(frames[3], CGRect(x: 1000 - strip.width, y: 0, width: 500, height: 600))
    }

    func testHalfWidthColumnsFillTheAreaWithTheGapBetweenThem() {
        let layout = ScrollLayout(windows: [1, 2], width: 0.5)
        let frames = frames(layout, gap: 10)
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 495, height: 600))
        XCTAssertEqual(frames[2], CGRect(x: 505, y: 0, width: 495, height: 600))
    }

    func testTheWindowsOfAColumnShareItsHeight() {
        let layout = ScrollLayout(columns: [.init(windows: [1, 2], width: 0.5), .init(windows: [3], width: 0.5)])
        let frames = frames(layout, gap: 10)
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 495, height: 295))
        XCTAssertEqual(frames[2], CGRect(x: 0, y: 305, width: 495, height: 295))
    }

    func testANewWindowGetsAColumnRightOfTheFocusedOneAndAnEmptyColumnIsRemoved() {
        var layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        XCTAssertEqual(layout.insert(4, after: 1, width: 0.5), 2)
        XCTAssertEqual(layout.windowIDs, [1, 2, 4, 3])
        layout.remove(2)
        XCTAssertEqual(layout.columns.count, 3)
        XCTAssertEqual(layout.windowIDs, [1, 4, 3])
    }

    func testScrolledToTheRightEndTheLeftColumnsAreParkedAtTheLeftEdge() {
        var layout = ScrollLayout(windows: [1, 2, 3, 4], width: 0.5)
        layout.reveal(3, in: screen, gap: 0, mode: .nearest)
        XCTAssertEqual(layout.offset, 1000)
        let frames = frames(layout)
        XCTAssertEqual(frames[1]?.minX, strip.width - 500)
        XCTAssertEqual(frames[2]?.minX, strip.width - 500)
        XCTAssertEqual(frames[3], CGRect(x: 0, y: 0, width: 500, height: 600))
        XCTAssertEqual(frames[4], CGRect(x: 500, y: 0, width: 500, height: 600))
    }

    func testFocusingRightScrollsByJustOneColumn() {
        var layout = ScrollLayout(windows: [1, 2, 3, 4], width: 0.5)
        layout.reveal(1, in: screen, gap: 0, mode: .nearest)
        XCTAssertEqual(layout.offset, 0)
        layout.reveal(2, in: screen, gap: 0, mode: .nearest)
        XCTAssertEqual(layout.offset, 500)
    }

    func testCenterPutsTheColumnInTheMiddleWithinTheRow() {
        var layout = ScrollLayout(windows: [1, 2, 3, 4], width: 0.5)
        layout.reveal(2, in: screen, gap: 0, mode: .center)
        XCTAssertEqual(layout.offset, 750)
        layout.reveal(0, in: screen, gap: 0, mode: .center)
        XCTAssertEqual(layout.offset, 0)
    }

    func testAPartlyVisibleColumnStaysWhereItIs() {
        var layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        layout.scroll(to: 200, in: screen, gap: 0)
        let frames = frames(layout)
        XCTAssertEqual(frames[1]?.minX, -200)
        XCTAssertEqual(frames[3]?.minX, 800)
    }

    func testANeighbourOnTheRightParksTheRightColumnsAtTheLeftEdge() {
        let layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        let frames = frames(layout, neighbours: [.right])
        XCTAssertEqual(frames[3]?.minX, strip.width - 500)
        XCTAssertEqual(frames[1]?.minX, 0)
    }

    func testNeighboursOnBothSidesParkAtTheBottomEdge() {
        var layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        layout.scroll(to: 200, in: screen, gap: 0)
        let frames = frames(layout, neighbours: [.left, .right])
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 600 - strip.height, width: 500, height: 600))
        XCTAssertEqual(frames[3], CGRect(x: 500, y: 600 - strip.height, width: 500, height: 600))
        XCTAssertEqual(frames[2]?.minY, 0)
    }

    func testAColumnEdgeSetsItsWidthAndTheWestEdgeKeepsTheRightEdgeInPlace() {
        var layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        XCTAssertTrue(layout.resize(1, edge: .east, by: 200, in: screen, gap: 0))
        XCTAssertEqual(frames(layout)[1]?.width, 700)
        layout.scroll(to: 200, in: screen, gap: 0)
        XCTAssertTrue(layout.resize(2, edge: .west, by: 100, in: screen, gap: 0))
        XCTAssertEqual(frames(layout)[2], CGRect(x: 400, y: 0, width: 600, height: 600), "its right edge stays at 1000")
    }

    func testTheEdgeBetweenTwoWindowsMovesHeightAndStepsKeepTheRestInProportion() {
        var layout = ScrollLayout(columns: [.init(windows: [1, 2, 3], width: 0.5)])
        XCTAssertTrue(layout.resize(1, edge: .south, by: 100, in: screen, gap: 0))
        XCTAssertEqual(frames(layout)[1]?.height, 300)
        XCTAssertEqual(frames(layout)[2]?.height, 100)
        XCTAssertFalse(layout.resize(1, edge: .north, by: 50, in: screen, gap: 0), "nothing above the top window")
        XCTAssertEqual(layout.setHeight(of: 3) { _ in 0.5 }, 0.5)
        XCTAssertEqual(frames(layout)[1]?.height, 225, "the others keep their proportion of the rest")
        var alone = ScrollLayout(windows: [1], width: 0.5)
        XCTAssertNil(alone.setHeight(of: 1) { _ in 0.5 }, "alone in its column")
        layout.remove(2)
        XCTAssertEqual(frames(layout)[1]?.height, 300, "a window leaving makes the heights equal again")
    }

    func testTabsShareTheirColumnsFrameAndTheColumnSplitsAgainWhenOneIsLeft() {
        var layout = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        layout.tab(2, intoColumnOf: 1)
        XCTAssertEqual(layout.columns.count, 2)
        XCTAssertEqual(layout.tabs(of: 1), [1, 2])
        XCTAssertEqual(frames(layout)[2], frames(layout)[1], "the tabs share the whole column")
        XCTAssertEqual(frames(layout)[1]?.height, 600)
        XCTAssertFalse(layout.resize(1, edge: .south, by: 50, in: screen, gap: 0), "tabs have no edge between them")
        XCTAssertTrue(layout.expel(2))
        XCTAssertNil(layout.tabs(of: 1), "one window left: no tabs any more")
    }

    func testBalanceGivesEveryColumnTheFocusedWidthAndEqualHeights() {
        var layout = ScrollLayout(columns: [.init(windows: [1, 2], width: 0.667, heights: [0.7, 0.3]), .init(windows: [3], width: 0.333)])
        layout.balance(like: 1)
        XCTAssertEqual(layout.columns.map(\.width), [0.667, 0.667])
        XCTAssertEqual(frames(layout)[2]?.height, 300)
    }

    func testWidthsAreKeptBetweenATenthAndTheWholeArea() {
        var layout = ScrollLayout(windows: [1], width: 2)
        XCTAssertEqual(layout.columns[0].width, 1)
        layout.setWidth(0.01, ofColumn: 0)
        XCTAssertEqual(layout.columns[0].width, 0.1)
    }
}

@MainActor
final class ScrollLayoutManagerTests: XCTestCase {

    private let area = CGRect(x: 0, y: 0, width: 1200, height: 600)
    private var placer = FakePlacer()
    private var listed: Set<Int> = []
    private let parkedLeft = ScrollLayout.parkedStrip.width - 600
    private let parkedRight = 1200 - ScrollLayout.parkedStrip.width

    private func makeManager() -> LayoutManager {
        placer = FakePlacer()
        let placer = self.placer
        let manager = LayoutManager(
            place: { placer.place($0) },
            readAttributes: { windows in
                Dictionary(uniqueKeysWithValues: windows.map {
                    ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false))
                })
            },
            area: { [area] _ in area }, policy: FloatingPolicy(), settle: .zero,
            currentFrame: { [unowned self] id in self.listed.contains(id) ? placer.frames[id] : nil })
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0)
        manager.settleInterval = .zero
        manager.mode = { _ in .scroll }
        // A display that refreshes at 60 frames a second, as fast as the test runs
        manager.displayTicks = { tick in
            Task { @MainActor in
                var time = 0.0
                while tick(time) { time += 1.0 / 60; await Task.yield() }
            }
        }
        return manager
    }

    private func window(_ id: Int, x: Double = 0, focus: Bool = false, app: String = "App") -> Window {
        Window(id: id, pid: id, app: app, title: "", space: 1, frame: Window.WindowFrame(x: x, y: 0, w: 300, h: 300),
               hasFocus: focus, state: .shown, isSticky: false)
    }

    private let space = Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)

    private func run(_ manager: LayoutManager, _ windows: [Window]) async {
        listed = Set(windows.map(\.id))
        manager.handle(SpaceSnapshot(spaces: [space], windows: windows))
        await manager.waitUntilIdle()
    }

    /// Mail on top of Calendar in a half-width column, Notes in a column as wide as the screen
    private let plan = LayoutPlan(mode: .scroll, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Calendar"), PlaceMatch(app: "Notes")],
                                  columns: [PlanColumn(count: 2, width: 0.5), PlanColumn(count: 1, width: 1)])

    func testASavedScrollLayoutPutsEachWindowIntoItsColumnWithItsWidth() async {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, focus: true, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(plan, to: space)
        await run(manager, windows)
        XCTAssertEqual(manager.windowLists[1]?.arranged, [2, 3, 1])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 0, width: 600, height: 300), "Mail top left")
        XCTAssertEqual(placer.frames[3], CGRect(x: 0, y: 300, width: 600, height: 300), "Calendar below it")
        XCTAssertEqual(placer.frames[1]?.width, 1200, "Notes keeps its full width")
        XCTAssertEqual(manager.plan(ofSpace: space), plan, "saved again, the plan is the same")
    }

    func testAFreePlaceOfAScrollLayoutTakesItsWindowInItsColumnWhenItOpens() async {
        let manager = makeManager()
        let windows = [window(2, x: 0, focus: true, app: "Mail"), window(3, x: 400, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(plan, to: space)
        await run(manager, windows)
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).map(\.app), ["Notes"])
        await run(manager, windows + [window(4, x: 800, app: "Notes")])
        XCTAssertEqual(manager.windowLists[1]?.arranged, [2, 3, 4])
        XCTAssertEqual(placer.frames[4]?.width, 1200, "the width of its place")
    }

    func testWindowsLineUpInHalfWidthColumnsAndTheThirdIsParkedAtTheRightEdge() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[2], CGRect(x: 600, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[3], CGRect(x: parkedRight, y: 0, width: 600, height: 600))
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1, 2, 3])
    }

    func testANewWindowGetsAColumnRightOfTheFocusedOne() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800), window(4, x: 300, focus: true)])
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1, 4, 2, 3])
        XCTAssertEqual(placer.frames[4], CGRect(x: 600, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[2]?.minX, parkedRight)
    }

    func testFocusingAColumnOutOfViewScrollsAndMovesOnlyTheWindowsEnteringOrLeavingView() async {
        let manager = makeManager()
        let windows = [window(1, x: 0), window(2, x: 400), window(3, x: 800), window(4, x: 1000)]
        await run(manager, windows.enumerated().map { $0.offset == 0 ? window($0.element.id, x: $0.element.frame.x, focus: true) : $0.element })
        let before = placer.calls.count
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true), window(4, x: 1000)])
        XCTAssertEqual(placer.frames[1]?.minX, parkedLeft)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[4]?.minX, parkedRight, "the column after it stays parked")
        let moved = Set(placer.calls.dropFirst(before).flatMap(\.keys))
        XCTAssertEqual(moved, [1, 2, 3], "window 4 was parked and stays where it is")
    }

    func testAClosedWindowLeavesNoGapAndTheFocusStaysInView() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 0, width: 600, height: 600))
        await run(manager, [window(1, x: 0), window(2, x: 400, focus: true)])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[2], CGRect(x: 600, y: 0, width: 600, height: 600))
    }

    func testSwipingScrollsTheRowUnderThePointerButNotWhileMissionControlIsOpen() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        XCTAssertNil(manager.row(at: CGPoint(x: 2000, y: 100)), "no row outside the space's area")
        let row = manager.row(at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(row?.snapOffsets, [0, 600])

        manager.isPaused = true
        XCTAssertNil(manager.row(at: CGPoint(x: 100, y: 100)), "Mission Control is open: no swipe starts")
        manager.scrollRow(ofSpace: 1, to: 600)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, 0, "nothing moved")

        manager.isPaused = false
        manager.scrollRow(ofSpace: 1, to: 600)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, parkedLeft)
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 0, width: 600, height: 600))
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        XCTAssertEqual(placer.frames[3]?.minX, 600, "the row stays scrolled while the focus does not move")
    }

    func testASwipeMovesOnlyTheWindowsWhosePlaceMovedAndThePassAfterItPlacesTheRowExactly() async {
        let manager = makeManager()
        // Each window follows on its own: the latest origin per window
        var moved: [Int: CGPoint] = [:]
        manager.moveWindows = { moves in moved.merge(moves.mapValues(\.origin)) { _, new in new } }
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800), window(4, x: 1000)])
        let placements = placer.calls.count

        manager.slideRow(ofSpace: 1, to: 300)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(moved, [1: CGPoint(x: -300, y: 0), 2: CGPoint(x: 300, y: 0), 3: CGPoint(x: 900, y: 0)],
                       "window 4 stays parked; nothing is placed with its size")
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800), window(4, x: 1000)])
        XCTAssertEqual(placer.calls.count, placements, "no pass while the swipe moves the row")

        manager.endSlide(ofSpace: 1, into: RowScrollMotion.Snap(from: 300, to: 600, velocity: 0))
        try? await Task.sleep(for: .milliseconds(300))
        await manager.waitUntilIdle()
        XCTAssertEqual(moved[2]?.x ?? 100, 0, accuracy: LayoutManager.tolerance, "it glides to where the glide stops")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 0, width: 600, height: 600), "and is placed exactly afterwards")
    }

    func testANewSwipeStopsTheSnapStillRunning() async {
        let manager = makeManager()
        var ticks: [(TimeInterval) -> Bool] = []
        manager.displayTicks = { ticks.append($0) }      // the display refreshes only when the test says so
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        manager.slideRow(ofSpace: 1, to: 300)
        manager.endSlide(ofSpace: 1, into: RowScrollMotion.Snap(from: 300, to: 600, velocity: 0))
        XCTAssertTrue(ticks[0](0), "the snap runs")
        manager.holdRow(ofSpace: 1)
        manager.slideRow(ofSpace: 1, to: 100)
        XCTAssertFalse(ticks[0](0.1), "the new swipe stopped it")
        try? await Task.sleep(for: .milliseconds(200))
        await manager.waitUntilIdle()
        manager.endSlide(ofSpace: 1, into: RowScrollMotion.Snap(from: 100, to: 0, velocity: 0))
        _ = ticks[1](0); _ = ticks[1](2)
        try? await Task.sleep(for: .milliseconds(200))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, 0, "the row rests where the new swipe put it, not at 600")
    }

    func testAStepWaitsBrieflyForAllWindowsButNotForASlowOne() async {
        let manager = makeManager()
        var moved: [Int: CGPoint] = [:]
        manager.moveWindows = { moves in
            if moves[2] != nil { try? await Task.sleep(for: .milliseconds(300)) }   // an app that answers slowly
            moved.merge(moves.mapValues(\.origin)) { _, new in new }
        }
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        manager.slideRow(ofSpace: 1, to: 100)
        manager.slideRow(ofSpace: 1, to: 200)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(moved[1]?.x, -200, "the next step came after the wait, not after the slow window")
        XCTAssertNil(moved[2], "the slow window is still on its way")
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(moved[2]?.x, 400, "and catches up with the latest place")
    }

    func testDraggingAColumnEdgeKeepsTheNewWidthAfterTheMouseIsReleased() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        var frames = placer.frames
        frames[1]?.size.width += 200
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 800)
        XCTAssertEqual(placer.frames[2]?.minX, 800, "the next column moves along")
        XCTAssertTrue(manager.balance(spaceID: 1))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2]?.width, 800, "balanced to the focused column's width")
    }

    func testAnEdgeDragPressedInTheNeighbourStillKeepsTheNewWidth() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 400, focus: true)])
        var frames = placer.frames
        frames[1]?.size.width += 200
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: 802, y: 300), pressed: 2)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 800, "the press landed in window 2, but window 1 is the one resized")
        XCTAssertEqual(placer.frames[2]?.minX, 800)
    }

    func testDraggingAWindowEdgeShowsItsNewShareBeforeTheRelease() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        var frame = placer.frames[1]!
        frame.size.width += 200
        let preview = manager.resizePreview(of: 1, frame: frame)
        XCTAssertEqual(preview?.areas.first?.text, "67 % of the width")
        XCTAssertEqual(preview?.areas.first?.frame.width, 800)
        XCTAssertEqual(preview?.areas.last, DropPreview.Area(frame: CGRect(x: 800, y: 0, width: 600, height: 600), text: "App moves"),
                       "the next column moves along")
    }

    func testAWindowDroppedOnAnotherSwapsWithItOrJoinsItsColumn() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let dragged = placer.frames[1]!
        XCTAssertEqual(manager.dropTarget(of: 1, frame: dragged.centered(at: CGPoint(x: 900, y: 300)))?.zone, .swap)
        XCTAssertNil(manager.dropTarget(of: 1, frame: dragged.centered(at: CGPoint(x: 610, y: 300))),
                     "left of its right neighbour: where it is already")
        let below = dragged.centered(at: CGPoint(x: 900, y: 590))
        XCTAssertEqual(manager.dropPreview(of: 1, at: CGPoint(x: 900, y: 300), frame: below)?.areas.first?.text, "Insert below App")

        var frames = placer.frames
        frames[1] = below
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: 900, y: 300), pressed: 1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 0, width: 600, height: 300), "window 2 stays on top in its column")
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 300, width: 600, height: 300))
    }

    func testAWindowDraggedSidewaysKeepsThePlaceAndThePreviewMarksTheNeighbours() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, app: "Safari"), window(2, x: 400, focus: true)])
        var frames = placer.frames
        frames[2]?.origin.x -= 120
        let pointer = CGPoint(x: frames[2]!.midX, y: 300)
        XCTAssertEqual(manager.dropPreview(of: 2, at: pointer, frame: frames[2])?.areas.first?.text, "Safari gets narrower")
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 2)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 480)
        XCTAssertEqual(placer.frames[2], CGRect(x: 480, y: 0, width: 600, height: 600), "where it was let go, its size kept")
    }

    func testQuittingPutsTheParkedWindowsInView() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        XCTAssertEqual(manager.framesInView(), [3: CGRect(x: 600, y: 0, width: 600, height: 600)])
        await manager.putInView()
        XCTAssertEqual(placer.frames[3]?.minX, 600)
    }
}

final class ScrollDropTests: XCTestCase {

    func testTheMiddleSwapsTheSidesMakeAColumnOrJoinTheTargetsColumn() {
        var row = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        row.drop(1, onto: 3, zone: .swap)
        XCTAssertEqual(row.columns.map(\.windows), [[3], [2], [1]])
        row.drop(3, onto: 1, zone: .side(.east))
        XCTAssertEqual(row.columns.map(\.windows), [[2], [1], [3]])
        row.drop(2, onto: 3, zone: .side(.north))
        XCTAssertEqual(row.columns.map(\.windows), [[1], [2, 3]], "the empty column goes")
        row.drop(1, onto: 3, zone: .swap)
        XCTAssertEqual(row.columns.map(\.windows), [[3], [2, 1]], "a window in a column swaps with a window of another")
    }
}

final class ScrollShiftTests: XCTestCase {

    private let content = CGRect(x: 0, y: 0, width: 1200, height: 600)

    func testAMovedColumnKeepsItsSizeTheOneBeforeGetsNarrowerTheOneAfterWider() {
        var row = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        XCTAssertTrue(row.shift(2, by: CGVector(dx: -120, dy: 0), in: content, gap: 0))
        for (width, expected) in zip(row.columns.map(\.width), [0.4, 0.5, 0.6]) { XCTAssertEqual(width, expected, accuracy: 0.0001) }
    }

    func testTheFirstColumnGrowsIntoTheNextAndNothingGoesPastTheLimits() {
        var row = ScrollLayout(windows: [1, 2], width: 0.5)
        XCTAssertTrue(row.shift(1, by: CGVector(dx: 1200, dy: 0), in: content, gap: 0))
        XCTAssertEqual(row.columns[0].width, 0.9, accuracy: 0.0001)
        XCTAssertEqual(row.columns[1].width, 0.1, accuracy: 0.0001, "cut at a tenth for the column after")
        var alone = ScrollLayout(windows: [1], width: 0.5)
        XCTAssertFalse(alone.shift(1, by: CGVector(dx: 100, dy: 0), in: content, gap: 0), "no neighbour: it goes back")
    }

    func testAWindowMovedDownInItsColumnMakesTheOneAboveTallerAndTheOneBelowShorter() {
        var row = ScrollLayout(windows: [1, 2, 3], width: 0.5)
        row.move(2, intoColumnOf: 1)
        row.move(3, intoColumnOf: 1)
        XCTAssertTrue(row.shift(2, by: CGVector(dx: 0, dy: 60), in: content, gap: 0))
        let heights = row.columns[0].heights
        XCTAssertEqual(heights[0], 0.4333, accuracy: 0.001)
        XCTAssertEqual(heights[1], 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(heights[2], 0.2333, accuracy: 0.001)
    }
}

/// The swipe with the fingers macOS switches spaces with, while workspaces are used
final class WorkspaceSwipeTests: XCTestCase {

    func testASidewaysSwipeGoesToTheNextOrThePreviousWorkspace() {
        let start = CGPoint(x: 0.5, y: 0.5)
        XCTAssertEqual(RowSwipe.workspaceStep(from: start, to: CGPoint(x: 0.35, y: 0.52)), 1, "fingers moving left show the next one")
        XCTAssertEqual(RowSwipe.workspaceStep(from: start, to: CGPoint(x: 0.65, y: 0.48)), -1)
        XCTAssertNil(RowSwipe.workspaceStep(from: start, to: CGPoint(x: 0.45, y: 0.5)), "too short")
        XCTAssertNil(RowSwipe.workspaceStep(from: start, to: CGPoint(x: 0.38, y: 0.7)), "mostly up: Mission Control's")
    }
}

final class RowScrollMotionTests: XCTestCase {

    private let snaps: [CGFloat] = [0, 500, 1000, 1500, 2000, 2500]

    func testASlowReleaseSnapsToTheNearestEdge() {
        var motion = RowScrollMotion(offset: 0)
        for step in 1...30 { motion.follow(2, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.offset, 60)
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000), 0, "200 points a second: no flick, nearer 0")
    }

    func testAShortFlickGoesOnToTheNextColumn() {
        var motion = RowScrollMotion(offset: 0)
        // Recorded deltas of a short flick: 6 points every 10 ms
        for step in 1...6 { motion.follow(6, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000), 500, "600 points a second run out at 186, a flick")
    }

    func testAStrongSwingGoesAtMostAScreenFurther() {
        var motion = RowScrollMotion(offset: 0)
        for step in 1...6 { motion.follow(25, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 500), 500, "2500 points a second, below a throw: capped 500 past 150")
        let snap = motion.snap(snaps: snaps, reach: 1000)
        let frames = (0...90).map { snap.offset(at: Double($0) / 60) }
        XCTAssertEqual(frames.first ?? 0, motion.offset, accuracy: 0.01, "it starts where the fingers let go")
        XCTAssertGreaterThan(frames[1] - frames[0], 0, "and goes on in the swipe's direction")
        XCTAssertTrue(zip(frames.dropFirst(), frames).allSatisfy { $0 >= $1 - 0.001 }, "never back: no overshoot")
        XCTAssertEqual(frames.last ?? 0, 1000, accuracy: 0.5)
        XCTAssertTrue(snap.isDone(at: 1.5))
    }

    func testAThrowGoesToTheRowsEndEitherWay() {
        var motion = RowScrollMotion(offset: 1000)
        for step in 1...6 { motion.follow(50, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000), 2500, "5000 points a second")
        var back = RowScrollMotion(offset: 1500)
        for step in 1...6 { back.follow(-50, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(back.restingOffset(snaps: snaps, reach: 1000), 0)
    }

    func testEventsWithAlmostTheSameTimeDoNotMakeASpeed() {
        var motion = RowScrollMotion(offset: 0)
        motion.follow(10, at: 1.0)
        motion.follow(10, at: 1.0001)
        XCTAssertEqual(motion.velocity(), 0, "a burst of events is no movement over time")
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000), 0)
    }

    func testFingersThatRestedBeforeLiftingDoNotFling() {
        var motion = RowScrollMotion(offset: 0)
        for step in 1...6 { motion.follow(80, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000, releasedAt: 0.5), 500, "lifted 0.44 s later: nearest edge")
    }

    func testSwipingBackGoesToTheEdgeBefore() {
        var motion = RowScrollMotion(offset: 1000)
        for step in 1...6 { motion.follow(-6, at: TimeInterval(step) * 0.01) }
        XCTAssertEqual(motion.restingOffset(snaps: snaps, reach: 1000), 500)
    }

    func testTheRowSnapsToBothEdgesOfEveryColumnAndToItsEnds() {
        let row = ScrollLayout(windows: [1, 2, 3], width: 0.4)
        let content = CGRect(x: 0, y: 0, width: 1000, height: 600)
        XCTAssertEqual(row.snapOffsets(in: content, gap: 0), [0, 200],
                       "the row is 1200 wide: every column edge lies within 0...200 or is clamped to it")
        let wide = ScrollLayout(windows: [1, 2, 3, 4], width: 0.6)
        XCTAssertEqual(wide.snapOffsets(in: content, gap: 0), [0, 200, 600, 800, 1200, 1400],
                       "left edges at 0, 600, 1200 and right edges at 200, 800, 1400, the row ends at 1400")
    }
}
