// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveVirtualSpacesTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL=1): workspaces of TilingBud's own on the real desktop. Creates a workspace
//  on the main display, moves the Activity Monitor window `just live` started there (parked), shows it (the main
//  display's other windows parked), gives the parked Font Book the focus from outside (its workspace comes back),
//  removes the workspace and puts every window back. Reports where macOS kept a parked window, how long a switch took
//  and whether every window of the main display is back where it was. Touches the desktop for about ten seconds.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveVirtualSpacesTests: XCTestCase {

    /// The most recently launched instance of the app with this name (the one `open -n` started for the test)
    private static func newestInstance(of app: String) -> Int? {
        NSWorkspace.shared.runningApplications
            .filter { $0.localizedName == app }
            .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
            .map { Int($0.processIdentifier) }
    }

    private static func describe(_ frame: CGRect?) -> String {
        frame.map { "(\(Int($0.minX)), \(Int($0.minY)), \(Int($0.width)) × \(Int($0.height)))" } ?? "none"
    }

    private static func isNear(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    func testLiveWorkspacesParkShowAndPutBack() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_VIRTUAL"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud_live_workspaces_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let manager = NativeManager(spaceMode: .virtual, workspaceMemory: WorkspaceMemory(file: file))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        func snapshot() async throws -> SpaceSnapshot {
            try await Task.sleep(for: .milliseconds(200))
            return try await manager.querySnapshot()
        }
        func frame(_ id: Int, in snapshot: SpaceSnapshot) -> CGRect? { snapshot.windows.first { $0.id == id }?.cgFrame }

        let start = try await snapshot()
        let main = try XCTUnwrap(start.spaces.first { $0.display == 1 && $0.isVisible }, "no workspace on the main display")
        let monitorPid = try XCTUnwrap(Self.newestInstance(of: "Activity Monitor"), "Activity Monitor is not running")
        let fontBookPid = try XCTUnwrap(Self.newestInstance(of: "Font Book"), "Font Book is not running")
        let monitor = try XCTUnwrap(start.windows.first { $0.pid == monitorPid && $0.space == main.id }, "no Activity Monitor window on the main display")
        let fontBook = try XCTUnwrap(start.windows.first { $0.pid == fontBookPid && $0.space == main.id }, "no Font Book window on the main display")
        let before = Dictionary(start.windows.filter { $0.space == main.id && !$0.isSticky && $0.state == .shown }.map { ($0.id, $0.cgFrame) },
                                uniquingKeysWith: { first, _ in first })
        var lines = ["main display: workspace \(main.id) with \(before.count) windows"]

        try manager.startMonitoring { Task { @MainActor in _ = try? await manager.querySnapshot() } }
        defer { manager.stopMonitoring() }

        // Parked: where macOS keeps a window placed with 1 pt in view at the side and 32 pt at the bottom
        let workspace = try await manager.createSpace(onDisplay: 1)
        try await manager.moveWindow(id: monitor.id, toSpace: workspace)
        try await Task.sleep(for: .milliseconds(600))
        var now = try await snapshot()
        let parked = frame(monitor.id, in: now)
        let edges = ScreenGeometry.edges(forDisplayIdentifier: main.displayIdentifier ?? "")
        let asked = edges.map { WorkspaceParking.parkedFrame(size: monitor.cgFrame.size, edges: $0) }
        let outOfTheWay = parked.flatMap { frame in edges.map { WorkspaceParking.isParked(frame, edges: $0) } } ?? false
        lines.append("park Activity Monitor: asked \(Self.describe(asked)), kept by macOS \(Self.describe(parked)), "
                     + "held: \(Self.isNear(parked, asked)), only the strip in view: \(outOfTheWay)")

        // Showing the workspace: its window back, the main display's other windows parked
        let index = try XCTUnwrap(now.spaces.first { $0.id == workspace }?.index)
        let switchStart = ContinuousClock.now
        try await manager.switchToSpace(index: index)
        let switchTime = ContinuousClock.now - switchStart
        now = try await snapshot()
        let shownBack = Self.isNear(frame(monitor.id, in: now), monitor.cgFrame)
        // Parked: no more of it in view than the strip at the side and at the bottom
        let othersParked = before.keys.filter { $0 != monitor.id }.allSatisfy { id in
            guard let parkedFrame = frame(id, in: now), let edges else { return false }
            return !edges.screen.insetBy(dx: 2, dy: 33).intersects(parkedFrame)
        }
        lines.append("switch: \(Int(switchTime / .milliseconds(1))) ms for \(before.count) windows, Activity Monitor back: \(shownBack), the others parked: \(othersParked)")

        // Focus from outside: Font Book, parked with the first workspace, is activated by another app
        NSRunningApplication(processIdentifier: pid_t(fontBookPid))?.activate()
        try await Task.sleep(for: .milliseconds(1500))
        now = try await snapshot()
        let cameBack = now.spaces.first { $0.id == main.id }?.isVisible == true
        lines.append("focus from outside on parked Font Book: its workspace shown: \(cameBack), Font Book back: \(Self.isNear(frame(fontBook.id, in: now), fontBook.cgFrame))")

        // Removing the workspace gives its window to the shown one; quitting puts everything back
        try await manager.switchToSpace(index: try XCTUnwrap(now.spaces.first { $0.id == main.id }?.index))
        try await manager.destroySpace(id: workspace)
        await manager.putWindowsBack()
        try await Task.sleep(for: .milliseconds(600))
        now = try await snapshot()
        let notBack = before.filter { id, original in !Self.isNear(frame(id, in: now), original) }.map(\.key).sorted()
        lines.append("after removing the workspace: windows not back where they were: \(notBack)")

        let report = lines.joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_virtual_live.txt")
        XCTAssertTrue(outOfTheWay, report)
        XCTAssertTrue(shownBack, report)
        XCTAssertTrue(othersParked, report)
        XCTAssertTrue(cameBack, report)
        XCTAssertTrue(notBack.isEmpty, report)
    }
}
