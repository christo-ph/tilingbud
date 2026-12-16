// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveVirtualSpacesTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL=1): workspaces of TilingBud's own on the real desktop. Creates a workspace
//  on the main display, moves the Activity Monitor window `just live` started there (parked), shows it (the main
//  display's other windows parked), gives the parked Font Book the focus from outside (its workspace comes back), opens
//  a TextEdit document in the new workspace and puts it into native full screen, switches to the first workspace while
//  the full-screen space is shown and ends full screen (the document is back in its own workspace, parked), removes the
//  workspace and puts every window back. Reports where macOS kept a parked window, how long a switch took and whether every window of the main display
//  is back where it was. Touches the desktop for about twenty seconds.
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

        // Native full screen (TextEdit: Activity Monitor has none): the workspaces keep their windows while the
        // full-screen space is shown, a switch brings the desktop forward, and the window comes back to its own workspace
        // when full screen ends
        try await manager.switchToSpace(index: index)
        let document = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud-live-full-screen.txt")
        try "full screen".write(to: document, atomically: true, encoding: .utf8)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let textEditURL = try XCTUnwrap(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"))
        let textEdit = try await NSWorkspace.shared.open([document], withApplicationAt: textEditURL, configuration: configuration)
        defer { textEdit.forceTerminate() }
        var edited: Window?
        for _ in 0..<25 where edited == nil {
            now = try await snapshot()
            edited = now.windows.first { $0.pid == Int(textEdit.processIdentifier) && $0.space == workspace }
        }
        let editor = try XCTUnwrap(edited, "the TextEdit document did not join the shown workspace")
        let entered = try await manager.toggleNativeFullScreen(id: editor.id)
        try await Task.sleep(for: .seconds(2))
        now = try await snapshot()
        let listedInFullScreen = now.windows.contains { $0.id == fontBook.id && $0.space == main.id }
        try await manager.switchToSpace(index: try XCTUnwrap(now.spaces.first { $0.id == main.id }?.index))
        try await Task.sleep(for: .milliseconds(1500))
        now = try await snapshot()
        let desktopForward = now.windows.first { $0.id == fontBook.id }?.state == .shown
        _ = try await manager.toggleNativeFullScreen(id: editor.id)
        try await Task.sleep(for: .seconds(2))
        now = try await snapshot()
        let afterFullScreen = now.windows.first { $0.id == editor.id }
        let backInItsWorkspace = afterFullScreen?.space == workspace
        let parkedAfterFullScreen = afterFullScreen.flatMap { window in edges.map { WorkspaceParking.isParked(window.cgFrame, edges: $0) } } ?? false
        lines.append("full screen: entered: \(entered), Font Book still listed: \(listedInFullScreen), switch brought the desktop "
                     + "forward: \(desktopForward), the document back in its workspace: \(backInItsWorkspace), parked: \(parkedAfterFullScreen)")

        // Removing the workspace gives its window to the shown one; quitting puts everything back
        try await manager.destroySpace(id: workspace)
        await manager.putWindowsBack()
        try await Task.sleep(for: .milliseconds(600))
        now = try await snapshot()
        let notBack = before.filter { id, original in !Self.isNear(frame(id, in: now), original) }.map(\.key).sorted()
        let app = Dictionary(start.windows.map { ($0.id, $0.app) }, uniquingKeysWith: { first, _ in first })
        let notBackNamed = notBack.map { id in
            "\(id) \(app[id] ?? "-") \(Self.describe(before[id])) -> \(Self.describe(frame(id, in: now)))"
        }
        lines.append("after removing the workspace: windows not back where they were: \(notBackNamed)")

        let report = lines.joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_virtual_live.txt")
        XCTAssertTrue(outOfTheWay, report)
        XCTAssertTrue(shownBack, report)
        XCTAssertTrue(othersParked, report)
        XCTAssertTrue(cameBack, report)
        XCTAssertTrue(entered, report)
        XCTAssertTrue(listedInFullScreen, report)
        XCTAssertTrue(desktopForward, report)
        XCTAssertTrue(backInItsWorkspace, report)
        XCTAssertTrue(parkedAfterFullScreen, report)
        XCTAssertTrue(notBack.isEmpty, report)
    }

    /// Opt in with TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL=1: TilingBud ends without putting its windows back (a crash), and
    /// the next start finds the parked window in its workspace from the memory, still parked, and brings it back where
    /// it was when its workspace is shown
    func testLiveWorkspacesComeBackAfterACrash() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_VIRTUAL"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud_live_crash_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let crashed = NativeManager(spaceMode: .virtual, workspaceMemory: WorkspaceMemory(file: file))
        try XCTSkipIf(crashed.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        func snapshot(_ manager: NativeManager) async throws -> SpaceSnapshot {
            try await Task.sleep(for: .milliseconds(200))
            return try await manager.querySnapshot()
        }
        let start = try await snapshot(crashed)
        let main = try XCTUnwrap(start.spaces.first { $0.display == 1 && $0.isVisible }, "no workspace on the main display")
        let monitorPid = try XCTUnwrap(Self.newestInstance(of: "Activity Monitor"), "Activity Monitor is not running")
        let monitor = try XCTUnwrap(start.windows.first { $0.pid == monitorPid && $0.space == main.id }, "no Activity Monitor window on the main display")
        let edges = ScreenGeometry.edges(forDisplayIdentifier: main.displayIdentifier ?? "")

        let workspace = try await crashed.createSpace(onDisplay: 1)
        try await crashed.moveWindow(id: monitor.id, toSpace: workspace)
        try await Task.sleep(for: .milliseconds(600))
        // The crash: nothing puts the window back; a new start reads the memory the first one left
        let started = NativeManager(spaceMode: .virtual, workspaceMemory: WorkspaceMemory(file: file))
        var now = try await snapshot(started)
        let found = now.windows.first { $0.id == monitor.id }
        let inItsWorkspace = found?.space == workspace
        let stillParked = found.flatMap { window in edges.map { WorkspaceParking.isParked(window.cgFrame, edges: $0) } } ?? false
        try await started.switchToSpace(index: try XCTUnwrap(now.spaces.first { $0.id == workspace }?.index))
        now = try await snapshot(started)
        let backWhereItWas = Self.isNear(now.windows.first { $0.id == monitor.id }?.cgFrame, monitor.cgFrame)

        try await started.switchToSpace(index: try XCTUnwrap(now.spaces.first { $0.id == main.id }?.index))
        try await started.destroySpace(id: workspace)
        await started.putWindowsBack()
        try await Task.sleep(for: .milliseconds(600))
        now = try await snapshot(started)
        let report = ["after the crash: Activity Monitor in its workspace: \(inItsWorkspace), still parked: \(stillParked), "
                      + "back where it was when shown: \(backWhereItWas)",
                      "at the end: Activity Monitor where it started: \(Self.isNear(now.windows.first { $0.id == monitor.id }?.cgFrame, monitor.cgFrame))"]
            .joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_virtual_crash_live.txt")
        XCTAssertTrue(inItsWorkspace, report)
        XCTAssertTrue(stillParked, report)
        XCTAssertTrue(backWhereItWas, report)
    }

    /// Whether macOS shows the display it puts up while the only monitor wakes
    // macos-behavior: stand-in-display-while-monitor-wakes
    private static func standInShown() -> Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayVendorNumber($0) == ScreenGeometry.standInVendor }
    }

    /// Opt in (TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL_WAKE=1), in a virtual machine only: on the real Mac the lock screen
    /// after display sleep would end the run. Puts the display to sleep, wakes it and reads the workspaces all the while:
    /// afterwards they and their windows are the same, whether or not macOS showed its stand-in display meanwhile.
    func testLiveWorkspacesStayWhenTheMonitorWakes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_VIRTUAL_WAKE"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL_WAKE=1")
        try XCTSkipUnless(LiveReport.isVirtualMachine, "display sleep only in a virtual machine")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud_live_wake_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let manager = NativeManager(spaceMode: .virtual, workspaceMemory: WorkspaceMemory(file: file))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        func membership(_ snapshot: SpaceSnapshot) -> [Int: Int] {
            Dictionary(snapshot.windows.map { ($0.id, $0.space) }, uniquingKeysWith: { first, _ in first })
        }
        func run(_ tool: String, _ arguments: [String]) throws {
            let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
            process.waitUntilExit()
        }

        let before = try await manager.querySnapshot()
        try run("/usr/bin/pmset", ["displaysleepnow"])
        try await Task.sleep(for: .seconds(5))
        try run("/usr/bin/caffeinate", ["-u", "-t", "2"])
        // Read as TilingBud does while the display wakes: the stand-in lasts about four seconds
        var standInSeen = false
        let end = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < end {
            standInSeen = standInSeen || Self.standInShown()
            _ = try? await manager.querySnapshot()
            try await Task.sleep(for: .milliseconds(200))
        }
        let after = try await manager.querySnapshot()

        let sameWorkspaces = after.spaces.map(\.id) == before.spaces.map(\.id)
        let moved = membership(before).filter { id, space in membership(after)[id].map { $0 != space } ?? false }.keys.sorted()
        let report = ["stand-in display seen: \(standInSeen)",
                      "workspaces before \(before.spaces.map(\.id)), after \(after.spaces.map(\.id))",
                      "windows in another workspace afterwards: \(moved)"].joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_virtual_wake_live.txt")
        XCTAssertTrue(sameWorkspaces, report)
        XCTAssertTrue(moved.isEmpty, report)
    }
}
