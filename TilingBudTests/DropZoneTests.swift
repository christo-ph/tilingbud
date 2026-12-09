// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DropZoneTests.swift
//  TilingBudTests
//
//  Tests for dropping a dragged window onto another one: the zones of the target, the preview areas, and the preview
//  controller that follows a drag only between mouse-down and mouse-up.
//

import XCTest
@testable import TilingBud

final class DropZoneTests: XCTestCase {

    private let target = CGRect(x: 100, y: 100, width: 400, height: 200)

    func testTheMiddleExchangesPlaces() {
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 300, y: 200), in: target), .swap)
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 221, y: 161), in: target), .swap, "just inside the middle")
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 300, y: 245), in: target), .side(.south), "a bit below the middle is the lower part already")
    }

    func testTheTrianglesSplitTheTargetOnTheirSide() {
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 110, y: 200), in: target), .side(.west))
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 490, y: 200), in: target), .side(.east))
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 300, y: 105), in: target), .side(.north))
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 300, y: 295), in: target), .side(.south))
        XCTAssertEqual(DropZone.zone(at: CGPoint(x: 130, y: 105), in: target), .side(.north), "near a corner the nearer edge in shares wins")
        XCTAssertNil(DropZone.zone(at: CGPoint(x: 50, y: 50), in: target))
    }

    func testTheAnchorIsTheDraggedWindowsMiddleKeptInsideTheArea() {
        let area = CGRect(x: 0, y: 25, width: 1000, height: 600)
        XCTAssertEqual(DropZone.anchor(of: CGRect(x: 100, y: 100, width: 400, height: 200), in: area), CGPoint(x: 300, y: 200))
        XCTAssertEqual(DropZone.anchor(of: CGRect(x: -600, y: 100, width: 400, height: 200), in: area), CGPoint(x: 0, y: 200),
                       "pushed over the left edge: it points at the edge")
        XCTAssertEqual(DropZone.anchor(of: CGRect(x: 100, y: 500, width: 400, height: 600), in: area), CGPoint(x: 300, y: 624))
    }

    func testTheEdgeStripIsAShareOfTheTargetAndAtMost150Points() {
        // 400 × 200: 60 points along the left and right edges, 30 along the top and bottom
        XCTAssertEqual(DropZone.edgeStrip(at: CGPoint(x: 130, y: 200), in: target), .west)
        XCTAssertNil(DropZone.edgeStrip(at: CGPoint(x: 170, y: 200), in: target), "on the left side, outside the strip")
        XCTAssertEqual(DropZone.edgeStrip(at: CGPoint(x: 300, y: 290), in: target), .south)
        XCTAssertNil(DropZone.edgeStrip(at: CGPoint(x: 300, y: 200), in: target), "the middle")
        XCTAssertNil(DropZone.edgeStrip(at: CGPoint(x: 50, y: 50), in: target), "outside")
        let wide = CGRect(x: 0, y: 0, width: 2000, height: 600)
        XCTAssertEqual(DropZone.edgeStrip(at: CGPoint(x: 140, y: 300), in: wide), .west)
        XCTAssertNil(DropZone.edgeStrip(at: CGPoint(x: 160, y: 300), in: wide), "never wider than 150 points")
    }

    func testTheExplanationSaysWhatHappens() {
        XCTAssertEqual(DropZone.swap.explanation(targetApp: "Safari", windowCount: 3), "Swap with Safari")
        XCTAssertEqual(DropZone.side(.south).explanation(targetApp: "Safari", windowCount: 3), "Insert below Safari")
        XCTAssertEqual(DropZone.beside(.west, windows: [1, 2, 3]).explanation(targetApp: "Safari", windowCount: 3),
                       "Insert left of all windows")
        XCTAssertEqual(DropZone.beside(.south, windows: [1, 2]).explanation(targetApp: "Safari", windowCount: 3),
                       "Insert below these 2 windows")
    }

    /// "Insert right of Calendar" in a narrow area broke "Calendar" in the middle of the word
    @MainActor
    func testAWordWiderThanTheAreaGetsASmallerSizeInsteadOfBeingBroken() {
        let font = { (size: CGFloat) in NSFont.systemFont(ofSize: size, weight: .semibold) }
        XCTAssertEqual(DropPreviewAreaView.textSize(for: "Safari moves", width: 400), DropPreviewAreaView.largestTextSize)
        let size = DropPreviewAreaView.textSize(for: "Insert right of Calendar", width: 80)
        XCTAssertLessThan(size, DropPreviewAreaView.largestTextSize)
        XCTAssertLessThanOrEqual("Calendar".size(withAttributes: [.font: font(size)]).width + 6, 80,
                                 "the longest word fits, with the text field's padding")
        XCTAssertEqual(DropPreviewAreaView.textSize(for: "Calendar", width: 5), DropPreviewAreaView.smallestTextSize,
                       "never smaller than readable")
    }
}

@MainActor
private final class FakePreview: DropPreviewOverlay {
    private(set) var shown: [CGRect?] = []
    private(set) var texts: [String] = []
    func show(_ preview: DropPreview?) {
        shown.append(preview?.areas.first?.frame)
        if let text = preview?.areas.first?.text { texts.append(text) }
    }
}

@MainActor
final class DropPreviewControllerTests: XCTestCase {

    func testAPreviewFollowsAMovedWindowOnlyDuringTheDrag() async {
        let placer = FakePlacer()
        let manager = LayoutManager(
            place: { placer.place($0) },
            readAttributes: { windows in Dictionary(uniqueKeysWithValues: windows.map {
                ($0.id, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)) }) },
            area: { _ in CGRect(x: 0, y: 0, width: 1000, height: 600) }, policy: FloatingPolicy(), settle: .zero,
            currentFrame: { placer.frames[$0] })
        manager.settings = LayoutSettings(innerGap: 0, outerGap: 0)
        manager.mode = { _ in .bsp }
        func window(_ id: Int, x: Double) -> Window {
            Window(id: id, pid: id, app: "App", title: "", space: 1, frame: Window.WindowFrame(x: x, y: 0, w: 300, h: 300),
                   hasFocus: id == 1, state: .shown, isSticky: false)
        }
        manager.handle(SpaceSnapshot(spaces: [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)],
                                     windows: [window(1, x: 0), window(2, x: 500)]))
        await manager.waitUntilIdle()

        let overlay = FakePreview()
        var frames = placer.frames
        var following = 0
        let controller = DropPreviewController(layout: manager, overlay: overlay, currentFrame: { frames[$0] },
                                               followDrags: { _ in following += 1; return { following -= 1 } })
        controller.mouseDown(at: CGPoint(x: 900, y: 590))   // inside the place of 2
        XCTAssertTrue(controller.isFollowing)
        controller.mouseUp()
        XCTAssertFalse(controller.isFollowing)
        XCTAssertEqual(following, 0, "the drag monitor is removed")

        controller.mouseDown(at: CGPoint(x: 250, y: 10))    // the title bar of 1
        controller.mouseDragged(to: CGPoint(x: 260, y: 10))
        XCTAssertEqual(overlay.shown.last ?? nil, nil, "not moved yet: no preview")
        frames[1] = frames[1]?.centered(at: CGPoint(x: 950, y: 300))
        controller.mouseDragged(to: CGPoint(x: 950, y: 10))
        XCTAssertEqual(overlay.shown.last ?? nil, CGRect(x: 500, y: 0, width: 500, height: 600),
                       "where 1 goes: 2 takes the place 1 leaves, 1 the right half")
        XCTAssertEqual(overlay.texts.last, "Insert right of App")
        controller.mouseUp()
        XCTAssertEqual(overlay.shown.last ?? nil, nil, "hidden on mouse-up")
        XCTAssertFalse(controller.isFollowing)

        // A press on the edge between 1 and 2 lands in 2, but 1 is the window that grows
        frames = placer.frames
        controller.mouseDown(at: CGPoint(x: 503, y: 300))
        frames[1]?.size.width += 100
        controller.mouseDragged(to: CGPoint(x: 603, y: 300))
        XCTAssertEqual(controller.dragged, 1)
        XCTAssertEqual(overlay.texts.last, "60 % of the width", "the bsp split follows the edge")
        controller.mouseUp()
    }
}

final class DropPreviewTests: XCTestCase {

    func testThePreviewMarksEveryOtherWindowThatChanges() {
        let before = [1: CGRect(x: 0, y: 0, width: 400, height: 600), 2: CGRect(x: 400, y: 0, width: 400, height: 600),
                      3: CGRect(x: 800, y: 0, width: 400, height: 300), 4: CGRect(x: 800, y: 300, width: 400, height: 300)]
        var after = before
        after[1]?.origin.x = 100                                  // moved along
        after[3] = CGRect(x: 800, y: 0, width: 400, height: 200)  // shorter
        after[4] = CGRect(x: 800, y: 200, width: 400, height: 400) // taller
        after[2]?.origin.x = 300                                  // the dragged window: never marked
        let preview = DropPreview.changes(from: before, to: after, moved: 2, apps: [1: "Safari", 3: "Mail", 4: "Notes"])
        XCTAssertEqual(preview?.areas, [DropPreview.Area(frame: after[1]!, text: "Safari moves"),
                                        DropPreview.Area(frame: after[3]!, text: "Mail gets shorter"),
                                        DropPreview.Area(frame: after[4]!, text: "Notes gets taller")],
                       "in reading order, without the moved window and the unchanged one")
        XCTAssertNil(DropPreview.changes(from: before, to: before, moved: 2, apps: [:]), "nothing changes: nothing to show")
    }
}

extension CGRect {
    /// The frame moved so that its middle is at `point`: a dragged window whose middle, the anchor of a drop, is there
    func centered(at point: CGPoint) -> CGRect {
        CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }
}
