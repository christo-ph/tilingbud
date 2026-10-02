// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CoveredWindowsTests.swift
//  TilingBudTests
//
//  Tests for the covered check of the bar of floating windows: how much of a floating window the windows above it
//  hide, alone and together, and which entries of the on-screen list take part.
//

import XCTest
@testable import TilingBud

final class CoveredWindowsTests: XCTestCase {

    private let floating = CGRect(x: 100, y: 100, width: 200, height: 100)

    private func covered(by above: [CGRect]) -> Bool {
        let list = above.enumerated().map { CoveredWindows.Listed(id: 10 + $0.offset, frame: $0.element) }
            + [CoveredWindows.Listed(id: 1, frame: floating)]
        return CoveredWindows.covered([1], onScreen: list).contains(1)
    }

    func testAFullyHiddenWindowIsCovered() {
        XCTAssertTrue(covered(by: [CGRect(x: 0, y: 0, width: 1000, height: 1000)]))
    }

    func testHalfHiddenIsNotCoveredJustOverHalfIs() {
        XCTAssertFalse(covered(by: [CGRect(x: 100, y: 100, width: 100, height: 100)]), "exactly half")
        XCTAssertTrue(covered(by: [CGRect(x: 100, y: 100, width: 102, height: 100)]), "barely more than half")
    }

    func testAWindowBehindItDoesNotCoverIt() {
        let list = [CoveredWindows.Listed(id: 1, frame: floating),
                    CoveredWindows.Listed(id: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000))]
        XCTAssertTrue(CoveredWindows.covered([1], onScreen: list).isEmpty)
    }

    func testTwoWindowsHideItTogetherAndTheirOverlapCountsOnce() {
        let left = CGRect(x: 100, y: 100, width: 70, height: 100)
        let right = CGRect(x: 160, y: 100, width: 50, height: 100)
        XCTAssertFalse(covered(by: [left]), "35 % alone")
        XCTAssertTrue(covered(by: [left, right]), "together 55 %, the 10 points they share counted once")
        XCTAssertFalse(covered(by: [left, CGRect(x: 100, y: 100, width: 70, height: 100)]), "the same area twice is still 35 %")
    }

    func testOnlyTheGivenFloatingWindowsAreChecked() {
        let list = [CoveredWindows.Listed(id: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
                    CoveredWindows.Listed(id: 1, frame: floating),
                    CoveredWindows.Listed(id: 3, frame: floating)]
        XCTAssertEqual(CoveredWindows.covered([1], onScreen: list), [1], "window 3 is tiled")
    }

    func testOwnWindowsAndOtherLayersAreLeftOutOfTheList() {
        func info(_ id: Int, pid: Int, layer: Int = 0) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 500).dictionaryRepresentation]
        }
        let listed = CoveredWindows.listed(from: [info(5, pid: 99), info(6, pid: 1, layer: 25), info(7, pid: 1), info(8, pid: 2)],
                                           ownPID: 99)
        XCTAssertEqual(listed.map(\.id), [7, 8], "a border of TilingBud above the window does not cover it, nor the menu bar")
    }
}
