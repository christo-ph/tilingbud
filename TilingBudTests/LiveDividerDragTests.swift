// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveDividerDragTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_DIVIDER=1): drags the divider between two windows the running TilingBud app
//  arranges next to each other on the shown space (side by side or one above the other), with synthetic mouse events
//  just past the first window's edge, and reads the frames afterwards: the divider is where it was released and the
//  neighbour follows it. Drags back at the end. Writes the result to /tmp/tilingbud_divider_live.txt.
//

import XCTest
import AppKit
@testable import TilingBud

final class LiveDividerDragTests: XCTestCase {

    /// How far the divider is dragged
    private static let distance: CGFloat = 120
    /// Allowed difference between the expected and the read frames
    private static let slack: CGFloat = 12

    private func query(_ argument: String) throws -> [[String: Any]] {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tilingbud")
        process.arguments = ["query", argument]
        process.environment = ["LLVM_PROFILE_FILE": "/dev/null"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]], "query \(argument) is a JSON array")
    }

    private func frame(of id: Int) throws -> CGRect? {
        try query("--windows").first { $0["id"] as? Int == id }.flatMap(Self.frame)
    }

    private static func frame(_ window: [String: Any]) -> CGRect? {
        guard let frame = window["frame"] as? [String: Any],
              let x = frame["x"] as? Double, let y = frame["y"] as? Double,
              let w = frame["w"] as? Double, let h = frame["h"] as? Double else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The divider of a window, along the axis of the drag: its right edge, or its bottom edge
    private struct Divider {
        let vertical: Bool

        func edge(_ frame: CGRect) -> CGFloat { vertical ? frame.maxY : frame.maxX }
        func start(_ frame: CGRect) -> CGFloat { vertical ? frame.minY : frame.minX }
        func point(_ along: CGFloat, across: CGFloat) -> CGPoint { vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across) }
        /// Just past the window's edge: the resize area reaches past it, and the press stays away from the app's own
        /// controls at the edge (a column divider of Finder's column view, a scroll bar)
        func grab(_ frame: CGRect) -> CGPoint { point(edge(frame) + 2, across: vertical ? frame.midX : frame.midY) }
    }

    /// The window's frame from the window server, without a round trip through the command line tool
    private static func serverFrame(of id: Int) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    /// Presses the left button just past the divider of a window, moves it by `distance` in steps and releases it
    /// - Returns: The window's frame at the release, before TilingBud arranges anything
    private func drag(_ divider: Divider, of id: Int, from frame: CGRect, by distance: CGFloat) async throws -> CGRect? {
        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        let start = divider.grab(frame)
        let across = divider.vertical ? start.x : start.y
        let along = divider.vertical ? start.y : start.x
        let end = divider.point(along + distance, across: across)
        post(.mouseMoved, start)
        try await Task.sleep(for: .milliseconds(150))
        post(.leftMouseDown, start)
        try await Task.sleep(for: .milliseconds(150))
        let steps = 12
        for step in 1...steps {
            post(.leftMouseDragged, divider.point(along + distance * CGFloat(step) / CGFloat(steps), across: across))
            try await Task.sleep(for: .milliseconds(30))
        }
        // The app's live resize trails the pointer by one or two drag events and does not apply the release point
        // (Font Book stopped 10 pt short of a 120 pt drag in 12 steps, 7 pt short of 120 in 4 steps; a hand on a real
        // mouse ends with moves of a point or two). Held still at the end, as a hand would, until the edge is there
        for _ in 0..<10 {
            if let now = Self.serverFrame(of: id), abs(divider.edge(now) - (divider.edge(frame) + distance)) <= 3 { break }
            post(.leftMouseDragged, end)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(150))
        let released = Self.serverFrame(of: id)
        post(.leftMouseUp, end)
        try await waitUntilStill()
        return released
    }

    /// Waits until the arranged windows have kept their frames for a second. The pass after the release places the
    /// windows at once, but a neighbour with a minimum size is asked twice before the layout keeps it (1.7 s after the
    /// release with Font Book): a fixed wait read the frames before that, and the drag back grabbed the old edge
    private func waitUntilStill() async throws {
        let ids = try query("--windows").compactMap { $0["id"] as? Int }
        var last: [CGRect?] = []
        var stillSince = ContinuousClock.now
        let deadline = ContinuousClock.now + .seconds(6)
        try await Task.sleep(for: .milliseconds(300))
        while ContinuousClock.now < deadline {
            let frames = ids.map(Self.serverFrame)
            if frames != last {
                last = frames
                stillSince = .now
            } else if ContinuousClock.now - stillSince >= .seconds(1) {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func text(_ frame: CGRect?) -> String {
        frame.map { "(\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height)))" } ?? "-"
    }

    private struct Arranged {
        let id: Int
        let app: String
        let frame: CGRect
    }

    private func arrangedWindows(onSpace space: Int) throws -> [Arranged] {
        try query("--windows").compactMap { window -> Arranged? in
            guard window["space"] as? Int == space, window["floating"] as? Bool == false,
                  window["state"] as? String == "shown",
                  let id = window["id"] as? Int, let frame = Self.frame(window) else { return nil }
            return Arranged(id: id, app: window["app"] as? String ?? "", frame: frame)
        }
    }

    /// The app `just live` starts twice for this test. Its windows are dragged first: the drag stays off the user's work,
    /// and an app of the user can do its own thing (iTerm2 sizes its window in character cells; pressed at its edge
    /// while another app was active it once did not resize and once went back to its size after the release). Activity
    /// Monitor takes 740 x 384 pt at least, so 120 pt off half a screen still fits; Font Book takes no less than 532 pt
    /// in height, and the layout moved the divider of a drag between it and a window above it back to keep that
    private static let testApps: Set<String> = ["Activity Monitor"]

    /// Two windows next to each other: the second starts just after the first, side by side or one above the other,
    /// and they overlap across the divider. With three windows `bsp` puts two of them above each other beside the
    /// third, so no two have the same height
    private static func neighbours(_ windows: [Arranged]) -> (first: Arranged, second: Arranged, divider: Divider)? {
        var pairs: [(first: Arranged, second: Arranged, divider: Divider)] = []
        for first in windows {
            for second in windows where second.id != first.id {
                for divider in [Divider(vertical: false), Divider(vertical: true)] {
                    let gap = divider.start(second.frame) - divider.edge(first.frame)
                    let overlap = divider.vertical
                        ? min(first.frame.maxX, second.frame.maxX) - max(first.frame.minX, second.frame.minX)
                        : min(first.frame.maxY, second.frame.maxY) - max(first.frame.minY, second.frame.minY)
                    if gap >= 0, gap <= 30, overlap > 100 { pairs.append((first, second, divider)) }
                }
            }
        }
        // The test's own windows first, side by side before one above the other
        func rank(_ pair: (first: Arranged, second: Arranged, divider: Divider)) -> Int {
            (testApps.contains(pair.first.app) && testApps.contains(pair.second.app) ? 0 : 2) + (pair.divider.vertical ? 1 : 0)
        }
        return pairs.min { rank($0) < rank($1) }
    }

    func testDraggingADividerMovesTheNeighbour() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_DIVIDER"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_DIVIDER=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access (synthetic mouse events)")
        try XCTSkipIf(NSRunningApplication.runningApplications(withBundleIdentifier: "com.quantor.TilingBud")
            .allSatisfy { $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }, "TilingBud is not running (just run)")
        var report: [String] = []
        defer { try? LiveReport.write(report.joined(separator: "\n"), to: "/tmp/tilingbud_divider_live.txt") }

        let shown = try XCTUnwrap(try query("--spaces").first { $0["focused"] as? Bool == true }?["id"] as? Int)
        // A TilingBud started just before (its first start in a fresh VM) arranges the windows a few seconds later
        var arranged = try arrangedWindows(onSpace: shown)
        for _ in 0..<20 where Self.neighbours(arranged) == nil {
            try await Task.sleep(for: .milliseconds(500))
            arranged = try arrangedWindows(onSpace: shown)
        }
        let onSpace = try query("--windows").filter { $0["space"] as? Int == shown }
        report.append("windows on the space: " + onSpace.map { window in
            "\(window["app"] as? String ?? "?") \(window["id"] as? Int ?? 0) \(window["floating"] as? Bool == true ? "floating" : "arranged") \(Self.text(Self.frame(window)))"
        }.joined(separator: ", "))
        let (first, second, divider) = try XCTUnwrap(Self.neighbours(arranged), "no two arranged windows next to each other on the shown space")
        let side = divider.vertical ? "above" : "left of"
        report.append("before: \(first.app) \(first.id) \(Self.text(first.frame)) \(side) \(second.app) \(second.id) \(Self.text(second.frame))")

        let released = try await drag(divider, of: first.id, from: first.frame, by: Self.distance)
        let firstAfter = try frame(of: first.id), secondAfter = try frame(of: second.id)
        report.append("after dragging \(Int(Self.distance)) pt: released at \(Self.text(released)), then \(Self.text(firstAfter)), \(Self.text(secondAfter))")

        // Back to where the divider was
        if let firstAfter {
            _ = try await drag(divider, of: first.id, from: firstAfter, by: -Self.distance)
            let firstBack = try frame(of: first.id), secondBack = try frame(of: second.id)
            report.append("after dragging back: \(Self.text(firstBack)), \(Self.text(secondBack))")
        }

        let atRelease = try XCTUnwrap(released), grown = try XCTUnwrap(firstAfter), followed = try XCTUnwrap(secondAfter)
        // Where the edge is at the release is the app's choice: iTerm2 sizes its window in character cells and stopped
        // 13 pt short of a 120 pt drag in every run, whatever the pointer did. So the drag only has to have moved it,
        // and TilingBud is measured against the release: it keeps the edge there and the neighbour follows. In a tree
        // of more than two windows the dragged split scales the windows on both of its sides, so only the divider
        // itself is compared
        XCTAssertGreaterThan(divider.edge(atRelease) - divider.edge(first.frame), Self.distance / 2, "the drag resized the window")
        XCTAssertEqual(divider.edge(grown), divider.edge(atRelease), accuracy: Self.slack, "the dragged edge stays where it was released")
        XCTAssertEqual(divider.start(followed) - divider.edge(grown), divider.start(second.frame) - divider.edge(first.frame),
                       accuracy: Self.slack, "the neighbour follows the edge")
    }
}
