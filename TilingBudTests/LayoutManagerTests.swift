// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutManagerTests.swift
//  TilingBudTests
//
//  Tests for keeping managed spaces arranged: windows joining and leaving, moves between spaces,
//  hidden and full-screen spaces, display changes, minimum sizes, windows that resize themselves
//  and passes that write nothing when nothing changed. A fake placer stands in for Accessibility.
//

import XCTest
@testable import TilingBud

/// Places windows in memory; can enforce minimum widths and make windows grow after placement.
@MainActor
final class FakePlacer {
    var frames: [Int: CGRect] = [:]
    var minimumWidth: [Int: CGFloat] = [:]
    var minimumHeight: [Int: CGFloat] = [:]
    var maximumWidth: [Int: CGFloat] = [:]
    /// Points a window adds to its width after every placement
    var grows: [Int: CGFloat] = [:]
    /// Points a window narrows at most per placement (Word after a zoom)
    var shrinksAtMost: [Int: CGFloat] = [:]
    /// Frames a window keeps once instead of the one asked for (macOS still holding its own arrangement)
    var holdsOnce: [Int: CGRect] = [:]
    /// Windows that cannot be reached (their app not ready yet)
    var unreachable: Set<Int> = []
    private(set) var calls: [[Int: CGRect]] = []

    var writes: Int { calls.reduce(0) { $0 + $1.count } }

    func place(_ requested: [Int: CGRect]) -> [Int: PlacementResult] {
        calls.append(requested)
        var results: [Int: PlacementResult] = [:]
        for (id, frame) in requested {
            if unreachable.contains(id) { results[id] = .unreachable; continue }
            var actual = frame
            actual.size.width = min(max(frame.width, minimumWidth[id] ?? 0), maximumWidth[id] ?? .infinity) + (grows[id] ?? 0)
            actual.size.height = max(frame.height, minimumHeight[id] ?? 0)
            if let step = shrinksAtMost[id], let current = frames[id], actual.width < current.width - step {
                actual.size.width = current.width - step
            }
            if let held = holdsOnce.removeValue(forKey: id) { actual = held }
            frames[id] = actual
            results[id] = .placed(FrameResult(requested: frame, actual: actual))
        }
        return results
    }
}

@MainActor
final class LayoutManagerTests: XCTestCase {

    private var area = CGRect(x: 0, y: 25, width: 1000, height: 600)
    /// Areas of spaces on other displays
    private var areas: [Int: CGRect] = [:]
    /// The spaces are on the stand-in macOS shows while the only monitor wakes: no area to place in
    private var onStandIn = false
    private var placer = FakePlacer()
    private var floating = FloatingPolicy()
    private var subroles: [Int: String] = [:]
    /// Windows whose app does not let the size be set
    private var fixedSize: Set<Int> = []
    /// The mouse button, as `NSEvent.pressedMouseButtons` reports it
    private var mouseDown = false
    /// Windows of the last snapshot; only they exist for the window server
    private var listed: Set<Int> = []

    private func makeManager(managed: Set<Int> = [1], floatingApps: Set<String> = [],
                             docked: [String: ScreenEdge] = [:]) -> LayoutManager {
        let policy = FloatingPolicy()
        floating = policy
        // An app floats by its rule (`float = true`); `dock` floats it too
        policy.ruleOutcome = { window, _ in floatingApps.contains(window.app) || docked[window.app] != nil ? true : nil }
        placer = FakePlacer()
        let placer = self.placer
        let manager = LayoutManager(
            place: { placer.place($0) },
            readAttributes: { [unowned self] windows in
                Dictionary(uniqueKeysWithValues: windows.map { window in
                    (window.id, WindowAttributes(role: "AXWindow",
                                                 subrole: self.subroles[window.id].map { $0.isEmpty ? nil : $0 } ?? "AXStandardWindow",
                                                 isMinimized: false, isFullScreen: false,
                                                 isResizable: !self.fixedSize.contains(window.id)))
                })
            },
            area: { [unowned self] space in self.onStandIn ? nil : self.areas[space.id] ?? self.area },
            policy: policy,
            settle: .zero,
            currentFrame: { [unowned self] id in self.listed.contains(id) ? placer.frames[id] : nil },
            isMouseDown: { [unowned self] in self.mouseDown })
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0)
        manager.mode = { managed.contains($0.id) ? .bsp : .off }
        manager.dockEdge = { window, _ in docked[window.app] }
        return manager
    }

    private func space(_ id: Int, visible: Bool = true, fullscreen: Bool = false) -> Space {
        Space(id: id, index: id, label: "", type: fullscreen ? .fullscreen : .bsp, display: 1,
              hasFocus: visible, isVisible: visible)
    }

    private func window(_ id: Int, space: Int = 1, x: Double = 0, focus: Bool = false, minimized: Bool = false,
                        app: String = "App", sticky: Bool = false, title: String = "") -> Window {
        Window(id: id, pid: 1, app: app, title: title, space: space, frame: Window.WindowFrame(x: x, y: 25, w: 300, h: 300),
               hasFocus: focus, state: minimized ? .minimized : .shown, isSticky: sticky)
    }

    private func run(_ manager: LayoutManager, _ windows: [Window], spaces: [Space]? = nil) async {
        listed = Set(windows.map(\.id))
        manager.handle(SpaceSnapshot(spaces: spaces ?? [space(1), space(2, visible: false)], windows: windows))
        await manager.waitUntilIdle()
    }

    private func assertFillsArea(_ ids: [Int], file: StaticString = #filePath, line: UInt = #line) {
        let frames = ids.compactMap { placer.frames[$0] }
        XCTAssertEqual(frames.count, ids.count, "every window placed", file: file, line: line)
        XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height }, area.width * area.height, accuracy: 1,
                       "no gap, no overlap", file: file, line: line)
    }

    // MARK: Windows that leave

    func testWindowsNotDescribedAfterTheDisplaySleptKeepTheirPlaces() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let arranged = placer.frames
        subroles = [1: "", 2: ""]                       // the display sleeps: their app does not describe them
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        subroles = [:]                                  // after the wake it does; the list reports other frames
        await run(manager, [window(1, x: 900, focus: true), window(2, x: 400)])
        XCTAssertEqual(placer.frames, arranged, "the windows are back in their places, nothing was swapped")
    }

    func testAClosedWindowLeavesAtOnce() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        assertFillsArea([1, 2])
    }

    // MARK: Fixed-size windows

    func testAWindowWhoseSizeCannotBeSetIsNeverPlaced() async {
        let manager = makeManager()
        fixedSize = [3]
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        assertFillsArea([1, 2])
        XCTAssertNil(placer.frames[3], "the dialog-like window is left where its app put it")
    }

    func testAResizableWindowIsPlacedWhateverElseItLacks() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        assertFillsArea([1, 2])
    }

    // MARK: Tile anew

    func testTileArrangesTheSpaceAnewAndALaterPassKeepsIt() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 900)])
        XCTAssertTrue(try manager.resize(1, edge: .east, by: 100), "a dragged divider, which Tile drops")
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.retile(spaceID: 1))
        await manager.waitUntilIdle()
        let expected = LayoutTree(balanced: [1, 2, 3], in: area).solve(in: area, innerGap: 0, outerGap: 0).frames
        XCTAssertEqual(placer.frames.filter { [1, 2, 3].contains($0.key) }, expected, "the arrangement of the one rule, equal shares")
        let tiled = placer.frames
        // Switching away and back (another snapshot of the space) does not bring back the arrangement from before
        await run(manager, [window(1, x: 0), window(2, x: 400, focus: true), window(3, x: 900)])
        XCTAssertEqual(placer.frames, tiled)
    }

    func testTileOnASpaceWithoutLayoutIsNotHandledByTheLayout() async {
        let manager = makeManager(managed: [])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        XCTAssertFalse(manager.retile(spaceID: 1))
    }

    // MARK: Docked zone

    /// The tiled windows cover `remaining` without gap or overlap
    private func assertFills(_ remaining: CGRect, with ids: [Int], file: StaticString = #filePath, line: UInt = #line) {
        let frames = ids.compactMap { placer.frames[$0] }
        XCTAssertEqual(frames.count, ids.count, "every window placed", file: file, line: line)
        for frame in frames {
            XCTAssertTrue(remaining.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) lies in \(remaining)", file: file, line: line)
        }
        XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height }, remaining.width * remaining.height, accuracy: 1,
                       "no gap, no overlap", file: file, line: line)
    }

    private func phone(_ id: Int = 3, x: Double = 300) -> Window { window(id, x: x, app: "Phone") }

    func testADockedWindowSitsAtItsEdgeAndTheTiledWindowsLeaveItsStripFree() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        XCTAssertEqual(placer.frames[3], CGRect(x: 700, y: 25, width: 300, height: 300), "flush right, own size, where it was vertically")
        assertFills(CGRect(x: 0, y: 25, width: 700, height: 600), with: [1, 2])
    }

    func testEveryEdgeKeepsItsStrip() async {
        let expected: [ScreenEdge: (phone: CGPoint, remaining: CGRect)] = [
            .left: (CGPoint(x: 0, y: 25), CGRect(x: 300, y: 25, width: 700, height: 600)),
            .right: (CGPoint(x: 700, y: 25), CGRect(x: 0, y: 25, width: 700, height: 600)),
            .top: (CGPoint(x: 300, y: 25), CGRect(x: 0, y: 325, width: 1000, height: 300)),
            .bottom: (CGPoint(x: 300, y: 325), CGRect(x: 0, y: 25, width: 1000, height: 300))
        ]
        for (edge, want) in expected {
            let manager = makeManager(docked: ["Phone": edge])
            await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
            XCTAssertEqual(placer.frames[3]?.origin, want.phone, "\(edge)")
            assertFills(want.remaining, with: [1, 2])
        }
    }

    func testTheStripIsTheWindowsSizePlusTheOuterGap() async {
        let manager = makeManager(docked: ["Phone": .right])
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 10)
        await run(manager, [window(1, x: 0, focus: true), phone()])
        XCTAssertEqual(placer.frames[3]?.maxX, 990, "inside the outer gap")
        XCTAssertEqual(placer.frames[1]?.maxX ?? 0, 680, accuracy: 1, "one outer gap between the tiled and the docked window")
    }

    func testTwoDockedWindowsKeepTwoStrips() async {
        let manager = makeManager(docked: ["Phone": .right, "Notes": .left])
        await run(manager, [window(1, x: 0, focus: true), phone(), window(4, x: 100, app: "Notes")])
        XCTAssertEqual(placer.frames[4]?.minX, 0)
        XCTAssertEqual(placer.frames[3]?.maxX, 1000)
        assertFills(CGRect(x: 300, y: 25, width: 400, height: 600), with: [1])
    }

    func testTheStripIsReleasedWhenTheDockedWindowCloses() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        assertFillsArea([1, 2])
    }

    func testADockedWindowDraggedAwayStaysAndReleasesItsStrip() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        manager.settleInterval = .zero
        await run(manager, [window(1, x: 0), window(2, x: 400), phone(x: 700).withFocus(true)])
        placer.frames[3] = CGRect(x: 200, y: 100, width: 300, height: 300)   // the user drags it there
        let writes = placer.calls.filter { $0[3] != nil }.count
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        await run(manager, [window(1, x: 0), window(2, x: 400), phone(x: 200).withFocus(true)])
        XCTAssertEqual(placer.frames[3], CGRect(x: 200, y: 100, width: 300, height: 300), "left where it was dropped")
        XCTAssertEqual(placer.calls.filter { $0[3] != nil }.count, writes, "not placed again")
        assertFillsArea([1, 2])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone(x: 200)])
        XCTAssertEqual(placer.frames[3]?.minX, 200, "not docked while it is elsewhere")
        XCTAssertNil(manager.dropPreview(of: 3, at: CGPoint(x: 300, y: 200), frame: CGRect(x: 200, y: 100, width: 300, height: 300)),
                     "no preview for a floating window away from its strip")

        // Dragged back into its strip: docked again
        await run(manager, [window(1, x: 0), window(2, x: 400), phone(x: 200).withFocus(true)])
        let back = CGRect(x: 640, y: 300, width: 300, height: 300)
        placer.frames[3] = CGRect(x: 200, y: 100, width: 300, height: 300)
        XCTAssertEqual(manager.managedWindow(at: CGPoint(x: 300, y: 200)), 3, "the floating window above a tiled one is the one dragged")
        XCTAssertEqual(manager.dropPreview(of: 3, at: CGPoint(x: 800, y: 400), frame: back)?.areas.first?.text, "Docks on the right of this display")
        placer.frames[3] = back
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], CGRect(x: 700, y: 300, width: 300, height: 300), "docked again where it was let go")
        assertFills(CGRect(x: 0, y: 25, width: 700, height: 600), with: [1, 2])
    }

    func testADockedWindowDraggedAlongItsEdgeStaysDocked() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        manager.settleInterval = .zero
        await run(manager, [window(1, x: 0), window(2, x: 400), phone(x: 700).withFocus(true)])
        placer.frames[3] = CGRect(x: 688, y: 200, width: 300, height: 300)   // moved down, a few points off the edge
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], CGRect(x: 700, y: 200, width: 300, height: 300), "flush at the edge again, where it was let go")
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone(x: 700)])
        assertFills(CGRect(x: 0, y: 25, width: 700, height: 600), with: [1, 2])
    }

    func testThePreviewOfADraggedDockedWindowSaysWhetherItStays() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        XCTAssertEqual(manager.managedWindow(at: CGPoint(x: 800, y: 100)), 3, "a drag on the docked window is followed")

        let along = manager.dropPreview(of: 3, at: CGPoint(x: 800, y: 300), frame: CGRect(x: 650, y: 200, width: 300, height: 300))
        XCTAssertEqual(along?.areas.map(\.frame), [CGRect(x: 700, y: 200, width: 300, height: 300)], "flush at the edge where it is")
        XCTAssertEqual(along?.areas.first?.text, "Stays docked on the right")

        let out = manager.dropPreview(of: 3, at: CGPoint(x: 500, y: 300), frame: CGRect(x: 400, y: 200, width: 300, height: 300))
        XCTAssertEqual(out?.areas.map(\.frame), [CGRect(x: 400, y: 200, width: 300, height: 300)])
        XCTAssertEqual(out?.areas.first?.text, "Leaves the reserved area")
    }

    func testAStickyDockedWindowDraggedToTheOtherDisplayStaysDockedThere() async {
        let left = CGRect(x: 0, y: 25, width: 1000, height: 600), right = CGRect(x: 1000, y: 25, width: 1000, height: 600)
        areas = [1: left, 2: right]
        let manager = makeManager(managed: [1, 2], docked: ["Phone": .right])
        manager.settleInterval = .zero
        let spaces = [space(1), space(2)]
        let sticky = { (x: Double, focus: Bool) in self.window(3, x: x, focus: focus, app: "Phone", sticky: true) }
        await run(manager, [window(1, x: 0), window(2, space: 2, x: 1200), sticky(300, false)], spaces: spaces)
        XCTAssertEqual(placer.frames[3]?.maxX, 1000, "docked on the left display")
        // Dragged onto the right display near its right edge; the snapshot still has the old frame
        await run(manager, [window(1, x: 0), window(2, space: 2, x: 1200), sticky(700, true)], spaces: spaces)
        placer.frames[3] = CGRect(x: 1690, y: 100, width: 300, height: 300)
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], CGRect(x: 1700, y: 100, width: 300, height: 300), "docked on the right display")
        XCTAssertEqual(placer.frames[1], left, "the left display gets its strip back")
    }

    func testThePreviewOnAnotherDisplaySaysWhereTheWindowDocks() async {
        areas = [1: CGRect(x: 0, y: 25, width: 1000, height: 600), 2: CGRect(x: 1000, y: 25, width: 1000, height: 600)]
        let manager = makeManager(managed: [1, 2], docked: ["Phone": .right])
        let spaces = [space(1), space(2)]
        await run(manager, [window(1, x: 0), window(2, space: 2, x: 1200), window(3, x: 300, app: "Phone", sticky: true)], spaces: spaces)

        let nearEdge = manager.dropPreview(of: 3, at: CGPoint(x: 1800, y: 200), frame: CGRect(x: 1650, y: 100, width: 300, height: 300))
        XCTAssertEqual(nearEdge?.areas.first?.text, "Docks on the right of this display")
        XCTAssertEqual(nearEdge?.areas.map(\.frame), [CGRect(x: 1700, y: 100, width: 300, height: 300)])

        let middle = manager.dropPreview(of: 3, at: CGPoint(x: 1200, y: 200), frame: CGRect(x: 1050, y: 100, width: 300, height: 300))
        XCTAssertEqual(middle?.areas.first?.text, "Leaves the reserved area", "the other display's left side, next to the old zone")
    }

    func testADockedWindowMovedWithoutADragGoesBackToItsEdge() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        manager.settleInterval = .zero
        placer.frames[3] = CGRect(x: 0, y: 25, width: 500, height: 600)   // "Fill & Arrange" of macOS put it on the left half
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone(x: 0)])
        XCTAssertEqual(placer.frames[3], CGRect(x: 700, y: 25, width: 300, height: 300), "back at its edge with its docked size")
        assertFills(CGRect(x: 0, y: 25, width: 700, height: 600), with: [1, 2])
    }

    func testADockedWindowIsPlacedOnceAndNotMovedByLaterPasses() async {
        let manager = makeManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), phone()])
        await run(manager, [window(1, x: 0), phone(), window(2, x: 400, focus: true)])
        await run(manager, [window(1, x: 0, focus: true), phone(x: 700)])
        XCTAssertEqual(placer.calls.filter { $0[3] != nil }.count, 1, "the docked window is placed when it opens only")
        assertFills(CGRect(x: 0, y: 25, width: 700, height: 600), with: [1])
    }

    func testAlwaysKeepsTheStripWithoutADockedWindow() async {
        let manager = makeManager(docked: ["Phone": .right])
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0, dockZone: .always, dockSize: 340, dockEdges: [.right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        assertFills(CGRect(x: 0, y: 25, width: 660, height: 600), with: [1, 2])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        assertFills(CGRect(x: 0, y: 25, width: 660, height: 600), with: [1, 2])
        XCTAssertEqual(placer.frames[3]?.maxX, 1000)
    }

    func testOffAndStackedIgnoreTheDockedZone() async {
        let off = makeManager(managed: [], docked: ["Phone": .right])
        await run(off, [window(1, x: 0, focus: true), phone()])
        XCTAssertNil(placer.frames[3], "off: the window is not moved")

        let stacked = makeManager(docked: ["Phone": .right])
        stacked.mode = { _ in .stacked }
        stacked.settings = LayoutSettings(innerGap: 0, outerGap: 0, stackBar: .off)
        await run(stacked, [window(1, x: 0, focus: true), phone()])
        XCTAssertNil(placer.frames[3], "stacked: the window is not moved")
        XCTAssertEqual(placer.frames[1], area, "stacked: no strip")
    }

    // MARK: Tabs

    private func finder(_ id: Int, frame: CGRect, focus: Bool = false, shown: Bool = true) -> Window {
        Window(id: id, pid: 7, app: "Finder", title: "", space: 1,
               frame: Window.WindowFrame(x: frame.minX, y: frame.minY, w: frame.width, h: frame.height),
               hasFocus: focus, state: shown ? .shown : .minimized, isSticky: false)
    }

    func testSelectingAnotherTabKeepsThePlaceAndTheDraggedRatio() async throws {
        let manager = makeManager()
        let shown = finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300))
        await run(manager, [window(1, x: 0, focus: true), shown, window(3, x: 800)])
        // The user dragged a divider: window 1 is narrower than half
        XCTAssertTrue(try manager.resize(1, edge: .east, by: -200))
        await manager.waitUntilIdle()
        let before = [1: placer.frames[1]!, 3: placer.frames[3]!]
        let place = placer.frames[2]!
        let writes = placer.writes

        // Window 2 is a Finder tab; selecting another tab shows window 9 at the same frame and hides 2
        await run(manager, [window(1, x: 0), window(3, x: 800), finder(2, frame: place, shown: false),
                            finder(9, frame: place, focus: true)])
        XCTAssertEqual(placer.frames[1], before[1], "nothing else changes")
        XCTAssertEqual(placer.frames[3], before[3])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 3, 9], "the tab took the place of window 2")
        XCTAssertEqual(placer.writes, writes, "the tab already has the frame of the place, nothing is written")
    }

    /// Seen in Finder on 27.0.1 (2026-10-24): `open ~` lists the new tab with the window's frame while the tab it hides
    /// is still listed as shown for half a second
    func testANewTabTakesThePlaceWhileTheTabItHidesIsStillListed() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300)),
                            window(3, x: 800)])
        let arranged = placer.frames
        let place = placer.frames[2]!

        await run(manager, [window(1, x: 0), finder(2, frame: place), window(3, x: 800), finder(9, frame: place, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 3, 9], "the new tab took the place, nothing is split")
        await run(manager, [window(1, x: 0), window(3, x: 800), finder(9, frame: place, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 3, 9], "the hidden tab leaving changes nothing")
        XCTAssertEqual(placer.frames[1], arranged[1], "nothing else moved")
        XCTAssertEqual(placer.frames[3], arranged[3])
    }

    func testClosingTheShownTabLeavesTheNextTabInThePlace() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300))])
        let place = placer.frames[2]!
        await run(manager, [window(1, x: 0), finder(9, frame: place, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 9])
        XCTAssertEqual(manager.expectedFrames(ofSpace: 1)[9], place, "the remaining tab has the place, nothing moves")
    }

    func testTheNextTabAppearingAPassAfterTheClosedOneLeftTakesThePlace() async {
        let manager = makeManager()
        manager.frontmostApp = { 7 }
        await run(manager, [window(1, x: 0, focus: true), finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300)),
                            window(3, x: 800)])
        let arranged = placer.frames
        let place = placer.frames[2]!
        // The shown tab closed; the next tab is not on screen yet
        await run(manager, [window(1, x: 0), window(3, x: 800)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 2, 3], "the closed tab keeps its place")
        await run(manager, [window(1, x: 0), window(3, x: 800), finder(9, frame: place, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 3, 9], "the next tab took the place")
        XCTAssertEqual(placer.frames[1], arranged[1], "nothing else moved")
        XCTAssertEqual(placer.frames[3], arranged[3])
    }

    func testAClosedWindowOfTheAppInFrontLeavesAfterTheGrace() async throws {
        let manager = makeManager()
        manager.vanishGrace = .milliseconds(20)
        manager.frontmostApp = { 7 }
        await run(manager, [window(1, x: 0, focus: true), finder(2, frame: CGRect(x: 500, y: 25, width: 300, height: 300))])
        let remaining = SpaceSnapshot(spaces: [space(1), space(2, visible: false)], windows: [window(1, x: 0, focus: true)])
        manager.requestSnapshot = { manager.handle(remaining) }
        await run(manager, remaining.windows)
        try await Task.sleep(for: .milliseconds(100))
        await manager.waitUntilIdle()
        assertFillsArea([1])
    }

    /// In Console a read left out two windows still on screen for seven seconds, after the store's
    /// grace; the others were stretched over them until the space was shown again
    func testAWindowMissingFromTheListButStillOnScreenKeepsItsPlace() async {
        let manager = makeManager()
        var onScreen: Set<Int> = [2]
        manager.isOnScreen = { onScreen.contains($0) }
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 800)])
        let arranged = placer.frames
        await run(manager, [window(1, x: 0, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 2], "the window on screen keeps its place")
        XCTAssertEqual(placer.frames[1], arranged[1], "nothing moved")
        onScreen = []
        await run(manager, [window(1, x: 0, focus: true)])
        assertFillsArea([1])
    }

    func testAClosedWindowOfAnAppInTheBackLeavesAtOnce() async {
        let manager = makeManager()
        manager.frontmostApp = { 1 }
        await run(manager, [window(1, x: 0, focus: true), finder(2, frame: CGRect(x: 500, y: 25, width: 300, height: 300))])
        await run(manager, [window(1, x: 0, focus: true)])
        assertFillsArea([1])
    }

    /// In Console a tab opened in a window taken out of the layout joined it, and so did the
    /// floated tab when it was selected again
    func testTheTabsOfAWindowTakenOutFloatToo() async {
        let manager = makeManager()
        let floated = finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300), focus: true)
        await run(manager, [window(1, x: 0), floated])
        floating.setFloats(true, for: floated)
        await run(manager, [window(1, x: 0), floated])
        let place = placer.frames[2] ?? floated.cgFrame

        // A new tab is listed over it, the tab it hides is still listed for a moment
        await run(manager, [window(1, x: 0), finder(2, frame: place), finder(9, frame: place, focus: true)])
        XCTAssertEqual(arranged(manager), [1], "the new tab floats like its window")
        await run(manager, [window(1, x: 0), finder(9, frame: place, focus: true)])
        XCTAssertEqual(arranged(manager), [1], "the hidden tab leaving changes nothing")

        // Selecting the first tab again shows window 2 where 9 was
        await run(manager, [window(1, x: 0), finder(2, frame: place, focus: true)])
        XCTAssertEqual(arranged(manager), [1], "the tab selected again floats")
        assertFillsArea([1])
    }

    func testASecondWindowOfTheSameAppElsewhereIsStillInserted() async {
        let manager = makeManager()
        let first = finder(2, frame: CGRect(x: 400, y: 25, width: 300, height: 300))
        await run(manager, [window(1, x: 0, focus: true), first])
        await run(manager, [window(1, x: 0), first, finder(9, frame: CGRect(x: 450, y: 60, width: 300, height: 300), focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.sorted(), [1, 2, 9], "a new window, not a tab")
        assertFillsArea([1, 2, 9])
    }

    // MARK: Floating windows for the bar

    /// Which windows a space has is the snapshot's answer (sheets and panels never reach it); the layout only says
    /// which of them it arranges
    func testEveryWindowOfTheSnapshotTheLayoutDoesNotArrangeFloats() async {
        let manager = makeManager(floatingApps: ["Float"])
        subroles = [4: "AXDialog"]
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 300, app: "Float"), window(4, x: 500)])
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1])
        XCTAssertEqual(manager.windowLists[1]?.floating, [2, 4])
    }

    /// Before Accessibility answers (not granted yet, an app slow to answer) the shown space still lists its windows
    func testANewWindowIsListedAtOnceAndUndecidedUntilTheLayoutPlacedIt() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true)])
        listed = [1, 3]
        manager.handle(SpaceSnapshot(spaces: [space(1), space(2, visible: false)], windows: [window(1, x: 0), window(3, x: 500, focus: true)]))
        XCTAssertEqual(manager.windowLists[1]?.ids, [1, 3], "listed before the pass")
        XCTAssertEqual(manager.windowLists[1]?.floating, [], "neither floating nor arranged yet: the control bar waits")
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1, 3])
    }

    func testAWindowOnAllSpacesIsListedAsFloatingOnTheSpaceItIsShownOn() async {
        let manager = makeManager()
        // System Settings with `all_spaces = true`: never arranged, so it floats
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 300, app: "System Settings", sticky: true)])
        XCTAssertEqual(manager.windowLists[1]?.others, [2])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs, [1], "not arranged")
    }

    func testAWindowOfAnAppThatRefusesAccessibilityFloatsAndIsNotAskedOnEveryPass() async {
        let manager = makeManager()
        var checks = 0
        manager.refusesAccessibility = { pid in
            checks += 1
            return pid == 7
        }
        subroles[2] = ""
        let refusing = Window(id: 2, pid: 7, app: "Ledger Pro", title: "", space: 1,
                              frame: Window.WindowFrame(x: 400, y: 25, w: 300, h: 300),
                              hasFocus: false, state: .shown, isSticky: false)
        await run(manager, [window(1, x: 0, focus: true), refusing])
        XCTAssertEqual(manager.windowLists[1]?.others, [2], "listed, not left out")
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs, [1], "not arranged")
        XCTAssertEqual(manager.refusingApps, [7])
        await run(manager, [window(1, x: 10, focus: true), refusing])
        XCTAssertEqual(checks, 1, "asked again only after the recheck interval")
    }

    func testARefusalWhileTilingBudMayControlSomeAppsOnlyNamesThatReason() async {
        let manager = makeManager()
        var limited = false
        manager.controlLimitedToSomeApps = { limited }
        manager.refusesAccessibility = { $0 == 7 }
        subroles[2] = ""
        let notChosen = Window(id: 2, pid: 7, app: "Safari", title: "", space: 1,
                               frame: Window.WindowFrame(x: 400, y: 25, w: 300, h: 300),
                               hasFocus: false, state: .shown, isSticky: false)
        await run(manager, [window(1, x: 0, focus: true), notChosen])
        XCTAssertEqual(manager.refusal(of: 7), .refuses)
        XCTAssertEqual(manager.refusal(of: 7)?.logText, "the app refuses Accessibility")
        limited = true
        XCTAssertEqual(manager.refusal(of: 7), .notAllowed)
        XCTAssertEqual(manager.refusal(of: 7)?.logText, "TilingBud may not control this app")
        XCTAssertNil(manager.refusal(of: 1), "an app that answers has no refusal")
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs, [1], "its window stays unarranged")
    }

    func testTheAppsPageListsEachRefusingAppOnceByNameWithItsReason() async {
        let manager = makeManager()
        var limited = false
        manager.controlLimitedToSomeApps = { limited }
        manager.refusesAccessibility = { $0 == 7 || $0 == 8 }
        subroles[2] = ""
        subroles[3] = ""
        subroles[4] = ""
        func refusing(_ id: Int, pid: Int, app: String) -> Window {
            Window(id: id, pid: pid, app: app, title: "", space: 1, frame: Window.WindowFrame(x: 400, y: 25, w: 300, h: 300),
                   hasFocus: false, state: .shown, isSticky: false)
        }
        let windows = [window(1, x: 0, focus: true), refusing(2, pid: 8, app: "Safari"),
                       refusing(3, pid: 7, app: "Ledger Pro"), refusing(4, pid: 7, app: "Ledger Pro")]
        XCTAssertEqual(manager.refusingAppList(in: windows), [], "nothing before the check")
        await run(manager, windows)

        XCTAssertEqual(manager.refusingAppList(in: windows), [RefusingApp(pid: 7, name: "Ledger Pro", refusal: .refuses),
                                                              RefusingApp(pid: 8, name: "Safari", refusal: .refuses)])
        limited = true
        XCTAssertEqual(manager.refusingAppList(in: windows).map(\.refusal), [.notAllowed, .notAllowed])
        XCTAssertEqual(manager.refusingAppList(in: windows.filter { $0.pid != 8 }).map(\.name), ["Ledger Pro"],
                       "an app without a window now is left out")
    }

    func testTheRefusalReasonOnTheAppsPage() {
        XCTAssertEqual(String(localized: AccessibilityRefusal.notAllowed.text), "TilingBud may not control this app")
        XCTAssertEqual(String(localized: AccessibilityRefusal.refuses.text),
                       "It does not answer Accessibility, so TilingBud cannot arrange its windows. Restarting the app usually helps.")
    }

    // MARK: The window list of each space

    func testTheListKeepsItsOrderWhenTheStackingOrderChanges() async {
        let manager = makeManager(floatingApps: ["Float"])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 300, app: "Float"), window(3, x: 600, app: "Float")])
        XCTAssertEqual(manager.windowLists[1]?.ids, [1, 2, 3], "the arranged window, then the floating ones")
        // Front to back the other way round: a click raised window 3
        await run(manager, [window(3, x: 600, focus: true, app: "Float"), window(2, x: 300, app: "Float"), window(1, x: 0)])
        XCTAssertEqual(manager.windowLists[1]?.ids, [1, 2, 3])
    }

    func testANewWindowComesAfterTheWindowsTheSpaceHad() async {
        let manager = makeManager(floatingApps: ["Float"])
        await run(manager, [window(1, x: 0, focus: true), window(5, x: 300, app: "Float")])
        await run(manager, [window(1, x: 0, focus: true), window(5, x: 300, app: "Float"), window(4, x: 600, app: "Float")])
        XCTAssertEqual(manager.windowLists[1]?.others, [5, 4], "by arrival, not by window ID")
    }

    func testAHiddenSpaceListsAllItsWindowsAndAMinimizedOneStaysListed() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 300, minimized: true),
                            window(7, space: 2), window(6, space: 2)])
        XCTAssertEqual(manager.windowLists[1]?.ids, [1, 2], "the minimized window is listed after the arranged one")
        XCTAssertEqual(manager.windowLists[2]?.ids, [6, 7], "a space not shown lists its windows by arrival")
        XCTAssertEqual(manager.windowLists[2]?.arranged, [], "nothing arranged there yet")
    }

    func testAWindowOnAHiddenSpaceIsLeftOutUntilTheSpaceIsShown() async {
        let manager = makeManager(managed: [1, 2])
        let hidden = window(7, space: 2)
        await run(manager, [window(1, focus: true), hidden])
        XCTAssertEqual(manager.leftOut(hidden, current: standard), .spaceHidden)
        XCTAssertNil(manager.leftOut(window(1, focus: true), current: standard), "an arranged window is not left out")
    }

    func testAWindowDescribedAsADialogWhenItAppearedStaysLeftOutWithThatReason() async {
        let manager = makeManager()
        subroles[3] = "AXDialog"                        // the main window of a Java app while its dialog is open
        await run(manager, [window(1, x: 0, focus: true), window(3, x: 500)])
        subroles[3] = nil                               // later it describes itself as a standard window
        await run(manager, [window(1, x: 0, focus: true), window(3, x: 500)])
        XCTAssertEqual(manager.leftOut(window(3, x: 500), current: standard),
                       .describedAsFloatingWhenItAppeared(subrole: "AXDialog"))
    }

    private var standard: WindowAttributes {
        WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
    }

    func testNoFloatingWindowListsNothing() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        XCTAssertEqual(manager.windowLists[1]?.others, [])
        XCTAssertEqual(manager.windowLists[1]?.arranged, [1, 2])
    }

    // MARK: Commands

    func testSwapExchangesPlacesWithTheNeighborInThatDirection() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        XCTAssertTrue(try manager.swap(1, toward: .east))
        await manager.waitUntilIdle()
        XCTAssertGreaterThan(placer.frames[1]?.minX ?? 0, placer.frames[2]?.minX ?? 0, "window 1 is on the right now")
        XCTAssertFalse(try manager.swap(1, toward: .east), "nothing further east")
    }

    func testWarpMovesAWindowIntoItsNeighborsArea() async throws {
        let manager = makeManager()
        // 1 and 3 share the left half (3 preselected below 1), 2 has the right half
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        XCTAssertTrue(try manager.preselect(1, side: .south))
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600), window(3, x: 700)])
        XCTAssertTrue(try manager.warp(1, toward: .east))
        await manager.waitUntilIdle()
        XCTAssertGreaterThanOrEqual(placer.frames[1]?.minX ?? 0, area.midX - 1, "window 1 is in the right half")
        assertFillsArea([1, 2, 3])
    }

    func testResizeMovesTheEdgeByTheGivenPoints() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        let before = try XCTUnwrap(placer.frames[1]?.width)
        XCTAssertTrue(try manager.resize(1, edge: .east, by: 50))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width ?? 0, before + 50, accuracy: 1)
        assertFillsArea([1, 2])
    }

    func testRotateAndMirrorChangeTheArrangement() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        try manager.rotate(spaceID: 1, degrees: 90)
        await manager.waitUntilIdle()
        XCTAssertLessThan(placer.frames[1]?.minY ?? .infinity, placer.frames[2]?.minY ?? 0, "the former left window is on top")
        XCTAssertEqual(placer.frames[1]?.minX, placer.frames[2]?.minX)
        try manager.mirror(spaceID: 1, axis: .vertical)
        await manager.waitUntilIdle()
        XCTAssertGreaterThan(placer.frames[1]?.minY ?? 0, placer.frames[2]?.minY ?? 0, "mirrored top and bottom")
    }

    func testThePreselectedWindowIsSplitOnItsSideByTheNextWindow() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        XCTAssertTrue(try manager.preselect(1, side: .south))
        XCTAssertEqual(manager.preselections, [1: .south])
        await run(manager, [window(1, x: 0), window(2, x: 600), window(3, x: 0, focus: true)])
        let upper = try XCTUnwrap(placer.frames[1]), lower = try XCTUnwrap(placer.frames[3])
        XCTAssertEqual(upper.minX, lower.minX, "same column")
        XCTAssertGreaterThan(lower.minY, upper.minY, "the new window is below the marked one")
        XCTAssertEqual(manager.preselections, [:], "used up")

        XCTAssertTrue(try manager.preselect(2, side: .north))
        XCTAssertFalse(try manager.preselect(2, side: .north), "the same side again clears it")
        XCTAssertEqual(manager.preselections, [:])
    }

    func testZoomCoversTheSpaceAndGoesBackWithoutChangingTheTree() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)])
        let tree = manager.tree(ofSpace: 1)
        let before = try XCTUnwrap(placer.frames[1])
        XCTAssertTrue(try manager.toggleZoom(1, fullscreen: true))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], area, "the whole usable area")
        XCTAssertEqual(manager.zoomedWindows, [1])
        XCTAssertEqual(manager.tree(ofSpace: 1), tree, "the tree stays")

        // A new window joins the layout, the zoom stays
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800), window(4, x: 800, focus: true)])
        XCTAssertEqual(placer.frames[1], area)
        XCTAssertTrue(manager.tree(ofSpace: 1)?.contains(4) ?? false)

        XCTAssertFalse(try manager.toggleZoom(1, fullscreen: true), "the same command ends it")
        await manager.waitUntilIdle()
        XCTAssertNotEqual(placer.frames[1], area)
        XCTAssertEqual(placer.frames[1]?.minX, before.minX)
        XCTAssertEqual(manager.zoomedWindows, [])
    }

    func testClosingOrMovingTheZoomedWindowEndsTheZoom() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 600)])
        try manager.toggleZoom(1, fullscreen: true)
        await run(manager, [window(1, space: 2, x: 0), window(2, x: 600, focus: true)])
        XCTAssertEqual(manager.zoomedWindows, [], "moved to another space")
        XCTAssertEqual(placer.frames[2], area, "the other window takes the area")
    }

    func testZoomToTheParentCoversTheSplitAroundTheWindow() async throws {
        let manager = makeManager()
        // 1 left, 2 right; 3 splits 1, the neighbor of 2, so 1 and 3 share the left half
        await run(manager, [window(1, x: 0), window(2, x: 600, focus: true)])
        await run(manager, [window(1, x: 0), window(2, x: 600), window(3, x: 0, focus: true)])
        let first = try XCTUnwrap(placer.frames[1]), third = try XCTUnwrap(placer.frames[3])
        try manager.toggleZoom(3, fullscreen: false)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], first.union(third), "the left half that 1 and 3 share")
    }

    func testToggleSplitTurnsSideBySideIntoOnTop() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        let width = try XCTUnwrap(placer.frames[1]?.width)
        try manager.toggleSplit(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, placer.frames[2]?.minX, "on top of each other")
        XCTAssertEqual((placer.frames[1]?.height ?? 0) / area.height, width / area.width, accuracy: 0.01, "same ratio")
    }

    func testAStackedWindowSharesTheCellOfItsTarget() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        let cellOfOne = try XCTUnwrap(placer.frames[1])
        try manager.stack(3, onto: 1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], placer.frames[1], "one frame for the stack")
        XCTAssertNotEqual(placer.frames[1], cellOfOne, "two cells share the space now")
        assertFillsArea([1, 2])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.count, 2, "the stack is one cell")
        XCTAssertTrue(manager.manages(window(1)), "a window behind in the stack is still arranged")
        XCTAssertEqual(try manager.stackNeighbor(of: 3, forward: true), 1)
        XCTAssertEqual(try manager.stackNeighbor(of: 1, forward: true), 3, "wraps around")
        XCTAssertEqual(try manager.stackNeighbor(of: 2, forward: true), 2, "a window alone in its cell")
    }

    func testAWindowLeavesItsStackForACellOfItsOwn() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 600, focus: true)])
        XCTAssertTrue(try manager.stack(2, toward: .west))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2], placer.frames[1])
        XCTAssertFalse(try manager.unstack(1) == false, "the window behind can leave too")
        await manager.waitUntilIdle()
        assertFillsArea([1, 2])
        XCTAssertFalse(try manager.unstack(1), "not in a stack any more")
    }

    func testClosingTheFirstWindowOfAStackKeepsTheOthersInTheCell() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        try manager.stack(3, onto: 1)
        await manager.waitUntilIdle()
        let cell = try XCTUnwrap(placer.frames[3])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        XCTAssertEqual(placer.frames[1], cell, "window 1 keeps the cell")
        assertFillsArea([1, 2])
    }

    func testSwappedSpacesKeepTheModeChosenByCommandWhenTheFileSwapsTheirSavedModes() async throws {
        let manager = makeManager(managed: [1, 2])
        var saved: [Int: LayoutMode] = [1: .bsp, 2: .off]
        manager.mode = { saved[$0.id] ?? .off }
        let spaces = [space(1), space(2, visible: false)].map { space -> Space in
            var identified = space
            identified.stableID = "uuid-\(space.id)"
            return identified
        }
        await run(manager, [window(1, x: 0), window(2, x: 600)], spaces: spaces)
        manager.setMode(.main, of: spaces[0])
        await run(manager, [window(1, x: 0), window(2, x: 600)], spaces: spaces)
        await manager.exchangeArrangements(of: spaces[0], spaces[1]) {}
        saved = [1: .off, 2: .bsp]
        await run(manager, [window(1, space: 2, x: 0), window(2, space: 2, x: 600)], spaces: spaces)
        XCTAssertEqual(manager.mode(of: spaces[1]), .main, "the mode chosen by command went along with the windows")
        XCTAssertEqual(manager.mode(of: spaces[0]), .off)
    }

    func testSwappedSpacesKeepTheirArrangementWithTheirWindows() async throws {
        let manager = makeManager(managed: [1, 2])
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        try manager.setRatio(of: 1) { _ in 0.7 }
        let arranged = try XCTUnwrap(manager.tree(ofSpace: 1))
        var paused = false
        await manager.exchangeArrangements(of: space(1), space(2, visible: false)) { paused = manager.isPaused }
        XCTAssertTrue(paused, "nothing is placed while the windows move")
        XCTAssertEqual(manager.tree(ofSpace: 2), arranged, "space 2 has the arrangement of the windows that came")
        XCTAssertNil(manager.tree(ofSpace: 1))
    }

    func testASpaceWithANewIDKeepsItsTreeByItsStableIdentifier() async throws {
        let manager = makeManager(managed: [1, 7])
        var before = space(1)
        before.stableID = "uuid-mail"
        await run(manager, [window(1, x: 0), window(2, x: 600)], spaces: [before])
        try manager.setRatio(of: 1) { _ in 0.7 }
        await manager.waitUntilIdle()
        let arranged = try XCTUnwrap(manager.tree(ofSpace: 1))

        var after = space(7)
        after.stableID = "uuid-mail"
        await run(manager, [window(1, space: 7, x: 0), window(2, space: 7, x: 600)], spaces: [after])
        XCTAssertEqual(manager.tree(ofSpace: 7), arranged, "the 70/30 split stays with the space")
        XCTAssertNil(manager.tree(ofSpace: 1))
    }

    // MARK: Saved layouts

    /// Mail on the left 60 %, Calendar top right, Notes bottom right
    private let mailPlan = LayoutPlan(mode: .bsp, tree: .split(
        axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
        second: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Calendar")), second: .place(PlaceMatch(app: "Notes")))))

    func testASavedLayoutPutsEachWindowIntoItsPlace() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail on the left 60 %")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300), "Calendar top right")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300), "Notes bottom right")
    }

    func testAPlaceWithoutItsWindowTakesNoAreaUntilTheWindowOpens() async throws {
        let manager = makeManager()
        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar")])
        await manager.apply(mailPlan, to: space(1))
        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar")])
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 600), "Calendar fills the right, no empty area for Notes")
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).map(\.app), ["Notes"])
        XCTAssertEqual(arranged(manager), [2, 3], "a free place is no window")
        XCTAssertTrue(manager.keepsForPlace(window(4, x: 100, app: "Notes")), "a rule leaves it here")
        XCTAssertTrue(manager.keepsForPlace(window(2, x: 0, app: "Mail")), "it took its place")
        XCTAssertFalse(manager.keepsForPlace(window(5, x: 100, app: "Safari")))

        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar"), window(4, x: 100, focus: true, app: "Notes")])
        XCTAssertEqual(placer.frames[4], CGRect(x: 600, y: 325, width: 400, height: 300), "Notes takes its place")
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// A Finder place waits for "Projects"; the Finder window opened for it showed "Recents" and joined in the middle
    func testAWindowOpenedForAPlaceTakesItWhateverItsTitle() async throws {
        let finderPlan = LayoutPlan(mode: .bsp, tree: .split(
            axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
            second: .place(PlaceMatch(app: "Finder", title: "^Projects$"))))
        let manager = makeManager()
        await run(manager, [window(2, x: 0, app: "Mail")])
        await manager.apply(finderPlan, to: space(1))
        await run(manager, [window(2, x: 0, app: "Mail")])
        manager.opening(manager.freePlaces(ofSpace: 1), on: 1)
        await run(manager, [window(2, x: 0, app: "Mail"), window(5, x: 300, focus: true, app: "Finder")])
        XCTAssertEqual(placer.frames[5], CGRect(x: 600, y: 25, width: 400, height: 600), "Finder takes the right 40 %")
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// A Finder place with a folder: Finder opens it in a window of its own beside the empty one the opener made, which is
    /// then closed; the folder's window takes the empty one's place, not the spot it joined at
    func testTheWindowAnAppOpensItsDocumentInTakesThePlaceOfTheEmptyOne() async throws {
        let finderPlan = LayoutPlan(mode: .bsp, tree: .split(
            axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
            second: .place(PlaceMatch(app: "Finder", file: "~/Projects"))))
        let manager = makeManager()
        await run(manager, [window(2, x: 0, app: "Mail")])
        await manager.apply(finderPlan, to: space(1))
        await run(manager, [window(2, x: 0, app: "Mail")])
        manager.opening(manager.freePlaces(ofSpace: 1), on: 1)
        await run(manager, [window(2, x: 0, app: "Mail"), window(5, x: 300, focus: true, app: "Finder")])
        await run(manager, [window(2, x: 0, app: "Mail"), window(5, x: 600, app: "Finder"),
                            window(6, x: 300, focus: true, app: "Finder")])
        manager.handOver(5, to: 6)
        await run(manager, [window(2, x: 0, app: "Mail"), window(6, x: 300, focus: true, app: "Finder")])
        XCTAssertEqual(placer.frames[6], CGRect(x: 600, y: 25, width: 400, height: 600), "the folder takes the right 40 %")
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail keeps the left 60 %")
    }

    /// Contacts placed by the saved layout, hidden with Cmd-H and shown again: it takes its place again
    func testAWindowThatLeavesItsPlaceTakesItAgainWhenItComesBack() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)

        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail")])
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).map(\.app), ["Calendar"], "its place waits for it")

        await run(manager, windows)
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300), "Calendar top right again")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300))
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// macOS hid both Code windows, which shared a split, for 6 s; back, one took its place and
    /// the other joined as a new window, so the arrangement changed
    func testTwoWindowsThatShareASplitTakeTheirPlacesAgainWhenBothComeBack() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)

        await run(manager, [window(2, x: 400, app: "Mail")])
        XCTAssertEqual(Set(manager.freePlaces(ofSpace: 1).map(\.app)), ["Calendar", "Notes"], "both places wait")

        await run(manager, windows)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail keeps the left 60 %")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300), "Calendar top right again")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300), "Notes bottom right again")
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// During a sleep macOS listed none of the four windows of "Coding"; back, only the
    /// first took its place and the others joined as new windows, iTerm on the right half instead of the second quarter
    func testEveryWindowOfASavedLayoutTakesItsPlaceAgainAfterAllLeftAtOnce() async throws {
        let manager = makeManager()
        let quarters = LayoutPlan(mode: .bsp, tree: .split(
            axis: .horizontal, ratio: 0.5,
            first: .split(axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Safari")), second: .place(PlaceMatch(app: "iTerm"))),
            second: .split(axis: .horizontal, ratio: 0.5, first: .place(PlaceMatch(app: "Chrome")), second: .place(PlaceMatch(app: "Code")))))
        let windows = [window(1, x: 0, app: "Safari"), window(2, x: 250, app: "iTerm"),
                       window(3, x: 500, app: "Chrome"), window(4, x: 750, app: "Code")]
        await run(manager, windows)
        await manager.apply(quarters, to: space(1))
        await run(manager, windows)

        await run(manager, [])
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).count, 4, "every place waits")

        await run(manager, windows)
        for (id, x) in [1: 0, 2: 250, 3: 500, 4: 750] {
            XCTAssertEqual(placer.frames[id], CGRect(x: x, y: 25, width: 250, height: 600), "window \(id) in its quarter")
        }
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// Windows that leave one after the other wait beside the windows still there at that moment; coming back in
    /// another order, each still goes where the saved layout has it
    func testWindowsThatLeftOneByOneComeBackToTheirPlacesInAnyOrder() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)

        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail")])
        await run(manager, [window(1, x: 0, app: "Notes")])
        await run(manager, [window(1, x: 0, app: "Notes"), window(3, x: 800, app: "Calendar")])
        await run(manager, windows)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail on the left 60 %")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300), "Calendar top right")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300), "Notes bottom right")
    }

    /// A saved layout with auto-balance on: Contacts hidden and shown again leaves every saved ratio as it was
    func testASavedLayoutKeepsItsRatiosWhileAWindowLeavesAndComesBackWithAutoBalance() async throws {
        let manager = makeManager()
        manager.settings.autoBalance = true
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)

        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail")])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail keeps its 60 %")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 25, width: 400, height: 600))

        await run(manager, windows)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600))
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300))
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300))
    }

    /// A saved layout applied to an empty space: each window that opens goes where the layout has it
    func testWindowsOfAnEmptySpaceTakeTheirPlacesInTheOrderTheyOpen() async throws {
        let manager = makeManager()
        await run(manager, [])
        await manager.apply(mailPlan, to: space(1))
        await run(manager, [window(1, x: 0, app: "Notes")])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 25, width: 1000, height: 600), "alone, it has the space")
        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 0, app: "Mail")])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail on the left")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 25, width: 400, height: 600))
        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 0, app: "Mail"), window(3, x: 0, app: "Calendar")])
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 300), "Calendar above Notes")
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300))
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
    }

    /// Mail on the left 60 %, Chrome on the right as a parking place
    private let parkingPlan = LayoutPlan(mode: .bsp, tree: .split(
        axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")), second: .place(PlaceMatch(app: "Chrome", park: true))))

    func testASecondWindowTakesTheParkingPlaceAndTheFirstGoesToTheDock() async throws {
        let manager = makeManager()
        var minimized: [Int] = []
        manager.minimize = { minimized.append($0) }
        let mail = window(1, x: 0, app: "Mail"), first = window(2, x: 600, app: "Chrome")
        await run(manager, [mail, first])
        await manager.apply(parkingPlan, to: space(1))
        await run(manager, [mail, first])

        await run(manager, [mail, first, window(3, x: 100, focus: true, app: "Chrome")])
        XCTAssertEqual(minimized, [2], "the first Chrome window goes to the Dock")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 600), "the second has its place")
        XCTAssertEqual(arranged(manager), [1, 3], "the window on its way to the Dock is not arranged")

        await run(manager, [mail, window(2, x: 600, minimized: true, app: "Chrome"), window(3, x: 600, app: "Chrome")])
        await run(manager, [mail, window(2, x: 300, focus: true, app: "Chrome"), window(3, x: 600, app: "Chrome")])
        XCTAssertEqual(minimized, [2, 3], "back from the Dock, the first parks the second")
        XCTAssertEqual(placer.frames[2], CGRect(x: 600, y: 25, width: 400, height: 600))
        XCTAssertEqual(arranged(manager), [1, 2])
    }

    func testWithoutParkingASecondWindowJoinsTheLayout() async throws {
        let manager = makeManager()
        var minimized: [Int] = []
        manager.minimize = { minimized.append($0) }
        let mail = window(1, x: 0, app: "Mail"), notes = window(2, x: 600, app: "Notes")
        await run(manager, [mail, notes])
        await manager.apply(LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.6, first: .place(PlaceMatch(app: "Mail")),
                                                               second: .place(PlaceMatch(app: "Notes")))), to: space(1))
        await run(manager, [mail, notes])
        await run(manager, [mail, notes, window(3, x: 100, focus: true, app: "Notes")])
        XCTAssertEqual(minimized, [])
        assertFillsArea([1, 2, 3])

        await run(manager, [mail, window(2, x: 600, minimized: true, app: "Notes"), window(3, x: 100, app: "Notes")])
        XCTAssertEqual(minimized, [])
        assertFillsArea([1, 3])
    }

    func testAParkingPlaceIsKeptWhenTheArrangementIsSaved() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Mail"), window(2, x: 600, app: "Chrome")]
        await run(manager, windows)
        await manager.apply(parkingPlan, to: space(1))
        await run(manager, windows)
        XCTAssertEqual(manager.plan(ofSpace: space(1))?.orderedPlaces.map(\.parks), [false, true])
    }

    func testMainPlacesKeepTheirOrderWhenTheirWindowsOpenTheOtherWayRound() async throws {
        let manager = makeManager()
        await run(manager, [window(3, x: 0, app: "Calendar")])
        await manager.apply(LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes"), PlaceMatch(app: "Calendar")],
                                       mainRatio: 0.5, mainCount: 1), to: space(1))
        await run(manager, [window(3, x: 0, app: "Calendar"), window(2, x: 0, app: "Notes")])
        await run(manager, [window(3, x: 0, app: "Calendar"), window(2, x: 0, app: "Notes"), window(1, x: 0, app: "Mail")])
        XCTAssertEqual(placer.frames[1]?.minX, 0, "Mail, the first place, is the main window")
        XCTAssertEqual(placer.frames[2]?.minY, 25, "Notes above Calendar")
        XCTAssertEqual(placer.frames[3]?.minY, 325)
    }

    func testAWindowNoPlaceNamesJoinsAndTheOthersKeepTheirPlaces() async throws {
        let manager = makeManager()
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar"),
                       window(5, x: 900, app: "Safari")]
        await run(manager, windows)
        await manager.apply(mailPlan, to: space(1))
        await run(manager, windows)
        assertFillsArea([1, 2, 3, 5])
        let mail = try XCTUnwrap(placer.frames[2]), calendar = try XCTUnwrap(placer.frames[3]), notes = try XCTUnwrap(placer.frames[1])
        XCTAssertLessThan(mail.maxX, calendar.midX, "Mail stays left of Calendar")
        XCTAssertLessThan(calendar.minY, notes.minY, "Calendar stays above Notes")
    }

    func testWithFloatingOthersAWindowNoPlaceNamesFloatsAndAMissingOneStillTakesItsPlace() async throws {
        let manager = makeManager()
        let windows = [window(2, x: 0, app: "Mail"), window(3, x: 400, app: "Calendar"), window(5, x: 900, app: "Safari")]
        await run(manager, windows)
        var plan = mailPlan
        plan.floatsOthers = true
        await manager.apply(plan, to: space(1))
        await run(manager, windows)
        XCTAssertEqual(arranged(manager), [2, 3], "Safari takes no place and floats")
        XCTAssertEqual(placer.frames[3], CGRect(x: 600, y: 25, width: 400, height: 600), "Notes' place takes no area")

        await run(manager, windows + [window(4, x: 100, focus: true, app: "Notes"), window(6, x: 200, app: "Safari")])
        XCTAssertEqual(placer.frames[4], CGRect(x: 600, y: 325, width: 400, height: 300), "Notes takes its place")
        XCTAssertEqual(arranged(manager), [2, 3, 4], "another stranger floats as well")
        XCTAssertEqual(manager.plan(ofSpace: space(1))?.floatsOthers, true, "the arrangement keeps the choice")
    }

    /// Notes floated half over the arranged windows of a saved layout where macOS opened it
    func testAFloatingStrangerIsPutInTheMiddleOnceAndCanJoinTheArrangement() async throws {
        let manager = makeManager()
        let windows = [window(2, x: 0, app: "Mail"), window(3, x: 400, app: "Calendar"), window(1, x: 600, app: "Notes")]
        await run(manager, windows)
        var plan = mailPlan
        plan.floatsOthers = true
        await manager.apply(plan, to: space(1))
        await run(manager, windows)
        let middle = FloatingPlacement.Grid.middleHalf.frame(in: area)

        let safari = window(5, x: 900, focus: true, app: "Safari")
        await run(manager, windows + [safari])
        XCTAssertEqual(placer.frames[5], middle, "where floating windows lie")
        XCTAssertEqual(manager.windowLists[1]?.others, [5], "the control bar lists it with the floating windows")
        await run(manager, windows + [safari, window(6, x: 940, app: "Safari")])
        XCTAssertEqual(placer.frames[6]?.minX, middle.minX + 40, "a little apart from the first")
        XCTAssertTrue(area.contains(try XCTUnwrap(placer.frames[6])), "and inside the space")
        placer.frames[5] = CGRect(x: 10, y: 30, width: 300, height: 300)
        await run(manager, windows + [safari, window(6, x: 940, app: "Safari")])
        XCTAssertEqual(placer.frames[5], CGRect(x: 10, y: 30, width: 300, height: 300), "moved by the user, it stays")

        XCTAssertTrue(manager.floatsBesideLayout(safari))
        manager.join(safari)
        await run(manager, windows + [safari, window(6, x: 940, app: "Safari")])
        XCTAssertEqual(arranged(manager), [1, 2, 3, 5], "joined, it is arranged; the other stranger still floats")
        XCTAssertFalse(manager.floatsBesideLayout(safari))
    }

    /// Applying the layout showed the hidden Code window of its place again; unhiding
    /// Code brought its window of another space along, which was focused last and took the place
    func testAWindowShownAgainForAPlaceTakesItBeforeAnotherWindowOfItsApp() async {
        let manager = makeManager()
        manager.focusOrder = { [6, 4] }
        let windows = [window(2, x: 0, app: "Mail"), window(3, x: 400, app: "Calendar")]
        await run(manager, windows)
        var plan = mailPlan
        plan.floatsOthers = true
        await manager.apply(plan, to: space(1))
        await run(manager, windows)

        let hidden = window(4, x: 100, app: "Notes")
        XCTAssertTrue(manager.reservePlace(for: hidden))
        await run(manager, windows + [hidden, window(6, x: 200, focus: true, app: "Notes")])
        XCTAssertEqual(placer.frames[4], CGRect(x: 600, y: 325, width: 400, height: 300),
                       "the window shown again takes the place, not the one its app brought along")
    }

    /// In Finder the second tab of a window floating beside a saved layout was put in the middle,
    /// a little apart as for a window of its own, and the window moved with it
    func testTheTabsOfAFloatingStrangerStayWhereTheirWindowIs() async {
        let manager = makeManager()
        let windows = [window(2, x: 0, app: "Mail"), window(3, x: 400, app: "Calendar"), window(1, x: 600, app: "Notes")]
        await run(manager, windows)
        var plan = mailPlan
        plan.floatsOthers = true
        await manager.apply(plan, to: space(1))
        await run(manager, windows + [finder(8, frame: CGRect(x: 900, y: 25, width: 300, height: 300), focus: true)])
        // The user moved it
        let moved = CGRect(x: 10, y: 30, width: 300, height: 300)
        let writes = placer.writes

        await run(manager, windows + [finder(8, frame: moved), finder(9, frame: moved, focus: true)])
        await run(manager, windows + [finder(9, frame: moved, focus: true)])
        XCTAssertEqual(placer.writes, writes, "a new tab stays where its window is")
        await run(manager, windows + [finder(8, frame: moved, focus: true)])
        XCTAssertEqual(placer.writes, writes, "so does the first tab selected again")
        XCTAssertEqual(arranged(manager), [1, 2, 3])
    }

    func testTwoWindowsOfOneAppTakeTheirPlacesByThePagesTheyShow() async throws {
        let manager = makeManager()
        manager.focusOrder = { [3, 2] }
        manager.readDocuments = { _ in [2: "https://a.example", 3: "https://b.example"] }
        let windows = [window(2, x: 0, app: "Safari"), window(3, x: 600, app: "Safari")]
        await run(manager, windows)
        let plan = LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.5,
                                                       first: .place(PlaceMatch(app: "Safari", url: "https://b.example")),
                                                       second: .place(PlaceMatch(app: "Safari", url: "https://a.example"))))
        await manager.apply(plan, to: space(1))
        await run(manager, windows)
        XCTAssertEqual(placer.frames[3]?.minX, 0, "the window showing b takes the left place")
        XCTAssertEqual(placer.frames[2]?.minX, 500, "the window showing a the right one")
    }

    func testSavingWithDetailsKeepsTheDocumentEachWindowShows() async throws {
        let manager = makeManager()
        manager.readDocuments = { _ in [2: "https://example.com/board", 3: "file:///Users/someone/notes.md"] }
        await run(manager, [window(2, x: 0, app: "Google Chrome"), window(3, x: 600, app: "Code")])
        let detailed = await manager.plan(ofSpace: space(1), details: true)
        XCTAssertEqual(detailed?.orderedPlaces.map(\.url), ["https://example.com/board", nil])
        XCTAssertEqual(detailed?.orderedPlaces.map(\.file), [nil, "/Users/someone/notes.md"])
        let plain = await manager.plan(ofSpace: space(1), details: false)
        XCTAssertEqual(plain?.orderedPlaces, [PlaceMatch(app: "Google Chrome"), PlaceMatch(app: "Code")])
    }

    func testStoppingALayoutLetsTheWindowsFillTheSpaceAndNoLongerFloatsOthers() async throws {
        let manager = makeManager()
        var floating = mailPlan
        floating.floatsOthers = true
        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar")])
        await manager.apply(floating, to: space(1))
        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar")])
        XCTAssertTrue(manager.stopLayout(spaceID: 1))
        await manager.waitUntilIdle()
        assertFillsArea([2, 3])
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty)
        XCTAssertFalse(manager.keepsForPlace(window(2, x: 0, app: "Mail")), "rules move its windows again")
        await run(manager, [window(2, x: 0, app: "Mail"), window(3, x: 600, app: "Calendar"), window(5, x: 900, focus: true, app: "Safari")])
        assertFillsArea([2, 3, 5])
        XCTAssertFalse(manager.stopLayout(spaceID: 1), "nothing left to stop")
    }

    func testAMainLayoutKeepsItsShareOnceTheWindowOfItsFreePlaceOpens() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0, app: "Mail")])
        await manager.apply(LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Notes")], mainRatio: 0.7, mainCount: 1),
                      to: space(1))
        await run(manager, [window(1, x: 0, app: "Mail")])
        XCTAssertEqual(manager.mode(of: space(1)), .main)
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 25, width: 1000, height: 600), "no empty area for Notes")
        await run(manager, [window(1, x: 0, app: "Mail"), window(2, x: 500, app: "Notes")])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 25, width: 700, height: 600))
        XCTAssertEqual(placer.frames[2], CGRect(x: 700, y: 25, width: 300, height: 600))
    }

    /// Reminders on the hidden space 2 after a restart: its rule left it alone only once the layout there was arranged
    func testAHiddenSpaceThatKeepsALayoutKeepsTheWindowsOfItsPlacesFromRules() async throws {
        let manager = makeManager()
        manager.keptLayout = { [mailPlan] space in space.id == 2 ? mailPlan : nil }
        await run(manager, [window(1, space: 2, x: 0, app: "Notes"), window(2, space: 2, x: 0, app: "Safari")])
        XCTAssertTrue(manager.keepsForPlace(window(1, space: 2, x: 0, app: "Notes")), "the layout has a place for it")
        XCTAssertFalse(manager.keepsForPlace(window(2, space: 2, x: 0, app: "Safari")), "no place for it")
    }

    func testAWindowOpeningElsewhereIsWaitedForByTheSpaceWhoseLayoutHasAFreePlaceForIt() async throws {
        let manager = makeManager()
        manager.keptLayout = { [mailPlan] space in space.id == 2 ? mailPlan : nil }
        await run(manager, [window(1, space: 2, x: 0, app: "Mail"), window(2, x: 0, app: "Notes"), window(3, x: 0, app: "Safari")])
        XCTAssertEqual(manager.spaceWaiting(for: window(2, x: 0, app: "Notes")), .init(space: 2, source: .keptLayout), "space 2 has a free place for Notes")
        XCTAssertNil(manager.spaceWaiting(for: window(3, x: 0, app: "Safari")), "no place for it")
        await run(manager, [window(1, space: 2, x: 0, app: "Mail"), window(4, space: 2, x: 0, app: "Notes"), window(2, x: 0, app: "Notes")])
        XCTAssertNil(manager.spaceWaiting(for: window(2, x: 0, app: "Notes")), "its place is taken")
    }

    // MARK: Back to their spaces after a restart

    private func remembering(_ plans: [Int: LayoutPlan]) -> LayoutManager {
        let memory = ArrangementMemory(file: nil)
        for (space, plan) in plans { memory.remember(plan, for: "uuid-\(space)|wide") }
        let manager = makeManager(managed: [1, 2, 3])
        manager.arrangementMemory = memory
        manager.memoryKey = { $0.stableID.map { "\($0)|wide" } }
        return manager
    }

    private func place(_ app: String, seen: String? = nil) -> PlanNode {
        var match = PlaceMatch(app: app)
        match.seenTitle = seen
        return .place(match)
    }

    func testAWindowFindsTheFreePlaceOfAnotherSpacesRememberedArrangement() async throws {
        let manager = remembering([2: LayoutPlan(mode: .bsp, tree: place("Docker"))])
        let spaces = [identified(space(1)), identified(space(2, visible: false))]
        await run(manager, [window(1, x: 0, app: "Docker")], spaces: spaces)
        XCTAssertEqual(manager.spaceWaiting(for: window(1, x: 0, app: "Docker")), .init(space: 2, source: .remembered))
        await run(manager, [window(1, x: 0, app: "Docker"), window(2, space: 2, x: 0, app: "Docker")], spaces: spaces)
        XCTAssertNil(manager.spaceWaiting(for: window(1, x: 0, app: "Docker")), "its place is taken")
    }

    func testAKeptLayoutGoesBeforeARememberedPlace() async throws {
        let manager = remembering([2: LayoutPlan(mode: .bsp, tree: place("Notes"))])
        manager.keptLayout = { [mailPlan] space in space.id == 3 ? mailPlan : nil }
        await run(manager, [window(1, x: 0, app: "Notes")],
                  spaces: [identified(space(1)), identified(space(2, visible: false)), identified(space(3, visible: false))])
        XCTAssertEqual(manager.spaceWaiting(for: window(1, x: 0, app: "Notes")), .init(space: 3, source: .keptLayout))
    }

    func testTheTitleDecidesBetweenTwoSpacesWithAPlaceForTheApp() async throws {
        let manager = remembering([2: LayoutPlan(mode: .bsp, tree: place("Code", seen: "demo-workspace")),
                                   3: LayoutPlan(mode: .bsp, tree: place("Code", seen: "widgets"))])
        await run(manager, [window(1, x: 0, app: "Code", title: "widgets"), window(2, x: 500, app: "Code", title: "demo-workspace")],
                  spaces: [identified(space(1)), identified(space(2, visible: false)), identified(space(3, visible: false))])
        XCTAssertEqual(manager.spaceWaiting(for: window(1, x: 0, app: "Code", title: "widgets")), .init(space: 3, source: .remembered))
        XCTAssertEqual(manager.spaceWaiting(for: window(2, x: 500, app: "Code", title: "demo-workspace")), .init(space: 2, source: .remembered))
        XCTAssertNil(manager.spaceWaiting(for: window(3, x: 0, app: "Code", title: "notes")), "a title that points nowhere")
    }

    func testASpaceWhoseLayoutIsOffWaitsForNothing() async throws {
        let manager = remembering([2: LayoutPlan(mode: .bsp, tree: place("Docker"))])
        manager.mode = { $0.id == 2 ? .off : .bsp }
        await run(manager, [window(1, x: 0, app: "Docker")], spaces: [identified(space(1)), identified(space(2, visible: false))])
        XCTAssertNil(manager.spaceWaiting(for: window(1, x: 0, app: "Docker")))
    }

    func testASpaceThatKeepsALayoutIsArrangedByItWithoutACommand() async throws {
        let manager = makeManager()
        manager.keptLayout = { [mailPlan] space in space.id == 1 ? mailPlan : nil }
        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600))
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300))
    }

    func testAKeptLayoutKnownOnlyAfterTheWindowsArrangesThemThenAndKeepsAWindowThatOpensLater() async throws {
        let manager = makeManager()
        var known: LayoutPlan?
        manager.keptLayout = { _ in known }
        await run(manager, [window(3, x: 0, app: "Calendar"), window(2, x: 500, app: "Mail")])
        XCTAssertEqual(placer.frames[3]?.minX, 0, "arranged as usual while the layout is not known")
        known = mailPlan
        await run(manager, [window(3, x: 0, app: "Calendar"), window(2, x: 500, app: "Mail")])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "Mail moves to its place")
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).map(\.app), ["Notes"])
        await run(manager, [window(3, x: 0, app: "Calendar"), window(2, x: 500, app: "Mail"), window(1, x: 0, app: "Notes")])
        XCTAssertEqual(placer.frames[1], CGRect(x: 600, y: 325, width: 400, height: 300), "the layout is not applied again over it")
    }

    func testAKeptLayoutGivesTheSpaceItsModeAndAnUnmanagedSpaceStaysUnmanaged() async throws {
        let manager = makeManager(managed: [1])
        manager.keptLayout = { _ in LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail")]) }
        await run(manager, [window(1, x: 0, app: "Mail"), window(2, space: 2, x: 0, app: "Mail")],
                  spaces: [space(1), space(2)])
        XCTAssertEqual(manager.barStates[1]?.mode, .stacked)
        XCTAssertNil(manager.tree(ofSpace: 2), "a space with layout off is not arranged by a kept layout")
    }

    func testADisplayChangeArrangesTheSpaceByTheVariantOfItsNewDisplayAndBack() async throws {
        let manager = makeManager()
        let wide = mailPlan
        let laptop = LayoutPlan(mode: .main, places: [PlaceMatch(app: "Mail"), PlaceMatch(app: "Calendar"), PlaceMatch(app: "Notes")],
                                mainRatio: 0.5, mainCount: 1)
        var onLaptop = false
        manager.keptLayout = { _ in onLaptop ? laptop : wide }
        let windows = [window(1, x: 0, app: "Notes"), window(2, x: 400, app: "Mail"), window(3, x: 800, app: "Calendar")]
        await run(manager, windows)
        XCTAssertEqual(manager.barStates[1]?.mode, .bsp)
        onLaptop = true
        area = CGRect(x: 0, y: 25, width: 600, height: 400)
        await run(manager, windows)
        XCTAssertEqual(manager.barStates[1]?.mode, .main)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 300, height: 400), "Mail in the main area")
        onLaptop = false
        area = CGRect(x: 0, y: 25, width: 1000, height: 600)
        await run(manager, windows)
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 600, height: 600), "back on the wide display")
    }

    func testAWindowARuleSendsToAPlaceTakesItWhateverItsApp() async throws {
        let manager = makeManager()
        await run(manager, [window(2, x: 0, app: "Mail")])
        await manager.apply(mailPlan, to: space(1))
        await run(manager, [window(2, x: 0, app: "Mail")])
        manager.place(5, in: try XCTUnwrap(LayoutSlot("mail.3")))
        await run(manager, [window(2, x: 0, app: "Mail"), window(5, x: 0, app: "Safari")])
        XCTAssertEqual(placer.frames[5], CGRect(x: 600, y: 25, width: 400, height: 600), "Safari takes Notes' place, right of Mail")
        XCTAssertEqual(manager.freePlaces(ofSpace: 1).map(\.app), ["Calendar"])
    }

    // MARK: Arrangement kept across restarts

    private func identified(_ space: Space) -> Space {
        var identified = space
        identified.stableID = "uuid-\(space.id)"
        return identified
    }

    func testARestartKeepsADraggedDividerAndEachWindowOnItsSide() async throws {
        let memory = ArrangementMemory(file: nil)
        let first = makeManager()
        first.arrangementMemory = memory
        first.memoryKey = { space in space.stableID.map { "\($0)|wide" } }
        await run(first, [window(1, x: 0, app: "Mail"), window(2, x: 600, app: "Notes")], spaces: [identified(space(1))])
        try first.setRatio(of: 1) { _ in 0.7 }
        await first.waitUntilIdle()
        await run(first, [window(1, x: 0, app: "Mail"), window(2, x: 600, app: "Notes")], spaces: [identified(space(1))])

        let second = makeManager()
        second.arrangementMemory = memory
        second.memoryKey = first.memoryKey
        // After the restart the apps' windows have new IDs and the window server lists Notes first
        await run(second, [window(12, x: 0, app: "Notes"), window(11, x: 600, app: "Mail")], spaces: [identified(space(1))])
        XCTAssertEqual(placer.frames[11], CGRect(x: 0, y: 25, width: 700, height: 600), "Mail on the left at 70 %")
        XCTAssertEqual(placer.frames[12], CGRect(x: 700, y: 25, width: 300, height: 600))
    }

    /// Two iTerm windows swapped sides on every restart of TilingBud: places held only the app
    func testTwoWindowsOfOneAppKeepTheirSidesByTitle() async throws {
        let memory = ArrangementMemory(file: nil)
        let first = makeManager()
        first.arrangementMemory = memory
        first.memoryKey = { space in space.stableID.map { "\($0)|wide" } }
        await run(first, [window(1, x: 0, app: "iTerm", title: "build"), window(2, x: 600, app: "iTerm", title: "logs")],
                  spaces: [identified(space(1))])

        let second = makeManager()
        second.arrangementMemory = memory
        second.memoryKey = first.memoryKey
        // New IDs, and "logs" has the focus, which alone would put it first
        await run(second, [window(12, x: 0, focus: true, app: "iTerm", title: "logs"), window(11, x: 600, app: "iTerm", title: "build")],
                  spaces: [identified(space(1))])
        XCTAssertLessThan(try XCTUnwrap(placer.frames[11]).minX, try XCTUnwrap(placer.frames[12]).minX, "build stays on the left")
        XCTAssertEqual(memory.plan(for: "uuid-1|wide")?.orderedPlaces.compactMap(\.seenTitle), ["build", "logs"])
        let toSave = await second.plan(ofSpace: identified(space(1)), details: false)
        XCTAssertEqual(toSave?.orderedPlaces.compactMap(\.seenTitle), [], "a layout saved from the space has no titles")
    }

    func testAWindowClosedMeanwhileLeavesNoGapAndTheOthersKeepTheirPlaces() async throws {
        let memory = ArrangementMemory(file: nil)
        memory.remember(mailPlan, for: "uuid-1|wide")
        let manager = makeManager()
        manager.arrangementMemory = memory
        manager.memoryKey = { $0.stableID.map { "\($0)|wide" } }
        await run(manager, [window(1, x: 0, app: "Notes"), window(2, x: 600, app: "Mail")], spaces: [identified(space(1))])
        assertFillsArea([1, 2])
        XCTAssertLessThan(try XCTUnwrap(placer.frames[2]).minX, try XCTUnwrap(placer.frames[1]).minX, "Mail stays left of Notes")
        XCTAssertTrue(manager.freePlaces(ofSpace: 1).isEmpty, "a restored place of a closed window is not kept free")
    }

    /// Space 2 floated Notes and Contacts after a restart: the layout applied there before had "other windows float"
    func testARestoredArrangementDoesNotFloatTheOtherWindows() async throws {
        let memory = ArrangementMemory(file: nil)
        var remembered = LayoutPlan(mode: .bsp, tree: .place(PlaceMatch(app: "iTerm2")))
        remembered.floatsOthers = true
        memory.remember(remembered, for: "uuid-1|wide")
        let manager = makeManager()
        manager.arrangementMemory = memory
        manager.memoryKey = { $0.stableID.map { "\($0)|wide" } }
        await run(manager, [window(1, x: 0, app: "iTerm2")], spaces: [identified(space(1))])
        await run(manager, [window(1, x: 0, app: "iTerm2"), window(2, x: 600, focus: true, app: "Notes")], spaces: [identified(space(1))])
        assertFillsArea([1, 2])
    }

    func testEachDisplayKeepsItsOwnArrangementAndAKeptLayoutWins() async throws {
        let memory = ArrangementMemory(file: nil)
        memory.remember(LayoutPlan(mode: .bsp, tree: .split(axis: .horizontal, ratio: 0.8, first: .place(PlaceMatch(app: "Mail")),
                                                             second: .place(PlaceMatch(app: "Notes")))), for: "uuid-1|wide")
        memory.remember(LayoutPlan(mode: .bsp, tree: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Notes")),
                                                             second: .place(PlaceMatch(app: "Mail")))), for: "uuid-1|laptop")
        let manager = makeManager()
        manager.arrangementMemory = memory
        var display = "laptop"
        manager.memoryKey = { space in space.stableID.map { "\($0)|\(display)" } }
        let windows = [window(1, x: 0, app: "Mail"), window(2, x: 600, app: "Notes")]
        await run(manager, windows, spaces: [identified(space(1))])
        XCTAssertEqual(placer.frames[2], CGRect(x: 0, y: 25, width: 1000, height: 300), "the laptop arrangement: Notes on top")
        display = "wide"
        await run(manager, windows, spaces: [identified(space(1))])
        XCTAssertEqual(placer.frames[1], CGRect(x: 0, y: 25, width: 800, height: 600), "back at the desk: the wide arrangement")

        let kept = makeManager()
        kept.arrangementMemory = memory
        kept.memoryKey = manager.memoryKey
        kept.keptLayout = { _ in LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail")]) }
        await run(kept, windows, spaces: [identified(space(1))])
        XCTAssertEqual(kept.barStates[1]?.mode, .stacked, "the saved layout the space keeps goes first")
    }

    /// After the monitor woke, its space had the arrangement made on the stand-in macOS shows for a few seconds
    func testTheStandInWhileTheMonitorWakesLeavesTheArrangementAlone() async throws {
        let memory = ArrangementMemory(file: nil)
        let manager = makeManager()
        manager.arrangementMemory = memory
        var display = "wide"
        manager.memoryKey = { space in space.stableID.map { "\($0)|\(display)" } }
        let windows = [window(1, x: 0, app: "iTerm2"), window(2, x: 250, app: "Safari"), window(3, x: 500, app: "Safari"),
                       window(4, x: 750, app: "Code")]
        await run(manager, windows, spaces: [identified(space(1))])
        let onTheMonitor = placer.frames
        let remembered = memory.plans
        memory.remember(LayoutPlan(mode: .bsp, tree: .split(axis: .vertical, ratio: 0.5, first: .place(PlaceMatch(app: "Code")),
                                                             second: .place(PlaceMatch(app: "iTerm2")))), for: "uuid-1|stand-in")

        display = "stand-in"
        onStandIn = true
        await run(manager, windows, spaces: [identified(space(1))])
        display = "wide"
        onStandIn = false
        await run(manager, windows, spaces: [identified(space(1))])
        XCTAssertEqual(placer.frames, onTheMonitor, "back on the monitor, nothing moved")
        XCTAssertEqual(memory.plans["uuid-1|wide"], remembered["uuid-1|wide"], "the monitor's arrangement is kept")
    }

    func testASpaceWithoutIdentifierIsNotKept() async throws {
        let memory = ArrangementMemory(file: nil)
        let manager = makeManager()
        manager.arrangementMemory = memory
        manager.memoryKey = { $0.stableID }
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertTrue(memory.plans.isEmpty)
    }

    func testRatioSetsTheWindowsShareExactlyOrRelatively() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertEqual(try manager.setRatio(of: 1) { _ in 0.7 }, 0.7, accuracy: 0.001)
        await manager.waitUntilIdle()
        XCTAssertEqual((placer.frames[1]?.width ?? 0) / area.width, 0.7, accuracy: 0.01)
        XCTAssertEqual(try manager.setRatio(of: 2) { $0 + 0.1 }, 0.4, accuracy: 0.001, "window 2 had 0.3")
        await manager.waitUntilIdle()
        XCTAssertEqual((placer.frames[2]?.width ?? 0) / area.width, 0.4, accuracy: 0.01)
        XCTAssertEqual(try manager.setRatio(of: 1) { $0 + 0.5 }, 0.9, accuracy: 0.001, "at most 0.9")
        XCTAssertEqual(try manager.setRatio(of: 1) { _ in 0.01 }, 0.1, accuracy: 0.001, "at least 0.1")
    }

    func testRatioNeedsASplitAndAnArrangingMode() async throws {
        let manager = makeManager()
        await run(manager, [window(1, x: 0)])
        XCTAssertThrowsError(try manager.setRatio(of: 1) { _ in 0.6 }) { XCTAssertEqual($0 as? LayoutManager.CommandError, .noSplit) }
        manager.mode = { _ in .stacked }
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertThrowsError(try manager.setRatio(of: 1) { _ in 0.6 }) {
            XCTAssertEqual($0 as? LayoutManager.CommandError, .needsMode(.bsp, has: .stacked))
        }
    }

    func testGapsGoAwayAndComeBack() async throws {
        let manager = makeManager()
        manager.settings = LayoutSettings(innerGap: 10, outerGap: 20)
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertEqual(placer.frames[1]?.minX, 20)
        XCTAssertTrue(try manager.toggleGaps(spaceID: 1))
        await manager.waitUntilIdle()
        assertFillsArea([1, 2])
        XCTAssertFalse(try manager.toggleGaps(spaceID: 1))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, 20, "the configured gaps again")
    }

    func testAModeChosenByCommandHoldsUntilResetOrANewSavedMode() async throws {
        let manager = makeManager()
        var saved = LayoutMode.bsp
        manager.mode = { _ in saved }
        await run(manager, [window(1, x: 0), window(2, x: 600)])

        manager.setMode(.stacked, of: space(1))
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertEqual(manager.mode(of: space(1)), .stacked)
        XCTAssertEqual(placer.frames[1], placer.frames[2], "stacked: one frame for all")

        manager.setMode(nil, of: space(1))
        XCTAssertEqual(manager.mode(of: space(1)), .bsp, "reset: the saved mode")

        manager.setMode(.stacked, of: space(1))
        saved = .main
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        XCTAssertEqual(manager.mode(of: space(1)), .main, "a new saved mode replaces the one chosen by command")
    }

    func testAModeChosenByCommandIsKeptAcrossARestartUntilReset() throws {
        let suite = "LayoutManagerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var bosch = space(3)
        bosch.stableID = "73E12ADF-8FEF-4E4D-A810-0751E1B1845B"
        let withoutStableID = space(4)
        func launch() -> LayoutManager {
            let manager = LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil },
                                        policy: FloatingPolicy(), rememberedModes: defaults)
            manager.mode = { _ in .off }
            return manager
        }

        let first = launch()
        first.setMode(.bsp, of: bosch)
        first.setMode(.stacked, of: withoutStableID)
        XCTAssertEqual(launch().mode(of: bosch), .bsp, "the chosen mode outlives the restart")
        XCTAssertEqual(launch().mode(of: withoutStableID), .off, "a space without a stable ID keeps it for the session")

        let second = launch()
        second.setMode(nil, of: bosch)
        XCTAssertEqual(launch().mode(of: bosch), .off, "reset: the saved mode, also after the next restart")
    }

    func testAModeChosenByCommandYieldsToAFileChangedWhileTilingBudWasOff() async throws {
        let suite = "LayoutManagerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var shown = space(1)
        shown.stableID = "B2C1"
        var fileMode = LayoutMode.bsp
        func launch() -> LayoutManager {
            let manager = LayoutManager(place: { _ in [:] }, readAttributes: { _ in [:] }, area: { _ in nil },
                                        policy: FloatingPolicy(), settle: .zero, rememberedModes: defaults)
            manager.mode = { _ in fileMode }
            return manager
        }
        launch().setMode(.main, of: shown)
        let kept = launch()
        kept.handle(SpaceSnapshot(spaces: [shown], windows: []))
        await kept.waitUntilIdle()
        XCTAssertEqual(kept.mode(of: shown), .main, "the file still says bsp: the command's mode stays")

        fileMode = .off
        let changed = launch()
        changed.handle(SpaceSnapshot(spaces: [shown], windows: []))
        await changed.waitUntilIdle()
        XCTAssertEqual(changed.mode(of: shown), .off, "the file changed while TilingBud was off: its mode applies")
        XCTAssertEqual(launch().mode(of: shown), .off, "and the command's choice is gone")
    }

    func testWhereAFloatingWindowLiesIsDecidedInOnePlace() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let middle = FloatingPlacement.Grid.middleHalf.frame(in: area)
        let last = CGRect(x: 10, y: 20, width: 300, height: 200)
        XCTAssertEqual(LayoutManager.floatingFrame(position: .center, grid: nil, last: last, in: area), middle)
        XCTAssertEqual(LayoutManager.floatingFrame(position: .last, grid: nil, last: last, in: area), last)
        XCTAssertEqual(LayoutManager.floatingFrame(position: .last, grid: nil, last: nil, in: area), middle, "never floated: the middle")
        XCTAssertNil(LayoutManager.floatingFrame(position: .stay, grid: nil, last: last, in: area))
        XCTAssertEqual(LayoutManager.floatingFrame(position: .stay, grid: .middleHalf, last: nil, in: area), middle, "a grid wins")
    }

    func testAGapResetReturnsToTheGapsOfTheSpacesDisplay() async throws {
        let manager = makeManager()
        manager.settings = LayoutSettings(innerGap: 8, outerGap: 8)
        manager.settingsOfSpace = { _ in LayoutSettings(innerGap: 2, outerGap: 8) }
        await run(manager, [window(1, x: 0), window(2, x: 600)])
        _ = try manager.setGaps(spaceID: 1, inner: .points(20), outer: nil)
        let reset = try manager.setGaps(spaceID: 1, inner: .reset, outer: nil)
        XCTAssertEqual(reset.inner, 2, "the display profile's value, as the space is arranged with it")
    }

    func testGapAndPaddingAreSetChangedAndReset() async throws {
        let manager = makeManager()
        manager.settings = LayoutSettings(innerGap: 10, outerGap: 20)
        await run(manager, [window(1, x: 0), window(2, x: 600)])

        XCTAssertTrue(try manager.toggleGaps(spaceID: 1))
        let values = try manager.setGaps(spaceID: 1, inner: .points(4), outer: .by(6))
        XCTAssertEqual(values.inner, 4)
        XCTAssertEqual(values.outer, 6, "a change counts from what the space has: no gaps after the toggle")
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, 6)
        XCTAssertEqual((placer.frames[2]?.minX ?? 0) - (placer.frames[1]?.maxX ?? 0), 4, accuracy: 0.5)

        XCTAssertEqual(try manager.setGaps(spaceID: 1, inner: nil, outer: .by(-100)).outer, 0, "never below zero")
        XCTAssertEqual(try manager.setGaps(spaceID: 1, inner: .reset, outer: .reset).outer, 20)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, 20, "the configured padding again")
    }

    func testThePaddingDiffersPerSideAndAChangeKeepsTheDifferences() async throws {
        let manager = makeManager()
        manager.settings = LayoutSettings(innerGap: 0, outerGap: EdgeGaps(top: 10, right: 0, bottom: 0, left: 30))
        await run(manager, [window(1, x: 0)])
        XCTAssertEqual(placer.frames[1]?.minX, 30)
        XCTAssertEqual(placer.frames[1]?.minY, area.minY + 10)

        let values = try manager.setGaps(spaceID: 1, inner: nil, outer: .by(5))
        XCTAssertEqual(values.outer, EdgeGaps(top: 15, right: 5, bottom: 5, left: 35))
        XCTAssertEqual(manager.outerGap(of: space(1)), values.outer, "the control bar keeps the same distance")
    }

    func testTheWindowOrderStaysAcrossModesAndThePreviousModeIsKnown() async throws {
        var mode = LayoutMode.main
        let manager = makeManager()
        manager.mode = { $0.id == 1 ? mode : .off }
        // Window 3 is the rightmost, promoted to main
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        try manager.promote(3)
        await manager.waitUntilIdle()
        mode = .bsp
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs.first, 3, "the main window is the first window of bsp")
        XCTAssertEqual(placer.frames[3]?.minX, area.minX, "and has the first place")
        XCTAssertEqual(manager.previousMode(ofSpace: 1), .main)
    }

    func testPromoteSwapsWithThePriorityWindowInEveryMode() async throws {
        for mode in [LayoutMode.bsp, .main, .stacked] {
            let manager = makeManager()
            manager.mode = { $0.id == 1 ? mode : .off }
            await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
            try manager.promote(3)
            await manager.waitUntilIdle()
            let order = mode == .bsp ? manager.tree(ofSpace: 1)?.windowIDs : manager.windowLists[1]?.arranged
            if mode != .main { XCTAssertEqual(order?.first, 3, "\(mode)") }
            if mode == .main { XCTAssertEqual(placer.frames[3]?.minX, area.minX, "main window") }
        }
    }

    func testMainCommandsChangeTheMainAreaOfTheSpace() async throws {
        let manager = makeManager()
        manager.mode = { $0.id == 1 ? .main : .off }
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800, focus: true)])
        let mainWidth = try XCTUnwrap(placer.frames[1]?.width)
        try manager.swapWithMain(3)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3]?.width, mainWidth, "window 3 is the main window now")
        XCTAssertEqual(try manager.changeMainCount(spaceID: 1, by: 1), 2)
        XCTAssertEqual(try manager.changeMainCount(spaceID: 1, by: -5), 1, "at least one")
        XCTAssertEqual(try manager.changeMainRatio(spaceID: 1, by: 0.1), 0.6, accuracy: 0.001)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3]?.width ?? 0, area.width * 0.6, accuracy: 1)
        XCTAssertEqual(try manager.changeMainRatio(spaceID: 1, by: 0.9), 0.9, accuracy: 0.001, "at most 0.9")
        XCTAssertEqual(try manager.setRatio(of: 2) { _ in 0.4 }, 0.4, accuracy: 0.001, "the main area's share, from any window")
    }

    func testStackOrderWrapsAround() async throws {
        let manager = makeManager()
        manager.mode = { $0.id == 1 ? .stacked : .off }
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800)])
        XCTAssertEqual(try manager.stackNeighbor(of: 3, forward: true), 1)
        XCTAssertEqual(try manager.stackNeighbor(of: 1, forward: false), 3)
        XCTAssertThrowsError(try manager.preselect(1, side: .east)) { error in
            XCTAssertEqual(error as? LayoutManager.CommandError, .needsMode(.bsp, has: .stacked))
        }
    }

    func testCommandsNameWhyTheyCannotRun() async throws {
        let manager = makeManager()
        manager.mode = { $0.id == 1 ? .main : .off }
        await run(manager, [window(1, x: 0), window(2, x: 600), window(3, space: 2)],
                  spaces: [space(1), Space(id: 2, index: 2, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: true)])
        XCTAssertThrowsError(try manager.warp(1, toward: .east)) { error in
            XCTAssertEqual(error as? LayoutManager.CommandError, .needsMode(.bsp, has: .main))
        }
        XCTAssertThrowsError(try manager.rotate(spaceID: 1, degrees: 90)) { error in
            XCTAssertEqual(error as? LayoutManager.CommandError, .needsMode(.bsp, has: .main))
        }
        XCTAssertThrowsError(try manager.swap(3, toward: .east)) { error in
            XCTAssertEqual(error as? LayoutManager.CommandError, .notManaged, "its space is off")
        }
        XCTAssertTrue(try manager.swap(1, toward: .east), "swap works in main")
    }

    // MARK: Joining and leaving

    func testSwitchingASpaceOnArrangesItsWindowsInTheirOrder() async {
        let manager = makeManager()
        await run(manager, [window(1, x: 600), window(2, x: 0), window(3, x: 300)])
        assertFillsArea([1, 2, 3])
        XCTAssertEqual(manager.tree(ofSpace: 1)?.windowIDs, [2, 3, 1], "left to right as they were")
    }

    func testEverySpaceIsArrangedWithTheValuesOfItsDisplay() async {
        let manager = makeManager(managed: [1, 2])
        // Space 2 is shown on a second display whose profile sets gaps
        manager.settingsOfSpace = { $0.id == 2 ? LayoutSettings(innerGap: 20, outerGap: 10) : LayoutSettings(innerGap: 0, outerGap: 0) }
        let spaces = [space(1), Space(id: 2, index: 2, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: true)]
        await run(manager, [window(1), window(2, x: 500), window(3, space: 2), window(4, space: 2, x: 500)], spaces: spaces)
        assertFillsArea([1, 2])
        XCTAssertEqual(placer.frames[3]?.minX, area.minX + 10, "the outer gap of display 2")
        XCTAssertEqual((placer.frames[4]?.minX ?? 0) - (placer.frames[3]?.maxX ?? 0), 20, accuracy: 0.5, "the inner gap of display 2")
    }

    func testANewWindowSplitsTheNeighborAndTheWindowInUseKeepsItsSize() async {
        let manager = makeManager()
        await run(manager, [window(1, focus: true), window(2, x: 500)])
        await run(manager, [window(1, focus: true), window(2, x: 500), window(3)])
        assertFillsArea([1, 2, 3])
        XCTAssertEqual(placer.frames[3]?.minX, placer.frames[2]?.minX, "3 splits the area of 2, the neighbor of 1")
        XCTAssertEqual(placer.frames[1]?.width, 500, "1, the window in use, keeps its half")
    }

    func testANewWindowSplitsTheNeighborUsedLongestAgo() async {
        area = CGRect(x: 0, y: 25, width: 3000, height: 600)   // three columns that are wider than high
        let manager = makeManager()
        manager.focusOrder = { [2, 3, 1] }
        await run(manager, [window(1, x: 0), window(2, x: 400, focus: true), window(3, x: 800)])
        let columns = [1: placer.frames[1]!, 2: placer.frames[2]!, 3: placer.frames[3]!]
        await run(manager, [window(1, x: 0), window(2, x: 400), window(3, x: 800), window(4, x: 900, focus: true)])
        XCTAssertEqual(placer.frames[2], columns[2], "the window in use keeps its place")
        XCTAssertEqual(placer.frames[3], columns[3], "3 was used more recently than 1")
        XCTAssertTrue(columns[1]!.insetBy(dx: -1, dy: -1).contains(placer.frames[4]!), "4 splits 1")
        XCTAssertGreaterThan(placer.frames[4]!.minX, columns[1]!.minX, "on the side of 1 next to 2")
    }

    func testANewWindowThatHasFocusItselfIsPlacedFromThePreviouslyFocusedOne() async {
        let manager = makeManager()
        await run(manager, [window(1), window(2, x: 500, focus: true)])
        // macOS focuses a new window at once: the snapshot that reports it shows it focused
        await run(manager, [window(1), window(2, x: 500), window(3, x: 700, focus: true)])
        assertFillsArea([1, 2, 3])
        XCTAssertEqual(placer.frames[3]?.minX, placer.frames[1]?.minX, "3 splits the area of 1, the neighbor of 2 focused before")
        XCTAssertEqual(placer.frames[2]?.width, 500, "2 keeps its half")
    }

    func testClosingAndMinimizingCloseTheGapAndRestoringReinserts() async {
        let manager = makeManager()
        await run(manager, [window(1), window(2, x: 500), window(3, x: 800)])
        await run(manager, [window(1), window(2, x: 500)])
        assertFillsArea([1, 2])
        await run(manager, [window(1), window(2, x: 500, minimized: true)])
        XCTAssertEqual(placer.frames[1], area)
        await run(manager, [window(1), window(2, x: 500)])
        assertFillsArea([1, 2])
    }

    func testASlowNewWindowJoinsOnceItsAppDescribesItWithoutAnotherSnapshot() async {
        let manager = makeManager()
        manager.retryInterval = .milliseconds(10)
        await run(manager, [window(1)])
        subroles[2] = ""                                // the app does not describe the new window yet
        manager.handle(SpaceSnapshot(spaces: [space(1)], windows: [window(1), window(2, x: 500)]))
        try? await Task.sleep(for: .milliseconds(5))
        subroles[2] = nil                               // a moment later it does
        await manager.waitUntilIdle()
        assertFillsArea([1, 2])
    }

    func testAWindowThatResizesItselfBackIsPlacedAgain() async {
        let manager = makeManager()
        manager.settleInterval = .zero
        let windows = [window(1), window(2, x: 500)]
        await run(manager, windows)
        let home = placer.frames[2]
        placer.frames[2]?.size.width = 900              // the app restores its old size after the placement
        await run(manager, windows)                     // any event starts the next pass
        XCTAssertEqual(placer.frames[2], home)
    }

    func testNothingIsPlacedWhileTheMouseButtonIsHeld() async {
        var mouseDown = true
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
            currentFrame: { placer.frames[$0] }, isMouseDown: { mouseDown })
        manager.mode = { _ in .bsp }
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.writes, 0, "the user is dragging")
        mouseDown = false
        manager.mouseReleased { placer.frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(Set(placer.frames.keys), [1, 2], "placed once the button is up")
    }

    func testNothingIsPlacedWhileMissionControlIsOpen() async {
        let manager = makeManager()
        manager.isPaused = true
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.writes, 0, "a window dragged in Mission Control stays where it was dropped")
        manager.isPaused = false
        await manager.waitUntilIdle()
        XCTAssertEqual(Set(placer.frames.keys), [1, 2], "placed once Mission Control closed")
    }

    func testDialogsAndFloatingAppsStayOut() async {
        let manager = makeManager(floatingApps: ["Calculator"])
        subroles[3] = "AXDialog"
        await run(manager, [window(1), window(2, x: 500, app: "Calculator"), window(3, x: 800)])
        XCTAssertEqual(placer.frames[1], area)
        XCTAssertNil(placer.frames[2])
        XCTAssertNil(placer.frames[3])
    }

    func testASpaceThatIsOffIsNeverTouched() async {
        let manager = makeManager(managed: [])
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.writes, 0)
    }

    func testSwitchingTheModeInTheConfigurationAppliesAtOnce() async {
        let manager = makeManager(managed: [])
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.writes, 0)
        manager.mode = { _ in .bsp }                  // what a configuration change sets
        manager.invalidate()
        await manager.waitUntilIdle()
        assertFillsArea([1, 2])
        manager.mode = { _ in .off }
        manager.invalidate()
        await manager.waitUntilIdle()
        XCTAssertNil(manager.tree(ofSpace: 1), "switched off: the windows keep their frames")
    }

    // MARK: Passes

    func testAnIdleSnapshotWritesNothing() async {
        let manager = makeManager()
        let windows = [window(1), window(2, x: 500)]
        await run(manager, windows)
        let writes = placer.writes
        await run(manager, windows)
        await run(manager, windows)
        XCTAssertEqual(placer.writes, writes)
    }

    func testTenWindowsAtOnceNeedFewPasses() async {
        let manager = LayoutManager(place: { [placer] in placer.place($0) },
                                    readAttributes: { windows in
                                        Dictionary(uniqueKeysWithValues: windows.map {
                                            ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false))
                                        })
                                    },
                                    area: { [area] _ in area }, policy: FloatingPolicy(),
                                    settle: .milliseconds(30))
        manager.mode = { $0.id == 1 ? .bsp : .off }
        var windows: [Window] = [window(1)]
        manager.handle(SpaceSnapshot(spaces: [space(1)], windows: windows))
        for id in 2...10 {
            windows.append(window(id, x: Double(id * 50)))
            manager.handle(SpaceSnapshot(spaces: [space(1)], windows: windows))
        }
        await manager.waitUntilIdle()
        XCTAssertLessThanOrEqual(placer.calls.count, 2, "a burst of snapshots becomes one or two passes")
        XCTAssertEqual(Set(placer.frames.keys), Set(1...10))
    }

    // MARK: Windows reshaped without a drag (macOS's own tiling)

    private func reshapingManager(docked: [String: ScreenEdge] = [:]) -> LayoutManager {
        let manager = makeManager(docked: docked)
        manager.reshapeQuiet = .milliseconds(20)
        manager.ownPlacementEcho = .zero
        manager.settleInterval = .zero
        return manager
    }

    func testAWindowArrangedByMacOSGoesBackWithoutAnotherSnapshot() async {
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let placed = placer.frames
        placer.frames[1] = CGRect(x: 0, y: 25, width: 1000, height: 600)   // "Fill" from the green button
        manager.windowFrameChanged(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames, placed, "back in its place, the other window untouched")
    }

    func testFrameNotificationsInTheMiddleOfAPlacementFloatNoWindow() async {
        // A regression: while a window is moved and resized, macOS reports frames in between (moved, still
        // at its old size, smaller than its place); a rule taking them for a refusal floated iTerm and Chrome
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        for id in [1, 2] {
            let place = placer.frames[id]!
            for _ in 0..<3 {
                placer.frames[id] = CGRect(origin: place.origin, size: CGSize(width: place.width / 2, height: place.height / 2))
                manager.windowFrameChanged(id)
            }
        }
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.reports.isEmpty, "no window floats: \(manager.reports)")
        assertFillsArea([1, 2])
    }

    func testAClickInAWindowThatChangedItsOwnSizeIsNoResize() async {
        let manager = makeManager()
        manager.settleInterval = .zero
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let neighbor = placer.frames[2]
        placer.frames[1]?.size.width -= 200   // the window shrank itself, then the user clicks into it
        manager.mousePressed { [placer] in placer.frames[$0] }
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2], neighbor, "the neighbor does not take the room of a resize nobody made")
    }

    func testAPressWhileAMovedWindowIsStillExpectedOnTheSpaceItLeftDoesNotCrash() async {
        // A regression: `tilingbud window --space 1 --follow` crashed the app (2026-12-05, `just live CLI`). The drag
        // of the move pressed the mouse while the window was still expected on the space it left and already on the
        // one it went to; the sizes at the press were collected with unique keys and trapped on the duplicate
        let manager = makeManager(managed: [1, 2])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        await run(manager, [window(1, space: 2, x: 0, focus: true), window(3, space: 2, x: 400), window(2, x: 400)],
                  spaces: [space(1, visible: false), space(2)])
        manager.mousePressed { [placer] in placer.frames[$0] }
        manager.mouseReleased(currentFrame: { [placer] in placer.frames[$0] })
        await manager.waitUntilIdle()
        XCTAssertNotNil(placer.frames[1])
    }

    func testTheEchoOfTheOwnPlacementIsIgnored() async {
        let manager = makeManager()
        manager.reshapeQuiet = .milliseconds(20)
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let calls = placer.calls.count
        placer.frames[1] = CGRect(x: 0, y: 25, width: 1000, height: 600)
        manager.windowFrameChanged(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.calls.count, calls, "a notification right after TilingBud placed the window is its own move")
    }

    func testNothingIsPlacedWhileTheButtonIsHeld() async {
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let calls = placer.calls.count
        mouseDown = true
        placer.frames[1] = CGRect(x: 50, y: 60, width: 500, height: 600)   // being dragged
        manager.windowFrameChanged(1)
        manager.windowFrameChanged(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.calls.count, calls, "the mouse release decides what the drag meant")
    }

    func testMacOSHoldingItsArrangementTeachesNothingAndGetsASecondAttempt() async {
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        let placed = placer.frames
        let fill = CGRect(x: 0, y: 25, width: 1000, height: 600)
        placer.frames[1] = fill
        placer.holdsOnce[1] = fill
        manager.windowFrameChanged(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames, placed, "back in its place at the second attempt")
        XCTAssertTrue(manager.reports.isEmpty, "not left floating as a window that does not fit")
        XCTAssertTrue(manager.tree(ofSpace: 1)?.contains(1) ?? false)
    }

    func testAWindowThatKeepsReshapingItselfIsLeftToOrdinaryPasses() async {
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400)])
        for _ in 0..<LayoutManager.restoreBudget {
            placer.frames[1] = CGRect(x: 0, y: 25, width: 900, height: 600)
            manager.windowFrameChanged(1)
            await manager.waitUntilIdle()
        }
        let calls = placer.calls.count
        placer.frames[1] = CGRect(x: 0, y: 25, width: 900, height: 600)
        manager.windowFrameChanged(1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.calls.count, calls, "no more restores within the budget's time")
    }

    func testADockedWindowMovedByMacOSGoesBackToItsEdgeAtOnce() async {
        let manager = reshapingManager(docked: ["Phone": .right])
        await run(manager, [window(1, x: 0, focus: true), window(2, x: 400), phone()])
        placer.frames[3] = CGRect(x: 0, y: 25, width: 500, height: 600)
        manager.windowFrameChanged(3)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[3], CGRect(x: 700, y: 25, width: 300, height: 300))
    }

    func testAFloatingWindowIsNotWatched() async {
        let manager = reshapingManager()
        await run(manager, [window(1, x: 0, focus: true), window(9, x: 400, app: "Free")])
        let calls = placer.calls.count
        manager.windowFrameChanged(42)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.calls.count, calls)
    }

    // MARK: Spaces and displays

    func testAWindowMovedToAnotherSpaceJoinsWithoutAnotherSnapshot() async {
        let manager = makeManager(managed: [1, 2])
        manager.retryInterval = .milliseconds(10)
        let both = [space(1), space(2)]
        await run(manager, [window(1), window(2, x: 500), window(3, space: 2)], spaces: both)
        let callsBefore = placer.calls.count
        // Dragged to the other display: one snapshot, then nothing changes any more
        await run(manager, [window(1), window(2, space: 2), window(3, space: 2)], spaces: both)
        let firstCall = placer.calls[callsBefore]
        XCTAssertEqual(firstCall[1], area, "the source closes its gap at once")
        XCTAssertNil(firstCall[2], "the window waits one pass on its new space")
        XCTAssertTrue(manager.tree(ofSpace: 2)?.contains(2) ?? false, "the waiting pass comes on its own")
    }

    func testHiddenAndFullScreenSpacesAreNotArranged() async {
        let manager = makeManager(managed: [1, 2, 3])
        await run(manager, [window(1, space: 2), window(2, space: 3)],
                  spaces: [space(1), space(2, visible: false), space(3, fullscreen: true)])
        XCTAssertEqual(placer.writes, 0)
        XCTAssertNil(manager.tree(ofSpace: 3))
    }

    func testADisplayChangePlacesEverythingAgain() async {
        let manager = makeManager()
        let windows = [window(1), window(2, x: 500)]
        await run(manager, windows)
        area = CGRect(x: 0, y: 25, width: 1600, height: 900)   // the space now shows on a larger display
        manager.invalidate()
        await manager.waitUntilIdle()
        assertFillsArea([1, 2])
        XCTAssertEqual(placer.frames[2]?.maxX, 1600)
    }

    // MARK: Minimum sizes and self-resizing windows

    func testAMinimumWidthIsLearnedAndTheNeighborAdapts() async {
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.minimumWidth[2] = 700
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.frames[2]?.width, 700)
        XCTAssertEqual(placer.frames[2]?.maxX, 1000, "the right window stays inside the screen")
        XCTAssertEqual(placer.frames[1]?.width, 300, "rearranged around the minimum in the corrective pass")
        XCTAssertTrue(manager.reports.isEmpty)
    }

    func testWindowsAreArrangedBesideADockedBar() async {
        let manager = makeManager()
        manager.barReservation = { _ in (.left, 54) }
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.frames[1]?.minX, area.minX + 54, "the bar's room stays free")
        XCTAssertEqual(placer.frames[2]?.maxX, area.maxX)
        XCTAssertEqual(LayoutManager.area(area, without: (.bottom, 18)), CGRect(x: area.minX, y: area.minY, width: area.width,
                                                                               height: area.height - 18))
    }

    func testADockedBarIsAsFarFromTheWindowsAsTheWindowsFromEachOther() async {
        let manager = makeManager()
        manager.mode = { _ in .stacked }
        manager.settings = LayoutSettings(innerGap: 8, outerGap: 0, stackBar: .off, layoutOuterGaps: [.stacked: 40])
        // The bar keeps the stack margin to the left edge and is 36 wide
        manager.barReservation = { _ in (.left, 40 + 36) }
        await run(manager, [window(1)])
        XCTAssertEqual(placer.frames[1]?.minX, area.minX + 40 + 36 + 8, "the inner gap after the bar, not the margin again")
        XCTAssertEqual(placer.frames[1]?.maxX, area.maxX - 40, "the margin at the other edges")
    }

    func testAWindowTakenOutComesBackToItsPlace() async {
        let manager = makeManager()
        let windows = [window(1, x: 0), window(2, x: 300), window(3, x: 600, focus: true)]
        await run(manager, windows)
        let before = placer.frames
        floating.setFloats(true, for: windows[0])
        await run(manager, windows)
        XCTAssertFalse(arranged(manager).contains(1))
        floating.setFloats(false, for: windows[0])
        await run(manager, windows)
        XCTAssertEqual(placer.frames[1], before[1], "back where it was, not beside the focused window")
        XCTAssertEqual(placer.frames[3], before[3])
    }

    func testAWindowBackFromAllSpacesComesBackToItsPlace() async {
        let manager = makeManager()
        let windows = [window(1, x: 0), window(2, x: 300), window(3, x: 600, focus: true)]
        await run(manager, windows)
        let before = placer.frames
        await run(manager, [window(1, x: 0, sticky: true), windows[1], windows[2]])
        XCTAssertFalse(arranged(manager).contains(1))
        await run(manager, windows)
        XCTAssertEqual(placer.frames[1], before[1], "back where it was, not beside the focused window")
    }

    func testEveryWindowOfASpaceWithTheLayoutOffFloats() async {
        let manager = makeManager(managed: [], floatingApps: ["Phone"])
        await run(manager, [window(1, app: "Phone"), window(2)], spaces: [space(1)])
        XCTAssertEqual(manager.windowLists[1]?.others, [1, 2], "nothing is arranged there, so every window floats")
        XCTAssertEqual(manager.barStates[1], SpaceBarState(mode: .off))
    }

    func testAWindowCountsAsPlacedOnlyAfterItsPlacementWorked() async {
        let manager = makeManager()
        XCTAssertFalse(manager.isPlaced(1))
        await run(manager, [window(1)])
        XCTAssertTrue(manager.isPlaced(1), "its Accessibility notification needs no second pass")
    }

    func testAWindowThatCouldNotBeReachedIsNotPlacedAndTriedAgain() async {
        let manager = makeManager()
        placer.unreachable = [1]
        await run(manager, [window(1)])
        XCTAssertFalse(manager.isPlaced(1), "its Accessibility notification still starts a pass")
        placer.unreachable = []
        await run(manager, [window(1)])
        XCTAssertTrue(manager.isPlaced(1))
        XCTAssertEqual(placer.frames[1], area)
    }

    func testAMinimumIsLearnedOnlyWhenTheWindowRefusesTheSameSizeTwice() async {
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.minimumWidth[2] = 700
        await run(manager, [window(1), window(2, x: 500)])
        let asksForWindow2 = placer.calls.compactMap { $0[2]?.width }
        XCTAssertEqual(Array(asksForWindow2.prefix(2)), [500, 500], "asked once more before the minimum counts")
        XCTAssertEqual(asksForWindow2.last, 700)
    }

    func testATerminalRoundingToItsGridGetsNoMinimumAndKeepsItsNeighbors() async {
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.grows[2] = 12
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.frames[1]?.width, 500, "the neighbor keeps its place")
        XCTAssertEqual(placer.frames[2]?.width, 512)
        let calls = placer.calls.count
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.calls.count, calls, "the rounded frame counts as placed, nothing is chased")
        XCTAssertTrue(manager.reports.isEmpty)
    }

    func testATerminalRoundingDownToItsGridStaysArranged() async {
        // Terminal takes a few points less than asked (1255 of 1258); it was floated as resizing itself
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.grows[2] = -7
        for _ in 0..<5 { await run(manager, [window(1), window(2, x: 500)]) }
        XCTAssertEqual(placer.frames[2]?.width, 493)
        XCTAssertTrue(manager.reports.isEmpty, "the rounded frame counts as placed, the window stays arranged")
    }

    func testAMinimumThatChangesIsLearnedWhenItRepeats() async {
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.holdsOnce[2] = CGRect(x: 500, y: 25, width: 700, height: 600)
        placer.minimumWidth[2] = 800
        await run(manager, [window(1), window(2, x: 500)])
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.frames[2]?.width, 800, "700 then 800 is no minimum yet, 800 twice is")
        XCTAssertEqual(placer.frames[1]?.width, 200)
    }

    func testAMinimumHeightInTheBottomPlaceStaysOnScreen() async {
        area = CGRect(x: 0, y: 25, width: 600, height: 1000)
        let manager = makeManager()
        await run(manager, [window(1)])
        placer.minimumHeight[2] = 700
        await run(manager, [window(1), window(2)])
        XCTAssertEqual(placer.frames[2]?.height, 700)
        XCTAssertEqual(placer.frames[2]?.maxY, 1025, "the bottom window grows upwards, not off screen")
        XCTAssertEqual(placer.frames[1]?.height, 300)
    }

    func testWindowsThatDoNotFitFloatAndReturnWhenThereIsRoom() async {
        let manager = makeManager()
        for id in 1...3 { placer.minimumWidth[id] = 600 }
        await run(manager, [window(1), window(2, x: 300)])
        await run(manager, [window(1), window(2, x: 300)])
        XCTAssertEqual(manager.reports.map(\.windowID), [2])
        XCTAssertEqual(manager.reports.first?.reason, .doesNotFit)
        await run(manager, [window(2, x: 300)])        // 1 closes: room for 2
        XCTAssertTrue(manager.reports.isEmpty)
        XCTAssertEqual(placer.frames[2]?.minX, 0)
    }

    func testAWindowThatCannotGrowToItsPlaceFloatsAfterTheSecondTry() async {
        let manager = makeManager()
        placer.maximumWidth[2] = 300
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.calls.compactMap { $0[2] }.count, 2, "asked once more, then left floating")
        XCTAssertEqual(manager.reports, [LayoutReport(windowID: 2, spaceID: 1, reason: .fixedSize)])
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertEqual(placer.frames[1]?.width, 1000, "the other window takes the space")
    }

    /// After a zoom, Word narrowed by about 230 pt per placement, and the layout left it floating after four
    func testAWindowThatComesCloserWithEveryPlacementGetsToItsPlace() async {
        let manager = makeManager()
        placer.frames[2] = CGRect(x: 0, y: 25, width: 3000, height: 600)
        placer.shrinksAtMost[2] = 230
        await run(manager, [window(1), window(2, x: 500)])
        XCTAssertTrue(manager.reports.isEmpty, "not floating")
        XCTAssertEqual(placer.frames[2]?.width ?? 0, placer.frames[1]?.width ?? 0, accuracy: 2, "the two share the width")
    }

    func testAWindowThatKeepsGrowingEndsUpFloatingWithAReport() async {
        let manager = makeManager()
        placer.grows[2] = 40
        for _ in 0..<6 { await run(manager, [window(1), window(2, x: 500)]) }
        XCTAssertLessThanOrEqual(placer.calls.count, 8, "bounded number of placements")
        XCTAssertEqual(manager.reports, [LayoutReport(windowID: 2, spaceID: 1, reason: .keepsResizing)])
        XCTAssertEqual(placer.frames[1]?.width, 1000, "the other window takes the space")
    }
}

@MainActor
final class LayoutMouseTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 600)

    private func window(_ id: Int, x: Double, focus: Bool = false, app: String = "App") -> Window {
        Window(id: id, pid: 1, app: app, title: "", space: 1, frame: Window.WindowFrame(x: x, y: 25, w: 300, h: 300),
               hasFocus: focus, state: .shown, isSticky: false)
    }

    /// Two windows side by side (or the given windows, all arranged at once), arranged; returns the manager and the placed frames
    private func arranged(windows: [Window]? = nil, autoBalance: Bool = false, dragKeepsPlace: Bool = true,
                          minimumWidths: [Int: CGFloat] = [:], in area: CGRect? = nil) async -> (LayoutManager, FakePlacer) {
        let area = area ?? self.area
        let placer = FakePlacer()
        placer.minimumWidth = minimumWidths
        let manager = LayoutManager(
            place: { placer.place($0) },
            readAttributes: { windows in
                Dictionary(uniqueKeysWithValues: windows.map {
                    ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false))
                })
            },
            area: { [area] _ in area }, policy: FloatingPolicy(), settle: .zero,
            currentFrame: { placer.frames[$0] })
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0, autoBalance: autoBalance, dragKeepsPlace: dragKeepsPlace)
        manager.settleInterval = .zero
        manager.mode = { _ in .bsp }
        manager.handle(SpaceSnapshot(spaces: [Space(id: 1, index: 1, label: "", type: .bsp, display: 1,
                                                    hasFocus: true, isVisible: true)],
                                     windows: windows ?? [window(1, x: 0, focus: true), window(2, x: 500, focus: false)]))
        await manager.waitUntilIdle()
        return (manager, placer)
    }

    func testDraggingTheDividerMovesTheSplitAndTheNeighborFollows() async {
        let (manager, placer) = await arranged()
        // The user drags the right edge of window 1 by 100 points; window 2 is untouched yet
        var frames = placer.frames
        frames[1]?.size.width += 100
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 600)
        XCTAssertEqual(placer.frames[2]?.minX, 600)
        XCTAssertEqual(placer.frames[2]?.width, 400)

        let writes = placer.writes
        manager.mouseReleased { placer.frames[$0] }    // released again, nothing moved
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.writes, writes, "stable: no further movement")
    }

    /// A quick drag ends before the snapshot reports that pressing the edge focused the window
    func testDraggingTheDividerOfAnUnfocusedWindowMovesTheSplit() async {
        let (manager, placer) = await arranged()
        var frames = placer.frames
        frames[2]?.origin.x -= 100
        frames[2]?.size.width += 100
        manager.mouseReleased(currentFrame: { frames[$0] }, pressed: 2)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 400)
        XCTAssertEqual(placer.frames[2]?.minX, 400)
    }

    /// `balance_space`: a divider dragged by hand goes back to equal areas
    func testBalancingGivesEqualAreasAgain() async {
        let (manager, placer) = await arranged()
        var frames = placer.frames
        frames[1]?.size.width += 100
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 600)

        XCTAssertTrue(manager.balance(spaceID: 1))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 500)
        XCTAssertEqual(placer.frames[2]?.width, 500)
        XCTAssertFalse(manager.balance(spaceID: 9), "a space that is not arranged")
    }

    /// A workspace switch while the button was held parked the window it went down in, in a lower corner: the release
    /// dropped it below all the others
    func testAWindowParkedWhileTheButtonIsHeldIsNotDropped() async {
        let (manager, placer) = await arranged()
        let before = placer.frames
        manager.mousePressed { placer.frames[$0] }
        let parked = { (id: Int) in
            Window(id: id, pid: 1, app: "App", title: "", space: 1, frame: Window.WindowFrame(x: 999, y: 593, w: 500, h: 600),
                   hasFocus: false, state: .otherSpace, isSticky: false)
        }
        manager.handle(SpaceSnapshot(spaces: [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false),
                                              Space(id: 2, index: 2, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)],
                                     windows: [parked(1), parked(2)]))
        await manager.waitUntilIdle()
        let frames = [1: parked(1).cgFrame, 2: parked(2).cgFrame]
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: 300, y: 300), pressed: 1)
        await manager.waitUntilIdle()

        manager.handle(SpaceSnapshot(spaces: [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)],
                                     windows: [window(1, x: 0, focus: true), window(2, x: 500)]))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], before[1], "side by side as before")
        XCTAssertEqual(placer.frames[2], before[2])
    }

    func testAWindowDroppedOntoTheSideOfAnotherIsInsertedThere() async {
        let (manager, placer) = await arranged()
        let target = placer.frames[2]!
        // Window 1 is dragged with its middle over the lower part of window 2 and released there
        var frames = placer.frames
        frames[1] = frames[1]?.centered(at: CGPoint(x: target.midX, y: target.maxY - 100))
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: target.midX, y: target.minY + 10))
        await manager.waitUntilIdle()
        // The column 1 left is gone, so 2 has the whole width; 1 is below it
        XCTAssertEqual(placer.frames[2], CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height / 2))
        XCTAssertEqual(placer.frames[1], CGRect(x: area.minX, y: area.midY, width: area.width, height: area.height / 2))
    }

    func testADropRebalancesWithAutoBalance() async {
        let (manager, placer) = await arranged(windows: [window(1, x: 0, focus: true), window(2, x: 400), window(3, x: 800)],
                                               autoBalance: true)
        // Three columns; 1 is dropped onto the lower half of 3: two columns remain, 3 and 1 share the right one
        let third = placer.frames[3]!
        var frames = placer.frames
        frames[1] = frames[1]?.centered(at: CGPoint(x: third.midX, y: third.maxY - 100))
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: third.midX, y: third.maxY - 10))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2]?.width ?? 0, area.width / 2, accuracy: 1, "two equal columns again")
        XCTAssertEqual(placer.frames[1]?.width ?? 0, area.width / 2, accuracy: 1)
        XCTAssertEqual(placer.frames[1]?.height ?? 0, area.height / 2, accuracy: 1)
    }

    func testAWindowDroppedWithItsMiddleOverTheMiddleOfAnotherExchangesPlacesWhereverThePointerIs() async {
        let (manager, placer) = await arranged()
        let first = placer.frames[1]!, second = placer.frames[2]!
        var frames = placer.frames
        frames[1] = frames[1]?.centered(at: CGPoint(x: second.midX, y: second.midY))
        // Grabbed at its title bar: the pointer is over the upper edge of 2, the window covers 2
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: second.midX, y: second.minY + 10))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], second)
        XCTAssertEqual(placer.frames[2], first)
    }

    func testAResizeIsNoDropAndAPreviewNeedsATarget() async {
        let (manager, placer) = await arranged()
        let second = placer.frames[2]!
        let right = placer.frames[1]!.centered(at: CGPoint(x: second.maxX - 100, y: second.midY))
        XCTAssertEqual(manager.dropPreview(of: 1, at: CGPoint(x: second.maxX - 100, y: second.minY + 10), frame: right)?.areas.first?.frame,
                       second, "where 1 goes: 2 takes the place 1 leaves, 1 the right half")
        XCTAssertNil(manager.dropPreview(of: 1, at: CGPoint(x: 10, y: second.midY), frame: placer.frames[1]), "over itself: back to its place")
        XCTAssertEqual(manager.managedWindow(at: CGPoint(x: second.midX, y: second.midY)), 2)

        // Dragging the right edge of 1 into 2 resizes, even with the pointer over 2
        var frames = placer.frames
        frames[1]?.size.width += 100
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: CGPoint(x: second.minX + 100, y: second.midY))
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 600)
    }

    func testAWindowMovedWithinItsSpaceKeepsThePlaceAndItsNeighborsMakeRoom() async {
        // A wide display: three columns side by side
        let (manager, placer) = await arranged(windows: [window(1, x: 0, app: "Safari"), window(2, x: 800, focus: true),
                                                         window(3, x: 1600, app: "Mail")],
                                               in: CGRect(x: 0, y: 25, width: 2400, height: 600))
        let before = placer.frames
        XCTAssertEqual(Set(before.values.map(\.height)), [600], "three columns")
        var frames = placer.frames
        frames[2]?.origin.x -= 100
        let pointer = CGPoint(x: frames[2]!.midX, y: frames[2]!.midY)
        let preview = manager.dropPreview(of: 2, at: pointer, frame: frames[2])
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 2)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[2]?.minX ?? 0, (before[2]?.minX ?? 0) - 100, accuracy: 1, "where it was let go")
        XCTAssertEqual(placer.frames[2]?.width ?? 0, before[2]?.width ?? 0, accuracy: 1, "its size stays")
        XCTAssertEqual(placer.frames[1]?.width ?? 0, (before[1]?.width ?? 0) - 100, accuracy: 1, "the window in front gives room")
        XCTAssertEqual(placer.frames[3]?.width ?? 0, (before[3]?.width ?? 0) + 100, accuracy: 1, "the window behind takes it")
        XCTAssertEqual(preview?.areas, [DropPreview.Area(frame: placer.frames[1]!, text: "Safari gets narrower"),
                                        DropPreview.Area(frame: placer.frames[3]!, text: "Mail gets wider")],
                       "the preview marks the windows that make room, each with what happens to it")
    }

    /// Chrome dragged below iTerm marked the lower half of iTerm's place, while iTerm was marked wider, over the column
    /// Chrome leaves; with many windows an area for every window that changed was unreadable
    func testTheDropPreviewFillsWhereTheWindowGoesAndOutlinesWhatItGoesBeside() async {
        let (manager, placer) = await arranged(windows: [window(1, x: 0, app: "Safari"), window(2, x: 800, app: "iTerm"),
                                                         window(3, x: 1600, focus: true, app: "Chrome")],
                                               in: CGRect(x: 0, y: 25, width: 2400, height: 600))
        let target = placer.frames[2]!
        var frames = placer.frames
        frames[3] = frames[3]?.centered(at: CGPoint(x: target.midX, y: target.maxY - 100))
        let pointer = CGPoint(x: target.midX, y: frames[3]!.minY + 10)
        let preview = manager.dropPreview(of: 3, at: pointer, frame: frames[3])
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 3)
        await manager.waitUntilIdle()

        XCTAssertEqual(preview?.areas, [DropPreview.Area(frame: placer.frames[3]!, text: "Insert below iTerm"),
                                        DropPreview.Area(frame: placer.frames[2]!, text: "", style: .outline)],
                       "the dragged window's area where it goes, and iTerm outlined where it will be; Safari is not marked")
    }

    func testASwapOutlinesOnlyThePlaceTheWindowTakes() async {
        let (manager, placer) = await arranged(windows: [window(1, x: 0, app: "Safari"), window(2, x: 800, app: "iTerm"),
                                                         window(3, x: 1600, focus: true, app: "Chrome")],
                                               in: CGRect(x: 0, y: 25, width: 2400, height: 600))
        let target = placer.frames[1]!
        let dragged = placer.frames[3]!.centered(at: CGPoint(x: target.midX, y: target.midY))
        XCTAssertEqual(manager.dropPreview(of: 3, at: CGPoint(x: target.midX, y: dragged.minY + 10), frame: dragged)?.areas,
                       [DropPreview.Area(frame: target, text: "Swap with Safari", style: .outline)])
    }

    /// Two rows of two windows on a tall area, with the windows by row from the top left
    private func twoRows() async -> (LayoutManager, FakePlacer, rows: [[Int]]) {
        let (manager, placer) = await arranged(windows: [window(1, x: 0, focus: true), window(2, x: 100), window(3, x: 200),
                                                         window(4, x: 300)],
                                               in: CGRect(x: 0, y: 25, width: 1000, height: 1600))
        let rows = Dictionary(grouping: placer.frames.keys) { placer.frames[$0]!.minY }
            .sorted { $0.key < $1.key }
            .map { $0.value.sorted { placer.frames[$0]!.minX < placer.frames[$1]!.minX } }
        return (manager, placer, rows)
    }

    /// Three rows, and the window at the top left wanted on the left over the whole height: every drop only split the
    /// window under the pointer
    func testTheWindowAtTheTopLeftPushedOverTheLeftEdgeGoesLeftOfAllRows() async {
        let (manager, placer, rows) = await twoRows()
        XCTAssertEqual(rows.map(\.count), [2, 2], "two rows of two")
        let pushed = rows[0][0]
        var frames = placer.frames
        // About halfway over the left edge of the area
        frames[pushed] = frames[pushed]?.centered(at: CGPoint(x: -20, y: frames[pushed]!.midY))
        let pointer = CGPoint(x: 10, y: frames[pushed]!.minY + 10)
        XCTAssertEqual(manager.dropPreview(of: pushed, at: pointer, frame: frames[pushed])?.areas.first?.text,
                       "Insert left of all windows")
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: pushed)
        await manager.waitUntilIdle()

        let column = placer.frames[pushed]!
        XCTAssertEqual(column.minX, 0)
        XCTAssertEqual(column.minY, 25)
        XCTAssertEqual(column.height, 1600, "the whole height")
        XCTAssertEqual(column.width, 1000 / 3, accuracy: 1, "one column against the two of the rows")
        let others = rows.flatMap { $0 }.filter { $0 != pushed }
        XCTAssertTrue(others.allSatisfy { placer.frames[$0]!.minX >= column.maxX - 1 }, "the rows are right of it")
        XCTAssertEqual(placer.frames[rows[1][0]]?.minY, placer.frames[rows[1][1]]?.minY, "the lower row keeps its two windows side by side")
    }

    func testAWindowInTheLowerStripOfAWindowGoesBelowItsWholeRow() async {
        let (manager, placer, rows) = await twoRows()
        let dragged = rows[1][0], target = placer.frames[rows[0][1]]!
        var frames = placer.frames
        frames[dragged] = frames[dragged]?.centered(at: CGPoint(x: target.midX, y: target.maxY - 20))
        let pointer = CGPoint(x: target.midX, y: frames[dragged]!.minY + 10)
        XCTAssertEqual(manager.dropPreview(of: dragged, at: pointer, frame: frames[dragged])?.areas.map(\.text),
                       ["Insert below these 2 windows", ""], "the area it gets and the outline of the row")
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: dragged)
        await manager.waitUntilIdle()

        let row = placer.frames[dragged]!
        XCTAssertEqual(row.minX, 0)
        XCTAssertEqual(row.width, 1000, "the whole width of the upper row")
        XCTAssertEqual(row.minY, placer.frames[rows[0][0]]!.maxY, accuracy: 1, "right below the upper row")
        XCTAssertEqual(placer.frames[rows[0][0]]?.minY, placer.frames[rows[0][1]]?.minY, "the upper row keeps its two windows")
    }

    /// Calendar dragged next to Safari: the preview marked the places without the windows' minimum sizes, so its
    /// areas lay beside the windows and over each other, and the swap then gave other widths than shown
    func testTheDropPreviewKeepsTheMinimumSizesTheWindowsWillGet() async {
        let (manager, placer) = await arranged(windows: [window(1, x: 0, app: "Safari"), window(2, x: 800, app: "Calendar"),
                                                         window(3, x: 1600, focus: true, app: "Mail")],
                                               minimumWidths: [3: 1000], in: CGRect(x: 0, y: 25, width: 2400, height: 600))
        XCTAssertEqual(placer.frames[3]?.width, 1000, "Mail is no narrower than it can be")
        for (pointer, zone) in [(CGPoint(x: placer.frames[3]!.midX, y: placer.frames[3]!.midY), "swap"),
                                (CGPoint(x: placer.frames[2]!.minX + 150, y: placer.frames[2]!.midY), "insert")] {
            var frames = placer.frames
            frames[1] = frames[1]?.centered(at: pointer)
            let areas = manager.dropPreview(of: 1, at: pointer, frame: frames[1])?.areas ?? []
            XCTAssertFalse(areas.isEmpty, zone)
            for (index, area) in areas.enumerated() {
                XCTAssertGreaterThanOrEqual(area.frame.width, area.text.hasPrefix("Mail") ? 1000 : 0, "\(zone): \(area.text)")
                for other in areas.dropFirst(index + 1) {
                    XCTAssertFalse(area.frame.intersection(other.frame).width > 1, "\(zone): \(area.text) over \(other.text)")
                }
            }
        }
        let target = placer.frames[3]!
        var frames = placer.frames
        let pointer = CGPoint(x: target.midX, y: target.midY)
        frames[1] = frames[1]?.centered(at: pointer)
        let preview = manager.dropPreview(of: 1, at: pointer, frame: frames[1])
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 1)
        await manager.waitUntilIdle()
        for area in preview?.areas ?? [] {
            XCTAssertTrue(placer.frames.values.contains(area.frame), "\(area.text) is marked where it will be: \(area.frame)")
        }
    }

    /// Reminders, above Notes, dragged beside Safari in a full space was asked to be 0 points wide and left floating
    /// over Notes, while the preview showed nothing for it
    func testADropThatDoesNotFitIsShownAndPutsTheWindowBack() async {
        // 1 above 2 on the left, 3 on the right, each as narrow as it can be
        let (manager, placer) = await arranged(windows: [window(1, x: 0, app: "Reminders"), window(2, x: 500, focus: true, app: "Notes"),
                                                         window(3, x: 600, app: "Safari")],
                                               minimumWidths: [1: 300, 2: 400, 3: 600])
        let before = placer.frames
        XCTAssertEqual(before[1]?.maxY, before[2]?.minY, "1 above 2")
        let target = before[3]!
        var frames = before
        let pointer = CGPoint(x: target.minX + 20, y: target.midY)
        frames[1] = frames[1]?.centered(at: pointer)
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames, before, "back to its place, nothing floats")
        XCTAssertEqual(Set(manager.windowLists.values.flatMap(\.arranged)), [1, 2, 3], "all three stay arranged")

        // The minimum sizes are known now: the next drag there says so before the release
        XCTAssertEqual(manager.dropPreview(of: 1, at: pointer, frame: frames[1]),
                       DropPreview(area: target, text: "Reminders does not fit here"))
    }

    func testAWindowDraggedOverTheWindowItIsBelowIsNoDrop() async {
        // 1 above 2 on the left, 3 on the right
        let (manager, placer) = await arranged(windows: [window(1, x: 0), window(2, x: 500, focus: true), window(3, x: 600)])
        let upper = placer.frames[1]!, lower = placer.frames[2]!
        XCTAssertEqual(upper.maxY, lower.minY, "1 above 2")
        let dragged = placer.frames[2]!
        XCTAssertNil(manager.dropTarget(of: 2, frame: dragged.centered(at: CGPoint(x: upper.midX, y: upper.maxY - 10))),
                     "below 1 is where 2 is already")
        XCTAssertEqual(manager.dropTarget(of: 2, frame: dragged.centered(at: CGPoint(x: upper.midX, y: upper.minY + 60)))?.zone,
                       .side(.north), "above 1 is a place")
    }

    func testAWindowMovedTowardsTheBorderShrinksAwayFromItsNeighbor() async {
        let (manager, placer) = await arranged()
        let home = placer.frames[1]!
        var frames = placer.frames
        frames[1]?.origin.x -= 50       // 1 is the left window: its edge to 2 follows, its edge at the border stays
        let pointer = CGPoint(x: frames[1]!.midX, y: frames[1]!.midY)
        XCTAssertNotNil(manager.dropPreview(of: 1, at: pointer, frame: frames[1]))
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.minX, home.minX)
        XCTAssertEqual(placer.frames[1]?.width ?? 0, home.width - 50, accuracy: 1)
    }

    func testWithDragKeepsPlaceOffAMovedWindowGoesBack() async {
        let (manager, placer) = await arranged(dragKeepsPlace: false)
        let home = placer.frames[1]
        var frames = placer.frames
        frames[1]?.origin.x -= 50
        let pointer = CGPoint(x: frames[1]!.midX, y: frames[1]!.midY)
        XCTAssertNil(manager.dropPreview(of: 1, at: pointer, frame: frames[1]))
        manager.mouseReleased(currentFrame: { frames[$0] }, pointer: pointer, pressed: 1)
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], home)
    }

    func testAWindowDraggedAwaySnapsBack() async {
        let (manager, placer) = await arranged()
        let home = placer.frames[1]
        var frames = placer.frames
        frames[1]?.origin = CGPoint(x: 200, y: 200)
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1], home)
    }

    func testNothingHappensWhenNothingMovedOrRightAfterAPlacement() async {
        let (manager, placer) = await arranged()
        let writes = placer.writes
        manager.mouseReleased { placer.frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.writes, writes)

        manager.settleInterval = .seconds(10)           // the windows were placed a moment ago
        var frames = placer.frames
        frames[1]?.size.width += 100
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.writes, writes, "an app still settling is not mistaken for the user")
    }

    func testAnotherWindowThatResizedItselfIsPlacedAgainNotTakenAsADrag() async {
        let (manager, placer) = await arranged()
        let home = placer.frames[2]
        var frames = placer.frames
        frames[2]?.size.width += 300                    // window 2 (not focused) grew by itself
        manager.mouseReleased { frames[$0] }
        await manager.waitUntilIdle()
        XCTAssertEqual(placer.frames[1]?.width, 500, "the split did not move")
        XCTAssertEqual(placer.frames[2], home)
    }

    func testTheEdgeThatMovedMostWins() {
        let old = CGRect(x: 0, y: 0, width: 500, height: 600)
        XCTAssertEqual(LayoutManager.draggedEdge(from: old, to: CGRect(x: 0, y: 0, width: 560, height: 610))?.0, .east)
        XCTAssertEqual(LayoutManager.draggedEdge(from: old, to: CGRect(x: -40, y: 0, width: 540, height: 600))?.0, .west)
        XCTAssertEqual(LayoutManager.draggedEdge(from: old, to: CGRect(x: 0, y: 30, width: 500, height: 570))?.1, -30,
                       "the top edge moved down: the window shrank to the north")
        XCTAssertNil(LayoutManager.draggedEdge(from: old, to: old))
    }
}

/// The windows the layouts arrange now, on every space
@MainActor
private func arranged(_ manager: LayoutManager) -> Set<Int> {
    Set(manager.windowLists.values.flatMap(\.arranged))
}
