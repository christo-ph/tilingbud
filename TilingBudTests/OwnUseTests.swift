// SPDX-License-Identifier: GPL-3.0-or-later
//
//  OwnUseTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class OwnUseTests: XCTestCase {

    func testTheLastMinuteIsTheCPUShareBetweenTheOldestAndNewestSampleAndOlderOnesGo() {
        let samples = [OwnUse.Sample(time: 0, cpuSeconds: 100, footprint: 0),
                       OwnUse.Sample(time: 30, cpuSeconds: 101, footprint: 0),
                       OwnUse.Sample(time: 90, cpuSeconds: 103, footprint: 88_080_384)]
        let kept = OwnUse.keepLastMinute(samples)
        XCTAssertEqual(kept.map(\.time), [30, 90], "older than a minute goes")
        let use = OwnUse(samples: kept)
        XCTAssertEqual(use.lastMinutePercent ?? 0, 2 / 60 * 100, accuracy: 0.001)
        let percent = (10.0 / 3).formatted(.number.precision(.fractionLength(1)))   // in the region's own notation
        XCTAssertEqual(use.cpuText, "1 min, 43 sec since launch · \(percent) % last minute")
        XCTAssertEqual(use.memoryText, "84 MB", "as Activity Monitor counts memory")
        XCTAssertNotNil(OwnUse.Sample.now(), "the own process can always be read")
    }
}
