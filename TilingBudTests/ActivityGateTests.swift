// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ActivityGateTests.swift
//  TilingBudTests
//

import AppKit
import XCTest
@testable import TilingBud

@MainActor
final class ActivityGateTests: XCTestCase {

    func testPeriodicWorkPausesWhileDisplaysSleepOrTheScreenIsLockedAndResumesWhenAllAreBack() {
        let workspace = NotificationCenter(), distributed = NotificationCenter(), local = NotificationCenter()
        var lowPower = false
        let gate = ActivityGate(workspace: workspace, distributed: distributed, local: local, lowPower: { lowPower },
                                awayNow: { [] })
        var changes = 0
        gate.observe { changes += 1 }

        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        XCTAssertEqual(gate.away, [.displaysAsleep, .screenLocked])
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertTrue(gate.isAway, "still locked")
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        XCTAssertFalse(gate.isAway)
        XCTAssertEqual(changes, 4)

        XCTAssertEqual(gate.interval(1), 1)
        lowPower = true
        local.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertEqual(gate.interval(1), 2, "twice the interval in Low Power Mode")
        XCTAssertEqual(changes, 5)
    }

    func testALaunchWhileTheScreenIsLockedStartsAwayAndUnlockingBringsItBack() {
        let distributed = NotificationCenter()
        let gate = ActivityGate(workspace: NotificationCenter(), distributed: distributed, local: NotificationCenter(),
                                lowPower: { false }, awayNow: { [.screenLocked] })
        XCTAssertTrue(gate.isAway)
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        XCTAssertFalse(gate.isAway)
    }

    func testTheSafetyNetStretchesWhileEventsArriveAndComesBackAfterAQuietInterval() {
        XCTAssertEqual(SafetyNetSchedule.nextRead(interval: 2, lastRead: 100, lastEvent: nil, now: 101), 102)
        XCTAssertEqual(SafetyNetSchedule.nextRead(interval: 2, lastRead: 100, lastEvent: 101, now: 102), 108,
                       "an event within the interval: no earlier than four intervals after the last read")
        XCTAssertEqual(SafetyNetSchedule.nextRead(interval: 2, lastRead: 108, lastEvent: 101, now: 108), 110,
                       "quiet for an interval: back to the interval")
    }
}
