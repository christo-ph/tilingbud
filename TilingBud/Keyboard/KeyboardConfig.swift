// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardConfig.swift
//  TilingBud
//
//  Settings of the keyboard (`[keyboard]`): Caps Lock as Control and Escape, shortcut hints, windows dragged with a
//  modifier key held.
//

import Foundation
import CoreGraphics

struct KeyboardConfig: Equatable {
    /// Caps Lock is the left Control key and Escape when tapped alone; Escape is Caps Lock. For every app.
    var capsLockControlEscape = false
    /// Longest press of Caps Lock, in milliseconds, that is a tap and sends Escape. Taps measured 120 to 180 ms;
    /// QMK keyboards take 200 ms, Karabiner 1000 ms
    var tapMilliseconds = 250

    /// A shortcut that runs shows its keys and title for a moment
    var shortcutHints = false

    /// With `dragModifier` held, a press anywhere in a window and a drag moves it (left button) or resizes it (right
    /// button, when `rightDrag` says so). For every app.
    var dragWindows = false
    var dragModifier = DragModifier.option
    var rightDrag = RightDrag.resize

    static let tapRange = 50...500
    static let keys: Set<String> = ["caps_lock_control_escape", "tap_ms", "shortcut_hints", "drag_windows", "drag_modifier", "right_drag"]

    /// Reads the `[keyboard]` table; problems are reported with their line.
    static func parse(_ table: TOMLTable?) -> (config: KeyboardConfig, issues: [ConfigIssue]) {
        var config = KeyboardConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }

        for entry in table.entries {
            switch entry.key {
            case "caps_lock_control_escape":
                if let value = entry.value.boolValue { config.capsLockControlEscape = value } else { issues.append(ConfigIssue(line: entry.line, message: "caps_lock_control_escape must be true or false")) }
            case "tap_ms":
                if let value = entry.value.intValue, tapRange.contains(value) { config.tapMilliseconds = value } else { issues.append(ConfigIssue(line: entry.line, message: "tap_ms must be a whole number from 50 to 500")) }
            case "shortcut_hints":
                if let value = entry.value.boolValue { config.shortcutHints = value } else { issues.append(ConfigIssue(line: entry.line, message: "shortcut_hints must be true or false")) }
            case "drag_windows":
                if let value = entry.value.boolValue { config.dragWindows = value } else { issues.append(ConfigIssue(line: entry.line, message: "drag_windows must be true or false")) }
            case "drag_modifier":
                if let text = entry.value.stringValue, let value = DragModifier(rawValue: text) { config.dragModifier = value } else { issues.append(ConfigIssue(line: entry.line, message: "drag_modifier must be \"option\", \"control\", \"command\", \"shift\", \"fn\" or \"control_command\"")) }
            case "right_drag":
                if let text = entry.value.stringValue, let value = RightDrag(rawValue: text) { config.rightDrag = value } else { issues.append(ConfigIssue(line: entry.line, message: "right_drag must be \"resize\" or \"none\"")) }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [keyboard]"))
            }
        }
        return (config, issues)
    }
}

/// The key held to drag a window from anywhere inside it
enum DragModifier: String, CaseIterable, Equatable {
    case option, control, command, shift, fn
    case controlCommand = "control_command"

    /// The modifier flags that must be held, and no other of option, control, command, shift and fn
    var flags: CGEventFlags {
        switch self {
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .command: return .maskCommand
        case .shift: return .maskShift
        case .fn: return .maskSecondaryFn
        case .controlCommand: return [.maskControl, .maskCommand]
        }
    }

    /// The key's name
    var name: String {
        switch self {
        case .option: return String(localized: "Option key")
        case .control: return String(localized: "Control key")
        case .command: return String(localized: "Command key")
        case .shift: return String(localized: "Shift key")
        case .fn: return String(localized: "Fn key")
        case .controlCommand: return String(localized: "Control and Command keys")
        }
    }

    var symbol: String {
        switch self {
        case .option: return "⌥"
        case .control: return "⌃"
        case .command: return "⌘"
        case .shift: return "⇧"
        case .fn: return "fn"
        case .controlCommand: return "⌃⌘"
        }
    }

    func isHeld(in flags: CGEventFlags) -> Bool {
        flags.intersection(Self.considered) == self.flags
    }

    private static let considered: CGEventFlags = [.maskAlternate, .maskControl, .maskCommand, .maskShift, .maskSecondaryFn]
}

/// What a drag with the right button does while the modifier is held
enum RightDrag: String, CaseIterable, Equatable {
    case resize, none
}
