// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppRules.swift
//  TilingBud
//
//  The rule that names only an app (`[[rule]] app = "X"`, without bundle or title) holds what applies to all of the
//  app's windows: floating, no border, a space. This edits that rule in the file's text.
//

import Foundation

nonisolated enum AppRules {

    /// The last rule that names only this app; later rules win, so a change goes there
    static func appRule(_ app: String, in rules: [WindowRule]) -> WindowRule? {
        rules.last { $0.app?.caseInsensitiveCompare(app) == .orderedSame && $0.bundle == nil && $0.titlePattern == nil }
    }

    /// Sets an option in the app's rule, or adds a rule for the app with it
    static func setting(_ key: String, to value: TOMLValue, forApp app: String, in text: String) -> String {
        let rules = WindowRuleParser.parse(TOMLLite.parse(text)).rules
        if let rule = appRule(app, in: rules) {
            return ConfigWriter.setting(key, to: value, inArrayTable: "rule", atLine: rule.line, of: text)
        }
        return ConfigWriter.appendingArrayTable("rule", entries: [("app", .string(app)), (key, value)], to: text)
    }

    /// Removes an option from the app's rule; a rule left without anything to do is removed
    static func removing(_ key: String, forApp app: String, in text: String) -> String {
        let document = TOMLLite.parse(text)
        guard let rule = appRule(app, in: WindowRuleParser.parse(document).rules),
              let table = document.arrayTables("rule").first(where: { $0.line == rule.line }) else { return text }
        let kept = table.entries.filter { $0.key != key }.map { (key: $0.key, value: $0.value) }
        guard kept.contains(where: { WindowRule.actionKeys.contains($0.key) }) else {
            return ConfigWriter.removingArrayTable("rule", atLine: rule.line, from: text)
        }
        return ConfigWriter.replacingArrayTable("rule", atLine: rule.line, entries: kept, in: text)
    }
}
