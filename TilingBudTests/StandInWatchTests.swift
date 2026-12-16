// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StandInWatchTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class StandInWatchTests: XCTestCase {

    func testTheStandInCountsWhileTheMonitorWakesAndIsTheDisplayWhenItStays() {
        var watch = StandInWatch()
        let start = ContinuousClock.now
        XCTAssertTrue(watch.isWaking(80, looksLikeOne: true, connected: [80], now: start))
        XCTAssertTrue(watch.isWaking(80, looksLikeOne: true, connected: [80], now: start + .seconds(4)))
        XCTAssertFalse(watch.isWaking(80, looksLikeOne: true, connected: [80], now: start + StandInWatch.wake),
                       "shown for longer, it is the only display, as with Screen Sharing and the monitor off")
    }

    func testAStandInThatWentAwayCountsAgainAtTheNextWake() {
        var watch = StandInWatch()
        let start = ContinuousClock.now
        _ = watch.isWaking(80, looksLikeOne: true, connected: [80], now: start)
        XCTAssertFalse(watch.isWaking(2, looksLikeOne: false, connected: [2], now: start + .seconds(5)), "the monitor is back")
        XCTAssertTrue(watch.isWaking(80, looksLikeOne: true, connected: [80], now: start + .seconds(3600)))
    }
}
