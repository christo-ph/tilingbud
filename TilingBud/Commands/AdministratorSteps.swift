// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AdministratorSteps.swift
//  TilingBud
//
//  Runs a few fixed programs (`mkdir`, `ln`, `rm`) as administrator after macOS's own password dialog, as
//  installers and "Install … command in PATH" of other apps do. Used only on the user's request, for the
//  `tilingbud` link in `/usr/local/bin`.
//
//  `AuthorizationExecuteWithPrivileges` is deprecated since macOS 10.7 and not visible to Swift; it is looked up at
//  runtime. Where it is missing the caller shows the equivalent `sudo` command to copy instead.
//

import Foundation
import Security

/// One program with its arguments, run without a shell
nonisolated struct AdministratorStep: Equatable {
    let program: String
    let arguments: [String]

    /// The step as a shell command line, for the `sudo` fallback
    var commandLine: String {
        ([program] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }

    static func sudoCommand(_ steps: [AdministratorStep]) -> String {
        steps.map { "sudo " + $0.commandLine }.joined(separator: " && ")
    }
}

nonisolated enum AdministratorSteps {

    enum Failure: LocalizedError, Equatable {
        /// The system offers no way to run programs as administrator after a password dialog
        case unavailable
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return "macOS offers no password dialog for this here"
            case .cancelled: return "cancelled"
            case .failed(let reason): return reason
            }
        }
    }

    private typealias ExecuteWithPrivileges = @convention(c) (
        AuthorizationRef, UnsafePointer<CChar>, AuthorizationFlags,
        UnsafePointer<UnsafeMutablePointer<CChar>?>, UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?
    ) -> OSStatus

    // macos-behavior: authorization-execute-with-privileges
    private static let executeWithPrivileges: ExecuteWithPrivileges? = {
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let symbol = dlsym(handle, "AuthorizationExecuteWithPrivileges") else { return nil }
        return unsafeBitCast(symbol, to: ExecuteWithPrivileges.self)
    }()

    static var isAvailable: Bool { executeWithPrivileges != nil }

    /// Shows macOS's password dialog with `prompt` and runs the steps one after another, each to its end.
    /// Blocks while the dialog is shown: call it off the main actor.
    static func run(_ steps: [AdministratorStep], prompt: String) throws {
        guard let execute = executeWithPrivileges else { throw Failure.unavailable }
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess, let authorization else {
            throw Failure.failed("no authorization session")
        }
        defer { AuthorizationFree(authorization, []) }

        // The item names and the prompt have to stay valid for the whole call
        let rightName = strdup(kAuthorizationRightExecute)!
        let promptName = strdup(kAuthorizationEnvironmentPrompt)!
        let promptText = strdup(prompt)!
        defer {
            free(rightName)
            free(promptName)
            free(promptText)
        }
        var right = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
        var promptItem = AuthorizationItem(name: promptName, valueLength: strlen(promptText), value: promptText, flags: 0)
        let status = withUnsafeMutablePointer(to: &right) { rightPointer in
            withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                var rights = AuthorizationRights(count: 1, items: rightPointer)
                var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                return AuthorizationCopyRights(authorization, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        if status == errAuthorizationCanceled { throw Failure.cancelled }
        guard status == errAuthorizationSuccess else { throw Failure.failed("macOS refused the authorization (\(status))") }

        for step in steps {
            try run(step, with: authorization, execute: execute)
        }
    }

    private static func run(_ step: AdministratorStep, with authorization: AuthorizationRef, execute: ExecuteWithPrivileges) throws {
        let arguments = step.arguments.map { strdup($0) }
        defer { arguments.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments + [nil]
        var pipe: UnsafeMutablePointer<FILE>?
        let status = argv.withUnsafeMutableBufferPointer { buffer in
            execute(authorization, step.program, [], buffer.baseAddress!, &pipe)
        }
        guard status == errAuthorizationSuccess else { throw Failure.failed("\(step.program) did not run (\(status))") }
        // The pipe closes when the program ends; reading to its end waits for that
        if let pipe {
            while fgetc(pipe) != EOF {}
            fclose(pipe)
        }
    }
}
