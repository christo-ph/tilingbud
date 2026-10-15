// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutTester.swift
//  TilingBud
//
//  The tester on the Shortcuts page: while it is on, TilingBud's shortcuts are suspended and every press shows what it
//  would do. It turns off when the page goes, the window closes (which resumes the shortcuts), TilingBud is no longer
//  in front, and after two minutes without a press, so the shortcuts are never left silent.
//

import SwiftUI
import AppKit

struct ShortcutTesterSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var controller = ShortcutController.shared

    @State private var isOn = false
    @State private var monitor: Any?
    @State private var presses: [Press] = []
    @State private var idleTimer: Task<Void, Never>?

    typealias Press = ShortcutPress

    private static let idleLimit: Duration = .seconds(120)

    var body: some View {
        Section {
            SettingToggle(title: "Try shortcuts",
                          explanation: "While this is on, TilingBud's shortcuts do nothing: each press shows what it would do. macOS's own shortcuts still act.",
                          isOn: Binding(get: { isOn }, set: { $0 ? start() : stop() }))
            SettingToggle(title: "Show what a shortcut does",
                          explanation: "Each shortcut that runs shows its keys and what it does for a moment at the bottom of the screen",
                          isOn: Binding(
                              get: { configuration.config.keyboard.shortcutHints },
                              set: { configuration.setValue(.bool($0), forKey: "shortcut_hints", inTable: "keyboard") }),
                          reset: configuration.reset("shortcut_hints", inTable: "keyboard", value: configuration.config.keyboard.shortcutHints,
                                                     default: KeyboardConfig().shortcutHints))
            if !controller.recentRuns.isEmpty && !isOn {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recently Run").font(.callout).foregroundStyle(.secondary)
                    ForEach(Array(controller.recentRuns.enumerated()), id: \.offset) { _, run in
                        HStack(spacing: 12) {
                            KeyCaps(combo: run.binding.combo).frame(minWidth: 90, alignment: .leading)
                            Text(verbatim: run.binding.action.title)
                            Spacer()
                            Text(run.time, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if isOn {
                if let last = presses.first {
                    ShortcutPressView(press: last, isLatest: true)
                    ForEach(Array(presses.dropFirst().enumerated()), id: \.offset) { _, press in
                        ShortcutPressView(press: press, isLatest: false)
                    }
                } else {
                    Text("Press a shortcut…").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Try It")
        }
        .settingsAnchor(.shortcutHelp)
        .onDisappear { stop() }
        // The recorder or the window's close resumed the shortcuts
        .onChange(of: controller.isSuspended) { _, suspended in if !suspended { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func start() {
        isOn = true
        presses = []
        controller.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
        restartIdleTimer()
    }

    private func stop() {
        guard isOn else { return }
        isOn = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        idleTimer?.cancel()
        controller.resume()
    }

    /// Shows what the press would do; true when it was a shortcut, which is then used up
    private func handle(_ event: NSEvent) -> Bool {
        guard let press = Press(event, bindings: configuration.config.shortcuts) else { return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            presses = Array(([press] + presses).prefix(3))
        }
        restartIdleTimer()
        return true
    }

    private func restartIdleTimer() {
        idleTimer?.cancel()
        idleTimer = Task { @MainActor in
            try? await Task.sleep(for: Self.idleLimit)
            guard !Task.isCancelled else { return }
            stop()
        }
    }
}

/// One press of a shortcut's keys with what it would do
struct ShortcutPress: Equatable {
    let combo: KeyCombo
    let held: HeldModifiers
    let result: ShortcutLookup.Result

    /// The binding the keys run, if any
    var binding: ShortcutBinding? {
        if case .runs(let binding) = result { return binding }
        return nil
    }

    /// The press of a key event; nil for typing without a modifier, which is no shortcut
    init?(_ event: NSEvent, bindings: [ShortcutBinding]) {
        // NSEvent's modifier flags have the bits of CGEvent's
        combo = KeyCombo(keyCode: Int(event.keyCode), eventFlagBits: UInt64(event.modifierFlags.rawValue))
        guard !combo.modifiers.isEmpty || combo.isFunctionKey else { return nil }
        held = HeldModifiers(deviceFlags: UInt64(event.modifierFlags.rawValue))
        result = ShortcutLookup.result(of: combo, held: held, bindings: bindings,
                                       system: SymbolicHotKeys.enabledCombos(in: SymbolicHotKeys.systemSettings()))
    }

    /// The keys as pressed, with the side of each modifier where a binding cares about sides
    var shownCombo: KeyCombo {
        let sided: Bool
        switch result {
        case .runs(let binding): sided = binding.combo.isOneSided
        case .free(let closest): sided = closest.contains { $0.combo.isOneSided }
        case .system: sided = false
        }
        guard sided else { return combo }
        return KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers,
                        leftOnly: held.left.subtracting(held.right), rightOnly: held.right.subtracting(held.left))
    }
}

/// A press's keys and what they would do: the bound command, macOS's use of them, or that nothing is bound
struct ShortcutPressView: View {
    let press: ShortcutPress
    var isLatest = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            KeyCaps(combo: press.shownCombo)
                .frame(minWidth: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                switch press.result {
                case .runs(let binding):
                    Text(verbatim: binding.action.title).font(isLatest ? .body.weight(.semibold) : .body)
                    Text(verbatim: "\(binding.action.text) · " + String(localized: "line \(binding.line)"))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                case .system(let name):
                    Text("macOS: \(name)").font(isLatest ? .body.weight(.semibold) : .body)
                    Text("macOS uses these keys; TilingBud has no shortcut on them.").font(.caption).foregroundStyle(.secondary)
                case .free(let closest):
                    Text("Nothing is bound to these keys").font(isLatest ? .body.weight(.semibold) : .body)
                        .foregroundStyle(.secondary)
                    ForEach(Array(closest.enumerated()), id: \.offset) { _, binding in
                        Text(verbatim: String(localized: "Did you mean \(binding.combo.displayString)?") + " " + binding.action.title)
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .opacity(isLatest ? 1 : 0.55)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
