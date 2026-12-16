// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveWorkspaceMeasurements.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL_MEASURE=1): measures workspaces of TilingBud's own on the real desktop.
//  Where macOS keeps a parked window of each app the test can open (and of Safari, System Settings and the apps of
//  other kinds that run), how long a switch takes with about 30 windows of 8 apps, and what happens when an app whose
//  only window is parked is activated from outside (`open -a`, activation as a Dock click does it). Opens its own
//  windows and closes them afterwards; touches the desktop for about a minute.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveWorkspaceMeasurements: XCTestCase {

    private var manager: NativeManager!
    private var lines: [String] = []
    /// Apps the test started, ended afterwards
    private var started: [NSRunningApplication] = []
    /// Finder windows the test opened, closed afterwards (Finder keeps running)
    private var finderWindows: [Int] = []
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud_live_measure_\(UUID().uuidString)")

    /// Also after a failure: the apps and Finder windows the test opened do not stay on the desktop
    override func tearDown() async throws {
        if let manager {
            for id in finderWindows { try? await manager.closeWindow(id: id) }
        }
        for app in started where !app.isTerminated { app.forceTerminate() }
        finderWindows = []
        started = []
        try await super.tearDown()
    }

    private func snapshot() async throws -> SpaceSnapshot {
        try await Task.sleep(for: .milliseconds(200))
        return try await manager.querySnapshot()
    }

    private static func describe(_ frame: CGRect?) -> String {
        frame.map { "(\(Int($0.minX)), \(Int($0.minY)), \(Int($0.width)) × \(Int($0.height)))" } ?? "none"
    }

    /// Opens files with an app (a new instance the test ends afterwards, or the running one) and waits a moment
    private func open(_ files: [URL], with bundleID: String, newInstance: Bool = true,
                      settle: Duration = .seconds(2)) async throws -> NSRunningApplication? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = newInstance
        let app = files.isEmpty
            ? try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            : try await NSWorkspace.shared.open(files, withApplicationAt: url, configuration: configuration)
        if newInstance { started.append(app) }
        try await Task.sleep(for: settle)
        return app
    }

    private func file(_ name: String, _ contents: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func image(_ name: String, hue: CGFloat) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let bitmap else { throw XCTSkip("no bitmap") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 400, height: 300).fill()
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        return url
    }

    func testMeasureWorkspaces() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_VIRTUAL_MEASURE"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_VIRTUAL_MEASURE=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let memory = folder.appendingPathComponent("workspaces.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        manager = NativeManager(spaceMode: .virtual, workspaceMemory: WorkspaceMemory(file: memory))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        let first = try await snapshot()
        let main = try XCTUnwrap(first.spaces.first { $0.display == 1 && $0.isVisible }, "no workspace on the main display")
        let before = Set(first.windows.map(\.id))
        let edges = try XCTUnwrap(ScreenGeometry.edges(forDisplayIdentifier: main.displayIdentifier ?? ""))

        // About 30 windows of 8 apps on the shown workspace
        let texts = try (1...10).map { try file("text \($0).txt", "Text \($0)") }
        let scripts = try (1...4).map { try file("script \($0).applescript", "-- script \($0)") }
        let images = try (1...5).map { try image("image \($0).png", hue: CGFloat($0) / 6) }
        let folders = try (1...7).map { index -> URL in
            let url = folder.appendingPathComponent("folder \(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        // One file at a time: opened together, Preview shows them in one window
        for (files, app) in [(texts, "com.apple.TextEdit"), (scripts, "com.apple.ScriptEditor2"), (images, "com.apple.Preview"),
                             (folders, "com.apple.finder")] {
            for (index, file) in files.enumerated() {
                _ = try await open([file], with: app, newInstance: index == 0 && app != "com.apple.finder", settle: .milliseconds(400))
            }
        }
        _ = try await open([], with: "com.apple.calculator")
        _ = try await open([], with: "com.apple.ActivityMonitor")
        let fontBook = try await open([], with: "com.apple.FontBook")
        _ = try await open([], with: "com.apple.systempreferences")
        try await Task.sleep(for: .seconds(2))
        var now = try await snapshot()
        let opened = now.windows.filter { !before.contains($0.id) && $0.space == main.id && $0.state == .shown }
        finderWindows = opened.filter { $0.app == "Finder" }.map(\.id)
        let shownCount = now.windows.filter { $0.space == main.id && $0.state == .shown }.count
        let apps = Set(now.windows.filter { $0.space == main.id && $0.state == .shown }.map(\.app))
        lines.append("shown workspace: \(shownCount) windows of \(apps.count) apps")

        // 2.1 Park position: one window of each app moved to a hidden workspace; where macOS keeps it over time
        let hidden = try await manager.createSpace(onDisplay: 1)
        var parkedByApp: [String: Window] = [:]
        for window in now.windows where window.space == main.id && window.state == .shown && parkedByApp[window.app] == nil {
            parkedByApp[window.app] = window
        }
        for (app, window) in parkedByApp.sorted(by: { $0.key < $1.key }) {
            let asked = WorkspaceParking.parkedFrame(size: window.cgFrame.size, edges: edges)
            try await manager.moveWindow(id: window.id, toSpace: hidden)
            var seen: [String] = []
            // Read 300 ms, 1.5 s and 4 s after the move
            for (wait, pause) in [(300, 300), (1500, 1200), (4000, 2500)] {
                try await Task.sleep(for: .milliseconds(pause))
                now = try await snapshot()
                let frame = now.windows.first { $0.id == window.id }?.cgFrame
                let parked = frame.map { WorkspaceParking.isParked($0, edges: edges) } ?? false
                seen.append("\(wait) ms \(Self.describe(frame)) parked \(parked)")
            }
            lines.append("park \(app): asked \(Self.describe(asked)); " + seen.joined(separator: ", "))
            try await manager.moveWindow(id: window.id, toSpace: main.id)
        }

        // 2.2 Switch speed: the full workspace and one with a single window, back and forth
        now = try await snapshot()
        let single = try XCTUnwrap(now.windows.first { $0.space == main.id && $0.app == "Calculator" } ?? now.windows.first { $0.space == main.id })
        try await manager.moveWindow(id: single.id, toSpace: hidden)
        now = try await snapshot()
        let hiddenIndex = try XCTUnwrap(now.spaces.first { $0.id == hidden }?.index)
        let mainIndex = try XCTUnwrap(now.spaces.first { $0.id == main.id }?.index)
        var away: [Int] = []
        var back: [Int] = []
        for _ in 1...3 {
            var clock = ContinuousClock.now
            try await manager.switchToSpace(index: hiddenIndex)
            away.append(Int((ContinuousClock.now - clock) / .milliseconds(1)))
            try await Task.sleep(for: .milliseconds(500))
            clock = ContinuousClock.now
            try await manager.switchToSpace(index: mainIndex)
            back.append(Int((ContinuousClock.now - clock) / .milliseconds(1)))
            try await Task.sleep(for: .milliseconds(500))
        }
        now = try await snapshot()
        lines.append("switch: parking \(shownCount - 1) windows and showing 1: \(away) ms; "
                     + "showing \(shownCount - 1) and parking 1: \(back) ms (windows placed per app in parallel)")

        // 2.3 Focus from outside: Font Book's only window waits in the hidden workspace
        if let fontBook, let window = now.windows.first(where: { $0.pid == Int(fontBook.processIdentifier) && $0.space == main.id }) {
            try await manager.moveWindow(id: window.id, toSpace: hidden)
            for (way, activate) in [("activation (as a Dock click)", { fontBook.activate() }),
                                    ("open -a", { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-a", "Font Book"]) })]
                    as [(String, () -> Void)] {
                try await manager.switchToSpace(index: mainIndex)
                try await Task.sleep(for: .milliseconds(1500))
                let clock = ContinuousClock.now
                activate()
                var shownAfter: Int?
                var focused: [Int] = []
                while ContinuousClock.now - clock < .seconds(3), shownAfter == nil {
                    now = try await manager.querySnapshot()
                    if let id = now.windows.first(where: \.hasFocus)?.id, focused.last != id { focused.append(id) }
                    if now.spaces.first(where: { $0.id == hidden })?.isVisible == true {
                        shownAfter = Int((ContinuousClock.now - clock) / .milliseconds(1))
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                lines.append("focus from outside by \(way): its workspace shown after \(shownAfter.map { "\($0) ms" } ?? "no switch within 3 s"), "
                             + "focus went to \(focused.map { $0 == window.id ? "Font Book" : String($0) })")
            }
        }

        // Back as it was
        try await manager.switchToSpace(index: mainIndex)
        try await manager.destroySpace(id: hidden)
        await manager.putWindowsBack()

        let report = lines.joined(separator: "\n")
        try LiveReport.write(report, to: "/tmp/tilingbud_virtual_measure.txt")
        XCTAssertGreaterThanOrEqual(shownCount, 25, report)
    }
}
