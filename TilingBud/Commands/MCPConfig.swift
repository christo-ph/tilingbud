// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MCPConfig.swift
//  TilingBud
//
//  The `[mcp]` table: whether AI apps may control TilingBud through `tilingbud mcp`.
//

import Foundation

struct MCPConfig: Equatable {
    /// AI apps may run commands; read at every request, so a change applies to the next one
    var enabled = false

    static let keys: Set<String> = ["enabled"]

    /// Reads the `[mcp]` table; problems are reported with their line and leave the default.
    static func parse(_ table: TOMLTable?) -> (config: MCPConfig, issues: [ConfigIssue]) {
        var config = MCPConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }
        for entry in table.entries {
            switch entry.key {
            case "enabled":
                if let value = entry.value.boolValue { config.enabled = value } else { issues.append(ConfigIssue(line: entry.line, message: "enabled must be true or false")) }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [mcp]"))
            }
        }
        return (config, issues)
    }
}
