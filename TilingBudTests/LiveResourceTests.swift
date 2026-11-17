// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveResourceTests.swift
//  TilingBudTests
//
//  What a release build of TilingBud costs on the real desktop: the test
//  launches the build `just resources` made with a configuration directory of its own (`XDG_CONFIG_HOME`), runs fixed
//  scenarios and reports CPU seconds per minute, idle wake-ups per second, the energy impact `top` shows and the memory
//  footprint per scenario in /tmp/tilingbud_resources.txt. Idle scenarios fail when they exceed the budget recorded for
//  this chip and build in docs/resource-use.md. Opt-in: TEST_RUNNER_TILINGBUD_LIVE_RESOURCES=1, with
//  TEST_RUNNER_TILINGBUD_RESOURCES_APP pointing at the release build.
//

import AppKit
import ApplicationServices
import Darwin
import XCTest
@testable import TilingBud

final class LiveResourceTests: XCTestCase {

    private static let reportPath = "/tmp/tilingbud_resources.txt"
    /// Seconds a scenario settles before it is measured, and how long it is measured
    private static let settle: TimeInterval = 20
    private static let measure: TimeInterval = 60

    /// The figures of one scenario
    struct Figures {
        var cpuSecondsPerMinute: Double
        var wakeupsPerSecond: Double
        var energyImpact: Double?
        var footprintMB: Double

        var line: String {
            String(format: "%.2f s CPU per minute, %.1f wake-ups per second, energy impact %@, footprint %.0f MB",
                   cpuSecondsPerMinute, wakeupsPerSecond, energyImpact.map { String(format: "%.1f", $0) } ?? "n/a", footprintMB)
        }
    }

    private struct Scenario {
        let name: String
        let isIdle: Bool
        let config: String
        /// What happens during the measurement; nil is idle
        let action: ((Process) async throws -> Void)?
    }

    func testResourceUseOfAReleaseBuild() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TILINGBUD_LIVE_RESOURCES"] == "1" else {
            throw XCTSkip("Measures a release build on the real desktop; set TEST_RUNNER_TILINGBUD_LIVE_RESOURCES=1 (just resources)")
        }
        guard let appPath = environment["TILINGBUD_RESOURCES_APP"], FileManager.default.fileExists(atPath: appPath) else {
            throw XCTSkip("TEST_RUNNER_TILINGBUD_RESOURCES_APP must name the release build of TilingBud.app")
        }
        let configHome = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud-resources-\(UUID().uuidString)")
        let configDirectory = configHome.appendingPathComponent(ConfigLocation.folderName)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configHome) }
        let configFile = configDirectory.appendingPathComponent(ConfigLocation.fileName)

        let scenarios = [
            Scenario(name: "idle, own menu bar", isIdle: true, config: Self.config(displays: "own", borders: true), action: nil),
            Scenario(name: "idle, active menu bar", isIdle: true, config: Self.config(displays: "active", borders: true), action: nil),
            Scenario(name: "idle, borders off", isIdle: true, config: Self.config(displays: "own", borders: false), action: nil),
            Scenario(name: "a window moved for 10 s", isIdle: false, config: Self.config(displays: "own", borders: true)) { _ in
                try await Self.moveAWindow(for: 10)
            },
            Scenario(name: "ten space switches", isIdle: false, config: Self.config(displays: "own", borders: true)) { _ in
                try await Self.switchSpaces(10, cli: URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Helpers/tilingbud"))
            }
        ]

        try scenarios[0].config.write(to: configFile, atomically: true, encoding: .utf8)
        let app = try Self.launch(appPath, configHome: configHome)
        defer { app.terminate(); app.waitUntilExit() }

        let budgets = Budgets.load(for: Self.chip, build: MacOSVersion.current.description)
        var lines = [Self.header(budgets: budgets)]
        var overBudget: [String] = []
        for scenario in scenarios {
            // Written into place as an editor saves it: the running app reloads it
            try scenario.config.write(to: configFile, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(Self.settle))
            let figures = try await Self.measure(app) { try await scenario.action?(app) }
            lines.append("\(scenario.name): \(figures.line)")
            if scenario.isIdle, let budget = budgets?.idle[scenario.name] {
                overBudget += budget.exceeded(by: figures).map { "\(scenario.name): \($0)" }
            }
        }
        lines += overBudget.map { "OVER BUDGET \($0)" }
        try LiveReport.write(lines.joined(separator: "\n") + "\n", to: Self.reportPath)
        XCTAssertTrue(overBudget.isEmpty, overBudget.joined(separator: "; "))
    }

    // MARK: - Scenarios

    private static func config(displays: String, borders: Bool) -> String {
        """
        [menu_bar]
        displays = "\(displays)"

        [borders]
        enabled = \(borders)
        """
    }

    private static func launch(_ appPath: String, configHome: URL) throws -> Process {
        let app = Process()
        app.executableURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/TilingBud")
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_CONFIG_HOME"] = configHome.path
        // The test host's own variables would make the build return early as under XCTest
        environment["XCTestConfigurationFilePath"] = nil
        environment["XCInjectBundleInto"] = nil
        environment["DYLD_INSERT_LIBRARIES"] = nil
        app.environment = environment
        try app.run()
        return app
    }

    /// Moves the frontmost window of Activity Monitor back and forth through Accessibility, 30 times a second
    private static func moveAWindow(for seconds: TimeInterval) async throws {
        guard let monitor = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ActivityMonitor").first else {
            throw MeasurementFailed("Activity Monitor is not running (just resources starts it)")
        }
        let element = AXUIElementCreateApplication(monitor.processIdentifier)
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &windows)
        guard let window = (windows as? [AXUIElement])?.first else { throw MeasurementFailed("Activity Monitor shows no window") }
        var origin: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &origin)
        var start = CGPoint.zero
        if let origin { AXValueGetValue(origin as! AXValue, .cgPoint, &start) }   // swiftlint:disable:this force_cast
        let steps = Int(seconds * 30)
        for step in 0..<steps {
            var point = CGPoint(x: start.x + CGFloat(step % 60) * 4, y: start.y)
            if let value = AXValueCreate(.cgPoint, &point) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            }
            try await Task.sleep(for: .milliseconds(33))
        }
        if let value = AXValueCreate(.cgPoint, &start) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
    }

    /// Switches to the next space and back through the release build's own command line tool
    private static func switchSpaces(_ count: Int, cli: URL) async throws {
        for step in 0..<count {
            let tool = Process()
            tool.executableURL = cli
            tool.arguments = ["space", "--focus", step.isMultiple(of: 2) ? "next" : "prev"]
            try tool.run()
            tool.waitUntilExit()
            try await Task.sleep(for: .seconds(1.5))
        }
    }

    // MARK: - Measuring

    /// The process's counters before and after `measure` seconds, with `during` running at the start
    private static func measure(_ app: Process, during: () async throws -> Void) async throws -> Figures {
        let pid = app.processIdentifier
        guard let before = Usage(pid: pid) else { throw MeasurementFailed("proc_pid_rusage refused pid \(pid)") }
        let started = ContinuousClock.now
        try await during()
        let remaining = Duration.seconds(Self.measure) - (ContinuousClock.now - started)
        if remaining > .zero { try await Task.sleep(for: remaining) }
        // `top` samples the last two seconds of the measurement for its energy impact
        let energy = energyImpact(of: pid)
        guard let after = Usage(pid: pid) else { throw MeasurementFailed("proc_pid_rusage refused pid \(pid)") }
        let elapsed = Double((ContinuousClock.now - started).components.seconds)
        return Figures(cpuSecondsPerMinute: (after.cpuSeconds - before.cpuSeconds) / elapsed * 60,
                       wakeupsPerSecond: Double(after.wakeups - before.wakeups) / elapsed,
                       energyImpact: energy,
                       footprintMB: Double(after.footprint) / 1_048_576)
    }

    /// CPU time, wake-ups and footprint of a process of the same user, without root
    struct Usage {
        let cpuSeconds: Double
        let wakeups: UInt64
        let footprint: UInt64

        init?(pid: pid_t) {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard result == 0 else { return nil }
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            let ticks = Double(info.ri_user_time + info.ri_system_time)
            cpuSeconds = ticks * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
            wakeups = info.ri_pkg_idle_wkups + info.ri_interrupt_wkups
            footprint = info.ri_phys_footprint
        }
    }

    /// The energy impact `top` shows for the process over two seconds; nil when `top` gives none
    private static func energyImpact(of pid: pid_t) -> Double? {
        let top = Process()
        top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        top.arguments = ["-l", "2", "-s", "2", "-pid", "\(pid)", "-stats", "pid,power"]
        let pipe = Pipe()
        top.standardOutput = pipe
        guard (try? top.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        top.waitUntilExit()
        // The second sample is the one over the interval; its line starts with the pid
        let line = output.split(separator: "\n").last { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(pid) ") }
        return line?.split(separator: " ").last.flatMap { Double($0) }
    }

    // MARK: - Conditions

    /// The chip ("Apple M3 Ultra"): budgets are kept per chip, not per Mac model
    private static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var brand = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
        return String(cString: brand)
    }

    private static func header(budgets: Budgets?) -> String {
        let power = (try? shell("/usr/bin/pmset", ["-g", "batt"]))?.contains("AC Power") == true ? "mains power" : "battery"
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        return [
            "\(chip), \(power), Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"), "
                + "\(NSScreen.screens.count) display(s), load \(String(format: "%.2f %.2f %.2f", load[0], load[1], load[2]))",
            "Settle \(Int(settle)) s, measure \(Int(measure)) s per scenario; "
                + (budgets.map { "budgets of \($0.source)" } ?? "no budget for this chip and build in docs/resource-use.md yet")
        ].joined(separator: "\n")
    }

    private static func shell(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }
}

/// The idle budgets of docs/resource-use.md for one chip and macOS build: rows of the "Budgets" table,
/// `| Chip | build | scenario | CPU s/min | wake-ups/s | footprint MB |`
struct Budgets {
    struct Budget {
        let cpu: Double
        let wakeups: Double
        let footprint: Double

        func exceeded(by figures: LiveResourceTests.Figures) -> [String] {
            var over: [String] = []
            if figures.cpuSecondsPerMinute > cpu {
                over.append(String(format: "%.2f s CPU per minute, budget %.2f s", figures.cpuSecondsPerMinute, cpu))
            }
            if figures.wakeupsPerSecond > wakeups {
                over.append(String(format: "%.1f wake-ups per second, budget %.1f", figures.wakeupsPerSecond, wakeups))
            }
            if figures.footprintMB > footprint {
                over.append(String(format: "%.0f MB footprint, budget %.0f MB", figures.footprintMB, footprint))
            }
            return over
        }
    }

    let source: String
    let idle: [String: Budget]

    static func load(for chip: String, build: String,
                     file: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .appendingPathComponent("../docs/resource-use.md")) -> Budgets? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return parse(text, chip: chip, build: build)
    }

    static func parse(_ text: String, chip: String, build: String) -> Budgets? {
        guard let section = text.components(separatedBy: "## Budgets").dropFirst().first else { return nil }
        var idle: [String: Budget] = [:]
        for line in section.split(separator: "\n") where line.hasPrefix("|") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 6, cells[0] == chip, build.contains(cells[1]),
                  let cpu = Double(cells[3]), let wakeups = Double(cells[4]), let footprint = Double(cells[5]) else { continue }
            idle[cells[2]] = Budget(cpu: cpu, wakeups: wakeups, footprint: footprint)
        }
        return idle.isEmpty ? nil : Budgets(source: "\(chip), \(build)", idle: idle)
    }
}

/// The budget table is read as the test reads it
final class ResourceBudgetTests: XCTestCase {

    func testTheBudgetsOfThisChipAndBuildAreReadAndCompared() throws {
        let text = """
        ## Budgets

        | Chip | build | scenario | CPU s/min | wake-ups/s | footprint MB |
        |---|---|---|---|---|---|
        | Apple M2 Max | 26A434 | idle, own menu bar | 3.0 | 20 | 120 |
        | Apple M2 Max | 25G77 | idle, own menu bar | 2.0 | 10 | 100 |
        | Apple M1 Pro | 26A434 | idle, own menu bar | 1.0 | 5 | 90 |
        """
        let budgets = try XCTUnwrap(Budgets.parse(text, chip: "Apple M2 Max", build: "27.0.1 (26A434)"))
        let budget = try XCTUnwrap(budgets.idle["idle, own menu bar"])
        XCTAssertEqual(budget.cpu, 3.0)
        let figures = LiveResourceTests.Figures(cpuSecondsPerMinute: 4.1, wakeupsPerSecond: 12, energyImpact: nil, footprintMB: 90)
        XCTAssertEqual(budget.exceeded(by: figures), ["4.10 s CPU per minute, budget 3.00 s"])
        XCTAssertNil(Budgets.parse(text, chip: "Apple M2 Max", build: "27.1 (26B10)"), "no budget for another build")
    }
}

/// A scenario that could not be measured once the run had started: a failure with its reason, not a skip
private struct MeasurementFailed: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
