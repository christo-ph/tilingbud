// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutModeTests.swift
//  TilingBudTests
//
//  Tests for the `main` and `stacked` layouts: their frames, minimum sizes, how windows join and
//  leave, divider drags and switching a space between layouts.
//

import XCTest
@testable import TilingBud

final class MainAndStackedFrameTests: XCTestCase {

    private let wide = CGRect(x: 0, y: 0, width: 1200, height: 600)
    private let tall = CGRect(x: 0, y: 0, width: 600, height: 1200)

    private func mainFrames(_ order: [Int], count: Int = 1, ratio: Double = 0.5, position: MainPosition = .auto,
                            in area: CGRect, minimums: [Int: CGSize] = [:]) -> LayoutSolution {
        LayoutTree(main: order, count: count, ratio: ratio, position: position, in: area)
            .solve(in: area, innerGap: 0, outerGap: 0, minimums: minimums)
    }

    func testTheOldestWindowFillsTheMainAreaAndTheOthersShareTheSecondaryArea() {
        let frames = mainFrames([1, 2, 3, 4], in: wide).frames
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(frames[2], CGRect(x: 600, y: 0, width: 600, height: 200))
        XCTAssertEqual(frames[3], CGRect(x: 600, y: 200, width: 600, height: 200))
        XCTAssertEqual(frames[4], CGRect(x: 600, y: 400, width: 600, height: 200))
    }

    func testAutoPutsTheMainAreaOnTopOfATallDisplay() {
        let frames = mainFrames([1, 2, 3], in: tall).frames
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(frames[2], CGRect(x: 0, y: 600, width: 300, height: 600))
        XCTAssertEqual(frames[3], CGRect(x: 300, y: 600, width: 300, height: 600))
    }

    func testEveryFixedPositionAndTheRatio() {
        XCTAssertEqual(mainFrames([1, 2], ratio: 0.75, position: .right, in: wide).frames[1],
                       CGRect(x: 300, y: 0, width: 900, height: 600))
        XCTAssertEqual(mainFrames([1, 2], position: .bottom, in: wide).frames[1],
                       CGRect(x: 0, y: 300, width: 1200, height: 300))
        XCTAssertEqual(mainFrames([1, 2], position: .top, in: wide).frames[2],
                       CGRect(x: 0, y: 300, width: 1200, height: 300))
    }

    func testSeveralMainWindowsAndASingleWindow() {
        let frames = mainFrames([1, 2, 3], count: 2, in: wide).frames
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 0, width: 600, height: 300))
        XCTAssertEqual(frames[2], CGRect(x: 0, y: 300, width: 600, height: 300))
        XCTAssertEqual(frames[3], CGRect(x: 600, y: 0, width: 600, height: 600))
        XCTAssertEqual(mainFrames([1], in: wide).frames[1], wide)
        XCTAssertEqual(mainFrames([1, 2], count: 3, in: wide).frames[2], CGRect(x: 0, y: 300, width: 1200, height: 300))
    }

    func testTheNewestSecondaryWindowGivesWayWhenMinimumsDoNotFit() {
        let solution = mainFrames([1, 2, 3], in: wide, minimums: [2: CGSize(width: 0, height: 400),
                                                                   3: CGSize(width: 0, height: 400)])
        XCTAssertEqual(solution.overflow, [3])
        XCTAssertEqual(solution.frames[2]?.height, 600)
    }

    func testTheShareOfTheMainAreaIsReadBackFromTheTree() {
        var tree = LayoutTree(main: [1, 2], count: 1, ratio: 0.5, position: .right, in: wide)
        XCTAssertTrue(tree.resize(1, edge: .west, by: 120, in: wide, innerGap: 0, outerGap: 0))
        XCTAssertEqual(tree.mainShare(position: .right, in: wide, count: 1) ?? 0, 0.6, accuracy: 0.001)
        XCTAssertNil(LayoutTree(main: [1], count: 1, ratio: 0.5, position: .left, in: wide)
            .mainShare(position: .left, in: wide, count: 1), "no secondary area, no divider")
    }

    func testStackedWindowsShareOneFrameBesideTheBar() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let solution = StackedLayout.solve([1, 2, 3], in: area, margin: 40, bar: .left, gap: 8, minimums: [:])
        let expected = CGRect(x: 96, y: 40, width: 864, height: 520)
        XCTAssertEqual(solution.frames, [1: expected, 2: expected, 3: expected])
        XCTAssertEqual(StackedLayout.barFrame(in: area, margin: 40, bar: .left), CGRect(x: 40, y: 40, width: 48, height: 520))

        XCTAssertEqual(StackedLayout.windowFrame(in: area, margin: 40, bar: .right, gap: 8), CGRect(x: 40, y: 40, width: 864, height: 520))
        XCTAssertEqual(StackedLayout.windowFrame(in: area, margin: 40, bar: .top, gap: 8), CGRect(x: 40, y: 96, width: 920, height: 464))
        XCTAssertEqual(StackedLayout.windowFrame(in: area, margin: 40, bar: .bottom, gap: 8), CGRect(x: 40, y: 40, width: 920, height: 464))
        XCTAssertEqual(StackedLayout.windowFrame(in: area, margin: 40, bar: .off, gap: 8), CGRect(x: 40, y: 40, width: 920, height: 520))
        XCTAssertEqual(StackedLayout.barFrame(in: area, margin: 40, bar: .bottom), CGRect(x: 40, y: 512, width: 920, height: 48))
        XCTAssertNil(StackedLayout.barFrame(in: area, margin: 40, bar: .off))
    }

    func testAStackedWindowLargerThanTheFrameIsLeftOut() {
        let solution = StackedLayout.solve([1, 2], in: wide, margin: 0, bar: .off, gap: 0,
                                           minimums: [2: CGSize(width: 1300, height: 0)])
        XCTAssertEqual(solution.overflow, [2])
        XCTAssertEqual(solution.frames.keys.sorted(), [1])
    }
}

@MainActor
final class LayoutModeManagerTests: XCTestCase {

    private let area = CGRect(x: 0, y: 0, width: 1200, height: 600)
    private var placer = FakePlacer()
    private var layoutMode = LayoutMode.main
    /// Windows of the last snapshot: a closed window no longer exists for the window server
    private var listed: Set<Int> = []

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
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0, stackBar: .off)
        manager.settleInterval = .zero
        manager.mode = { [unowned self] _ in self.layoutMode }
        return manager
    }

    private func window(_ id: Int, x: Double = 0, focus: Bool = false) -> Window {
        Window(id: id, pid: 1, app: "App", title: "", space: 1, frame: Window.WindowFrame(x: x, y: 0, w: 300, h: 300),
               hasFocus: focus, state: .shown, isSticky: false)
    }

    private func run(_ manager: LayoutManager, _ windows: [Window]) async {
        listed = Set(windows.map(\.id))
        manager.handle(SpaceSnapshot(spaces: [Space(id: 1, index: 1, label: "", type: .bsp, display: 1,
                                                     hasFocus: true, isVisible: true)], windows: windows))
        await manager.waitUntilIdle()
    }

    func testANewWindowJoinsTheEndOfTheSecondaryAreaAndAClosedOneLeavesNoGap() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        await run(manager, [window(1, x: 0), window(2, x: 600), window(3, x: 300, focus: true)])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 0, width: 600, height: 600), "the main window stays")
        XCTAssertEqual(placer.frames[2], CGRect(x: 600, y: 0, width: 600, height: 300))
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 300, width: 600, height: 300), "newest last, whatever has focus")

        await run(manager, [window(1, x: 0), window(3, x: 600, focus: true)])
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 0, width: 600, height: 600))
    }

    func testDraggingTheMainDividerKeepsTheNewShareForTheNextWindow() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        var frames = placer.frames
        frames[1]?.size.width += 200
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2], CGRect(x: 800, y: 0, width: 400, height: 600))

        await run(manager, [window(1, x: 0, focus: true), window(2, x: 800), window(3, x: 900)])
        XCTAssertEqual(placer.frames[1]?.width, 800, "the dragged share stays")
        XCTAssertEqual(placer.frames[3], CGRect(x: 800, y: 300, width: 400, height: 300))
    }

    func testStackedWindowsShareTheFrameAndAResizedOneGoesBack() async {
        layoutMode = .stacked
        let manager = makeManager()
        await run(manager, [window(1, focus: true), window(2, x: 600)])
        XCTAssertEqual(placer.frames[1], area)
        XCTAssertEqual(placer.frames[2], area)

        var frames = placer.frames
        frames[1]?.size.width -= 300
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], area)
    }

    func testAStackedSpaceKeepsRoomForTheBarAndPublishesItsWindowsInStackOrder() async {
        layoutMode = .stacked
        let manager = makeManager()
        manager.settings.stackBar = .left
        manager.settings.layoutOuterGaps[.stacked] = 40
        await run(manager, [window(1, focus: true), window(2, x: 600)])
        XCTAssertEqual(manager.barStates[1], SpaceBarState(mode: .stacked))
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1, 2])
        XCTAssertEqual(placer.frames[1], CGRect(x: 88, y: 40, width: 1072, height: 520), "the window starts beside the bar")

        layoutMode = .main
        manager.invalidate()
        await run(manager, [window(1, focus: true), window(2, x: 600)])
        XCTAssertEqual(manager.barStates[1]?.mode, .main)
        XCTAssertTrue(manager.manages(window(2)))
    }

    func testSwitchingTheLayoutOfASpaceArrangesItAnew() async {
        layoutMode = .bsp
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        XCTAssertEqual(placer.frames[3], CGRect(x: 800, y: 0, width: 400, height: 600), "bsp: three columns")

        layoutMode = .main
        manager.invalidate()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600), window(3, x: 600)])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 0, width: 600, height: 600))
        XCTAssertEqual(placer.frames[2], CGRect(x: 600, y: 0, width: 600, height: 300))
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 300, width: 600, height: 300))
    }
}
