// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ResponsivenessTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class ResponsivenessTests: XCTestCase {

    func testSummaryOfDurations() throws {
        let summary = try XCTUnwrap(Responsiveness.Summary([.milliseconds(640), .milliseconds(180), .milliseconds(220)]))
        XCTAssertEqual(summary.median, .milliseconds(220))
        XCTAssertEqual(summary.percentile95, .milliseconds(640))
        XCTAssertEqual(summary.maximum, .milliseconds(640))
        XCTAssertEqual(summary.count, 3)
        XCTAssertNil(Responsiveness.Summary([]))
    }

    func testPercentileOfManyEvents() throws {
        let summary = try XCTUnwrap(Responsiveness.Summary((1...100).map { .milliseconds($0) }))
        XCTAssertEqual(summary.median, .milliseconds(50))
        XCTAssertEqual(summary.percentile95, .milliseconds(95))
    }

    func testKeepsOnlyTheLatestEvents() throws {
        let stats = Responsiveness()
        for ms in 1...(Responsiveness.kept + 20) { stats.record(.milliseconds(ms), for: .placement) }
        let summary = try XCTUnwrap(stats.summary(of: .placement))
        XCTAssertEqual(summary.count, Responsiveness.kept)
        XCTAssertEqual(summary.maximum, .milliseconds(Responsiveness.kept + 20))
    }

    func testFirstChangeSinceThePassCountsAndExpires() {
        var now = ContinuousClock.now
        let stats = Responsiveness { now }
        let first = now
        stats.changeSignaled()
        now += .milliseconds(80)
        stats.changeSignaled()
        XCTAssertEqual(stats.takeChange(), first)
        XCTAssertNil(stats.takeChange(), "a pass takes the change, the next pass has none")

        stats.changeSignaled()
        now += Responsiveness.changeExpiry + .milliseconds(1)
        XCTAssertNil(stats.takeChange(), "an old change did not bring the window")
    }

    func testReportLines() {
        let stats = Responsiveness()
        XCTAssertEqual(stats.reportLines(appName: { _ in nil }), ["responsiveness: nothing measured yet"])

        for ms in [180, 220, 640] { stats.record(.milliseconds(ms), for: .newWindow) }
        stats.recordAnswer(pid: 7, took: .milliseconds(90))
        stats.recordAnswer(pid: 7, took: .milliseconds(178))
        stats.recordAnswer(pid: 9, took: .milliseconds(120))
        let lines = stats.reportLines(appName: { $0 == 7 ? "iTerm2" : nil })
        XCTAssertEqual(lines, [
            "responsiveness (latest \(Responsiveness.kept) events each):",
            "  new window placed after its change event: median 220 ms, 95% 640 ms, max 640 ms (3 events)",
            "  slowest apps to answer: iTerm2 178 ms, pid 9 120 ms"
        ])
    }
}
