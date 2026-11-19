// SPDX-License-Identifier: GPL-3.0-or-later
//
//  UpdateController.swift
//  TilingBud
//
//  What TilingBud knows and does about new versions: it applies `[updates]` to the updater, checks
//  10 s after launch and when asked, and publishes the last check, its result and an available version for the menu,
//  Settings and the `update` command. Views and commands use this, never Sparkle; Sparkle sits behind `UpdateEngine`
//  (SparkleUpdater.swift) and reports back through the `found`, `notFound`, `failed` and `skipped` calls.
//

import Foundation
import Combine

/// The part of an updater the controller drives; Sparkle's `SPUUpdater` has it, tests use a fake
protocol UpdateEngine: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var updateCheckInterval: TimeInterval { get set }
    var lastUpdateCheckDate: Date? { get }
    /// A check or an update is running; a new check would be ignored
    var sessionInProgress: Bool { get }
    /// Checks and shows the updater's own window with the release notes and Install, Skip and Remind Me Later
    func checkForUpdates()
    /// Checks without a window; the result comes back through the controller's calls
    func checkForUpdateInformation()
    /// The scheduled check: downloads with `automaticallyDownloadsUpdates` and installs on quit, opens no window (gentle
    /// reminders); the result comes back through the controller's calls
    func checkForUpdatesInBackground()
}

@MainActor
final class UpdateController: ObservableObject {

    enum Result: Equatable {
        case upToDate
        case available(version: String)
        case failed(reason: String)
    }

    /// The version announced in the menu and Settings; nil when none is newer or it was skipped
    @Published private(set) var available: String?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var result: Result?

    /// A copy the Homebrew cask installed: it announces versions and leaves installing to `brew upgrade`
    let installedWithHomebrew: Bool
    static let homebrewCommand = "brew upgrade --cask tilingbud"
    /// Once a day
    static let interval: TimeInterval = 24 * 60 * 60
    static let firstCheckDelay: TimeInterval = 10

    /// The running version, as `tilingbud update --check` names it
    let installedVersion: String

    private let engine: UpdateEngine?
    /// `update --check` calls waiting for the result of the running check
    private var waiting: [CheckedContinuation<Result, Never>] = []

    /// - Parameter engine: nil for a build without a feed (every build from source), which never checks
    init(engine: UpdateEngine?, installedWithHomebrew: Bool, installedVersion: String) {
        self.engine = engine
        self.installedWithHomebrew = installedWithHomebrew
        self.installedVersion = installedVersion
        lastCheck = engine?.lastUpdateCheckDate
    }

    /// False in builds from source: no menu entry, no checks
    var isAvailable: Bool { engine != nil }

    /// Applies `[updates]`: daily checks with `check`, background downloads with `install = "automatic"`, never for a
    /// Homebrew copy
    func apply(_ config: UpdatesConfig) {
        guard let engine else { return }
        engine.updateCheckInterval = Self.interval
        engine.automaticallyChecksForUpdates = config.check
        engine.automaticallyDownloadsUpdates = config.install == .automatic && !installedWithHomebrew
    }

    /// The first check after launch, without a window: a new version shows in the menu, and with
    /// `install = "automatic"` it is downloaded for installing on quit
    func checkAfterLaunch(_ config: UpdatesConfig) {
        guard engine != nil, config.check else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstCheckDelay) { [weak self] in
            self?.engine?.checkForUpdatesInBackground()
        }
    }

    /// "Check for Updates…" and `tilingbud update --check`: the updater's window for a copy it may replace, the
    /// result in the menu and Settings for a Homebrew copy
    func checkNow() {
        guard let engine else { return }
        if installedWithHomebrew { engine.checkForUpdateInformation() } else { engine.checkForUpdates() }
    }

    /// "TilingBud X is available…": the release notes with Install and Relaunch, Skip This Version and Remind Me Later
    func showAvailable() {
        guard let engine, !installedWithHomebrew else { return }
        engine.checkForUpdates()
    }

    // MARK: - Commands

    /// `update --check`: checks without a window and answers when the result is in
    func checkCommand() async throws -> String {
        guard let engine else { throw Self.notThisBuild }
        // Waits before the check starts: an updater may answer at once
        let result = await withCheckedContinuation { continuation in
            waiting.append(continuation)
            if !engine.sessionInProgress { engine.checkForUpdateInformation() }
        }
        switch result {
        case .available(let version): return "\(version) available (installed \(installedVersion))"
        case .upToDate: return "TilingBud \(installedVersion) is current"
        case .failed(let reason): throw CommandFailure(message: "the check failed: \(reason)")
        }
    }

    /// `update`: the update window with Install and Relaunch, as "TilingBud X is available…" in the menu
    func installCommand() throws -> String {
        guard engine != nil else { throw Self.notThisBuild }
        guard !installedWithHomebrew else { throw CommandFailure(message: "installed with Homebrew: run \(Self.homebrewCommand)") }
        engine?.checkForUpdates()
        return "the update window is open"
    }

    private static let notThisBuild = CommandFailure(message: "this build does not look for updates: it was built from source")

    // MARK: - What the updater reports

    func found(version: String) {
        available = version
        finish(.available(version: version))
    }

    func notFound() {
        available = nil
        finish(.upToDate)
    }

    /// A check that could not reach the server or read the list; a scheduled one shows nothing but this result
    func failed(reason: String) {
        finish(.failed(reason: reason))
    }

    private func finish(_ result: Result) {
        self.result = result
        lastCheck = Date()
        let answered = waiting
        waiting = []
        answered.forEach { $0.resume(returning: result) }
    }

    /// "Skip This Version": not announced again; a later version is
    func skipped(version: String) {
        if available == version { available = nil }
    }

    // MARK: - Homebrew

    /// A copy in the Homebrew Caskroom, or in Applications with the cask's receipt next to the Caskroom entry
    nonisolated static func isHomebrewCopy(bundle: URL, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let path = bundle.resolvingSymlinksInPath().path
        if path.contains("/Caskroom/") { return true }
        return ["/opt/homebrew/Caskroom/tilingbud/.metadata", "/usr/local/Caskroom/tilingbud/.metadata"].contains(where: fileExists)
    }
}
