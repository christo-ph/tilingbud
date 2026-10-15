// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardPage.swift
//  TilingBud
//
//  Keyboard: what Caps Lock and Escape do, and dragging windows with a modifier key held (`[keyboard]`).
//

import SwiftUI

struct KeyboardPage: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var remapper = KeyRemapper.shared
    /// macOS's Modifier Keys change Caps Lock or Escape; read every 2 seconds while the page is shown
    @State private var systemModifierKeys = false


    private var keyboard: KeyboardConfig { configuration.config.keyboard }
    private let defaults = KeyboardConfig()

    var body: some View {
        VStack(spacing: 0) {
            KeyboardPreviewHeader()
            form
        }
    }

    private var form: some View {
        Form {
            SettingsPageHeader(page: .keyboard)
            Section {
                SettingToggle(title: "Caps Lock as Control and Escape",
                              explanation: "Recommended for TilingBud's shortcuts on Control: the key lies under your little finger. Tapped alone it is Escape, held it is Control, and Escape becomes Caps Lock. It applies in every app, not only in TilingBud.",
                              isOn: Binding(
                                  get: { keyboard.capsLockControlEscape },
                                  set: { configuration.setValue(.bool($0), forKey: "caps_lock_control_escape", inTable: "keyboard") }),
                              reset: reset("caps_lock_control_escape", keyboard.capsLockControlEscape, defaults.capsLockControlEscape))
                if keyboard.capsLockControlEscape {
                    SettingStepper(title: "Longest tap", explanation: "Held longer, or with another key, it is Control only",
                                   value: Binding(
                                       get: { keyboard.tapMilliseconds },
                                       set: { configuration.setValue(.integer($0), forKey: "tap_ms", inTable: "keyboard") }),
                                   range: KeyboardConfig.tapRange, step: 10, unit: .milliseconds,
                                   reset: reset("tap_ms", keyboard.tapMilliseconds, defaults.tapMilliseconds))
                    PressTester(remapper: remapper)
                }
                if systemModifierKeys {
                    conflict("macOS changes Caps Lock or Escape itself, under Keyboard > Keyboard Shortcuts > Modifier Keys. Set them back to their own action there, or leave Caps Lock here off.",
                             opensKeyboardSettings: true)
                }
                FunctionKeysStatus()
                if keyboard.capsLockControlEscape, remapper.otherToolSendsEscape {
                    conflict("Another tool also sends Escape when Caps Lock is tapped (Hammerspoon, Karabiner), so every tap arrives twice. Turn it off in that tool.",
                             opensKeyboardSettings: false)
                }
                if remapper.replacedOtherMapping {
                    conflict("Another tool had changed keys (Hammerspoon, Karabiner or a hidutil command); TilingBud's setting replaced it. Turn the key change off in that tool, or it may change the keys again.",
                             opensKeyboardSettings: false)
                }
            } header: {
                Text("Keys")
            }
            .settingsAnchor(.keyboardKeys)
            dragSection
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
        // Ends when the page disappears; the values change in System Settings while the page is open
        .task {
            while !Task.isCancelled {
                readSystemSettings()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var dragSection: some View {
        Section {
            SettingToggle(title: "Drag windows with a modifier key",
                          explanation: "Hold the key, press anywhere in a window and drag it, not only at its title bar. Let go over another window to swap or insert it, as after a drag at the title bar.",
                          isOn: Binding(
                              get: { keyboard.dragWindows },
                              set: { configuration.setValue(.bool($0), forKey: "drag_windows", inTable: "keyboard") }),
                          reset: reset("drag_windows", keyboard.dragWindows, defaults.dragWindows))
            if keyboard.dragWindows {
                WindowDragPreview(modifier: keyboard.dragModifier)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
                SettingRow(title: "Modifier key", explanation: "Clicks with this key held go to TilingBud in every app, for example Option-dragging to copy in Finder",
                           reset: reset("drag_modifier", keyboard.dragModifier, defaults.dragModifier)) {
                    Picker("Modifier key", selection: Binding(
                        get: { keyboard.dragModifier },
                        set: { configuration.setValue(.string($0.rawValue), forKey: "drag_modifier", inTable: "keyboard") }
                    )) {
                        ForEach(DragModifier.allCases, id: \.self) { modifier in
                            Text(verbatim: "\(modifier.symbol)  \(modifier.name)").tag(modifier)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingRow(title: "Dragging with the right button", explanation: nil,
                           reset: reset("right_drag", keyboard.rightDrag, defaults.rightDrag)) {
                    Picker("Dragging with the right button", selection: Binding(
                        get: { keyboard.rightDrag },
                        set: { configuration.setValue(.string($0.rawValue), forKey: "right_drag", inTable: "keyboard") }
                    )) {
                        Text("Resizes the window").tag(RightDrag.resize)
                        Text("Does nothing").tag(RightDrag.none)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        } header: {
            Text("Windows with the Mouse")
        }
        .settingsAnchor(.windowDrag)
    }

    /// What System Settings says about Caps Lock and Escape; they change there while this page is open
    private func readSystemSettings() {
        systemModifierKeys = KeyboardConflicts.systemModifierKeysChangeCapsLockOrEscape()
    }

    private func conflict(_ text: LocalizedStringKey, opensKeyboardSettings: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if opensKeyboardSettings {
                Button("Open Keyboard Settings…") {
                    if let url = SystemSettingsLink.modifierKeys { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "keyboard", value: value, default: defaultValue)
    }
}

/// Whether F1 to F12 work as standard function keys: a green check when they do, a warning with a way to System
/// Settings when they do not and a shortcut uses them, nothing otherwise. Read every 2 seconds while it is shown, since
/// it changes in System Settings.
struct FunctionKeysStatus: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @State private var standardFunctionKeys = true

    private var usesFunctionKeys: Bool {
        let config = configuration.config
        return KeyboardConflicts.usesTopRowFunctionKeys((config.shortcuts + config.shortcutModes.flatMap(\.bindings)).map(\.combo))
    }

    var body: some View {
        Group {
            if standardFunctionKeys {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green).imageScale(.small)
                    Text("F1 to F12 work as standard function keys")
                    Spacer()
                    Text("On").foregroundColor(.secondary)
                }
            } else if usesFunctionKeys {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text("Your shortcuts use F1 to F12, which now control brightness and volume. Recommended: turn on \"Use F1, F2, etc. keys as standard function keys\" under Keyboard > Keyboard Shortcuts > Function Keys.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Keyboard Settings…") {
                        if let url = SystemSettingsLink.functionKeys { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                standardFunctionKeys = KeyboardConflicts.standardFunctionKeys()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Shows how presses of Caps Lock are taken: a bar grows while the key is held, in the accent color up to the longest
/// tap (Escape) and gray beyond it (Control); a key cap shows what the app received. The two presses before stay as
/// paler bars.
private struct PressTester: View {
    @ObservedObject var remapper: KeyRemapper
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The track ends here: twice the longest tap, at least 500 ms
    private var trackMilliseconds: Double { max(500, 2 * milliseconds(remapper.tapLimit)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try It")
            HStack(alignment: .center, spacing: 16) {
                track
                resultKey
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
    }

    private var track: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let limitX = width * milliseconds(remapper.tapLimit) / trackMilliseconds
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 5) {
                        liveOrLastBar(width: width, limitX: limitX)
                        ForEach(Array(remapper.recentPresses.dropFirst().enumerated()), id: \.offset) { _, press in
                            bar(milliseconds: Double(press.milliseconds), isTap: press.kind == .tap, width: width, limitX: limitX)
                                .opacity(0.35)
                        }
                    }
                    Path { path in
                        path.move(to: CGPoint(x: limitX, y: -4))
                        path.addLine(to: CGPoint(x: limitX, y: geometry.size.height + 4))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .frame(height: 3 * 10 + 2 * 5)
            HStack {
                Text("Tap ▸ esc").foregroundStyle(Color.accentColor)
                Spacer()
                Text("\(Int(milliseconds(remapper.tapLimit))) ms").monospacedDigit()
                Spacer()
                Text("Hold ▸ ⌃")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// While Caps Lock is held, a bar that grows with the time; otherwise the last press
    @ViewBuilder
    private func liveOrLastBar(width: CGFloat, limitX: CGFloat) -> some View {
        if let start = remapper.pressStartedAt, !reduceMotion {
            TimelineView(.animation) { _ in
                let held = milliseconds(ContinuousClock.now - start)
                bar(milliseconds: held, isTap: held <= milliseconds(remapper.tapLimit), width: width, limitX: limitX)
            }
        } else if let last = remapper.recentPresses.first {
            bar(milliseconds: Double(last.milliseconds), isTap: last.kind == .tap, width: width, limitX: limitX)
        } else {
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 10)
        }
    }

    /// A bar as long as the press: accent color up to the longest tap, gray beyond it
    private func bar(milliseconds held: Double, isTap: Bool, width: CGFloat, limitX: CGFloat) -> some View {
        let length = min(width, width * held / trackMilliseconds)
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule()
                .fill(LinearGradient(stops: [.init(color: .accentColor, location: 0),
                                             .init(color: .accentColor, location: min(1, limitX / max(length, 1))),
                                             .init(color: .gray, location: min(1, limitX / max(length, 1)))],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: max(length, 10))
        }
        .frame(height: 10)
    }

    /// A key cap with what the app received, springing in at every press
    private var resultKey: some View {
        let last = remapper.recentPresses.first
        let label: String = switch last?.kind {
        case .tap: "esc"
        case .hold: "⌃"
        case .holdWith(let other): "⌃" + other
        case nil: "…"
        }
        return KeyCap(width: 56, height: 44, center: label, remapped: last != nil)
            .id(remapper.recentPresses.count + (last?.milliseconds ?? 0))
            .transition(.scale(scale: 0.6).combined(with: .opacity))
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.55), value: last)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}

/// A key cap with the modifier and a window that follows the pointer while the key is down, played a few times
private struct WindowDragPreview: View {
    let modifier: DragModifier

    var body: some View {
        // Key down, window moved, key up
        PlaysAFewTimes(steps: 4, interval: 0.8, animation: .spring(response: 0.55, dampingFraction: 0.85), key: modifier) { step in
            scene(keyDown: step == 1 || step == 2, dragged: step >= 2)
        }
    }

    private func scene(keyDown: Bool = true, dragged: Bool) -> some View {
        HStack(spacing: 20) {
            KeyCap(width: modifier == .controlCommand ? 64 : 48, height: 40, center: modifier.symbol, remapped: keyDown, isDown: keyDown)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                ZStack(alignment: .center) {
                    MiniWindow(isFront: true)
                    Image(systemName: keyDown ? "hand.draw.fill" : "cursorarrow")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .offset(x: 6, y: 10)
                }
                .frame(width: 70, height: 46)
                .offset(x: dragged ? 82 : 14, y: dragged ? 30 : 12)
            }
            .frame(width: 170, height: 92)
        }
    }
}
