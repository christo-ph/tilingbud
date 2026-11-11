// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import TilingBud

final class BusyProcessesTests: XCTestCase {

    func testTheBusiestProcessAboveTheThresholdIsNamedAndTheWindowServerIsNot() {
        let names: [pid_t: String] = [10: "WidgetRenderer_Activities", 11: "WindowServer", 12: "Mail"]
        let before: [pid_t: UInt64] = [10: 0, 11: 0, 12: 0]
        let after: [pid_t: UInt64] = [10: 620_000_000, 11: 1_150_000_000, 12: 50_000_000]
        let busy = BusyProcesses.busiest(before: before, after: after, seconds: 1, threshold: 40) { names[$0] }
        XCTAssertEqual(busy, BusyProcesses.Busy(pid: 10, name: "WidgetRenderer_Activities", percent: 62))
    }

    func testNothingIsNamedWhenNoProcessIsBusy() {
        let busy = BusyProcesses.busiest(before: [12: 0], after: [12: 100_000_000], seconds: 1, threshold: 40) { _ in "Mail" }
        XCTAssertNil(busy)
    }
}
