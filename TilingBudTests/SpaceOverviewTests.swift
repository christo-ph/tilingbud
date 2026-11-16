// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceOverviewTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class SpaceOverviewTests: XCTestCase {

    /// A scroll row of three half-width columns on a 1200 points wide screen, the third column out of view
    private let frames: [Int: CGRect] = [
        3: CGRect(x: 1200, y: 0, width: 600, height: 600),
        1: CGRect(x: 0, y: 0, width: 600, height: 300),
        2: CGRect(x: 0, y: 300, width: 600, height: 300),
        4: CGRect(x: 600, y: 0, width: 600, height: 600)
    ]

    func testTheWholeRowIsScaledToFitWithThePartInViewMarked() {
        let overview = SpaceOverview(frames: frames, inView: CGRect(x: 0, y: 0, width: 1200, height: 600),
                                     names: [1: ("iTerm", "build")], fitting: CGSize(width: 900, height: 600))
        XCTAssertEqual(overview.size, CGSize(width: 900, height: 300), "1800 points wide scaled to 900")
        XCTAssertEqual(overview.inView, CGRect(x: 0, y: 0, width: 600, height: 300))
        XCTAssertEqual(overview.boxes.map(\.id), [1, 2, 4, 3], "by column, then from top to bottom")
        XCTAssertEqual(overview.boxes.first?.app, "iTerm")
        XCTAssertEqual(overview.boxes.last?.frame, CGRect(x: 600, y: 0, width: 300, height: 300))
    }

    func testTheArrowsMoveThroughTheBoxesAndStopAtTheEnds() {
        let overview = SpaceOverview(frames: frames, inView: CGRect(x: 0, y: 0, width: 1200, height: 600),
                                     names: [:], fitting: CGSize(width: 900, height: 600))
        XCTAssertEqual(overview.box(after: nil, step: 1), 1, "nothing chosen: the first")
        XCTAssertEqual(overview.box(after: 2, step: 1), 4)
        XCTAssertEqual(overview.box(after: 3, step: 1), 3, "kept at the end")
        XCTAssertEqual(overview.box(after: 1, step: -1), 1, "kept at the start")
    }
}
