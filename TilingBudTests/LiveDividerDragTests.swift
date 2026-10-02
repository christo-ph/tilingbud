// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveDividerDragTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_DIVIDER=1): drags the divider between two windows the running TilingBud app
//  arranges side by side on the shown space, with synthetic mouse events at the left window's right edge, and reads
//  the frames afterwards: the divider is where it was released and the right window
//  follows it. Drags back at the end. Writes the result to /tmp/tilingbud_divider_live.txt.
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

    /// Presses the left button at a point, moves it by `dx` in steps and releases it
    private func drag(from start: CGPoint, by dx: CGFloat) async throws {
        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, start)
        try await Task.sleep(for: .milliseconds(150))
        post(.leftMouseDown, start)
        try await Task.sleep(for: .milliseconds(150))
        let steps = 12
        for step in 1...steps {
            post(.leftMouseDragged, CGPoint(x: start.x + dx * CGFloat(step) / CGFloat(steps), y: start.y))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(150))
        post(.leftMouseUp, CGPoint(x: start.x + dx, y: start.y))
        try await Task.sleep(for: .milliseconds(1500))
    }

    private static func text(_ frame: CGRect?) -> String {
        frame.map { "(\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height)))" } ?? "-"
    }

    private struct Arranged {
        let id: Int
        let frame: CGRect
    }

    private func arrangedWindows(onSpace space: Int) throws -> [Arranged] {
        try query("--windows").compactMap { window -> Arranged? in
            guard window["space"] as? Int == space, window["floating"] as? Bool == false,
                  window["state"] as? String == "shown",
                  let id = window["id"] as? Int, let frame = Self.frame(window) else { return nil }
            return Arranged(id: id, frame: frame)
        }
    }

    /// Two windows side by side: same top and height, the right one starting just after the left one
    private static func sideBySide(_ windows: [Arranged]) -> (Arranged, Arranged)? {
        for left in windows {
            for right in windows where right.id != left.id {
                let sameRow = abs(left.frame.minY - right.frame.minY) < 3 && abs(left.frame.height - right.frame.height) < 3
                let gap = right.frame.minX - left.frame.maxX
                if sameRow, gap >= 0, gap <= 30 { return (left, right) }
            }
        }
        return nil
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
        for _ in 0..<20 where Self.sideBySide(arranged) == nil {
            try await Task.sleep(for: .milliseconds(500))
            arranged = try arrangedWindows(onSpace: shown)
        }
        let onSpace = try query("--windows").filter { $0["space"] as? Int == shown }
        report.append("windows on the space: " + onSpace.map { window in
            "\(window["app"] as? String ?? "?") \(window["id"] as? Int ?? 0) \(window["floating"] as? Bool == true ? "floating" : "arranged") \(Self.text(Self.frame(window)))"
        }.joined(separator: ", "))
        let (left, right) = try XCTUnwrap(Self.sideBySide(arranged), "no two arranged windows side by side on the shown space")
        report.append("before: left \(left.id) \(Self.text(left.frame)), right \(right.id) \(Self.text(right.frame))")

        // The resize area reaches past the window's edge; grabbing just outside it keeps the press away from the app's
        // own controls at the edge (a column divider of Finder's column view, a scroll bar)
        let edge = CGPoint(x: left.frame.maxX + 2, y: left.frame.midY)
        try await drag(from: edge, by: Self.distance)
        let leftAfter = try frame(of: left.id), rightAfter = try frame(of: right.id)
        report.append("after dragging \(Int(Self.distance)) pt: left \(Self.text(leftAfter)), right \(Self.text(rightAfter))")

        // Back to where the divider was
        if let leftAfter {
            try await drag(from: CGPoint(x: leftAfter.maxX + 2, y: leftAfter.midY), by: -Self.distance)
            let leftBack = try frame(of: left.id), rightBack = try frame(of: right.id)
            report.append("after dragging back: left \(Self.text(leftBack)), right \(Self.text(rightBack))")
        }

        let grown = try XCTUnwrap(leftAfter), followed = try XCTUnwrap(rightAfter)
        // In a tree of more than two windows the dragged split scales the windows on both of its sides, so only the
        // divider itself is compared: it moved by the drag, and the neighbour starts right after it again
        XCTAssertEqual(grown.maxX, left.frame.maxX + Self.distance, accuracy: Self.slack, "the dragged edge is where it was released")
        XCTAssertEqual(followed.minX - grown.maxX, right.frame.minX - left.frame.maxX, accuracy: Self.slack, "the neighbour follows the edge")
    }
}
