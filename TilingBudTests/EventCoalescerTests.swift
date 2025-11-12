// SPDX-License-Identifier: GPL-3.0-or-later
//
//  EventCoalescerTests.swift
//  TilingBudTests
//
//  Tests burst coalescing with a manually driven clock.
//

import XCTest
@testable import TilingBud

@MainActor
final class EventCoalescerTests: XCTestCase {

    /// Collects scheduled work so the test decides when time passes.
    private final class ManualScheduler {
        var scheduled: [(delay: TimeInterval, work: () -> Void)] = []
        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) { scheduled.append((delay, work)) }
        func advance() { let due = scheduled; scheduled = []; due.forEach { $0.work() } }
    }

    func testBurstProducesOneCallback() {
        let scheduler = ManualScheduler()
        var calls = 0
        let coalescer = EventCoalescer(interval: 0.1, schedule: scheduler.schedule) { calls += 1 }

        for _ in 0..<10 { coalescer.signal() }
        XCTAssertEqual(calls, 0, "nothing before the window closes")
        XCTAssertEqual(scheduler.scheduled.count, 1, "only one timer for the whole burst")
        XCTAssertEqual(scheduler.scheduled.first?.delay, 0.1)

        scheduler.advance()
        XCTAssertEqual(calls, 1)
    }

    func testSpacedEventsProduceSeparateCallbacks() {
        let scheduler = ManualScheduler()
        var calls = 0
        let coalescer = EventCoalescer(interval: 0.1, schedule: scheduler.schedule) { calls += 1 }

        coalescer.signal()
        scheduler.advance()
        coalescer.signal()
        scheduler.advance()
        XCTAssertEqual(calls, 2)
    }

    func testEventDuringCallbackWindowStartsNewWindowAfterwards() {
        let scheduler = ManualScheduler()
        var calls = 0
        let coalescer = EventCoalescer(interval: 0.1, schedule: scheduler.schedule) { calls += 1 }

        coalescer.signal()
        scheduler.advance()
        XCTAssertEqual(calls, 1)
        coalescer.signal()
        XCTAssertEqual(scheduler.scheduled.count, 1, "a new window opens after the previous one closed")
    }

    func testDeallocatedCoalescerDoesNotCallBack() {
        let scheduler = ManualScheduler()
        var calls = 0
        var coalescer: EventCoalescer? = EventCoalescer(interval: 0.1, schedule: scheduler.schedule) { calls += 1 }
        coalescer?.signal()
        coalescer = nil
        scheduler.advance()
        XCTAssertEqual(calls, 0)
    }
}
