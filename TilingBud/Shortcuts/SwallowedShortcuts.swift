// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SwallowedShortcuts.swift
//  TilingBud
//
//  Which shortcuts do not reach TilingBud, from what happens to their presses: the key press listener sees a press
//  before other programs' keyboard taps; when the combination is registered and active, its hot key must follow. A
//  press whose hot key does not follow within `window` is a miss, two misses in a row mark the combination, one press
//  that arrives clears it. Combinations are compared on either side, as they are registered. Nothing else of a press
//  is kept.
//

import Foundation

nonisolated struct SwallowedShortcuts {
    /// How long a hot key may take after its press was seen: the window server delivers it within milliseconds on the
    /// same run loop, the rest is room for a busy main thread
    static let window: TimeInterval = 0.4
    /// Misses in a row before a combination is marked, so one press lost to a stalled main thread marks nothing
    static let missesToMark = 2

    /// The combinations whose presses do not reach TilingBud
    private(set) var marked: Set<KeyCombo> = []
    /// When each combination's latest unanswered press was seen
    private var pending: [KeyCombo: Date] = [:]
    /// Misses in a row per combination
    private var misses: [KeyCombo: Int] = [:]

    /// A press the listener saw; `expected` when the combination is registered and active now, so its hot key must
    /// follow. Returns whether `marked` changed.
    @discardableResult
    mutating func pressed(_ combo: KeyCombo, expected: Bool, at now: Date) -> Bool {
        let changed = expire(at: now)
        if expected { pending[combo] = now }
        return changed
    }

    /// The hot key of a combination fired. Returns whether `marked` changed.
    @discardableResult
    mutating func arrived(_ combo: KeyCombo, at now: Date) -> Bool {
        pending[combo] = nil
        misses[combo] = nil
        return marked.remove(combo) != nil
    }

    /// Turns the presses whose hot key did not follow in time into misses. Returns whether `marked` changed.
    @discardableResult
    mutating func expire(at now: Date) -> Bool {
        let late = pending.filter { now.timeIntervalSince($0.value) >= Self.window }.keys
        var changed = false
        for combo in late {
            pending[combo] = nil
            let count = (misses[combo] ?? 0) + 1
            misses[combo] = count
            if count >= Self.missesToMark, marked.insert(combo).inserted { changed = true }
        }
        return changed
    }
}
