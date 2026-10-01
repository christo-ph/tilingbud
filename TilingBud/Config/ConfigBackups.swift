// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConfigBackups.swift
//  TilingBud
//
//  Copies of the configuration file, saved before TilingBud replaces it as a whole (restoring the defaults or a
//  backup), and what restoring the defaults would discard.
//

import Foundation

/// The copies in `backups/` next to the file, named by time and occasion (`config-2026-10-01-101500-defaults.toml`);
/// the newest `kept` stay.
nonisolated struct ConfigBackups {
    let directory: URL
    var kept = 20

    /// Why a copy was saved
    enum Occasion: String, CaseIterable {
        /// Before the defaults replaced the file
        case defaults
        /// Before a backup replaced the file
        case restore
    }

    struct Backup: Identifiable, Equatable {
        let url: URL
        let date: Date
        let occasion: Occasion?
        var id: URL { url }
    }

    private static let format: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    /// Saves the text and removes the oldest copies beyond `kept`
    @discardableResult
    func save(_ text: String, occasion: Occasion, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.format.string(from: now)
        var url = directory.appendingPathComponent("config-\(stamp)-\(occasion.rawValue).toml")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("config-\(stamp)-\(occasion.rawValue)-\(number).toml")
            number += 1
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
        for old in list().dropFirst(kept) { try? FileManager.default.removeItem(at: old.url) }
        return url
    }

    /// The copies, newest first
    func list() -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url -> Backup? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "toml", name.hasPrefix("config-") else { return nil }
            let parts = name.dropFirst("config-".count).split(separator: "-").map(String.init)
            guard parts.count >= 4, let date = Self.format.date(from: parts[0...3].joined(separator: "-")) else { return nil }
            return Backup(url: url, date: date, occasion: parts.count > 4 ? Occasion(rawValue: parts[4]) : nil)
        }
        .sorted { $0.date == $1.date ? $0.url.lastPathComponent > $1.url.lastPathComponent : $0.date > $1.date }
    }
}

/// What the defaults would discard of a file: every option set to another value than the default, and every entry of
/// the array tables (rules, spaces, display profiles) the default file does not have.
struct ConfigDifferences: Equatable {
    /// `table.key = value`, in the order of the file
    var options: [String] = []
    /// Entries of `[[name]]` tables by name, each as its entries in one line
    var entries: [String: [String]] = [:]

    var isEmpty: Bool { options.isEmpty && entries.values.allSatisfy(\.isEmpty) }

    static func between(_ text: String, defaults defaultText: String) -> ConfigDifferences {
        let current = TOMLLite.parse(text)
        let defaults = TOMLLite.parse(defaultText)
        let defaultConfig = AppConfig.from(defaults).config
        var result = ConfigDifferences()

        for table in current.tables where !table.isArrayElement {
            for entry in table.entries {
                let qualified = table.name.isEmpty ? entry.key : "\(table.name).\(entry.key)"
                if defaults.table(table.name)?.value(entry.key) == entry.value { continue }
                // Written out but the same as the default: nothing is lost
                var alone = defaults
                if let index = alone.tables.firstIndex(where: { $0.name == table.name && !$0.isArrayElement }) {
                    alone.tables[index].entries.append(entry)
                } else {
                    alone.tables.append(TOMLTable(name: table.name, isArrayElement: false, line: 0, entries: [entry]))
                }
                if defaults.table(table.name)?.value(entry.key) == nil, AppConfig.from(alone).config == defaultConfig { continue }
                result.options.append("\(qualified) = \(ConfigWriter.serialize(entry.value))")
            }
        }

        let defaultElements = Set(defaults.tables.filter(\.isArrayElement).map { "\($0.name)|\(line(of: $0))" })
        for table in current.tables where table.isArrayElement && !defaultElements.contains("\(table.name)|\(line(of: table))") {
            result.entries[table.name, default: []].append(line(of: table))
        }
        return result
    }

    /// The entries of a table in one line, e.g. `app = "Slack", space = 3`
    private static func line(of table: TOMLTable) -> String {
        table.entries.map { "\($0.key) = \(ConfigWriter.serialize($0.value))" }.joined(separator: ", ")
    }
}
