// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowDragTests.swift
//  TilingBudTests
//
//  Dragging windows with a modifier key held: the settings, which presses are taken and the frames a drag gives.
//

import XCTest
@testable import TilingBud

@MainActor
final class WindowDragTests: XCTestCase {

    private func parse(_ text: String) -> (config: KeyboardConfig, issues: [ConfigIssue]) {
        KeyboardConfig.parse(TOMLLite.parse(text).table("keyboard"))
    }

    func testTheSettingsAreRead() {
        let result = parse("[keyboard]\ndrag_windows = true\ndrag_modifier = \"control_command\"\nright_drag = \"none\"\n")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertTrue(result.config.dragWindows)
        XCTAssertEqual(result.config.dragModifier, .controlCommand)
        XCTAssertEqual(result.config.rightDrag, RightDrag.none)
        let defaults = parse("").config
        XCTAssertFalse(defaults.dragWindows, "off by default")
        XCTAssertEqual(defaults.dragModifier, .option)
        XCTAssertEqual(defaults.rightDrag, .resize)
        XCTAssertEqual(parse("[keyboard]\ndrag_modifier = \"alt\"\nright_drag = 1\n").issues.count, 2)
    }

    func testOnlyTheModifierAloneCounts() {
        XCTAssertTrue(DragModifier.option.isHeld(in: [.maskAlternate, .maskAlphaShift]), "Caps Lock does not matter")
        XCTAssertFalse(DragModifier.option.isHeld(in: [.maskAlternate, .maskShift]), "another modifier with it")
        XCTAssertFalse(DragModifier.option.isHeld(in: []))
        XCTAssertTrue(DragModifier.controlCommand.isHeld(in: [.maskControl, .maskCommand]))
        XCTAssertFalse(DragModifier.controlCommand.isHeld(in: [.maskControl]))
    }

    func testAMoveAddsThePointersWay() {
        let drag = WindowDrag(kind: .move, startPointer: CGPoint(x: 100, y: 100), startFrame: CGRect(x: 50, y: 60, width: 400, height: 300))
        XCTAssertEqual(drag.frame(at: CGPoint(x: 130, y: 80)), CGRect(x: 80, y: 40, width: 400, height: 300))
    }

    func testAResizeMovesTheNearestCornerAndKeepsAMinimum() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertEqual(WindowDrag.resize(at: CGPoint(x: 350, y: 250), in: frame), .resize(left: false, top: false))
        XCTAssertEqual(WindowDrag.resize(at: CGPoint(x: 20, y: 20), in: frame), .resize(left: true, top: true))

        let bottomRight = WindowDrag(kind: .resize(left: false, top: false), startPointer: CGPoint(x: 350, y: 250), startFrame: frame)
        XCTAssertEqual(bottomRight.frame(at: CGPoint(x: 400, y: 270)), CGRect(x: 0, y: 0, width: 450, height: 320))
        let topLeft = WindowDrag(kind: .resize(left: true, top: true), startPointer: CGPoint(x: 20, y: 20), startFrame: frame)
        XCTAssertEqual(topLeft.frame(at: CGPoint(x: 0, y: 10)), CGRect(x: -20, y: -10, width: 420, height: 310), "the bottom right corner stays")
        XCTAssertEqual(topLeft.frame(at: CGPoint(x: 1000, y: 1000)), CGRect(x: 280, y: 220, width: 120, height: 80))
    }

    func testPressesWithTheModifierAreTakenUntilTheButtonGoesUp() {
        let target = WindowDragger.Target(windowID: 7, pid: 42, frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let dragger = WindowDragger(windowAt: { _ in target }, makeControl: { _, _ in nil }, usesEventTap: false)
        var started: [(Int, Bool)] = []
        dragger.onStarted = { id, _, moves in started.append((id, moves)) }
        var config = KeyboardConfig(); config.dragWindows = true
        dragger.apply(KeyboardConfig())   // off: nothing is taken
        XCTAssertFalse(dragger.handle(.leftMouseDown, location: .zero, flags: .maskAlternate))

        config.rightDrag = .none
        dragger.apply(config)
        XCTAssertFalse(dragger.handle(.leftMouseDown, location: .zero, flags: []), "without the modifier the app gets the click")
        XCTAssertFalse(dragger.handle(.rightMouseDown, location: .zero, flags: .maskAlternate), "right drags are off")
        XCTAssertTrue(dragger.handle(.leftMouseDown, location: CGPoint(x: 10, y: 10), flags: .maskAlternate))
        XCTAssertTrue(dragger.isDragging)
        XCTAssertTrue(dragger.handle(.leftMouseDragged, location: CGPoint(x: 30, y: 10), flags: []), "the key may be let go during the drag")
        XCTAssertFalse(dragger.handle(.rightMouseUp, location: .zero, flags: []), "the other button is not part of it")
        XCTAssertTrue(dragger.handle(.leftMouseUp, location: CGPoint(x: 40, y: 10), flags: []))
        XCTAssertFalse(dragger.isDragging)
        XCTAssertEqual(started.map(\.0), [7])
        XCTAssertEqual(started.map(\.1), [true])
    }
}
