// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SkhdConfig.swift
//  TilingBud
//
//  Reads skhd's configuration so Settings can say which of TilingBud's shortcuts a running skhd takes
//  (skhd's event tap sees the key press first and drops it). Read only: TilingBud never writes the file.
//
//  Covered syntax: comments, `\` continuations, `::mode` declarations, `mode < keys : command`, modifiers
//  with sides plus `hyper` and `meh`, hex key codes, skhd's named keys, character keys named after the
//  selected keyboard layout (as skhd and KeyCombo do), `->` pass-through, `[ "app" : command ]` lists
//  (taken in some apps, counted as taken). `.load` includes are not followed; `.blacklist` is skipped.
//

import Foundation

/// A key binding of skhd's configuration.
nonisolated struct SkhdBinding: Equatable {
    let combo: KeyCombo
    /// Line of the binding in the file (the first line when it continues over several)
    let line: Int
    /// `->`: skhd runs the command and passes the key press on
    let passesThrough: Bool
    /// False for a binding that belongs only to modes other than skhd's default mode
    let isDefaultMode: Bool

    /// Whether this binding drops a press of the combination
    func takes(_ other: KeyCombo) -> Bool {
        isDefaultMode && !passesThrough && combo.overlaps(other)
    }
}

nonisolated enum SkhdConfig {

    /// skhd's names for keys without a character; `delete` is forward delete and `backspace` the key above return,
    /// unlike TilingBud's names
    private static let namedKeyCodes: [String: Int] = [
        "return": 0x24, "tab": 0x30, "space": 0x31, "backspace": 0x33, "escape": 0x35, "delete": 0x75,
        "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79, "insert": 0x72,
        "left": 0x7B, "right": 0x7C, "up": 0x7E, "down": 0x7D,
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64, "f9": 0x65,
        "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "f13": 0x69, "f14": 0x6B, "f15": 0x71, "f16": 0x6A, "f17": 0x40,
        "f18": 0x4F, "f19": 0x50, "f20": 0x5A,
    ]

    private typealias Modifiers = KeyCombo.Modifiers

    /// Modifier names with the modifiers they stand for and the side (nil for either side)
    private static let modifierNames: [String: (Modifiers, isLeft: Bool?)] = [
        "alt": (.option, nil), "lalt": (.option, true), "ralt": (.option, false),
        "shift": (.shift, nil), "lshift": (.shift, true), "rshift": (.shift, false),
        "cmd": (.command, nil), "lcmd": (.command, true), "rcmd": (.command, false),
        "ctrl": (.control, nil), "lctrl": (.control, true), "rctrl": (.control, false),
        "hyper": ([.command, .option, .shift, .control], nil), "meh": ([.option, .shift, .control], nil),
    ]

    /// The bindings of a configuration text; lines that cannot be read are skipped.
    static func parse(_ text: String) -> [SkhdBinding] {
        let lines = text.components(separatedBy: "\n")
        var bindings: [SkhdBinding] = []
        var index = 0
        while index < lines.count {
            let number = index + 1
            // A statement continues while a line ends with a backslash or a bracket list is open
            var statement = lines[index]
            while statement.hasSuffix("\\") || opensList(statement), index + 1 < lines.count {
                if statement.hasSuffix("\\") { statement.removeLast() }
                index += 1
                statement += " " + lines[index]
            }
            index += 1
            let trimmed = statement.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("."), !trimmed.hasPrefix("::") else { continue }
            if let binding = binding(trimmed, line: number) { bindings.append(binding) }
        }
        return bindings
    }

    /// A `[` before any command (a process list or `.blacklist`) whose `]` is still to come
    private static func opensList(_ statement: String) -> Bool {
        let head = statement.prefix { $0 != ":" }
        return head.contains("[") && !statement.contains("]")
    }

    /// One binding: `[modes <] [mods -] key [->] (: command | [ list ])`
    private static func binding(_ statement: String, line: Int) -> SkhdBinding? {
        guard let end = statement.firstIndex(where: { $0 == ":" || $0 == "[" }) else { return nil }
        var header = String(statement[..<end]).trimmingCharacters(in: .whitespaces)

        var isDefaultMode = true
        if let modeEnd = header.firstIndex(of: "<") {
            let modes = header[..<modeEnd].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            isDefaultMode = modes.contains("default")
            header = String(header[header.index(after: modeEnd)...]).trimmingCharacters(in: .whitespaces)
        }

        let passesThrough = header.hasSuffix("->")
        if passesThrough { header = String(header.dropLast(2)).trimmingCharacters(in: .whitespaces) }

        // "mods - key" or "key"; the key itself may be "-"
        var modifierText = ""
        var keyText = header
        if let dash = header.range(of: " - ", options: .backwards) ?? header.range(of: "-", options: .backwards), dash.lowerBound > header.startIndex {
            modifierText = String(header[..<dash.lowerBound])
            keyText = String(header[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        guard let keyCode = keyCode(keyText.lowercased()) else { return nil }

        var modifiers: Modifiers = []
        var leftOnly: Modifiers = []
        var rightOnly: Modifiers = []
        for name in modifierText.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            // fn has no counterpart in TilingBud's shortcuts: such a binding takes none of them
            if name == "fn" { return nil }
            guard let (modifier, isLeft) = modifierNames[name] else { return nil }
            modifiers.formUnion(modifier)
            if isLeft == true { leftOnly.formUnion(modifier) }
            if isLeft == false { rightOnly.formUnion(modifier) }
        }
        return SkhdBinding(combo: KeyCombo(keyCode: keyCode, modifiers: modifiers, leftOnly: leftOnly, rightOnly: rightOnly),
                           line: line, passesThrough: passesThrough, isDefaultMode: isDefaultMode)
    }

    private static func keyCode(_ text: String) -> Int? {
        if text.hasPrefix("0x") { return Int(text.dropFirst(2), radix: 16) }
        if let code = namedKeyCodes[text] { return code }
        // One character: the key that types it on the selected layout
        guard text.count == 1, let combo = KeyCombo.parse(text) else { return nil }
        return combo.keyCode
    }

    // MARK: - File

    /// The file skhd reads, in skhd's own order: `-c`/`--config`, then `$XDG_CONFIG_HOME/skhd/skhdrc`
    /// (or `~/.config/skhd/skhdrc`), then `~/.skhdrc`. Nil when none exists.
    static func configPath(arguments: [String], environment: [String: String], home: String,
                           fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        if let flag = arguments.firstIndex(where: { $0 == "-c" || $0 == "--config" }), arguments.indices.contains(flag + 1) {
            return (arguments[flag + 1] as NSString).expandingTildeInPath
        }
        let configHome = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        return [configHome + "/skhd/skhdrc", home + "/.skhdrc"].first(where: fileExists)
    }
}

extension KeyCombo {
    /// Whether a press can satisfy both combinations: the same key and modifiers, and for every modifier sides that
    /// overlap (either side overlaps both, left and right do not overlap each other).
    nonisolated func overlaps(_ other: KeyCombo) -> Bool {
        guard keyCode == other.keyCode, modifiers == other.modifiers else { return false }
        return leftOnly.intersection(other.rightOnly).isEmpty && rightOnly.intersection(other.leftOnly).isEmpty
    }
}
