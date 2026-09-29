// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FloatingPlacementTests.swift
//  TilingBudTests
//
//  Frames for windows the layout does not place: grid cells, centering, moving and resizing, always inside the area.
//

import XCTest
@testable import TilingBud

final class FloatingPlacementTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 600)

    func testGridCells() throws {
        XCTAssertEqual(try XCTUnwrap(FloatingPlacement.Grid("1:2:0:0:1:1")).frame(in: area), CGRect(x: 0, y: 25, width: 500, height: 600),
                       "left half")
        XCTAssertEqual(try XCTUnwrap(FloatingPlacement.Grid("2:2:1:1:1:1")).frame(in: area), CGRect(x: 500, y: 325, width: 500, height: 300),
                       "bottom right quarter")
        XCTAssertNil(FloatingPlacement.Grid("1:2:1:0:2:1"), "wider than the grid")
        XCTAssertNil(FloatingPlacement.Grid("1:2:0:0"), "too few numbers")
    }

    func testCenterAndMoveStayInsideTheArea() {
        let window = CGRect(x: 10, y: 40, width: 400, height: 300)
        XCTAssertEqual(FloatingPlacement.centered(window, in: area), CGRect(x: 300, y: 175, width: 400, height: 300))
        XCTAssertEqual(FloatingPlacement.moved(window, dx: 50, dy: 20, in: area), CGRect(x: 60, y: 60, width: 400, height: 300))
        XCTAssertEqual(FloatingPlacement.moved(window, dx: 5000, dy: -500, in: area), CGRect(x: 600, y: 25, width: 400, height: 300),
                       "clamped to the right and top edges")
    }

    func testResizeMovesOneEdgeWithinTheArea() {
        let window = CGRect(x: 100, y: 100, width: 400, height: 300)
        XCTAssertEqual(FloatingPlacement.resized(window, edge: .east, by: 50, in: area).width, 450)
        XCTAssertEqual(FloatingPlacement.resized(window, edge: .west, by: 50, in: area), CGRect(x: 50, y: 100, width: 450, height: 300))
        XCTAssertEqual(FloatingPlacement.resized(window, edge: .east, by: 5000, in: area).maxX, area.maxX, "not beyond the area")
        XCTAssertEqual(FloatingPlacement.resized(window, edge: .north, by: -1000, in: area).height, 50, "a minimum remains")
    }
}
