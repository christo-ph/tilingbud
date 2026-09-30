// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarFit.swift
//  TilingBud
//
//  How far each display's pills are shrunk so that macOS does not hide the item on a narrow menu bar.
//

import Combine
import Foundation
import os

/// Keeps a shrink step per display (`[menu_bar] auto_shrink`): a display shrinks as soon as its pills do not fit the
/// room its menu bar offers, and grows back one step only when the larger pills fit with room to spare, so a change of
/// the frontmost app's menus does not make the item switch back and forth.
@MainActor
final class MenuBarFit: ObservableObject {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    /// Room the larger pills must leave free before a display grows back a step
    nonisolated static let growMargin: CGFloat = 40

    /// Displays (by name) where the item is hidden even with numbers only; shown on the Menu Bar page
    @Published private(set) var hiddenDisplays: [String] = []

    static let shared = MenuBarFit()

    private var steps: [String: ShrinkStep] = [:]
    private var hidden: [String: String] = [:]

    /// The step for a display, given the pills' length at every step and the room its menu bar offers (nil: not known,
    /// the display keeps its step)
    func step(forDisplay display: String, name: String, lengths: [ShrinkStep: CGFloat], room: CGFloat?) -> ShrinkStep {
        let current = steps[display] ?? .full
        let next = Self.step(from: current, lengths: lengths, room: room)
        steps[display] = next
        let doesNotFit = room.map { (lengths[.numbersOnly] ?? 0) > $0 } ?? false
        if doesNotFit != (hidden[display] != nil) {
            if doesNotFit {
                hidden[display] = name
                Self.logger.info("menu bar of \(name, privacy: .public) has room for \(Int(room ?? 0)) pt, too little even for the numbers")
            } else {
                hidden[display] = nil
            }
            hiddenDisplays = hidden.values.sorted()
        }
        return next
    }

    /// Forgets every display's step, e.g. when shrinking is turned off
    func reset() {
        steps.removeAll()
        hidden.removeAll()
        if !hiddenDisplays.isEmpty { hiddenDisplays = [] }
    }

    /// The step after `current`: the first step that fits when the pills are too long, else one step back as long as
    /// that step fits with `growMargin` to spare
    nonisolated static func step(from current: ShrinkStep, lengths: [ShrinkStep: CGFloat], room: CGFloat?) -> ShrinkStep {
        guard let room else { return current }
        func fits(_ step: ShrinkStep, margin: CGFloat) -> Bool { (lengths[step] ?? .infinity) + margin <= room }
        if !fits(current, margin: 0) {
            return ShrinkStep.allCases.first { $0 > current && fits($0, margin: 0) } ?? .numbersOnly
        }
        var step = current
        while let larger = ShrinkStep(rawValue: step.rawValue - 1), fits(larger, margin: growMargin) {
            step = larger
        }
        return step
    }
}
