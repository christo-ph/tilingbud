// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyRemapper.swift
//  TilingBud
//
//  Caps Lock as Control (and Escape when tapped alone) and Escape as Caps Lock, from `[keyboard]`. The keys are mapped
//  with the system's key mapping (`hidutil property --set {"UserKeyMapping": …}`, below every app, on every keyboard);
//  the tap is found with AppKit's event monitors (global ones need Accessibility; local ones for TilingBud's own
//  windows) and answered with a synthetic Escape.
//

import AppKit
import Combine
import os

/// One press of Control, as the Keyboard page's tester shows it
struct ControlPress: Equatable {
    enum Kind: Equatable {
        /// Released within the tap time with nothing in between: Escape
        case tap
        /// Held longer, alone: Control
        case hold
        /// Held with a key or a click (its name): Control with it
        case holdWith(String)
    }

    let kind: Kind
    let milliseconds: Int
}

/// Tells a tap of Control (released within the tap time, no key or click in between) from a hold
struct ControlTap {
    var limit: Duration
    private var pressedAt: ContinuousClock.Instant?
    /// The first key or click while Control was held
    private var other: String?

    init(limit: Duration) { self.limit = limit }

    mutating func controlDown(at time: ContinuousClock.Instant) {
        pressedAt = time
        other = nil
    }

    /// A key or a mouse button while Control is held: it is Control then
    mutating func otherInput(_ name: String) {
        if pressedAt != nil, other == nil { other = name }
    }

    /// The press the release ends; nil for a release without a press seen
    mutating func controlUp(at time: ContinuousClock.Instant) -> ControlPress? {
        defer { pressedAt = nil; other = nil }
        guard let pressedAt else { return nil }
        let held = time - pressedAt
        let milliseconds = Int(held.components.seconds * 1000 + held.components.attoseconds / 1_000_000_000_000_000)
        if let other { return ControlPress(kind: .holdWith(other), milliseconds: milliseconds) }
        return ControlPress(kind: held <= limit ? .tap : .hold, milliseconds: milliseconds)
    }
}

/// Tells whether another tool also answers a tap of Control with Escape: an Escape that is not TilingBud's arriving
/// right after a tap. A tap answered by TilingBud alone shows the other tool stopped.
struct EscapeEcho {
    /// How long after a tap another tool's Escape counts as its answer to the same tap
    static let window: TimeInterval = 0.2
    private var tappedAt: TimeInterval?
    /// Whether another tool answered the last tap
    private var echoed = false

    /// TilingBud answered a tap with Escape; `time` is when Control was released, from the event, since another tool's
    /// Escape can arrive before TilingBud handles the release. Times are seconds since the system started.
    ///
    /// - Returns: Whether another tool answered the tap before this one; nil for the first tap
    mutating func tapped(at time: TimeInterval) -> Bool? {
        defer { tappedAt = time; echoed = false }
        return tappedAt == nil ? nil : echoed
    }

    /// An Escape went down; true when it is another tool's answer to the last tap
    mutating func escapeDown(at time: TimeInterval, isOwn: Bool) -> Bool {
        guard !isOwn, !echoed, let tappedAt, time >= tappedAt, time - tappedAt <= Self.window else { return false }
        echoed = true
        return true
    }
}

@MainActor
final class KeyRemapper: ObservableObject {

    static let shared = KeyRemapper()

    /// HID usages of the keys (usage page 7, keyboard)
    static let capsLockUsage: UInt64 = 0x7_0000_0039
    static let escapeUsage: UInt64 = 0x7_0000_0029
    static let leftControlUsage: UInt64 = 0x7_0000_00E0

    /// Virtual key codes of AppKit and Core Graphics
    static let leftControlKeyCode: UInt16 = 59
    static let escapeKeyCode: CGKeyCode = 53

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "keyboard")

    /// Sets the system's key mapping; false when it could not be set
    private let setMapping: ([[String: UInt64]]) -> Bool
    /// The mapping TilingBud set; nil while it set none, so a mapping of another tool is never touched
    private(set) var appliedMapping: [[String: UInt64]]?
    private var tap = ControlTap(limit: .milliseconds(KeyboardConfig().tapMilliseconds))
    private var monitors: [Any] = []
    /// The pairs (source, destination) of the key mapping set now
    private let currentMapping: () -> Set<[UInt64]>
    /// Starts the guard that takes a mapping back when TilingBud ends without quitting
    private let guardMapping: @MainActor ([[String: UInt64]]) -> KeyMappingGuard?
    /// The guard of the mapping set now
    private(set) var mappingGuard: KeyMappingGuard?
    /// A key mapping of another tool was set when TilingBud set its own, which replaced it
    @Published private(set) var replacedOtherMapping = false
    /// Another tool sent Escape too after a tap of Control (Hammerspoon, Karabiner), so every tap arrives twice
    @Published private(set) var otherToolSendsEscape = false
    private var escapeEcho = EscapeEcho()
    /// The last presses of Control, newest first, for the tester
    @Published private(set) var recentPresses: [ControlPress] = []
    /// When Control went down, while it is held; for the tester's growing bar
    @Published private(set) var pressStartedAt: ContinuousClock.Instant?
    /// The longest tap, for the tester's mark
    @Published private(set) var tapLimit: Duration = .milliseconds(KeyboardConfig().tapMilliseconds)

    init(setMapping: @escaping ([[String: UInt64]]) -> Bool = KeyRemapper.setSystemMapping,
         currentMapping: @escaping () -> Set<[UInt64]> = KeyboardConflicts.currentKeyMapping,
         guardMapping: @escaping @MainActor ([[String: UInt64]]) -> KeyMappingGuard? = { KeyMappingGuard.start(for: $0) }) {
        self.setMapping = setMapping
        self.currentMapping = currentMapping
        self.guardMapping = guardMapping
    }

    /// The pairs of `UserKeyMapping` for the configuration
    static func mapping(for config: KeyboardConfig) -> [[String: UInt64]] {
        guard config.capsLockControlEscape else { return [] }
        return [pair(capsLockUsage, leftControlUsage), pair(escapeUsage, capsLockUsage)]
    }

    /// The mapping as (source, destination) pairs
    static func pairs(_ mapping: [[String: UInt64]]) -> Set<[UInt64]> {
        Set(mapping.compactMap { pair in
            guard let source = pair["HIDKeyboardModifierMappingSrc"], let destination = pair["HIDKeyboardModifierMappingDst"] else { return nil }
            return [source, destination]
        })
    }

    private static func pair(_ source: UInt64, _ destination: UInt64) -> [String: UInt64] {
        ["HIDKeyboardModifierMappingSrc": source, "HIDKeyboardModifierMappingDst": destination]
    }

    func apply(_ config: KeyboardConfig) {
        let mapping = Self.mapping(for: config)
        if mapping != (appliedMapping ?? []) {
            // Before the first mapping of its own, a mapping set is another tool's; one equal to TilingBud's own is left
            // from a run that ended without quitting (killed, crashed)
            if appliedMapping == nil, !mapping.isEmpty, !currentMapping().isSubset(of: Self.pairs(mapping)) {
                replacedOtherMapping = true
                Self.logger.info("another key mapping was set; TilingBud's replaces it")
            }
            if setMapping(mapping) {
                appliedMapping = mapping.isEmpty ? nil : mapping
                mappingGuard?.stop()
                mappingGuard = mapping.isEmpty ? nil : guardMapping(mapping)
            } else {
                Self.logger.error("the key mapping could not be set")
            }
        }
        tap.limit = .milliseconds(config.tapMilliseconds)
        tapLimit = tap.limit
        if config.capsLockControlEscape { startMonitors() } else { stopMonitors() }
    }

    /// Takes TilingBud's mapping back (on quit; when TilingBud ends without quitting, its guard does)
    func restore() {
        stopMonitors()
        guard appliedMapping != nil, setMapping([]) else { return }
        appliedMapping = nil
        mappingGuard?.stop()
        mappingGuard = nil
    }

    private static let otherInputs: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    /// Global monitors see the events of other apps, local ones those of TilingBud's own windows
    private func startMonitors() {
        guard monitors.isEmpty else { return }
        let globalFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
        }
        let globalOther = NSEvent.addGlobalMonitorForEvents(matching: Self.otherInputs) { [weak self] event in
            MainActor.assumeIsolated { self?.otherInput(event) }
        }
        let localFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
            return event
        }
        let localOther = NSEvent.addLocalMonitorForEvents(matching: Self.otherInputs) { [weak self] event in
            MainActor.assumeIsolated { self?.otherInput(event) }
            return event
        }
        monitors = [globalFlags, globalOther, localFlags, localOther].compactMap { $0 }
    }

    private func otherInput(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == Self.escapeKeyCode,
           escapeEcho.escapeDown(at: event.timestamp, isOwn: event.cgEvent.map(KeySender.isOwn) ?? false) {
            setOtherToolSendsEscape(true)
        }
        let name = event.type == .keyDown
            ? (event.charactersIgnoringModifiers?.uppercased() ?? "")
            : String(localized: "click")
        tap.otherInput(name)
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func flagsChanged(_ event: NSEvent) {
        guard event.keyCode == Self.leftControlKeyCode else {
            tap.otherInput(String(localized: "a modifier"))
            return
        }
        if event.modifierFlags.contains(.control) {
            let now = ContinuousClock.now
            tap.controlDown(at: now)
            pressStartedAt = now
        } else if let press = tap.controlUp(at: .now) {
            pressStartedAt = nil
            if press.kind == .tap {
                Self.postEscape()
                if escapeEcho.tapped(at: event.timestamp) == false { setOtherToolSendsEscape(false) }
            }
            recentPresses = Array(([press] + recentPresses).prefix(3))
        }
    }

    private func setOtherToolSendsEscape(_ sends: Bool) {
        guard sends != otherToolSendsEscape else { return }
        otherToolSendsEscape = sends
        Self.logger.info("another tool \(sends ? "also sends" : "no longer sends", privacy: .public) Escape after a tap of Control")
    }

    private static func postEscape() {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: escapeKeyCode, keyDown: down)
            event?.flags = []
            event?.setIntegerValueField(.eventSourceUserData, value: KeySender.marker)
            event?.post(tap: .cghidEventTap)
        }
    }

    /// Runs `hidutil property --set`, the system's tool for the key mapping
    nonisolated static func setSystemMapping(_ mapping: [[String: UInt64]]) -> Bool {
        let pairs = mapping.map { pair in
            "{\"HIDKeyboardModifierMappingSrc\":\(pair["HIDKeyboardModifierMappingSrc"] ?? 0),\"HIDKeyboardModifierMappingDst\":\(pair["HIDKeyboardModifierMappingDst"] ?? 0)}"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--set", "{\"UserKeyMapping\":[\(pairs.joined(separator: ","))]}"]
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
