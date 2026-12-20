// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandLineInstaller.swift
//  TilingBud
//
//  Puts the `tilingbud` tool on the command line, as "Install 'code' command in PATH" does for VS Code: a
//  symbolic link to the tool inside the running app, in `/usr/local/bin` (on every Mac's PATH) when that folder
//  can be written, else in a folder of the user's own that is already on the PATH (`~/.local/bin`, `~/bin`).
//  Where neither works, the link goes to `/usr/local/bin` after macOS's own password dialog (`AdministratorSteps`);
//  only where that dialog is not available is the `sudo` command shown to copy.
//
//  A `tilingbud` that is already on the PATH, from Homebrew (`/opt/homebrew/bin`), a package installer or an
//  earlier link, is found and left alone; one from Homebrew is removed by Homebrew only.
//

import Foundation

struct CommandLineInstaller {

    enum State: Equatable {
        /// A working `tilingbud` is on the PATH at this location
        case installed(URL)
        /// A `tilingbud` link on the PATH whose tool is gone (the app was moved or deleted)
        case broken(URL)
        /// Another program named `tilingbud` comes first on the PATH; it is left alone
        case other(URL)
        case notInstalled
    }

    enum Outcome: Equatable {
        case linked(URL)
        /// No folder on the PATH can be written without the administrator password; these steps do it
        case needsAdministrator([AdministratorStep])
    }

    enum InstallerError: LocalizedError, Equatable {
        /// Another program has the name
        case occupied(URL)
        /// Installed by Homebrew; `brew uninstall` removes it
        case managedByHomebrew(URL)
        case notALink(URL)

        var errorDescription: String? {
            switch self {
            case .occupied(let url): return "\(url.path) is another program; it is left alone"
            case .managedByHomebrew(let url): return "\(url.path) was installed by Homebrew; remove it with brew uninstall"
            case .notALink(let url): return "\(url.path) is not a link to TilingBud's tool; remove it by hand if it should go"
            }
        }
    }

    static let toolName = "tilingbud"
    /// On every Mac's PATH (`/etc/paths`); on Apple silicon usually owned by root
    static let systemFolder = URL(fileURLWithPath: "/usr/local/bin")
    /// Homebrew's own folders; TilingBud never writes there
    static let homebrewFolders = ["/opt/homebrew", "/usr/local/Homebrew", "/usr/local/Caskroom"]

    /// The tool inside the running app
    /// The tool inside this copy of the app
    static let ownTool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tilingbud")

    var toolURL = ownTool
    /// Folders of the user's shell PATH, in order
    var pathFolders: [URL]
    /// Folders of the user's own, used when `/usr/local/bin` cannot be written and they are on the PATH
    var userFolders = [".local/bin", "bin"].map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0) }
    var systemFolder = Self.systemFolder

    private var fileManager: FileManager { .default }

    /// The first `tilingbud` on the PATH, as the shell would find it
    var state: State {
        for folder in pathFolders {
            let candidate = folder.appendingPathComponent(Self.toolName)
            if isTilingBudLink(candidate) {
                return fileManager.isExecutableFile(atPath: candidate.path) ? .installed(candidate) : .broken(candidate)
            }
            if fileManager.isExecutableFile(atPath: candidate.path) { return .other(candidate) }
        }
        return .notInstalled
    }

    /// Where `install` puts the link: `/usr/local/bin` if it can be written, else the first own folder on the PATH
    var target: URL? {
        if isWritable(systemFolder) { return systemFolder.appendingPathComponent(Self.toolName) }
        let onPath = Set(pathFolders.map(\.standardizedFileURL.path))
        return userFolders.first { onPath.contains($0.standardizedFileURL.path) && isWritable($0) }?
            .appendingPathComponent(Self.toolName)
    }

    /// What the administrator does instead: a link in `/usr/local/bin`
    var administratorSteps: [AdministratorStep] {
        [AdministratorStep(program: "/bin/mkdir", arguments: ["-p", systemFolder.path]),
         AdministratorStep(program: "/bin/ln", arguments: ["-sf", toolURL.path, systemFolder.appendingPathComponent(Self.toolName).path])]
    }

    /// Links the tool, or points a link to another or a removed TilingBud at this app's tool where it is. A link of
    /// Homebrew is left to Homebrew.
    @discardableResult
    func install() throws -> Outcome {
        switch state {
        case .installed(let location) where location.resolvingSymlinksInPath() == toolURL.resolvingSymlinksInPath() || Self.isHomebrew(location):
            return .linked(location)
        case .installed(let location):
            guard isWritable(location.deletingLastPathComponent()) else {
                return .needsAdministrator([AdministratorStep(program: "/bin/ln", arguments: ["-sf", toolURL.path, location.path])])
            }
            try fileManager.removeItem(at: location)
            try fileManager.createSymbolicLink(at: location, withDestinationURL: toolURL)
            return .linked(location)
        case .other(let location):
            throw InstallerError.occupied(location)
        case .broken(let location) where isWritable(location.deletingLastPathComponent()) && !Self.isHomebrew(location):
            try fileManager.removeItem(at: location)
            try fileManager.createSymbolicLink(at: location, withDestinationURL: toolURL)
            return .linked(location)
        case .broken, .notInstalled:
            guard let target else { return .needsAdministrator(administratorSteps) }
            if fileManager.fileExists(atPath: target.path) || (try? fileManager.destinationOfSymbolicLink(atPath: target.path)) != nil {
                guard isTilingBudLink(target) else { throw InstallerError.occupied(target) }
                try fileManager.removeItem(at: target)
            }
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.createSymbolicLink(at: target, withDestinationURL: toolURL)
            return .linked(target)
        }
    }

    /// Removes the link on the PATH; a program that is not a link to a TilingBud tool, or Homebrew's, stays.
    /// A link in a folder TilingBud cannot write comes back as a step for the administrator.
    func uninstall() throws -> Outcome? {
        let location: URL
        switch state {
        case .installed(let found), .broken(let found): location = found
        case .other(let found): throw InstallerError.notALink(found)
        case .notInstalled: return nil
        }
        if Self.isHomebrew(location) { throw InstallerError.managedByHomebrew(location) }
        guard isTilingBudLink(location) else { throw InstallerError.notALink(location) }
        guard isWritable(location.deletingLastPathComponent()) else {
            return .needsAdministrator([AdministratorStep(program: "/bin/rm", arguments: [location.path])])
        }
        try fileManager.removeItem(at: location)
        return nil
    }

    // MARK: - Helpers

    /// A symbolic link to any copy of TilingBud's tool (this app's or one that was moved or deleted)
    private func isTilingBudLink(_ url: URL) -> Bool {
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else { return false }
        return destination.hasSuffix(".app/Contents/Helpers/\(Self.toolName)")
    }

    private func isWritable(_ folder: URL) -> Bool {
        var existing = folder
        while !fileManager.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent()
            if parent == existing { return false }
            existing = parent
        }
        return fileManager.isWritableFile(atPath: existing.path)
    }

    /// A location Homebrew manages, directly or through the link's destination
    static func isHomebrew(_ url: URL) -> Bool {
        let paths = [url.path, url.resolvingSymlinksInPath().path]
        return paths.contains { path in homebrewFolders.contains { path.hasPrefix($0 + "/") } }
    }
}

extension CommandLineInstaller {

    /// What installing or uninstalling came to, for the menu and Settings
    enum Report: Equatable {
        /// Done; the command's location after installing, nil after uninstalling
        case done(URL?)
        case cancelled
        /// macOS offered no password dialog; the command does it in Terminal
        case copyCommand(String)
        case failed(String)
    }

    /// Installs, asking for the administrator password through macOS where it is needed.
    func performInstall() async -> Report {
        await perform { try install() }
    }

    func performUninstall() async -> Report {
        await perform { try uninstall() }
    }

    private func perform(_ step: () throws -> Outcome?) async -> Report {
        let outcome: Outcome?
        do {
            outcome = try step()
        } catch {
            return .failed(error.localizedDescription)
        }
        switch outcome {
        case nil: return .done(nil)
        case .linked(let location): return .done(location)
        case .needsAdministrator(let steps):
            let prompt = "TilingBud wants to change the tilingbud command in \(systemFolder.path)."
            do {
                try await Task.detached { try AdministratorSteps.run(steps, prompt: prompt) }.value
            } catch AdministratorSteps.Failure.cancelled {
                return .cancelled
            } catch AdministratorSteps.Failure.unavailable {
                return .copyCommand(AdministratorStep.sudoCommand(steps))
            } catch {
                return .failed(error.localizedDescription)
            }
            if case .installed(let location) = state { return .done(location) }
            return state == .notInstalled ? .done(nil) : .failed(String(localized: "the tilingbud command did not change"))
        }
    }

    /// Whether the `tilingbud` found on the PATH works with this app: none, the running app's own, or one whose
    /// protocol this app still answers. A link to a TilingBud that is gone does not.
    func installedToolIsCurrent(protocolOf: (URL) async -> Int? = { await readProtocol(of: $0) }) async -> Bool {
        switch state {
        case .notInstalled, .other:
            return true
        case .broken:
            return false
        case .installed(let location):
            if location.resolvingSymlinksInPath() == toolURL.resolvingSymlinksInPath() { return true }
            // The first tools had no --protocol; they spoke version 1
            return (await protocolOf(location) ?? 1) >= CommandWire.oldestSupportedProtocol
        }
    }

    /// Whether installing would help: no `tilingbud` on the PATH, a link whose tool is gone, or a tool this app no
    /// longer answers. Another program named `tilingbud` is left alone, so it needs nothing.
    func needsInstall(protocolOf: (URL) async -> Int? = { await readProtocol(of: $0) }) async -> Bool {
        if state == .notInstalled { return true }
        return needsInstall(isCurrent: await installedToolIsCurrent(protocolOf: protocolOf))
    }

    /// `needsInstall` from an answer of `installedToolIsCurrent` already at hand
    func needsInstall(isCurrent: Bool) -> Bool {
        state == .notInstalled || !isCurrent
    }

    /// `tilingbud --protocol` of a tool; nil when it does not answer with a number within two seconds
    nonisolated static func readProtocol(of tool: URL) async -> Int? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = tool
                process.arguments = ["--protocol"]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { process.terminate() } }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
    }

    /// An installer for the user's PATH as the login shell sets it (an app started from the Dock does not get it)
    static func forShellPath() async -> CommandLineInstaller {
        let path = await readShellPath() ?? ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        return CommandLineInstaller(pathFolders: folders(ofPath: path))
    }

    static func folders(ofPath path: String) -> [URL] {
        path.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    }

    /// The `PATH` of the user's interactive login shell; nil when it could not be read within a few seconds
    nonisolated static func readShellPath(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-ilc", "printf '\\n%s' \"$PATH\""]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                // Startup files may print; the value is the last line
                let path = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init)
                continuation.resume(returning: process.terminationStatus == 0 ? path : nil)
            }
        }
    }
}
