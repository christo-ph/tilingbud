// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveCommandLineTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_CLI=1, see `just live CLI`): runs the built `tilingbud` tool against
//  the running TilingBud app on the real desktop. Switches spaces and moves a window of a separate Activity
//  Monitor instance (started by `just live CLI`) to the next space and back. Writes the result to
//  /tmp/tilingbud_cli_live.txt.
//

import XCTest
import AppKit
@testable import TilingBud

final class LiveCommandLineTests: XCTestCase {

    private struct Run {
        let status: Int32
        let output: Data
        let errors: String
    }

    private func json(_ args: String...) throws -> [[String: Any]] {
        let run = try tool(["query"] + args)
        XCTAssertEqual(run.status, 0, run.errors)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: run.output) as? [[String: Any]], "query \(args) is a JSON array")
    }

    private func tool(_ args: [String]) throws -> Run {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tilingbud")
        process.arguments = args
        process.environment = ["LLVM_PROFILE_FILE": "/dev/null"]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        return Run(status: process.terminationStatus, output: output.fileHandleForReading.readDataToEndOfFile(),
                   errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    private func focusedIndex() throws -> Int? {
        try json("--spaces").first { $0["focused"] as? Bool == true }?["index"] as? Int
    }

    func testLiveToolAgainstTheRunningApp() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_CLI"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_CLI=1 (see just live CLI)")
        var report: [String] = []
        defer { try? LiveReport.write(report.joined(separator: "\n"), to: "/tmp/tilingbud_cli_live.txt") }

        let spaces = try json("--spaces")
        report.append("query --spaces: \(spaces.count) spaces")
        let start = try XCTUnwrap(focusedIndex())

        XCTAssertEqual(try tool(["space", "--focus", "next"]).status, 0)
        let afterNext = try focusedIndex()
        XCTAssertEqual(try tool(["space", "--focus", "prev"]).status, 0)
        let back = try focusedIndex()
        report.append("space --focus next/prev: \(start) -> \(afterNext.map(String.init) ?? "?") -> \(back.map(String.init) ?? "?")")
        XCTAssertEqual(back, start, "next then prev returns to the start")

        let monitor = try XCTUnwrap(NSWorkspace.shared.runningApplications.filter { $0.localizedName == "Activity Monitor" }
            .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }, "just live CLI starts an Activity Monitor instance")
        let window = try XCTUnwrap(try json("--windows").first { $0["pid"] as? Int == Int(monitor.processIdentifier) }, "its window is listed")
        let windowID = try XCTUnwrap(window["id"] as? Int)
        let origin = try XCTUnwrap(spaces.first { $0["id"] as? Int == window["space"] as? Int }?["index"] as? Int)

        let there = try tool(["window", "--space", "next", "--id", "\(windowID)", "--follow"])
        let moved = try json("--windows").first { $0["id"] as? Int == windowID }
        let movedTo = try json("--spaces").first { $0["id"] as? Int == moved?["space"] as? Int }?["index"] as? Int
        report.append("window --space next --follow: exit \(there.status) \(there.errors) window on space \(movedTo.map(String.init) ?? "?"), focused space \(try focusedIndex().map(String.init) ?? "?")")
        XCTAssertEqual(there.status, 0, there.errors)
        XCTAssertNotEqual(movedTo, origin)
        XCTAssertEqual(try focusedIndex(), movedTo, "followed the window")

        let home = try tool(["window", "--space", "\(origin)", "--id", "\(windowID)", "--follow"])
        report.append("window --space \(origin) --follow: exit \(home.status) \(home.errors)")
        XCTAssertEqual(home.status, 0, home.errors)
    }
}
