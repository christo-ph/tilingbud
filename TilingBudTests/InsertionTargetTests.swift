// SPDX-License-Identifier: GPL-3.0-or-later
//
//  InsertionTargetTests.swift
//  TilingBudTests
//
//  Tests for where a new window goes on a `bsp` space: the neighbor of the window in use that was used longest ago is
//  split, on the side next to the window in use, so the window in use keeps its size.
//

import XCTest
@testable import TilingBud

final class InsertionTargetTests: XCTestCase {

    /// Four columns 1000 wide: 1 | 2 | 3 | 4
    private let columns: [Int: CGRect] = [
        1: CGRect(x: 0, y: 0, width: 1000, height: 2000), 2: CGRect(x: 1000, y: 0, width: 1000, height: 2000),
        3: CGRect(x: 2000, y: 0, width: 1000, height: 2000), 4: CGRect(x: 3000, y: 0, width: 1000, height: 2000)
    ]

    func testTheNeighborUsedLongestAgoIsSplit() {
        XCTAssertEqual(InsertionTarget.window(toSplitBeside: 2, frames: columns, recency: [2, 1, 3]), 3, "1 was used more recently than 3")
        XCTAssertEqual(InsertionTarget.window(toSplitBeside: 2, frames: columns, recency: [2, 3, 1]), 1)
    }

    func testANeverFocusedNeighborCountsAsUsedLongestAgo() {
        XCTAssertEqual(InsertionTarget.window(toSplitBeside: 2, frames: columns, recency: [2, 1]), 3)
    }

    func testOnlyNeighborsCountNotWindowsFurtherAway() {
        XCTAssertEqual(InsertionTarget.window(toSplitBeside: 1, frames: columns, recency: [1, 2, 3]), 2, "4 is older but not next to 1")
    }

    func testAWindowWithoutNeighborIsSplitItselfAndNoFocusLeavesItToTheTree() {
        XCTAssertEqual(InsertionTarget.window(toSplitBeside: 1, frames: [1: columns[1]!], recency: [1]), 1)
        XCTAssertNil(InsertionTarget.window(toSplitBeside: nil, frames: columns, recency: []))
    }

    func testTheNewWindowTakesTheHalfOfTheTargetNextToTheWindowInUse() {
        let area = CGRect(x: 0, y: 0, width: 4000, height: 1000)
        var tree = LayoutTree(balanced: [1, 2], in: area)   // two wide columns 2000 x 1000
        tree.insert(5, near: 2, toward: 1, in: area)        // 2 is wider than high: split side by side, 5 on 1's side
        let frames = tree.solve(in: area, innerGap: 0, outerGap: 0).frames
        XCTAssertEqual(frames[1]?.width, 2000, "the window in use keeps its size")
        XCTAssertEqual(frames[5]?.minX, 2000, "next to the window in use")
        XCTAssertEqual(frames[2]?.minX, 3000)
    }
}
