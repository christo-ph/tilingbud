// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FocusHistoryTests.swift
//  TilingBudTests
//
//  Tests for the focus history: order, closed and moved windows.
//

import XCTest
@testable import TilingBud

private func window(_ id: Int, space: Int = 1, x: Double = 0, focus: Bool = false, app: String = "App",
                    sticky: Bool = false) -> Window {
    Window(id: id, pid: id * 10, app: app, title: "", space: space, frame: Window.WindowFrame(x: x, y: 0, w: 500, h: 500),
           hasFocus: focus, state: .shown, isSticky: sticky)
}

@MainActor
final class FocusHistoryTests: XCTestCase {

    func testFocusOrderMostRecentFirst() {
        let history = SpaceFocusHistory(minimumSide: 300)
        history.record([window(1, focus: true), window(2)])
        history.record([window(1, focus: true), window(2)])
        history.record([window(1), window(2, focus: true)])
        XCTAssertEqual(history.focusOrder, [2, 1])
    }

    func testClosedWindowsLeaveAndMovedWindowsNoLongerStandForTheirOldSpace() {
        let history = SpaceFocusHistory(minimumSide: 300)
        history.record([window(1, focus: true), window(2)])
        history.record([window(1), window(2, focus: true)])
        history.record([window(2, focus: true)])
        XCTAssertEqual(history.focusOrder, [2], "window 1 closed")

        history.record([window(2, space: 5)])
        XCTAssertNil(history.lastFocused(onSpace: 1), "window 2 moved to space 5")
    }
}
