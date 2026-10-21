// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyCombo+Menu.swift
//  TilingBud
//
//  A shortcut as a menu entry shows it next to its title: the key as AppKit's key equivalent and the modifiers. Only
//  the keys the user bound to the entry's command are shown, so the menu never names keys that do something else.
//

import AppKit

extension KeyCombo {

    /// The key equivalent for `NSMenuItem.keyEquivalent`; empty for a key a menu cannot show
    var menuKey: String {
        let name = keyName
        if name.count == 1 { return name }
        if name.hasPrefix("f"), let number = Int(name.dropFirst()), (1...20).contains(number) {
            return String(Character(UnicodeScalar(NSF1FunctionKey + number - 1)!))
        }
        let special: [String: Int] = [
            "left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey, "up": NSUpArrowFunctionKey,
            "down": NSDownArrowFunctionKey, "return": 0x0D, "tab": 0x09, "space": 0x20, "delete": 0x08, "escape": 0x1B,
        ]
        return special[name].flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? ""
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }
}
