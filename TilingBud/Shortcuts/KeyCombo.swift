// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyCombo.swift
//  TilingBud
//
//  A keyboard shortcut as written in the configuration ("ctrl+alt+1", "lalt+h") and its conversions to
//  the values the system wants (virtual key code, Carbon and CGEvent modifier flags). A modifier can be
//  bound to one side ("lalt", "rctrl"); the system registers the combination for either side, and
//  `HeldModifiers` tells which side is held (see ShortcutController).
//  Character keys are named after the selected keyboard layout, as skhd does: "z" is the key printed with Z,
//  which is another key on a German layout than on a US one. Named keys (return, f1, left) are the same on all.
//

import Foundation
import CoreGraphics
import Carbon.HIToolbox
import os

nonisolated struct KeyCombo: Hashable {

    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    let keyCode: Int
    let modifiers: Modifiers
    /// Modifiers of `modifiers` that count only when held on the left side ("lalt")
    let leftOnly: Modifiers
    /// Modifiers of `modifiers` that count only when held on the right side ("ralt")
    let rightOnly: Modifiers

    /// The same keys for either side of every modifier: what the system registers and knows
    var eitherSide: KeyCombo { KeyCombo(keyCode: keyCode, modifiers: modifiers) }

    /// True when a modifier is bound to one side
    var isOneSided: Bool { !leftOnly.isEmpty || !rightOnly.isEmpty }

    /// Whether the held sides satisfy the one-sided modifiers (the either-side ones are checked by the system)
    func matches(_ held: HeldModifiers) -> Bool {
        held.left.isSuperset(of: leftOnly) && held.right.isSuperset(of: rightOnly)
    }

    // MARK: - Names

    /// Keys named by what they do, the same on every keyboard layout
    private static let namedKeyCodes: [String: Int] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64,
        "f18": 79, "f19": 80, "f20": 90,
        // Media keys: no key code of their own, so after `mediaKeyBase` by the system's key type (NX_KEYTYPE_…)
        "volume_up": mediaKeyBase + 0, "volume_down": mediaKeyBase + 1, "brightness_up": mediaKeyBase + 2,
        "brightness_down": mediaKeyBase + 3, "mute": mediaKeyBase + 7, "play": mediaKeyBase + 16,
        "next": mediaKeyBase + 17, "previous": mediaKeyBase + 18,
    ]

    /// Codes from here on are media keys; they arrive through the key tap, not as a hot key
    static let mediaKeyBase = 0x1000

    /// A media key (play, next, volume …): only the key tap sees it, it cannot be registered as a hot key
    var isMediaKey: Bool { keyCode >= Self.mediaKeyBase }

    /// The combination of a media key event: its key type (fast forward and rewind count as next and previous) and the
    /// modifiers held
    init(mediaKeyType: Int, eventFlagBits: UInt64) {
        let type = [19: 17, 20: 18][mediaKeyType] ?? mediaKeyType
        self.init(keyCode: Self.mediaKeyBase + type, eventFlagBits: eventFlagBits)
    }

    private static let namesByNamedKeyCode: [Int: String] = {
        var result: [Int: String] = [:]
        // Prefer the canonical names over aliases
        for (name, code) in namedKeyCodes where !["enter", "esc", "backspace"].contains(name) { result[code] = name }
        return result
    }()

    /// The keyboard layout that names the character keys; the US layout until the app sets the selected one
    private static let characterKeys = OSAllocatedUnfairLock(initialState: KeyboardLayoutKeys.ansi)

    /// Names the character keys ("z", "ö", "-") after the given layout from now on
    static func useKeyboardLayout(_ keys: KeyboardLayoutKeys) {
        characterKeys.withLock { $0 = keys }
    }

    private static func code(named name: String) -> Int? {
        namedKeyCodes[name] ?? characterKeys.withLock { $0.codesByName[name] }
    }

    private static func name(ofCode code: Int) -> String {
        namesByNamedKeyCode[code] ?? characterKeys.withLock { $0.namesByCode[code] } ?? "key\(code)"
    }

    private static let modifierNames: [String: Modifiers] = [
        "ctrl": .control, "control": .control, "alt": .option, "opt": .option, "option": .option,
        "shift": .shift, "cmd": .command, "command": .command
    ]

    private static let leftModifierNames: [String: Modifiers] = [
        "lctrl": .control, "lalt": .option, "lshift": .shift, "lcmd": .command
    ]

    private static let rightModifierNames: [String: Modifiers] = [
        "rctrl": .control, "ralt": .option, "rshift": .shift, "rcmd": .command
    ]

    /// Parses "ctrl+alt+1" or "lalt+h". Modifiers may come in any order and case, each at most once (on one side or
    /// either); a key is required and only one is allowed. Returns nil for anything else.
    static func parse(_ text: String) -> KeyCombo? {
        var modifiers: Modifiers = []
        var leftOnly: Modifiers = []
        var rightOnly: Modifiers = []
        var keyCode: Int?
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        // "ctrl++" means ctrl and the plus key, which is "=" with shift; not supported: use "="
        guard !parts.isEmpty, !parts.contains("") else { return nil }
        for part in parts {
            if let modifier = modifierNames[part] ?? leftModifierNames[part] ?? rightModifierNames[part] {
                if modifiers.contains(modifier) { return nil }
                modifiers.insert(modifier)
                if leftModifierNames[part] != nil { leftOnly.insert(modifier) }
                if rightModifierNames[part] != nil { rightOnly.insert(modifier) }
            } else if let code = code(named: part) {
                if keyCode != nil { return nil }
                keyCode = code
            } else {
                return nil
            }
        }
        guard let keyCode else { return nil }
        return KeyCombo(keyCode: keyCode, modifiers: modifiers, leftOnly: leftOnly, rightOnly: rightOnly)
    }

    /// "l" or "r" for a modifier bound to one side, "" for either side
    private func sidePrefix(_ modifier: Modifiers) -> String {
        leftOnly.contains(modifier) ? "l" : rightOnly.contains(modifier) ? "r" : ""
    }

    /// The modifiers in the order macOS shows them (⌃ ⌥ ⇧ ⌘), with their name and symbol
    private var orderedModifiers: [(modifier: Modifiers, name: String, symbol: String)] {
        [(Modifiers.control, "ctrl", "⌃"), (.option, "alt", "⌥"), (.shift, "shift", "⇧"), (.command, "cmd", "⌘")]
            .filter { modifiers.contains($0.0) }
    }

    private var modifierSymbols: [String] {
        orderedModifiers.map { sidePrefix($0.modifier).uppercased() + $0.symbol }
    }

    /// F1 to F20, which work as a shortcut without a modifier key
    var isFunctionKey: Bool {
        let name = Self.name(ofCode: keyCode)
        guard name.hasPrefix("f"), let number = Int(name.dropFirst()) else { return false }
        return (1...20).contains(number)
    }

    /// Normalized text: modifiers in the fixed order ctrl, alt, shift, cmd (with "l" or "r" for one side), then the key.
    var description: String {
        var parts = orderedModifiers.map { sidePrefix($0.modifier) + $0.name }
        parts.append(Self.name(ofCode: keyCode))
        return parts.joined(separator: "+")
    }

    /// The key's name as written in the file ("t", "f5", "left")
    var keyName: String { Self.name(ofCode: keyCode) }

    /// Symbols for display, e.g. "⌃⌥1"; a one-sided modifier is prefixed with L or R ("L⌥H").
    var displayString: String {
        let name = Self.name(ofCode: keyCode)
        return modifierSymbols.joined() + (isMediaKey ? Self.keyCapSymbols[name] ?? name : name.uppercased())
    }

    /// One label per key to press, in the order macOS shows them (⌃ ⌥ ⇧ ⌘, then the key), for drawing keycaps
    var keyCapLabels: [String] {
        var labels = modifierSymbols
        let name = Self.name(ofCode: keyCode)
        labels.append(Self.keyCapSymbols[name] ?? name.uppercased())
        return labels
    }

    /// Keys macOS shows as a symbol on menus and keycaps
    private static let keyCapSymbols: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "tab": "⇥", "delete": "⌫",
        "escape": "⎋", "space": "Space", "play": "⏯", "next": "⏭", "previous": "⏮", "volume_up": "🔊",
        "volume_down": "🔉", "mute": "🔇", "brightness_up": "🔆", "brightness_down": "🔅",
    ]

    // MARK: - System values

    /// Modifier bits as Carbon's hot key registration expects them.
    var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= 0x100 }
        if modifiers.contains(.shift) { flags |= 0x200 }
        if modifiers.contains(.option) { flags |= 0x800 }
        if modifiers.contains(.control) { flags |= 0x1000 }
        return flags
    }

    /// Modifier bits as the system's symbolic hot key settings store them (CGEvent flags).
    var eventFlagBits: UInt64 {
        var flags: UInt64 = 0
        if modifiers.contains(.shift) { flags |= CGEventFlags.maskShift.rawValue }
        if modifiers.contains(.control) { flags |= CGEventFlags.maskControl.rawValue }
        if modifiers.contains(.option) { flags |= CGEventFlags.maskAlternate.rawValue }
        if modifiers.contains(.command) { flags |= CGEventFlags.maskCommand.rawValue }
        return flags
    }

    /// The combination for a system shortcut (key code and CGEvent flag bits).
    init(keyCode: Int, eventFlagBits: UInt64) {
        var modifiers: Modifiers = []
        if eventFlagBits & CGEventFlags.maskShift.rawValue != 0 { modifiers.insert(.shift) }
        if eventFlagBits & CGEventFlags.maskControl.rawValue != 0 { modifiers.insert(.control) }
        if eventFlagBits & CGEventFlags.maskAlternate.rawValue != 0 { modifiers.insert(.option) }
        if eventFlagBits & CGEventFlags.maskCommand.rawValue != 0 { modifiers.insert(.command) }
        self.init(keyCode: keyCode, modifiers: modifiers)
    }

    init(keyCode: Int, modifiers: Modifiers, leftOnly: Modifiers = [], rightOnly: Modifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.leftOnly = leftOnly.intersection(modifiers)
        self.rightOnly = rightOnly.intersection(modifiers).subtracting(leftOnly)
    }
}

/// The modifier keys held on each side, from the device-dependent bits of an event's or the system's modifier flags.
nonisolated struct HeldModifiers: Equatable {
    var left: KeyCombo.Modifiers = []
    var right: KeyCombo.Modifiers = []

    /// Device-dependent bits (IOKit's NX_DEVICE*KEYMASK), present in `NSEvent.modifierFlags` and `CGEventFlags`
    private static let bits: [(bit: UInt64, modifier: KeyCombo.Modifiers, isLeft: Bool)] = [
        (0x0001, .control, true), (0x2000, .control, false), (0x0020, .option, true), (0x0040, .option, false),
        (0x0002, .shift, true), (0x0004, .shift, false), (0x0008, .command, true), (0x0010, .command, false),
    ]

    init(left: KeyCombo.Modifiers = [], right: KeyCombo.Modifiers = []) {
        self.left = left
        self.right = right
    }

    // macos-behavior: modifier-side-flags
    init(deviceFlags: UInt64) {
        for entry in Self.bits where deviceFlags & entry.bit != 0 {
            if entry.isLeft { left.insert(entry.modifier) } else { right.insert(entry.modifier) }
        }
    }
}

/// The keys of a keyboard layout that type one character, by that character (lowercase)
nonisolated struct KeyboardLayoutKeys: Sendable, Equatable {
    let codesByName: [String: Int]
    let namesByCode: [Int: String]

    /// Several keys typing the same character: the lower key code keeps the name
    init(names: [Int: String]) {
        namesByCode = names
        var codes: [String: Int] = [:]
        for (code, name) in names.sorted(by: { $0.key < $1.key }) where codes[name] == nil { codes[name] = code }
        codesByName = codes
    }

    /// The US ANSI layout, which virtual key codes are named after
    static let ansi = KeyboardLayoutKeys(names: [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w",
        14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j",
        39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 50: "`",
    ])

    /// Key codes of the main block that type a character (return, tab and space are named keys)
    private static let characterKeyCodes = (0...50).filter { ![36, 48, 49].contains($0) }

    /// The keyboard layout selected in macOS; nil when it has no key layout data (some input methods)
    static func selected() -> KeyboardLayoutKeys? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var names: [Int: String] = [:]
        data.withUnsafeBytes { buffer in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in characterKeyCodes {
                var deadKeyState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count,
                                            &length, &characters)
                guard status == noErr, length > 0 else { continue }
                let name = String(utf16CodeUnits: characters, count: length).lowercased()
                // "+" separates the parts of a shortcut and cannot name a key
                guard name.count == 1, name != "+", !name.unicodeScalars.contains(where: {
                    CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0)
                }) else { continue }
                names[code] = name
            }
        }
        return names.isEmpty ? nil : KeyboardLayoutKeys(names: names)
    }
}
