// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ProcessLookup.swift
//  TilingBud
//
//  Name and program path of another process by its pid, for the busy-process hint, the window rules and the
//  shortcut warnings.
//

import Darwin

nonisolated enum ProcessLookup {
    /// The short name of a process (`proc_name`); nil when the process is gone
    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The path of the program a process runs (`proc_pidpath`); nil when the process is gone
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
