// SPDX-License-Identifier: GPL-3.0-or-later
//
//  Responsiveness.swift
//  TilingBud
//
//  How fast TilingBud reacts, kept in memory for the latest events and printed by `tilingbud doctor`:
//  from a change event to a placed new window, the snapshot read, the placement, and the apps
//  slowest to answer. Recording costs a lock and an array append, so release builds keep it.
//

import AppKit

nonisolated final class Responsiveness: @unchecked Sendable {

    static let shared = Responsiveness()

    enum Measure: String, CaseIterable {
        case newWindow = "new window placed after its change event"
        case snapshot = "snapshot read"
        case placement = "placement"
    }

    /// Median, 95th percentile and maximum of a list of durations
    struct Summary: Equatable {
        let median: Duration
        let percentile95: Duration
        let maximum: Duration
        let count: Int

        init?(_ samples: [Duration]) {
            guard !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            median = sorted[(sorted.count - 1) / 2]
            percentile95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
            maximum = sorted[sorted.count - 1]
            count = sorted.count
        }
    }

    /// Events kept per measure
    static let kept = 100
    /// A change event older than this when a window joins did not bring that window
    static let changeExpiry: Duration = .seconds(2)

    private let lock = NSLock()
    private let clock: () -> ContinuousClock.Instant
    private var samples: [Measure: [Duration]] = [:]
    private var slowestAnswerByPid: [Int: Duration] = [:]
    private var changeSignaledAt: ContinuousClock.Instant?

    init(clock: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
    }

    func record(_ duration: Duration, for measure: Measure) {
        lock.lock(); defer { lock.unlock() }
        samples[measure, default: []].append(duration)
        if samples[measure]!.count > Self.kept { samples[measure]!.removeFirst() }
    }

    /// One Accessibility job for a window of the app took this long; the slowest per app is kept
    func recordAnswer(pid: Int, took duration: Duration) {
        lock.lock(); defer { lock.unlock() }
        slowestAnswerByPid[pid] = max(slowestAnswerByPid[pid] ?? .zero, duration)
    }

    /// Something changed (window server, Accessibility or workspace event); the first event since the last pass counts
    func changeSignaled() {
        lock.lock(); defer { lock.unlock() }
        if changeSignaledAt == nil { changeSignaledAt = clock() }
    }

    /// The change event a layout pass answers, cleared for the next pass; nil when there was none recently.
    // Limit: the first event since the last pass stands for the window's own event; a focus change just before a
    // new window shifts the time by at most `changeExpiry`. Tag snapshots with their event if that ever matters.
    func takeChange() -> ContinuousClock.Instant? {
        lock.lock(); defer { lock.unlock() }
        defer { changeSignaledAt = nil }
        guard let at = changeSignaledAt, clock() - at <= Self.changeExpiry else { return nil }
        return at
    }

    func summary(of measure: Measure) -> Summary? {
        lock.lock(); defer { lock.unlock() }
        return Summary(samples[measure] ?? [])
    }

    /// The section of `tilingbud doctor`
    func reportLines(appName: (Int) -> String? = { NSRunningApplication(processIdentifier: pid_t($0))?.localizedName }) -> [String] {
        let summaries = Measure.allCases.compactMap { measure in summary(of: measure).map { (measure, $0) } }
        lock.lock(); let answers = slowestAnswerByPid; lock.unlock()
        guard !summaries.isEmpty || !answers.isEmpty else { return ["responsiveness: nothing measured yet"] }
        var lines = ["responsiveness (latest \(Self.kept) events each):"]
        for (measure, summary) in summaries {
            lines.append("  \(measure.rawValue): median \(Self.text(summary.median)), 95% \(Self.text(summary.percentile95)), "
                         + "max \(Self.text(summary.maximum)) (\(summary.count) events)")
        }
        let slowest = answers.sorted { $0.value > $1.value }.prefix(3)
            .map { "\(appName($0.key) ?? "pid \($0.key)") \(Self.text($0.value))" }
        if !slowest.isEmpty { lines.append("  slowest apps to answer: " + slowest.joined(separator: ", ")) }
        return lines
    }

    private static func text(_ duration: Duration) -> String {
        "\(Int((Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15).rounded())) ms"
    }
}
