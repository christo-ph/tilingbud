// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SwallowedShortcutsTests.swift
//  TilingBudTests
//
//  Shortcuts found not to reach TilingBud from their presses: misses, marks and what clears them.
//

import XCTest
@testable import TilingBud

final class SwallowedShortcutsTests: XCTestCase {

    private let three = KeyCombo.parse("ctrl+3")!
    private let four = KeyCombo.parse("ctrl+4")!
    private let start = Date(timeIntervalSince1970: 1_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// A press whose hot key does not follow, settled a moment after the window
    private func lost(_ combo: KeyCombo, in detector: inout SwallowedShortcuts, at seconds: TimeInterval) {
        detector.pressed(combo, expected: true, at: at(seconds))
        detector.expire(at: at(seconds + SwallowedShortcuts.window + 0.01))
    }

    func testOneLostPressMarksNothing() {
        var detector = SwallowedShortcuts()
        lost(three, in: &detector, at: 0)
        XCTAssertTrue(detector.marked.isEmpty, "one press lost to a busy main thread is no proof")
    }

    func testTwoLostPressesInARowMarkTheShortcut() {
        var detector = SwallowedShortcuts()
        lost(three, in: &detector, at: 0)
        detector.pressed(three, expected: true, at: at(1))
        XCTAssertTrue(detector.expire(at: at(1.5)), "the second miss changes the marks")
        XCTAssertEqual(detector.marked, [three])
    }

    func testAPressThatArrivesClearsTheMarkAndTheMisses() {
        var detector = SwallowedShortcuts()
        lost(three, in: &detector, at: 0)
        lost(three, in: &detector, at: 1)
        detector.pressed(three, expected: true, at: at(2))
        XCTAssertTrue(detector.arrived(three, at: at(2.01)))
        XCTAssertTrue(detector.marked.isEmpty)
        lost(three, in: &detector, at: 3)
        XCTAssertTrue(detector.marked.isEmpty, "the misses start again from zero")
    }

    func testAHotKeyWithinTheWindowIsNoMiss() {
        var detector = SwallowedShortcuts()
        for second in 0..<3 {
            detector.pressed(three, expected: true, at: at(TimeInterval(second)))
            detector.arrived(three, at: at(TimeInterval(second) + 0.05))
            detector.expire(at: at(TimeInterval(second) + 1))
        }
        XCTAssertTrue(detector.marked.isEmpty)
    }

    func testPressesThatNeedNoHotKeyAreNoMisses() {
        var detector = SwallowedShortcuts()
        for second in 0..<3 {
            // Not registered, handed back to the system for another app, mode or side, or suspended for recording
            detector.pressed(three, expected: false, at: at(TimeInterval(second)))
        }
        detector.expire(at: at(5))
        XCTAssertTrue(detector.marked.isEmpty)
    }

    func testEachShortcutCountsOnItsOwn() {
        var detector = SwallowedShortcuts()
        lost(three, in: &detector, at: 0)
        lost(four, in: &detector, at: 1)
        lost(three, in: &detector, at: 2)
        XCTAssertEqual(detector.marked, [three], "one miss of ctrl+4 marks nothing")
        detector.arrived(three, at: at(3))
        XCTAssertTrue(detector.marked.isEmpty)
    }

    func testTheNextPressSettlesTheOneBefore() {
        var detector = SwallowedShortcuts()
        detector.pressed(three, expected: true, at: at(0))
        detector.pressed(three, expected: true, at: at(1))
        XCTAssertTrue(detector.pressed(four, expected: true, at: at(2)), "the press at 1 s became the second miss")
        XCTAssertEqual(detector.marked, [three])
    }
}
