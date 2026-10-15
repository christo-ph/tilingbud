// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutLookup.swift
//  TilingBud
//
//  What a press of keys does, for the tester on the Shortcuts page: the binding it runs, the macOS shortcut that has
//  the keys, or nothing, then with the bindings on the same key that differ only in a modifier or its side.
//

import Foundation

enum ShortcutLookup {

    enum Result: Equatable {
        /// The binding the press runs
        case runs(ShortcutBinding)
        /// macOS uses the keys (its name for the shortcut)
        case system(String)
        /// Nothing is bound; up to two bindings on the same key that differ only in a modifier or its side
        case free(closest: [ShortcutBinding])
    }

    /// - Parameters:
    ///   - combo: The keys pressed, either side
    ///   - held: The modifier sides held
    ///   - bindings: The configured bindings
    ///   - system: macOS's enabled shortcuts with their names
    static func result(of combo: KeyCombo, held: HeldModifiers, bindings: [ShortcutBinding], system: [KeyCombo: String]) -> Result {
        let group = bindings.filter { $0.combo.eitherSide == combo }
        if let binding = ShortcutController.binding(in: group, held: held) { return .runs(binding) }
        if let name = system[combo] { return .system(name) }
        // The same keys held on the other side first, then the same key with other modifiers
        let closest = group + bindings.filter { $0.combo.keyCode == combo.keyCode && $0.combo.eitherSide != combo }
        return .free(closest: Array(closest.prefix(2)))
    }
}
