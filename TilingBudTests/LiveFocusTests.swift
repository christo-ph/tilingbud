// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveFocusTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_FOCUS=1): focuses a window on another space, checks the
//  space switched, the app is in front and the frame did not change, then focuses the window
//  that had focus before. Touches the real desktop for about two seconds, and adds a desktop for the test
//  when the display has only one.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveFocusTests: XCTestCase {

    func testLiveCrossSpaceFocusAndBack() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_FOCUS"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_FOCUS=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let manager = NativeManager()
        try XCTSkipIf(manager.capabilities[.focus]?.isAvailable != true, "focus unavailable")

        // One desktop per display (TilingBud's workspaces): a second one is added for the test
        try await LiveDesktops.withSecondDesktop {
            var before = try await manager.querySnapshot()
            let visibleIDs = Set(before.spaces.filter(\.isVisible).map(\.id))
            let original = try XCTUnwrap(before.windows.first(where: \.hasFocus), "no focused window to return to")
            // A desktop without windows on other spaces (a fresh VM): `just live` starts Activity Monitor and Font
            // Book, and the one without focus is moved to another space of the same display first
            if !before.windows.contains(where: { !$0.isSticky && !visibleIDs.contains($0.space) && $0.pid != original.pid }),
               let shown = before.spaces.first(where: { $0.id == original.space }),
               let otherSpace = before.spaces.first(where: { $0.display == shown.display && !$0.isVisible }),
               let started = before.windows.first(where: { ["Activity Monitor", "Font Book"].contains($0.app) && $0.pid != original.pid }) {
                try await manager.moveWindow(id: started.id, toSpace: otherSpace.id)
                try await Task.sleep(for: .milliseconds(800))
                before = try await manager.querySnapshot()
            }
            // The largest window on another space: a small one can be a panel that does not bring its app forward
            // (a panel of 400 × 146 pt failed a full run)
            let target = try XCTUnwrap(
                before.windows.filter { !$0.isSticky && !visibleIDs.contains($0.space) && $0.pid != original.pid && !$0.isMinimized }
                    .max { $0.frame.w * $0.frame.h < $1.frame.w * $1.frame.h },
                "no window on another space")
            let originalSpace = original.space

            var report = "focus window \(target.id) (\(target.app)) on space \(target.space) from space \(originalSpace); "
            try await manager.focusWindow(id: target.id)
            try await Task.sleep(for: .milliseconds(1200))
            let during = try await manager.querySnapshot()
            let targetShown = during.spaces.contains { $0.id == target.space && $0.isVisible }
            let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let frameAfter = during.windows.first(where: { $0.id == target.id })?.frame
            report += "space switched: \(targetShown); app in front: \(frontPid == pid_t(target.pid)); "
            report += "frame unchanged: \(frameAfter.map { $0.x == target.frame.x && $0.y == target.frame.y && $0.w == target.frame.w && $0.h == target.frame.h } ?? false); "

            // Back to where the user was
            try await manager.focusWindow(id: original.id)
            try await Task.sleep(for: .milliseconds(1200))
            let after = try await manager.querySnapshot()
            let originalShown = after.spaces.contains { $0.id == originalSpace && $0.isVisible }
            report += "returned: \(originalShown && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid_t(original.pid))"
            try LiveReport.write(report, to: "/tmp/tilingbud_focus_live.txt")
            XCTAssertTrue(report.contains("space switched: true"), report)
            XCTAssertTrue(report.contains("app in front: true"), report)
            XCTAssertTrue(report.contains("frame unchanged: true"), report)
            XCTAssertTrue(report.contains("returned: true"), report)
        }
    }
}

/// Opt in (TEST_RUNNER_TILINGBUD_LIVE_TILE=1): opens Activity Monitor and Font Book (only if they are not
/// running), tiles only their two windows, checks the frames, then ends those two apps. No window of
/// the user is touched.
@MainActor
final class LiveTilingTests: XCTestCase {

    private static let apps = ["Activity Monitor", "Font Book"]

    /// The most recently launched instance of the app with this name (the one `open -n` started for the test)
    private static func newestInstance(of app: String) -> pid_t? {
        NSWorkspace.shared.runningApplications
            .filter { $0.localizedName == app }
            .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }?
            .processIdentifier
    }

    private func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = Pipe(); process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }

    func testLiveTilingOfTwoAppWindows() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_TILE"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_TILE=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let manager = NativeManager()
        try XCTSkipIf(manager.capabilities[.tiling]?.isAvailable != true, "tiling unavailable")
        // The apps must be started from outside the test process (TILINGBUD_LIVE_TILE_PRELAUNCHED=1): apps started by
        // the test are attributed to it, and macOS then shows it no real Accessibility tree of them.
        let prelaunched = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_TILE_PRELAUNCHED"] == "1"
        try XCTSkipUnless(prelaunched, "start Activity Monitor and Font Book from the shell first and pass TEST_RUNNER_TILINGBUD_LIVE_TILE_PRELAUNCHED=1")

        // Wait for both windows on the shown space
        var ids: Set<Int> = []
        var space: Space?
        for _ in 0..<40 where ids.count < 2 {
            try await Task.sleep(for: .milliseconds(250))
            let snapshot = try await manager.querySnapshot()
            space = snapshot.spaces.first(where: \.isVisible)
            // Only the instances started for the test: the user may have windows of the same apps on this space
            let testPids = Set(Self.apps.compactMap { Self.newestInstance(of: $0) })
            ids = Set(snapshot.windows.filter { testPids.contains(pid_t($0.pid)) && $0.space == space?.id && !$0.isMinimized }.map(\.id))
        }
        if ids.count < 2 || space == nil {
            let all = try await manager.querySnapshot().windows.filter { Self.apps.contains($0.app) }
            throw XCTSkip("windows on the shown space: \(ids.count); all: \(all.map { "\($0.app) id \($0.id) space \($0.space)" })")
        }

        try await Task.sleep(for: .seconds(2))
        // Optional: one app is marked floating, so its window must stay exactly where it is
        let floatingApp = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_TILE_FLOAT"]
        var floatingFrameBefore: Window.WindowFrame?
        if let floatingApp {
            floatingFrameBefore = try await manager.querySnapshot().windows.first { ids.contains($0.id) && $0.app == floatingApp }?.frame
        }
        // Arranged by the layout of a managed space, as in the app (there is no other way to tile with the native
        // backend). Only the test's windows take part: every other window of the space floats for the test.
        let testWindows = ids
        manager.floatingPolicy.ruleOutcome = { window, _ in
            guard testWindows.contains(window.id) else { return true }
            return floatingApp.map { window.app == $0 ? true : nil } ?? nil
        }
        let layout = LayoutManager(
            place: { [manager] frames in try await manager.applyFrames(frames) },
            readAttributes: { [manager] windows in await manager.windowAttributes(windows) },
            area: { [manager] space in manager.usableArea(ofSpace: space.id) },
            policy: manager.floatingPolicy,
            currentFrame: { BorderController.systemLiveInfo($0)?.frame })
        layout.settings = LayoutSettings(innerGap: 10, outerGap: 10)
        let target = space!.id
        layout.mode = { $0.id == target ? .bsp : .off }
        layout.handle(try await manager.querySnapshot())
        await layout.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(800))

        let after = try await manager.querySnapshot()
        if let floatingApp, let before = floatingFrameBefore,
           let now = after.windows.first(where: { ids.contains($0.id) && $0.app == floatingApp })?.frame {
            let untouched = before.x == now.x && before.y == now.y && before.w == now.w && before.h == now.h
            let other = after.windows.first { ids.contains($0.id) && $0.app != floatingApp }?.frame
            let text = "floating app \(floatingApp) untouched: \(untouched); other window: \(other.map { "(\(Int($0.x)),\(Int($0.y)) \(Int($0.w))x\(Int($0.h)))" } ?? "-")"
            try LiveReport.write(text, to: "/tmp/tilingbud_tile_float_live.txt")
            XCTAssertTrue(untouched, text)
            return
        }
        let frames = after.windows.filter { ids.contains($0.id) }.map(\.frame)
        var report = "windows: \(frames.map { "(\(Int($0.x)),\(Int($0.y)) \(Int($0.w))x\(Int($0.h)))" }.joined(separator: " "))"
        XCTAssertEqual(frames.count, 2)
        let rects = frames.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        let overlap = rects[0].intersection(rects[1])
        report += "; overlap: \(!(overlap.isNull || overlap.isEmpty))"
        XCTAssertTrue(overlap.isNull || overlap.isEmpty, "the tiled windows overlap: \(report)")
        let sorted = rects.sorted { $0.minX < $1.minX }
        report += "; gap between: \(sorted[1].minX - sorted[0].maxX)"
        try LiveReport.write(report, to: "/tmp/tilingbud_tile_live.txt")
        XCTAssertEqual(sorted[1].minX - sorted[0].maxX, 10, accuracy: 3, report)
        XCTAssertEqual(sorted[0].height, sorted[1].height, accuracy: 3, report)
    }
}

/// Opt in: reads snapshots repeatedly and reports what changes between them (to find what keeps the menu bar redrawing).
@MainActor
final class LiveSnapshotChurnTests: XCTestCase {
    func testWhatChangesBetweenSnapshots() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_CHURN"] == "1", "opt in")
        let manager = NativeManager()
        var lines: [String] = []
        var previous = try await manager.querySnapshot()
        for round in 1...30 {
            try await Task.sleep(for: .milliseconds(300))
            let current = try await manager.querySnapshot()
            let structural = SpaceStore.fingerprint(of: current, includingTitles: false) != SpaceStore.fingerprint(of: previous, includingTitles: false)
            if structural {
                let old = Dictionary(uniqueKeysWithValues: previous.windows.map { ($0.id, $0) })
                let new = Dictionary(uniqueKeysWithValues: current.windows.map { ($0.id, $0) })
                for (id, window) in new {
                    guard let before = old[id] else { lines.append("round \(round): window \(id) \(window.app) appeared"); continue }
                    if before.space != window.space { lines.append("round \(round): \(id) \(window.app) space \(before.space)->\(window.space)") }
                    if before.hasFocus != window.hasFocus { lines.append("round \(round): \(id) \(window.app) focus \(before.hasFocus)->\(window.hasFocus)") }
                    if before.isVisible != window.isVisible { lines.append("round \(round): \(id) \(window.app) visible \(before.isVisible)->\(window.isVisible)") }
                    if before.isMinimized != window.isMinimized { lines.append("round \(round): \(id) \(window.app) minimized \(before.isMinimized)->\(window.isMinimized)") }
                    if before.isSticky != window.isSticky { lines.append("round \(round): \(id) \(window.app) sticky \(before.isSticky)->\(window.isSticky)") }
                }
                for (id, window) in old where new[id] == nil { lines.append("round \(round): window \(id) \(window.app) disappeared") }
                if previous.spaces.map({ "\($0.id)\($0.isVisible)\($0.hasFocus)" }) != current.spaces.map({ "\($0.id)\($0.isVisible)\($0.hasFocus)" }) {
                    lines.append("round \(round): spaces changed")
                }
            }
            previous = current
        }
        try LiveReport.write(lines.isEmpty ? "no structural change in 30 rounds" : lines.joined(separator: "\n"), to: "/tmp/tilingbud_churn.txt")
    }
}
