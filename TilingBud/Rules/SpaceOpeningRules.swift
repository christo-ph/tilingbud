// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceOpeningRules.swift
//  TilingBud
//
//  The rules that open an app's windows on one space, for that space's details in Settings: which rules reach the
//  space, which of them are only an app and its space (added and removed there), and the entries of a new one.
//

import Foundation

nonisolated enum SpaceOpeningRules {
    /// Rules whose `space` reaches the space now, in the file's order
    static func rules(_ rules: [WindowRule], reaching space: Space, target: (WindowRule) -> Space?) -> [WindowRule] {
        rules.filter { $0.space != nil && target($0)?.id == space.id }
    }

    /// A rule of only an app, its space and perhaps a title: the space's details add and remove it; others are
    /// changed under Apps
    static func isPlain(_ rule: WindowRule) -> Bool {
        rule.app != nil && rule.bundle == nil && rule.mainWindow == nil && rule.floating == nil
            && rule.allSpaces == nil && rule.alwaysOnTop == nil && rule.border == nil && rule.dock == nil
    }

    /// The entries of a rule that opens the app on a space; `target` is the space's part (`AppConfig.ruleEntries(sendingTo:)`)
    static func newRule(app: String, title: String? = nil, target: [(key: String, value: TOMLValue)]) -> [(key: String, value: TOMLValue)] {
        [("app", .string(app))] + (title.map { [("title", .string($0))] } ?? []) + target
    }

    /// The parts of a window title between the separators apps put in it (` — `, ` - `, ` | `, ` · `):
    /// `main.swift — my-app — Visual Studio Code` gives the file, the project and the app
    static func titleParts(_ title: String) -> [String] {
        title.components(separatedBy: " — ").flatMap { $0.components(separatedBy: " - ") }
            .flatMap { $0.components(separatedBy: " | ") }.flatMap { $0.components(separatedBy: " · ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The part of a window title that tells this window from the app's others: the last part that is not the app's
    /// name (`main.swift — my-app — Visual Studio Code` in Code gives `my-app`); nil for a title of nothing else
    static func distinguishingPart(of title: String, app: String) -> String? {
        let appWords = Set(app.lowercased().split(separator: " "))
        return titleParts(title).last { part in
            // The app's name, a part of it ("Outlook" for Microsoft Outlook), or it among other words ("Visual Studio Code")
            !app.localizedCaseInsensitiveContains(part) && !appWords.isSubset(of: part.lowercased().split(separator: " "))
        }
    }
}
