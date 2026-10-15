// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardConflicts.swift
//  TilingBud
//
//  What else changes Caps Lock or Escape: macOS's own Modifier Keys (System Settings > Keyboard > Keyboard Shortcuts >
//  Modifier Keys, stored per keyboard in the current host's global preferences) and a key mapping another tool set
//  with `hidutil` (Hammerspoon, Karabiner). Also whether F1 to F12 reach shortcuts at all (System Settings > Keyboard >
//  Keyboard Shortcuts > Function Keys).
//

import Foundation

enum KeyboardConflicts {

    /// The preference keys macOS stores Modifier Keys under, one per keyboard
    static let modifierMappingPrefix = "com.apple.keyboard.modifiermapping"

    /// Whether macOS's Modifier Keys change Caps Lock or Escape on some keyboard
    static func systemModifierKeysChangeCapsLockOrEscape() -> Bool {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        let keys = CFPreferencesCopyKeyList(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            as? [String] ?? []
        let mappings = keys.filter { $0.hasPrefix(modifierMappingPrefix) }.flatMap { key in
            CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                as? [[String: Any]] ?? []
        }
        return changesCapsLockOrEscape(mappings)
    }

    /// Whether one of the pairs maps Caps Lock or Escape to another key
    static func changesCapsLockOrEscape(_ mappings: [[String: Any]]) -> Bool {
        mappings.contains { pair in
            guard let source = (pair["HIDKeyboardModifierMappingSrc"] as? NSNumber)?.uint64Value,
                  let destination = (pair["HIDKeyboardModifierMappingDst"] as? NSNumber)?.uint64Value else { return false }
            return [KeyRemapper.capsLockUsage, KeyRemapper.escapeUsage].contains(source) && source != destination
        }
    }

    /// The global preference behind "Use F1, F2, etc. keys as standard function keys": 1 when it is on
    nonisolated static let standardFunctionKeysKey = "com.apple.keyboard.fnState"

    typealias PreferenceReader = @Sendable (String) -> Any?
    /// Reads a global preference as System Settings last wrote it (without the sync the process keeps its first read)
    nonisolated static let globalPreference: PreferenceReader = { key in
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication)
    }

    /// Whether F1 to F12 work as standard function keys (System Settings > Keyboard > Keyboard Shortcuts > Function Keys)
    nonisolated static func standardFunctionKeys(readPreference: PreferenceReader = globalPreference) -> Bool {
        // macos-behavior: keyboard-fn-state-pref
        (readPreference(standardFunctionKeysKey) as? NSNumber)?.boolValue == true
    }

    /// Whether a shortcut uses F1 to F12: with standard function keys off these keys control brightness, volume and
    /// media (the Mac's default), and a press reaches no shortcut without Fn
    static func usesTopRowFunctionKeys(_ combos: [KeyCombo]) -> Bool {
        let topRow = (1...12).map { "f\($0)" }
        return combos.contains { topRow.contains($0.keyName) }
    }

    /// The pairs (source, destination) of the key mapping set with `hidutil`, from `hidutil property --get
    /// UserKeyMapping`; it lists the same mapping once per keyboard service
    nonisolated static func currentKeyMapping() -> Set<[UInt64]> {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--get", "UserKeyMapping"]
        process.standardOutput = output
        do {
            try process.run()
        } catch {
            return []
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return pairs(inListing: String(decoding: data, as: UTF8.self))
    }

    /// The pairs of a `hidutil` listing: each entry gives `HIDKeyboardModifierMappingDst = <n>;` and then
    /// `HIDKeyboardModifierMappingSrc = <n>;`
    nonisolated static func pairs(inListing listing: String) -> Set<[UInt64]> {
        var result: Set<[UInt64]> = []
        var destination: UInt64?
        for line in listing.split(separator: "\n") {
            let parts = line.split(separator: "=").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ;\t")) }
            guard parts.count == 2, let value = UInt64(parts[1]) else { continue }
            if parts[0] == "HIDKeyboardModifierMappingDst" { destination = value }
            if parts[0] == "HIDKeyboardModifierMappingSrc", let destination { result.insert([value, destination]) }
        }
        return result
    }
}
