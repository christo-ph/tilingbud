// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveSwipeSpeedProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_SWIPE_SPEED=1): posts the Dock swipe to the right neighbor and back with
//  several velocities and samples the listed position of a window of the shown space, which moves while the space
//  slides. Tells whether a fast synthetic swipe skips the slide (InstantSpaceSwitcher's approach) on this build.
//

import XCTest
import CoreGraphics
@testable import TilingBud

final class LiveSwipeSpeedProbe: XCTestCase {

    /// A normal window of another app on the shown space
    private func windowOnScreen() -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        return list.first { info in
            let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
            return info[kCGWindowLayer as String] as? Int == 0 && info[kCGWindowOwnerPID as String] as? Int != ownPID
                && (bounds["Width"] ?? 0) > 300 && (bounds["Height"] ?? 0) > 300
        }.flatMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }

    private func listedX(_ window: CGWindowID) -> Double? {
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first
        return (info?[kCGWindowBounds as String] as? [String: Double])?["X"]
    }

    /// Posts the swipe and samples the window's listed x every 5 ms for 1.2 s
    private func measure(_ direction: SwipeDirection, velocity: Double, window: CGWindowID) async -> String {
        let events = [SpaceGestureEvents.Phase.began, .changed, .ended].compactMap {
            SpaceGestureEvents.makeEvent(phase: $0, direction: direction, velocity: velocity,
                                         augmented: SpaceGestureEvents.requiresAugmentation(), invertDirection: false)
        }
        let start = Date()
        events.forEach { $0.post(tap: .cgSessionEventTap) }
        var samples: [(time: Double, x: Double)] = []
        while Date().timeIntervalSince(start) < 1.2 {
            if let x = listedX(window) { samples.append((Date().timeIntervalSince(start), x)) }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let positions = Set(samples.map { Int($0.x) })
        let moving = samples.filter { abs($0.x - (samples.last?.x ?? 0)) > 1 && abs($0.x - (samples.first?.x ?? 0)) > 1 }
        let lastMoving = moving.last.map { String(format: "%.3f s", $0.time) } ?? "-"
        let onScreen = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [])
            .contains { $0[kCGWindowNumber as String] as? CGWindowID == window }
        return "\(direction) velocity \(Int(velocity)): \(positions.count) positions, in between until \(lastMoving), "
            + "x \(Int(samples.first?.x ?? 0)) -> \(Int(samples.last?.x ?? 0)), window on screen afterwards: \(onScreen)"
    }

    /// TEST_RUNNER_TILINGBUD_LIVE_SWIPE_JUMPS=1: jumps by swipes on the main display (three spaces, to an empty space) and
    /// on the second display, each there and back; reports when the space is shown and which window has the focus
    @MainActor
    func testSwipeJumpsAcrossSpacesAndDisplays() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWIPE_JUMPS"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_SWIPE_JUMPS=1: this switches the real desktop")
        let manager = NativeManager()
        let driver = SystemSpaceSwitchDriver()
        var lines: [String] = []

        func shown(onDisplay display: Int) async throws -> Space? {
            try await manager.querySnapshot().spaces.first { $0.isVisible && $0.display == display }
        }

        func jump(display: Int, by offset: Int, label: String) async throws {
            let snapshot = try await manager.querySnapshot()
            guard let origin = snapshot.spaces.first(where: { $0.isVisible && $0.display == display }),
                  let identifier = origin.displayIdentifier else { lines.append("\(label): display \(display) not found"); return }
            let spaces = snapshot.regularSpaces(onDisplay: display)
            guard let from = spaces.firstIndex(where: { $0.id == origin.id }), spaces.indices.contains(from + offset) else {
                lines.append("\(label): no space \(offset) away"); return
            }
            let target = spaces[from + offset]
            let restorePointer = driver.focusDisplay(identifier)
            for (goal, direction, steps) in [(target, offset > 0 ? SwipeDirection.right : .left, abs(offset)),
                                             (origin, offset > 0 ? SwipeDirection.left : .right, abs(offset))] {
                let start = Date()
                _ = await driver.postSwipe(direction: direction, steps: steps, invertDirection: false)
                var arrived: Double?
                while Date().timeIntervalSince(start) < 2, arrived == nil {
                    if try await shown(onDisplay: display)?.id == goal.id { arrived = Date().timeIntervalSince(start) }
                    else { try await Task.sleep(for: .milliseconds(10)) }
                }
                try await Task.sleep(for: .milliseconds(300))
                let snapshot = try await manager.querySnapshot()
                let focused = snapshot.windows.first(where: \.hasFocus)
                let onGoal = snapshot.windows(forSpace: goal.id).count
                lines.append("\(label): to space \(goal.index) (\(onGoal == 0 ? "empty" : "\(onGoal) windows")) "
                             + (arrived.map { String(format: "shown after %.3f s", $0) } ?? "not shown within 2 s")
                             + "; focus: \(focused.map { "\($0.app) on space \($0.space)" } ?? "none")")
                try await Task.sleep(for: .milliseconds(700))
            }
            restorePointer()
        }

        let onlySecondDisplay = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWIPE_JUMPS_DISPLAY"] == "2"
        if onlySecondDisplay {
            let spaces = try await manager.querySnapshot().regularSpaces(onDisplay: 2)
            try await jump(display: 2, by: spaces.first?.isVisible == true ? 1 : -1, label: "second display")
            try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_swipe_jumps.txt")
            return
        }
        let steps = Int(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWIPE_JUMPS_STEPS"] ?? "") ?? 3
        try await jump(display: 1, by: steps, label: "main display, \(steps) spaces")
        if ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWIPE_JUMPS_STEPS"] != nil {
            try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_swipe_jumps.txt")
            return
        }
        let emptyOffset = try await {
            let snapshot = try await manager.querySnapshot()
            let spaces = snapshot.regularSpaces(onDisplay: 1)
            guard let from = spaces.firstIndex(where: \.isVisible),
                  let empty = spaces.indices.first(where: { $0 > from && snapshot.windows(forSpace: spaces[$0].id).allSatisfy(\.isSticky) })
            else { return 0 }
            return empty - from
        }()
        if emptyOffset > 0 { try await jump(display: 1, by: emptyOffset, label: "main display, empty space") }
        try await jump(display: 2, by: -1, label: "second display")
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_swipe_jumps.txt")
    }

    func testHowLongTheSyntheticSwipeSlides() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWIPE_SPEED"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_SWIPE_SPEED=1: this switches the real desktop")
        let window = try XCTUnwrap(windowOnScreen(), "no window of another app on the shown space")
        var lines: [String] = []
        for velocity in [2000.0, 20000.0, 200000.0] {
            lines.append(await measure(.right, velocity: velocity, window: window))
            lines.append(await measure(.left, velocity: velocity, window: window))
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_swipe_speed.txt")
    }
}
