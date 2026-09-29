// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PointerFollowerTests.swift
//  TilingBudTests
//
//  The pointer follows the focus to another display, never within one, and only when enabled. Nothing moves the
//  real pointer: location, move and display bounds are fakes.
//

import XCTest
@testable import TilingBud

@MainActor
final class PointerFollowerTests: XCTestCase {

    private var pointer = CGPoint(x: 100, y: 100)
    private var moves: [CGPoint] = []
    private let bounds = ["D1": CGRect(x: 0, y: 0, width: 1000, height: 800), "D2": CGRect(x: 1000, y: 0, width: 600, height: 400)]

    private func makeFollower() -> PointerFollower {
        PointerFollower(pointerLocation: { [unowned self] in pointer },
                        movePointer: { [unowned self] in moves.append($0); pointer = $0 },
                        displayBounds: { [bounds] in bounds[$0] },
                        isStandIn: { $0 == "D2" && self.standIn })
    }

    /// D2 is the stand-in macOS shows while the only monitor wakes
    private var standIn = false

    /// Space 1 on display D1, space 2 on D2; `focus` names the focused space, `window` a focused window on it
    private func snapshot(focus spaceID: Int, window frame: Window.WindowFrame? = nil) -> SpaceSnapshot {
        let spaces = [1, 2].map { id in
            Space(id: id, index: id, label: "", type: .float, display: id, hasFocus: id == spaceID,
                  isVisible: true, displayPosition: 1, displayIdentifier: "D\(id)")
        }
        let windows = frame.map { [Window(id: 7, pid: 1, app: "App", title: "", space: spaceID, frame: $0, hasFocus: true,
                                           state: .shown, isSticky: false)] } ?? []
        return SpaceSnapshot(spaces: spaces, windows: windows)
    }

    /// After the monitor woke, the pointer was in the top left corner: it went to the middle of the stand-in
    func testThePointerStaysWhileTheMonitorsSpacesAreOnTheStandIn() {
        standIn = true
        let follower = makeFollower()
        follower.handle(snapshot(focus: 1))
        follower.handle(snapshot(focus: 2))
        follower.handle(snapshot(focus: 1))
        XCTAssertEqual(moves, [], "neither to the stand-in nor back")
    }

    func testThePointerGoesToTheFocusedWindowOnTheOtherDisplay() {
        let follower = makeFollower()
        follower.handle(snapshot(focus: 1))
        follower.handle(snapshot(focus: 2, window: .init(x: 1100, y: 50, w: 200, h: 100)))
        XCTAssertEqual(moves, [CGPoint(x: 1200, y: 100)])
    }

    func testWithoutAWindowThePointerGoesToTheMiddleOfTheDisplay() {
        let follower = makeFollower()
        follower.handle(snapshot(focus: 1))
        follower.handle(snapshot(focus: 2))
        XCTAssertEqual(moves, [CGPoint(x: 1300, y: 200)])
    }

    func testNothingMovesWithinOneDisplayWhenAlreadyThereOrWhenOff() {
        let follower = makeFollower()
        follower.handle(snapshot(focus: 1))
        follower.handle(snapshot(focus: 1, window: .init(x: 500, y: 500, w: 100, h: 100)))
        XCTAssertEqual(moves, [], "same display")

        pointer = CGPoint(x: 1050, y: 50)
        follower.handle(snapshot(focus: 2))
        XCTAssertEqual(moves, [], "the pointer is on that display already")

        follower.isEnabled = false
        pointer = CGPoint(x: 1050, y: 50)
        follower.handle(snapshot(focus: 1))
        XCTAssertEqual(moves, [], "switched off")
    }
}
