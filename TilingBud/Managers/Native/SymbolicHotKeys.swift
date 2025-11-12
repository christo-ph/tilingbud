// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SymbolicHotKeys.swift
//  TilingBud
//
//  The system's own keyboard shortcuts for switching to Desktop 1 to 16 (Mission Control
//  shortcuts in System Settings). They ship disabled; when the user enabled one, posting its
//  key combination switches the space, which makes a fallback that does not depend on the
//  Dock swipe.
//

import Foundation
import CoreGraphics

nonisolated enum SymbolicHotKeys {

    /// A key combination: virtual key code and modifier flag bits (control is 0x40000).
    struct Shortcut: Equatable {
        let keyCode: Int
        let modifiers: UInt64
    }

    /// Symbolic hot key ID of "Switch to Desktop 1"; Desktop N is `firstDesktopID + N - 1`.
    static let firstDesktopID = 118
    static let lastDesktopNumber = 16

    /// The shortcut for Desktop `number` if it is enabled.
    ///
    /// - Parameters:
    ///   - number: 1 to 16
    ///   - settings: The `AppleSymbolicHotKeys` dictionary of the system preferences
    /// - Returns: nil if the shortcut is disabled, missing or malformed
    static func desktopShortcut(number: Int, in settings: [String: Any]) -> Shortcut? {
        guard (1...lastDesktopNumber).contains(number),
              let entry = settings[String(firstDesktopID + number - 1)] as? [String: Any],
              isEnabled(entry["enabled"]),
              let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Any], parameters.count >= 3,
              let keyCode = (parameters[1] as? NSNumber)?.intValue,
              let modifiers = (parameters[2] as? NSNumber)?.uint64Value,
              keyCode >= 0 else {
            return nil
        }
        return Shortcut(keyCode: keyCode, modifiers: modifiers)
    }

    /// Direction of the "Move left/right a space" shortcuts.
    enum SpaceStep {
        case left
        case right

        /// Symbolic hot key ID
        var id: Int { self == .left ? 79 : 81 }

        /// The combination macOS ships with: Control (plus the Fn flag arrow keys carry) and the arrow key
        var defaultShortcut: Shortcut {
            Shortcut(keyCode: self == .left ? 123 : 124, modifiers: 0x840000)
        }
    }

    /// The "Move left/right a space" shortcut. These ship enabled and are absent from the
    /// preferences until the user changes them, so a missing entry means the default.
    ///
    /// - Parameters:
    ///   - step: Direction
    ///   - settings: The `AppleSymbolicHotKeys` dictionary of the system preferences
    /// - Returns: nil if the user disabled the shortcut or its entry is malformed
    static func spaceStepShortcut(_ step: SpaceStep, in settings: [String: Any]) -> Shortcut? {
        guard let entry = settings[String(step.id)] as? [String: Any] else { return step.defaultShortcut }
        guard isEnabled(entry["enabled"]) else { return nil }
        guard let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Any], parameters.count >= 3,
              let keyCode = (parameters[1] as? NSNumber)?.intValue, keyCode >= 0, keyCode < 65535,
              let modifiers = (parameters[2] as? NSNumber)?.uint64Value else {
            return step.defaultShortcut
        }
        return Shortcut(keyCode: keyCode, modifiers: modifiers)
    }

    /// Names of well-known system shortcuts by their hot key ID.
    /// Names as System Settings shows them, in the app's language
    static let knownNames: [Int: String] = [
        32: String(localized: "Mission Control", comment: "name of a macOS keyboard shortcut"), 33: String(localized: "Application windows", comment: "name of a macOS keyboard shortcut"), 34: String(localized: "Mission Control (secondary)", comment: "name of a macOS keyboard shortcut"),
        36: String(localized: "Show Desktop", comment: "name of a macOS keyboard shortcut"), 60: String(localized: "Input source: previous", comment: "name of a macOS keyboard shortcut"), 61: String(localized: "Input source: next", comment: "name of a macOS keyboard shortcut"),
        64: String(localized: "Spotlight", comment: "name of a macOS keyboard shortcut"), 65: String(localized: "Finder search", comment: "name of a macOS keyboard shortcut"), 79: String(localized: "Move left a space", comment: "name of a macOS keyboard shortcut"), 81: String(localized: "Move right a space", comment: "name of a macOS keyboard shortcut"),
        118: String(localized: "Switch to Desktop 1", comment: "name of a macOS keyboard shortcut"), 119: String(localized: "Switch to Desktop 2", comment: "name of a macOS keyboard shortcut"), 120: String(localized: "Switch to Desktop 3", comment: "name of a macOS keyboard shortcut"),
        121: String(localized: "Switch to Desktop 4", comment: "name of a macOS keyboard shortcut"), 122: String(localized: "Switch to Desktop 5", comment: "name of a macOS keyboard shortcut"), 123: String(localized: "Switch to Desktop 6", comment: "name of a macOS keyboard shortcut"),
        124: String(localized: "Switch to Desktop 7", comment: "name of a macOS keyboard shortcut"), 125: String(localized: "Switch to Desktop 8", comment: "name of a macOS keyboard shortcut"), 126: String(localized: "Switch to Desktop 9", comment: "name of a macOS keyboard shortcut"),
        127: String(localized: "Switch to Desktop 10", comment: "name of a macOS keyboard shortcut"), 128: String(localized: "Switch to Desktop 11", comment: "name of a macOS keyboard shortcut"), 129: String(localized: "Switch to Desktop 12", comment: "name of a macOS keyboard shortcut"),
        130: String(localized: "Switch to Desktop 13", comment: "name of a macOS keyboard shortcut"), 131: String(localized: "Switch to Desktop 14", comment: "name of a macOS keyboard shortcut"), 132: String(localized: "Switch to Desktop 15", comment: "name of a macOS keyboard shortcut"),
        133: String(localized: "Switch to Desktop 16", comment: "name of a macOS keyboard shortcut")
    ]

    /// Every enabled system shortcut with a key combination, by combination.
    ///
    /// - Returns: The name (or "system shortcut <id>") of the shortcut using each combination
    static func enabledCombos(in settings: [String: Any]) -> [KeyCombo: String] {
        var result: [KeyCombo: String] = [:]
        for (idText, value) in settings {
            guard let id = Int(idText), let entry = value as? [String: Any], isEnabled(entry["enabled"]),
                  let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Any], parameters.count >= 3,
                  let keyCode = (parameters[1] as? NSNumber)?.intValue, keyCode >= 0, keyCode < 65535,
                  let modifiers = (parameters[2] as? NSNumber)?.uint64Value else { continue }
            result[KeyCombo(keyCode: keyCode, eventFlagBits: modifiers)] = knownNames[id] ?? String(localized: "system shortcut \(id)")
        }
        return result
    }

    /// State of the "Switch to Desktop N" shortcuts for N = 1 to `count`.
    static func desktopShortcutStates(count: Int, in settings: [String: Any]) -> [(number: Int, combo: KeyCombo?)] {
        (1...max(1, min(count, lastDesktopNumber))).map { number in
            let shortcut = desktopShortcut(number: number, in: settings)
            return (number, shortcut.map { KeyCombo(keyCode: $0.keyCode, eventFlagBits: $0.modifiers) })
        }
    }

    /// Reads the system's shortcut settings: the preference file, with the space shortcuts replaced
    /// by what the window server has registered (the file can lag behind a change in System
    /// Settings; the window server has the value in use, as Vorssaint reads it).
    // macos-behavior: symbolic-hotkeys-prefs
    static func systemSettings(api: SkyLightAPI = .system) -> [String: Any] {
        let value = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
        return applying(liveEntries(ids: spaceShortcutIDs, api: api), to: (value as? [String: Any]) ?? [:])
    }

    /// Hot key IDs TilingBud posts or checks: "Move left/right a space" and "Switch to Desktop 1 to 16"
    static let spaceShortcutIDs = [SpaceStep.left.id, SpaceStep.right.id]
        + Array(firstDesktopID...(firstDesktopID + lastDesktopNumber - 1))

    /// Modifier bits a system shortcut carries: shift, control, option, command and function
    static let modifierMask: UInt64 = 0x20000 | 0x40000 | 0x80000 | 0x100000 | 0x800000

    /// Key code the window server reports for a shortcut without a key
    static let unassignedKeyCode = 0xFFFF

    /// A shortcut as the window server has it registered.
    struct LiveEntry: Equatable {
        let isEnabled: Bool
        let character: Int
        let keyCode: Int
        let modifiers: UInt64
    }

    /// The registered shortcuts for `ids`; empty when the functions are missing, and an ID the
    /// window server does not answer for is left out (the preference file decides for it).
    static func liveEntries(ids: [Int], api: SkyLightAPI) -> [Int: LiveEntry] {
        guard let getValue = api.getSymbolicHotKeyValue, let isEnabled = api.isSymbolicHotKeyEnabled else { return [:] }
        var result: [Int: LiveEntry] = [:]
        for id in ids {
            var character: UInt32 = 0
            var keyCode: UInt32 = 0
            var modifiers: UInt32 = 0
            guard getValue(Int32(id), &character, &keyCode, &modifiers) == 0 else { continue }
            result[id] = LiveEntry(isEnabled: isEnabled(Int32(id)), character: Int(character),
                                   keyCode: Int(keyCode), modifiers: UInt64(modifiers))
        }
        return result
    }

    /// The preference entries with the live ones written over them, in the preference file's shape.
    static func applying(_ live: [Int: LiveEntry], to settings: [String: Any]) -> [String: Any] {
        var result = settings
        for (id, entry) in live {
            let parameters: [Any] = [entry.character, entry.keyCode, entry.modifiers & modifierMask]
            result[String(id)] = [
                "enabled": entry.isEnabled && entry.keyCode != unassignedKeyCode,
                "value": ["parameters": parameters, "type": "standard"]
            ] as [String: Any]
        }
        return result
    }

    /// Whether the system shortcut with the hot key ID is enabled (for "Move left/right a space"
    /// a missing entry counts as enabled, as macOS ships it that way).
    static func isShortcutEnabled(id: Int, in settings: [String: Any]) -> Bool {
        if let step = [SpaceStep.left, .right].first(where: { $0.id == id }) {
            return spaceStepShortcut(step, in: settings) != nil
        }
        let desktopNumber = id - firstDesktopID + 1
        return desktopShortcut(number: desktopNumber, in: settings) != nil
    }

    /// Whether Desktop `number` has an enabled shortcut on this system.
    static func isDesktopShortcutEnabled(number: Int) -> Bool {
        desktopShortcut(number: number, in: systemSettings()) != nil
    }

    private static func isEnabled(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        return (value as? NSNumber)?.boolValue ?? false
    }

    /// Posts the key combination as a key press and release.
    @discardableResult
    static func post(_ shortcut: Shortcut, tap: CGEventTapLocation = .cgSessionEventTap) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: false) else {
            return false
        }
        // The modifiers travel in the event itself, so no modifier key is left pressed afterwards
        down.flags = CGEventFlags(rawValue: shortcut.modifiers)
        up.flags = CGEventFlags(rawValue: shortcut.modifiers)
        down.post(tap: tap)
        up.post(tap: tap)
        return true
    }
}
