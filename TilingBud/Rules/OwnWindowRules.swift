// SPDX-License-Identifier: GPL-3.0-or-later
//
//  OwnWindowRules.swift
//  TilingBud
//
//  Window rules for TilingBud's own windows (the Settings window). The rule engine works on other apps' windows
//  through the backend; TilingBud's own window takes the same properties directly from AppKit: always on top as its
//  window level, all spaces as its collection behavior. It is never arranged by the layout, so `float` needs nothing.
//

import AppKit

@MainActor
enum OwnWindowRules {

    /// The combined rules that match a window of TilingBud
    static func outcome(for window: NSWindow, rules: [WindowRule]) -> RuleOutcome {
        RuleOutcome.combine(rules, for: RuleContext(app: "TilingBud", bundleID: Bundle.main.bundleIdentifier, title: window.title))
    }

    /// Sets what the rules say; a property no rule names goes back to the normal window behavior
    static func apply(_ outcome: RuleOutcome, to window: NSWindow) {
        window.level = outcome.alwaysOnTop == true ? .floating : .normal
        if outcome.allSpaces == true {
            window.collectionBehavior.insert(.canJoinAllSpaces)
        } else {
            window.collectionBehavior.remove(.canJoinAllSpaces)
        }
    }
}
