// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SnapshotTests.swift
//  TilingBudTests
//
//  Tests for the snapshot type and the default snapshot composition.
//

import XCTest
@testable import TilingBud

private func space(id: Int, index: Int) -> Space {
    Space(id: id, index: index, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false)
}

private func window(id: Int, space: Int, sticky: Bool = false) -> Window {
    Window(
        id: id, pid: 1, app: "App", title: "", space: space,
        frame: Window.WindowFrame(x: 0, y: 0, w: 100, h: 100),
        hasFocus: false, state: .shown, isSticky: sticky)
}

final class SnapshotTests: XCTestCase {

    func testWindowsForSpaceIncludeStickyOnes() {
        let snapshot = SpaceSnapshot(
            spaces: [],
            windows: [window(id: 1, space: 4), window(id: 2, space: 5), window(id: 3, space: 9, sticky: true)])
        XCTAssertEqual(snapshot.windows(forSpace: 4).map(\.id), [1, 3])
        XCTAssertEqual(snapshot.windows(forSpace: 5).map(\.id), [2, 3])
    }

    func testAWindowThatHidesWithItsAppIsOnNoSpaceAndNotMinimized() {
        let hiding = window(id: 2, space: 4).withState(.hidesWithApp)
        let snapshot = SpaceSnapshot(spaces: [], windows: [window(id: 1, space: 4), hiding])
        XCTAssertEqual(snapshot.windows(forSpace: 4).map(\.id), [1])
        XCTAssertEqual(snapshot.listedWindows(forSpace: 4).map(\.id), [1], "the menu bar lists no window that is not there")
        XCTAssertFalse(hiding.isMinimized)
        XCTAssertFalse(hiding.isVisible)
        XCTAssertEqual(hiding.withSpace(5).state, .hidesWithApp, "moving it along keeps the state")
    }

    func testWithSpaceKeepsOtherFields() {
        let moved = window(id: 7, space: 1, sticky: true).withSpace(9)
        XCTAssertEqual(moved.space, 9)
        XCTAssertEqual(moved.id, 7)
        XCTAssertTrue(moved.isSticky)
    }
}
