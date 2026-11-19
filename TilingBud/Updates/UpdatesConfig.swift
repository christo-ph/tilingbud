// SPDX-License-Identifier: GPL-3.0-or-later
//
//  UpdatesConfig.swift
//  TilingBud
//
//  Settings of the updater (`[updates]`): whether TilingBud looks for a new version by itself, and
//  whether it downloads one and installs it on quit or asks first.
//

import Foundation

struct UpdatesConfig: Equatable {
    /// Look for a new version 10 s after launch and then once a day
    var check = true
    var install = UpdateInstall.ask

    static let keys: Set<String> = ["check", "install"]

    /// Reads the `[updates]` table; problems are reported with their line and leave the default.
    static func parse(_ table: TOMLTable?) -> (config: UpdatesConfig, issues: [ConfigIssue]) {
        var config = UpdatesConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }
        for entry in table.entries {
            switch entry.key {
            case "check":
                if let value = entry.value.boolValue { config.check = value } else { issues.append(ConfigIssue(line: entry.line, message: "check must be true or false")) }
            case "install":
                if let text = entry.value.stringValue, let value = UpdateInstall(rawValue: text) { config.install = value } else { issues.append(ConfigIssue(line: entry.line, message: "install must be \"ask\" or \"automatic\"")) }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [updates]"))
            }
        }
        return (config, issues)
    }
}

enum UpdateInstall: String, CaseIterable, Equatable {
    /// Nothing is downloaded before the user chooses "Install and Relaunch"
    case ask
    /// Downloaded and verified in the background, installed when TilingBud quits
    case automatic
}
