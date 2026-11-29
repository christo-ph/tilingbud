// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyMappingGuard.swift
//  TilingBud
//
//  Takes TilingBud's key mapping back when TilingBud ends without quitting (killed, crashed, force quit). The system
//  keeps a `UserKeyMapping` after the process that set it is gone, so a small shell waits on a pipe whose writing end
//  only TilingBud holds: when TilingBud ends in any way the kernel closes that end, the shell reads end of file and
//  clears the mapping if it is still TilingBud's. Quitting stops the shell first, so it never runs twice.
//

import Foundation
import os

final class KeyMappingGuard {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "keyboard")

    private let process: Process
    private let pipe: Pipe

    private init(process: Process, pipe: Pipe) {
        self.process = process
        self.pipe = pipe
    }

    /// Starts a guard for the mapping; nil when the shell could not be started
    static func start(for mapping: [[String: UInt64]], hidutil: String = "/usr/bin/hidutil") -> KeyMappingGuard? {
        // macos-behavior: key-mapping-outlives-process
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script(for: KeyRemapper.pairs(mapping), hidutil: hidutil)]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            logger.error("the guard of the key mapping could not be started: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return KeyMappingGuard(process: process, pipe: pipe)
    }

    /// Ends the guard without touching the mapping (on quit, after TilingBud took the mapping back itself, and before a
    /// new mapping gets a guard of its own)
    func stop() {
        process.terminate()
        try? pipe.fileHandleForWriting.close()
    }

    /// What happens when TilingBud ends: the writing end closes and the guard takes the mapping back
    func release() {
        try? pipe.fileHandleForWriting.close()
    }

    var isRunning: Bool { process.isRunning }

    /// Waits for end of file on its input, then clears the mapping only while every value of TilingBud's pairs is still
    /// in it, so a mapping another tool set since stays
    static func script(for pairs: Set<[UInt64]>, hidutil: String) -> String {
        let values = Set(pairs.flatMap { $0 }).sorted().map(String.init).joined(separator: " ")
        return """
        while read -r _; do :; done
        listing=$("\(hidutil)" property --get UserKeyMapping) || exit 0
        for value in \(values); do
          case "$listing" in *"= $value;"*) ;; *) exit 0 ;; esac
        done
        "\(hidutil)" property --set '{"UserKeyMapping":[]}'
        """
    }
}
