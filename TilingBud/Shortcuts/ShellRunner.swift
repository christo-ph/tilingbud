// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShellRunner.swift
//  TilingBud
//
//  Runs the shell command of a shortcut (a value that is not a TilingBud command) through the user's login shell, so the PATH of the user's
//  profile applies (launchd starts TilingBud with a short PATH). Input, output and error go to /dev/null, the
//  current directory is the home folder. Only `ShortcutAction.shell` and signals reach here, which only the
//  configuration file builds; the command server never does.
//

import Foundation
import os

nonisolated struct ShellRunner {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "shortcuts")

    /// Starts the executable with the arguments and the environment variables added to TilingBud's, and calls back with
    /// its exit status; throws when it cannot start
    var launch: (_ executable: URL, _ arguments: [String], _ environment: [String: String],
                 _ onExit: @escaping @Sendable (Int32) -> Void) throws -> Void = ShellRunner.launchProcess
    /// The user's login shell
    var loginShell: () -> String = ShellRunner.userShell

    /// Starts the command and returns at once
    func start(_ line: String) throws {
        try start(line, environment: [:]) {}
    }

    /// Starts the command with these environment variables and calls back when it ended (a signal)
    func start(_ line: String, environment: [String: String], onExit: @escaping @Sendable () -> Void) throws {
        try launch(URL(fileURLWithPath: loginShell()), ["-l", "-c", line], environment) { status in
            Self.logger.info("shell command \(line, privacy: .private) ended with status \(status, privacy: .public)")
            onExit()
        }
    }

    /// Runs the command and returns its exit status when it ended (a step of a list)
    func run(_ line: String) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try launch(URL(fileURLWithPath: loginShell()), ["-l", "-c", line], [:]) { status in
                    Self.logger.info("shell command \(line, privacy: .private) ended with status \(status, privacy: .public)")
                    continuation.resume(returning: status)
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// The login shell from the password database, `/bin/zsh` when it names none
    static func userShell() -> String {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell, shell.pointee != 0 else { return "/bin/zsh" }
        return String(cString: shell)
    }

    private static func launchProcess(_ executable: URL, _ arguments: [String], _ environment: [String: String],
                                      _ onExit: @escaping @Sendable (Int32) -> Void) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, added in added }
        }
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { onExit($0.terminationStatus) }
        try process.run()
    }
}
