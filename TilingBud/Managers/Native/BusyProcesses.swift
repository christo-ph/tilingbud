// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BusyProcesses.swift
//  TilingBud
//
//  The process that keeps the Mac busy, measured as the CPU time every process used over a moment (libproc, the
//  numbers Activity Monitor shows). Used when spaces stop switching: a busy Mac shows a space seconds late or not at
//  all, and the notice names what keeps it busy.
//

import Darwin
import Foundation

nonisolated enum BusyProcesses {

    struct Busy: Equatable {
        let pid: pid_t
        let name: String
        /// Percent of one core, as Activity Monitor counts it (a process on four cores reaches 400)
        let percent: Int
    }

    /// System processes that macOS starts again by itself after they quit, with what they do: the notice offers to
    /// quit them
    static let restartable: [String: LocalizedStringResource] = [
        // macos-behavior: live-activity-renderer-keeps-mac-busy
        "WidgetRenderer_Activities": "Draws Live Activities, such as a call taken on this Mac",
    ]

    /// Processes that are busy because others are (the window server draws what they draw) or that cannot be quit
    private static let consequences: Set<String> = ["WindowServer", "kernel_task"]

    /// The busiest process over `interval` with at least `threshold` percent; nil when none is that busy
    static func busiest(over interval: Duration = .seconds(1), threshold: Int = 40) async -> Busy? {
        let before = cpuTimes()
        try? await Task.sleep(for: interval)
        let seconds = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
        return busiest(before: before, after: cpuTimes(), seconds: seconds, threshold: threshold, name: ProcessLookup.name(of:))
    }

    /// - Parameters:
    ///   - before: CPU time in nanoseconds per process at the start
    ///   - after: The same at the end
    static func busiest(before: [pid_t: UInt64], after: [pid_t: UInt64], seconds: Double, threshold: Int,
                        name: (pid_t) -> String?) -> Busy? {
        let own = getpid()
        let busy = after.compactMap { pid, end -> Busy? in
            guard pid != own, let start = before[pid], end >= start, let name = name(pid), !consequences.contains(name) else { return nil }
            return Busy(pid: pid, name: name, percent: Int(Double(end - start) / 1e9 / seconds * 100))
        }
        return busy.filter { $0.percent >= threshold }.max { $0.percent < $1.percent }
    }

    /// CPU time in nanoseconds of every process this user may read
    private static func cpuTimes() -> [pid_t: UInt64] {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(count) * 2)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var times: [pid_t: UInt64] = [:]
        for pid in pids.prefix(Int(max(found, 0))) where pid > 0 {
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard result == 0 else { continue }
            // The times are in Mach ticks on Apple silicon and in nanoseconds on Intel; the timebase converts both
            let ticks = usage.ri_user_time + usage.ri_system_time
            times[pid] = ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
        }
        return times
    }
}
