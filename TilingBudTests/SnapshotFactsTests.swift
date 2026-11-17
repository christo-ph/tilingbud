// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SnapshotFactsTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class SnapshotFactsTests: XCTestCase {

    func testAFactIsAskedOnceWithinItsLifetimeAndAgainAfterwards() {
        var time: TimeInterval = 100
        let facts = SnapshotFacts(now: { time })
        var asked = 0
        let read = { () -> Bool in asked += 1; return true }
        for _ in 0..<10 { _ = facts.isTopLevel(7, read: read) }
        XCTAssertEqual(asked, 1, "ten reads of the window list, one question")
        _ = facts.isTopLevel(8, read: read)
        XCTAssertEqual(asked, 2, "another window is asked for")
        time += SnapshotFacts.lifetime
        _ = facts.isTopLevel(7, read: read)
        XCTAssertEqual(asked, 3, "asked again after the lifetime")
        XCTAssertFalse(facts.isRegularApp(42) { false })
        XCTAssertFalse(facts.isRegularApp(42) { true }, "remembered")
    }
}
