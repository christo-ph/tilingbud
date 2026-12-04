// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutController.swift
//  TilingBud
//
//  Registers the configured shortcuts with the system and runs what they do. Bindings come
//  from the configuration; when the file changes the registrations are replaced.
//
//  Every combination of `[shortcuts]` and of every mode is registered once; which of them take the press is switched
//  with `HotKeyCenter.setActive`: a combination none of whose bindings applies now (another mode is on, the app in
//  front is excluded or not named by the binding) is handed back to the system, so the press reaches the app in front.
//
//  One-sided modifiers ("lalt+h"): the system registers keys for either side, so bindings that share
//  their keys are registered once and the press runs the binding that matches the sides held (a
//  one-sided binding before an either-side one). While the held sides match none of a combination's
//  bindings, the combination is handed back to the system, so the press reaches the app in front
//  (right option with L types "@" while "lalt+l" is bound). The sides come from a modifier monitor
//  that exists only while a one-sided binding is configured.
//

import Foundation
import AppKit
import Combine
import os

@MainActor
final class ShortcutController: ObservableObject {

    /// The app's controller; only it listens to key presses (tests build controllers without the listener)
    static let shared = ShortcutController(startKeyListener: { KeyPressListener(handler: $0) })

    nonisolated private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "shortcuts")
    private static let escape = KeyCombo.parse("escape")!

    /// Bindings that could not be registered, with the reason (e.g. the system already uses the combination).
    @Published private(set) var registrationProblems: [String] = []

    /// Bindings currently registered.
    @Published private(set) var registered: [ShortcutBinding] = []

    /// Combinations whose registration failed (the system or another app holds them)
    @Published private(set) var failedCombos: Set<KeyCombo> = []

    /// The mode that is on (`shortcuts --mode <name>`), nil for the shortcuts of `[shortcuts]`
    @Published private(set) var activeMode: String?

    /// True while a capturing mode or a media key is configured and the key tap cannot be created (Input Monitoring)
    @Published private(set) var keyTapMissing = false

    /// Combinations (either side) whose presses another program or macOS takes before their hot key; found only while
    /// Input Monitoring lets the key press listener run
    @Published private(set) var swallowedCombos: Set<KeyCombo> = []

    private var executor: CommandExecutor?
    private let center: HotKeyCenter
    /// The modifier sides held right now
    private let heldModifiers: () -> HeldModifiers
    /// Whether the modifier sides can be observed (Accessibility)
    private let sidesObservable: () -> Bool
    /// Starts observing modifier changes; the returned object keeps the observation alive
    private let startSideMonitor: @MainActor (@escaping (HeldModifiers) -> Void) -> AnyObject
    /// The programs that see key presses before the hot keys (read off the main thread, for the log)
    private let readInterception: @Sendable () -> ShortcutInterception
    private var sideMonitor: AnyObject?
    /// The app in front
    private let frontmostApp: () -> AppIdentity?
    /// Starts observing which app is in front; the returned object keeps the observation alive
    private let startAppMonitor: @MainActor (@escaping @MainActor @Sendable () -> Void) -> AnyObject
    private var appMonitor: AnyObject?
    private let shell: ShellRunner
    /// Posts a key press to the app in front (passthrough, `key --send`)
    private let postKey: (KeyCombo) -> Void
    /// Types text in the app in front (`key --type`)
    private let postText: (String) -> Void
    /// Starts the key tap with a handler that returns true to swallow a press; nil when it cannot be created
    private let startKeyTap: @MainActor (@escaping @MainActor (TappedKey) -> Bool) -> AnyObject?
    private var keyTap: AnyObject?
    /// A capturing mode ends after this long without a key press
    private let captureTimeout: Duration
    private var captureEnd: Task<Void, Never>?
    /// Starts the key press listener with a handler for every press it sees; nil when it cannot be created
    private let startKeyListener: @MainActor (@escaping @MainActor (KeyCombo) -> Void) -> AnyObject?
    private var keyListener: AnyObject?
    private let now: () -> Date
    private var swallowed = SwallowedShortcuts()
    /// The configured bindings of `[shortcuts]`, kept while the hot keys are suspended so they can be registered again.
    private var bindings: [ShortcutBinding] = []
    private var modes: [ShortcutMode] = []
    private var excludedApps: [String] = []
    /// Every registered combination (either side)
    private var registeredCombos: Set<KeyCombo> = []
    /// True while a shortcut is recorded in Settings: the hot keys are unregistered so a combination
    /// that is already bound reaches the recorder instead of running its action.
    @Published private(set) var isSuspended = false

    /// A shortcut that ran, for the list of recent shortcuts
    struct Run: Equatable {
        let binding: ShortcutBinding
        let time: Date
    }

    /// The last shortcuts that ran in this session, the latest first
    @Published private(set) var recentRuns: [Run] = []
    static let recentRunLimit = 5
    /// Called for every shortcut that runs (the hint on the screen)
    var onRun: ((ShortcutBinding) -> Void)?
    /// Called with the reason when a shortcut's command fails, to show it; without it the failure only beeps
    var onFailure: ((ShortcutBinding, String) -> Void)?

    init(center: HotKeyCenter? = nil,
         heldModifiers: @escaping () -> HeldModifiers = ModifierSideMonitor.heldNow,
         sidesObservable: @escaping () -> Bool = { AXIsProcessTrusted() },
         startSideMonitor: @escaping @MainActor (@escaping (HeldModifiers) -> Void) -> AnyObject = { ModifierSideMonitor(onChange: $0) },
         frontmostApp: @escaping () -> AppIdentity? = FrontmostAppMonitor.current,
         startAppMonitor: @escaping @MainActor (@escaping @MainActor @Sendable () -> Void) -> AnyObject = { FrontmostAppMonitor(onChange: $0) },
         shell: ShellRunner = ShellRunner(),
         postKey: @escaping (KeyCombo) -> Void = KeySender.send,
         postText: @escaping (String) -> Void = KeySender.type,
         startKeyTap: @escaping @MainActor (@escaping @MainActor (TappedKey) -> Bool) -> AnyObject? = { KeyEventTap(handler: $0) },
         captureTimeout: Duration = .seconds(120),
         readInterception: @escaping @Sendable () -> ShortcutInterception = { ShortcutInterceptionReader.shared.read() },
         startKeyListener: @escaping @MainActor (@escaping @MainActor (KeyCombo) -> Void) -> AnyObject? = { _ in nil },
         now: @escaping () -> Date = Date.init) {
        self.center = center ?? .shared
        self.readInterception = readInterception
        self.heldModifiers = heldModifiers
        self.sidesObservable = sidesObservable
        self.startSideMonitor = startSideMonitor
        self.frontmostApp = frontmostApp
        self.startAppMonitor = startAppMonitor
        self.shell = shell
        self.postKey = postKey
        self.postText = postText
        self.startKeyTap = startKeyTap
        self.captureTimeout = captureTimeout
        self.startKeyListener = startKeyListener
        self.now = now
    }

    func setExecutor(_ executor: CommandExecutor?) {
        self.executor = executor
    }

    /// Replaces all registrations with the given bindings, modes and excluded apps.
    func apply(_ bindings: [ShortcutBinding], modes: [ShortcutMode] = [], excludedApps: [String] = []) {
        self.bindings = bindings
        self.modes = modes
        self.excludedApps = excludedApps
        if let activeMode, !modes.contains(where: { $0.name == activeMode }) { self.activeMode = nil }
        guard !isSuspended else { return }
        let all = bindings + modes.flatMap { mode in mode.bindings + [leaveBinding(of: mode)].compactMap { $0 } }
        let needsTap = modes.contains(where: \.capture) || all.contains { $0.combo.isMediaKey }
        keyTap = needsTap ? (keyTap ?? startKeyTap { [weak self] in self?.tapped($0) ?? false }) : nil
        keyTapMissing = needsTap && keyTap == nil
        let observable = sidesObservable()
        let usable = all.filter { (observable || !$0.combo.isOneSided) && (!$0.combo.isMediaKey || keyTap != nil) }
        let combos = Set(usable.filter { !$0.combo.isMediaKey }.map(\.combo.eitherSide))
        let failures = center.setRegistrations(combos.sorted { $0.description < $1.description }.map { combo in
            HotKeyCenter.Registration(combo: combo) { [weak self] in self?.pressed(combo) }
        })
        let failedKeys = Set(failures.map(\.combo))
        registeredCombos = combos.subtracting(failedKeys)
        // The listener runs while a shortcut is registered; without Input Monitoring it cannot be created
        keyListener = registeredCombos.isEmpty ? nil : (keyListener ?? startKeyListener { [weak self] in self?.keyPressSeen($0) })
        let failedBindings = all.filter { failedKeys.contains($0.combo.eitherSide) || !usable.contains($0) }
        failedCombos = Set(failedBindings.map(\.combo))
        registered = bindings.filter { !failedCombos.contains($0.combo) }
        registrationProblems = failures.map { failure in
            "\(failure.combo.displayString) (\(failure.combo.description)) could not be registered: the system or another app already uses this combination (code \(failure.status))"
        } + all.filter { !usable.contains($0) }.map { binding in
            binding.combo.isMediaKey && keyTap == nil
                ? "\(binding.combo.displayString) (\(binding.combo.description)) is not active: media keys as shortcuts need Input Monitoring"
                : "\(binding.combo.displayString) (\(binding.combo.description)) is not active: telling the left and right modifier keys apart needs Accessibility"
        } + (keyTap == nil ? modes.filter(\.capture).map { mode in
            "mode \(mode.name) does not capture the other keys: that needs Input Monitoring; its shortcuts work"
        } : [])
        let oneSided = usable.contains { $0.combo.isOneSided && registeredCombos.contains($0.combo.eitherSide) }
        sideMonitor = oneSided ? (sideMonitor ?? startSideMonitor { [weak self] in self?.modifiersChanged($0) }) : nil
        let perApp = !excludedApps.isEmpty || all.contains { !$0.apps.isEmpty || !$0.exceptApps.isEmpty }
        appMonitor = perApp ? (appMonitor ?? startAppMonitor { [weak self] in self?.refreshActive() }) : nil
        refreshActive()
        Self.logger.info("registered \(self.registered.count, privacy: .public) shortcut(s), \(failedBindings.count, privacy: .public) failed, \(modes.count, privacy: .public) mode(s)")
        logInterception(of: registered)
    }

    /// Names the programs that can keep the registered shortcuts from firing; keys and commands stay out of the log
    private func logInterception(of bindings: [ShortcutBinding]) {
        Task.detached { [readInterception] in
            let interception = readInterception()
            guard !interception.interceptors.isEmpty else { return }
            let names = interception.interceptors.map(\.name).joined(separator: ", ")
            Self.logger.info("key presses are read first by: \(names, privacy: .public)")
            guard interception.skhd != nil else { return }
            if interception.skhdUnreadable {
                Self.logger.info("skhd's bindings could not be checked: configuration file not found or unreadable")
            } else {
                let taken = interception.skhdTakenCount(of: bindings)
                Self.logger.info("skhd takes \(taken, privacy: .public) of \(bindings.count, privacy: .public) shortcut(s)")
            }
        }
    }

    /// Turns a mode on, or off for nil (`shortcuts --mode <name|default>`)
    func setMode(_ name: String?) throws {
        guard let name else { return leaveMode() }
        guard modes.contains(where: { $0.name == name }) else {
            let known = modes.map(\.name).joined(separator: ", ")
            throw CommandFailure(message: modes.isEmpty ? "no mode is named \"\(name)\"; no modes are configured"
                                                        : "no mode is named \"\(name)\"; modes: \(known)")
        }
        switchMode(to: name)
    }

    /// Back to the shortcuts of `[shortcuts]`
    func leaveMode() {
        switchMode(to: nil)
    }

    private func switchMode(to name: String?) {
        activeMode = name
        refreshActive()
        restartCaptureEnd()
        Self.logger.info("shortcut mode \(name ?? "default", privacy: .public)")
    }

    /// The mode that is on captures the keyboard now (its `capture` and a key tap)
    private var isCapturing: Bool {
        keyTap != nil && modes.first { $0.name == activeMode }?.capture == true
    }

    /// A capturing mode ends after `captureTimeout` without a key press, so a forgotten mode does not trap the keyboard
    private func restartCaptureEnd() {
        captureEnd?.cancel()
        guard isCapturing else { return captureEnd = nil }
        captureEnd = Task { [weak self, captureTimeout] in
            try? await Task.sleep(for: captureTimeout)
            guard !Task.isCancelled else { return }
            self?.leaveMode()
        }
    }

    /// A press the key tap saw: a bound media key runs its binding; while a mode captures, every press it does not
    /// bind is swallowed. Returns true to swallow the press.
    func tapped(_ key: TappedKey) -> Bool {
        guard !isSuspended else { return false }
        let held = heldModifiers()
        func binding(for combo: KeyCombo) -> ShortcutBinding? {
            Self.binding(in: currentBindings.filter { $0.combo.eitherSide == combo.eitherSide }, held: held)
        }
        switch key {
        case .media(let combo, let isDown):
            guard let match = binding(for: combo) else { return false }
            if isDown { run(match) }
            return true
        case .key(let combo, _):
            guard isCapturing else { return false }
            restartCaptureEnd()
            // A bound press passes on to its hot key
            return binding(for: combo) == nil
        }
    }

    /// The names of the configured modes, in file order
    var modeNames: [String] { modes.map(\.name) }

    /// The bindings a press can run now: those of the mode that is on (with the `every_mode` bindings and Escape to
    /// leave), else those of `[shortcuts]`, without those that do not apply in the app in front
    var currentBindings: [ShortcutBinding] {
        let app = frontmostApp()
        if let app, excludedApps.contains(where: app.matches) { return [] }
        let candidates: [ShortcutBinding]
        if let activeMode, let mode = modes.first(where: { $0.name == activeMode }) {
            candidates = mode.bindings + bindings.filter(\.everyMode) + [leaveBinding(of: mode)].compactMap { $0 }
        } else {
            candidates = bindings
        }
        return candidates.filter { $0.applies(in: app) }
    }

    /// Escape leaves a mode unless the mode binds it itself
    private func leaveBinding(of mode: ShortcutMode) -> ShortcutBinding? {
        guard !mode.bindings.contains(where: { $0.combo.eitherSide == Self.escape }) else { return nil }
        return ShortcutBinding(combo: Self.escape, action: .setShortcutMode(nil), line: mode.line)
    }

    /// Gives the system the combinations whose bindings do not apply now or match none of the held sides, and takes
    /// back the others.
    func modifiersChanged(_ held: HeldModifiers) {
        guard !isSuspended else { return }
        let current = currentBindings
        for combo in registeredCombos {
            center.setActive(combo, current.contains { $0.combo.eitherSide == combo && (!$0.combo.isOneSided || $0.combo.matches(held)) })
        }
    }

    /// Applies the mode, the app in front and the held sides to the registrations
    func refreshActive() {
        modifiersChanged(heldModifiers())
    }

    /// The binding a press of the keys runs: the one-sided binding whose sides are held, else the either-side one
    static func binding(in group: [ShortcutBinding], held: HeldModifiers) -> ShortcutBinding? {
        group.first { $0.combo.isOneSided && $0.combo.matches(held) } ?? group.first { !$0.combo.isOneSided }
    }

    private func pressed(_ combo: KeyCombo) {
        updateSwallowed(swallowed.arrived(combo, at: now()))
        let group = currentBindings.filter { $0.combo.eitherSide == combo }
        // Limit: the sides are read when the press is handled; a modifier let go within those milliseconds finds no binding
        guard let binding = Self.binding(in: group, held: heldModifiers()) else { return }
        run(binding)
    }

    /// A press the key press listener saw before any other program's tap: its hot key must follow while the
    /// combination is registered and active (not suspended, not handed back for a mode, an app or a side)
    func keyPressSeen(_ combo: KeyCombo) {
        let combo = combo.eitherSide
        let expected = center.isActive(combo)
        updateSwallowed(swallowed.pressed(combo, expected: expected, at: now()))
        // Typing and keys without a shortcut wait for nothing
        guard expected else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(SwallowedShortcuts.window))
            self?.settleSwallowed()
        }
    }

    /// Counts the presses whose hot key did not follow in time
    func settleSwallowed() {
        updateSwallowed(swallowed.expire(at: now()))
    }

    private func updateSwallowed(_ changed: Bool) {
        guard changed else { return }
        swallowedCombos = swallowed.marked
        Self.logger.info("\(self.swallowedCombos.count, privacy: .public) shortcut(s) do not reach TilingBud")
    }

    /// Unregisters the hot keys until `resume()`; a configuration reload in between is kept for then.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        center.unregisterAll()
        registeredCombos = []
        Self.logger.info("shortcuts suspended while a shortcut is recorded")
    }

    /// Registers the configured bindings again after `suspend()`.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        apply(bindings, modes: modes, excludedApps: excludedApps)
    }

    private func run(_ binding: ShortcutBinding) {
        recentRuns = Array(([Run(binding: binding, time: Date())] + recentRuns).prefix(Self.recentRunLimit))
        onRun?(binding)
        Self.logger.info("shortcut \(binding.combo.description, privacy: .public) -> \(binding.action.logText, privacy: .public)")
        let task = Task { @MainActor in
            do {
                try await perform(binding.action, waitsForShell: false)
            } catch {
                Self.logger.error("shortcut \(binding.combo.description, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if let onFailure { onFailure(binding, error.localizedDescription) } else { NSSound.beep() }
            }
        }
        if binding.passesKey { send(binding.combo) }
        lastRun = task
    }

    /// The task of the last shortcut that ran (tests wait for it)
    private(set) var lastRun: Task<Void, Never>?

    /// Runs an action; a shell command alone is started and not waited for, a step of a list is waited for and a
    /// non-zero exit status stops the list
    func perform(_ action: ShortcutAction, waitsForShell: Bool) async throws {
        switch action {
        case .command(let command):
            guard let executor else { return }
            try await executor.perform(command)
        case .shell(let line):
            guard waitsForShell else { return try shell.start(line) }
            let status = try await shell.run(line)
            if status != 0 { throw CommandFailure(message: "the shell command ended with status \(status)") }
        case .sequence(let steps):
            for step in steps { try await perform(step, waitsForShell: true) }
        }
    }

    /// Posts a key press to the app in front without running a shortcut (`key --send`, and the press of a `pass = true`
    /// binding, which the system swallowed): a posted press runs a registered hot key like a typed one, so the
    /// combination is handed back while it is posted and taken again after `postedKeyDelay`.
    // macos-behavior: posted-keys-trigger-hot-keys
    // macos-behavior: shortcut-passthrough-repost
    func send(_ combo: KeyCombo) {
        center.setActive(combo.eitherSide, false)
        postKey(combo)
        takeBackAfterPosting()
    }

    /// Types text in the app in front with every shortcut handed back meanwhile (`key --type`): a typed character
    /// arrives as a key press and would run a mode's shortcut on that key.
    // macos-behavior: posted-keys-trigger-hot-keys
    func type(_ text: String) {
        for combo in registeredCombos { center.setActive(combo, false) }
        postText(text)
        takeBackAfterPosting()
    }

    /// How long posted presses take to pass the window server: a hot key registered again sooner still runs them
    // macos-behavior: posted-keys-trigger-hot-keys
    static let postedKeyDelay: Duration = .milliseconds(100)

    private func takeBackAfterPosting() {
        Task { [weak self] in
            try? await Task.sleep(for: Self.postedKeyDelay)
            self?.refreshActive()
        }
    }
}

/// Reports the app in front whenever another app comes to the front.
final class FrontmostAppMonitor {
    private var observer: NSObjectProtocol?

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    deinit {
        observer.map { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    nonisolated static func current() -> AppIdentity? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return AppIdentity(name: app.localizedName ?? "", bundleID: app.bundleIdentifier)
    }
}

/// Reports which side's modifier keys are held whenever a modifier key goes down or up, in every app.
final class ModifierSideMonitor {
    private var monitors: [Any] = []

    // macos-behavior: modifier-side-flags
    init(onChange: @escaping (HeldModifiers) -> Void) {
        let report: (NSEvent) -> Void = { onChange(HeldModifiers(deviceFlags: UInt64($0.modifierFlags.rawValue))) }
        // The global monitor misses the events while TilingBud itself is in front (Settings), the local one covers them
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: report),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { report($0); return $0 },
        ].compactMap { $0 }
    }

    deinit {
        monitors.forEach { NSEvent.removeMonitor($0) }
    }

    // macos-behavior: modifier-side-flags
    nonisolated static func heldNow() -> HeldModifiers {
        HeldModifiers(deviceFlags: CGEventSource.flagsState(.hidSystemState).rawValue)
    }
}
