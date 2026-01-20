// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConfigWriter.swift
//  TilingBud
//
//  Changes single values in the configuration text and leaves everything else as the user
//  wrote it: comments, blank lines, order and formatting of the other entries.
//

import Foundation

nonisolated enum ConfigWriter {

    /// The TOML text for a value.
    static func serialize(_ value: TOMLValue) -> String {
        switch value {
        case .string(let text):
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\t", with: "\\t")
            return "\"\(escaped)\""
        case .integer(let number): return String(number)
        case .double(let number):
            return number == number.rounded() && abs(number) < 1e9 ? String(Int(number)) : String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .array(let items): return "[" + items.map(serialize).joined(separator: ", ") + "]"
        case .table(let entries):
            return "{ " + entries.sorted { $0.key < $1.key }.map { "\(keyText($0.key)) = \(serialize($0.value))" }.joined(separator: ", ") + " }"
        }
    }

    /// Returns the text with `key` in `table` set to `value`. An existing entry keeps its
    /// position and trailing comment; a missing entry is added to the end of its table; a
    /// missing table is appended. The root table is the part before the first header.
    static func setting(_ key: String, to value: TOMLValue, inTable table: String, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let entryText = "\(keyText(key)) = \(serialize(value))"

        let region = tableRegion(named: table, in: lines)
        guard let region else {
            // The table does not exist: append it
            while lines.last == "" { lines.removeLast() }
            lines.append("")
            lines.append("[\(table)]")
            lines.append(entryText)
            lines.append("")
            return lines.joined(separator: "\n")
        }

        // Replace an existing entry, keeping its comment
        for index in region {
            guard let parsed = parseEntryLine(lines[index]), parsed.key == key else { continue }
            let comment = trailingComment(of: lines[index])
            lines[index] = entryText + comment
            return lines.joined(separator: "\n")
        }

        // Insert after the last entry of the table; a table without entries gets it right after
        // its header, the root right after its last non-blank line (below a leading comment)
        let insertAfter: Int
        if let lastEntry = region.last(where: { parseEntryLine(lines[$0]) != nil }) {
            insertAfter = lastEntry
        } else if table.isEmpty {
            insertAfter = region.last(where: { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }) ?? -1
        } else {
            insertAfter = region.lowerBound - 1
        }
        lines.insert(entryText, at: insertAfter + 1)
        return lines.joined(separator: "\n")
    }

    /// Returns the text without the entry `key` in `table` (unchanged if there is none).
    static func removing(_ key: String, inTable table: String, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let region = tableRegion(named: table, in: lines),
              let index = region.first(where: { parseEntryLine(lines[$0])?.key == key }) else {
            return text
        }
        lines.remove(at: index)
        return lines.joined(separator: "\n")
    }

    /// Appends a new `[[name]]` table with the given entries at the end of the text.
    static func appendingArrayTable(_ name: String, entries: [(key: String, value: TOMLValue)], to text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        lines.append("")
        lines.append("[[\(name)]]")
        for entry in entries { lines.append("\(keyText(entry.key)) = \(serialize(entry.value))") }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Replaces the entries of the `[[name]]` table whose header is on `line` (1-based), keeping its place in the
    /// file and the comment on its header. Unchanged if there is no such header.
    static func replacingArrayTable(_ name: String, atLine line: Int, entries: [(key: String, value: TOMLValue)], in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let table = arrayTable(name, atLine: line, in: lines) else { return text }
        let body = entries.map { "\(keyText($0.key)) = \(serialize($0.value))" }
        lines.replaceSubrange((table.header + 1)..<(table.lastContent + 1), with: body)
        return lines.joined(separator: "\n")
    }

    /// Returns the text with `key` set to `value` in the `[[name]]` table whose header is on `line` (1-based),
    /// keeping its other entries and comments. Unchanged if there is no such header.
    static func setting(_ key: String, to value: TOMLValue, inArrayTable name: String, atLine line: Int, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let table = arrayTable(name, atLine: line, in: lines) else { return text }
        let entryText = "\(keyText(key)) = \(serialize(value))"
        let body = (table.header + 1)...max(table.header + 1, table.lastContent)
        if let index = body.first(where: { lines.indices.contains($0) && parseEntryLine(lines[$0])?.key == key }) {
            lines[index] = entryText + trailingComment(of: lines[index])
        } else {
            lines.insert(entryText, at: table.header + 1)
        }
        return lines.joined(separator: "\n")
    }

    /// Returns the text without `key` in the `[[name]]` table whose header is on `line` (1-based). Unchanged if there
    /// is no such header or key.
    static func removing(_ key: String, inArrayTable name: String, atLine line: Int, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let table = arrayTable(name, atLine: line, in: lines),
              let index = ((table.header + 1)...max(table.header + 1, table.lastContent))
                .first(where: { lines.indices.contains($0) && parseEntryLine(lines[$0])?.key == key }) else { return text }
        lines.remove(at: index)
        return lines.joined(separator: "\n")
    }

    /// Removes the `[[name]]` table whose header is on `line` (1-based), with its entries and the
    /// blank line that separated it from the next section. Unchanged if there is no such header.
    static func removingArrayTable(_ name: String, atLine line: Int, from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let table = arrayTable(name, atLine: line, in: lines) else { return text }
        let start = table.header
        lines.removeSubrange(start...table.lastContent)
        // Do not leave two blank lines behind
        if start < lines.count, lines[start].trimmingCharacters(in: .whitespaces).isEmpty,
           start == 0 || lines[start - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            lines.remove(at: start)
        }
        return lines.joined(separator: "\n")
    }

    /// Returns the text with `key` set to `value` in the `[[name]]` table whose `idKey` entry is `id`. A missing
    /// table is appended with the id first. `headerComment` (e.g. the space's current position) replaces the
    /// comment on the table's header line.
    static func setting(_ key: String, to value: TOMLValue, inArrayTable name: String, where idKey: String, is id: String,
                        headerComment: String? = nil, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let entryText = "\(keyText(key)) = \(serialize(value))"
        guard let region = arrayTableRegion(name, where: idKey, is: id, in: lines) else {
            var entries: [(key: String, value: TOMLValue)] = [(idKey, .string(id))]
            if key != idKey { entries.append((key, value)) }
            var appended = appendingArrayTable(name, entries: entries, to: text).components(separatedBy: "\n")
            if let headerComment, let header = appended.lastIndex(of: "[[\(name)]]") {
                appended[header] += "  # \(headerComment)"
            }
            return appended.joined(separator: "\n")
        }
        if let headerComment { lines[region.lowerBound - 1] = "[[\(name)]]  # \(headerComment)" }
        if let index = region.first(where: { parseEntryLine(lines[$0])?.key == key }) {
            lines[index] = entryText + trailingComment(of: lines[index])
        } else {
            let last = region.last(where: { parseEntryLine(lines[$0]) != nil }) ?? region.lowerBound - 1
            lines.insert(entryText, at: last + 1)
        }
        return lines.joined(separator: "\n")
    }

    /// Returns the text without `key` in the `[[name]]` table whose `idKey` entry is `id`; the whole table goes
    /// when only its id would be left.
    static func removing(_ key: String, inArrayTable name: String, where idKey: String, is id: String, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let region = arrayTableRegion(name, where: idKey, is: id, in: lines) else { return text }
        let entries = region.filter { parseEntryLine(lines[$0]) != nil }
        if entries.allSatisfy({ [key, idKey].contains(parseEntryLine(lines[$0])?.key) }) {
            return removingArrayTable(name, atLine: region.lowerBound, from: text)
        }
        guard let index = entries.first(where: { parseEntryLine(lines[$0])?.key == key }) else { return text }
        lines.remove(at: index)
        return lines.joined(separator: "\n")
    }

    /// Returns the text without the `[[name]]` table whose `idKey` entry is `id`.
    static func removingArrayTable(_ name: String, where idKey: String, is id: String, from text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let region = arrayTableRegion(name, where: idKey, is: id, in: lines) else { return text }
        return removingArrayTable(name, atLine: region.lowerBound, from: text)
    }

    /// Returns the text without the `[name]` table when it has no entries left. Its comments go with it, except a
    /// comment block directly above the next header, which belongs to that section.
    static func removingTableIfEmpty(_ name: String, of text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let region = tableRegion(named: name, in: lines),
              !region.contains(where: { parseEntryLine(lines[$0]) != nil }) else { return text }
        var end = region.upperBound
        if end < lines.count {
            while end > region.lowerBound, lines[end - 1].trimmingCharacters(in: .whitespaces).hasPrefix("#") { end -= 1 }
        }
        let header = region.lowerBound - 1
        lines.removeSubrange(header..<end)
        // Do not leave two blank lines behind
        while header > 0, header < lines.count, lines[header].trimmingCharacters(in: .whitespaces).isEmpty,
              lines[header - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            lines.remove(at: header)
        }
        return lines.joined(separator: "\n")
    }

    /// The key on a line (1-based) with its table, as `table.key` (the root without a prefix, a `[[space]]` entry's
    /// keys as `space.key`); the table name alone for a header line.
    static func qualifiedKey(atLine line: Int, of text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line - 1) else { return "" }
        var table = ""
        for index in stride(from: line - 1, through: 0, by: -1) {
            let trimmed = TOMLLite.stripComment(lines[index]).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[") else { continue }
            table = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            if index == line - 1 { return table }
            break
        }
        // The key is read before the "=", so a line with a wrong value still names its key
        let code = TOMLLite.stripComment(lines[line - 1])
        guard let equals = code.firstIndex(of: "=") else { return table }
        let key = code[..<equals].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !key.isEmpty else { return table }
        return table.isEmpty ? key : "\(table).\(key)"
    }

    // MARK: - Helpers

    /// Entry lines of the `[[name]]` table whose `idKey` entry is `id` (the header is the line before).
    private static func arrayTableRegion(_ name: String, where idKey: String, is id: String, in lines: [String]) -> Range<Int>? {
        for (index, line) in lines.enumerated()
        where TOMLLite.stripComment(line).trimmingCharacters(in: .whitespaces) == "[[\(name)]]" {
            let end = lines[(index + 1)...].firstIndex {
                TOMLLite.stripComment($0).trimmingCharacters(in: .whitespaces).hasPrefix("[")
            } ?? lines.count
            let region = (index + 1)..<end
            if region.contains(where: { parseEntryLine(lines[$0]).map { $0.key == idKey && $0.value == .string(id) } ?? false }) {
                return region
            }
        }
        return nil
    }

    /// The index of the header line of the `[[name]]` table on `line` (1-based) and of its last entry line. The table
    /// ends after its last entry; blank lines and comments after it belong to what follows.
    private static func arrayTable(_ name: String, atLine line: Int, in lines: [String]) -> (header: Int, lastContent: Int)? {
        let header = line - 1
        guard lines.indices.contains(header),
              TOMLLite.stripComment(lines[header]).trimmingCharacters(in: .whitespaces) == "[[\(name)]]" else { return nil }
        var lastContent = header
        var index = header + 1
        while index < lines.count {
            let trimmed = TOMLLite.stripComment(lines[index]).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { break }
            if !trimmed.isEmpty { lastContent = index }
            index += 1
        }
        return (header, lastContent)
    }

    /// A key as written: bare where it can be, a dotted key (`when.kind`, `space."My Space".layout`) where every part
    /// between dots is not empty, else quoted as a whole. All three read back as the same key.
    private static func keyText(_ key: String) -> String {
        func isBare(_ part: Substring) -> Bool { !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || "_-".contains($0) } }
        if isBare(Substring(key)) { return key }
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty }) else { return serialize(.string(key)) }
        return parts.map { isBare($0) ? String($0) : serialize(.string(String($0))) }.joined(separator: ".")
    }

    /// Line indices belonging to a table: for a named table the lines after its header up to the
    /// next header; for the root the lines before the first header.
    private static func tableRegion(named name: String, in lines: [String]) -> Range<Int>? {
        func header(_ line: String) -> (name: String, isArray: Bool)? {
            let trimmed = TOMLLite.stripComment(line).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[["), trimmed.hasSuffix("]]"), trimmed.count > 4 {
                return (String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces), true)
            }
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 {
                return (String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces), false)
            }
            return nil
        }

        if name.isEmpty {
            let end = lines.firstIndex(where: { header($0) != nil }) ?? lines.count
            return 0..<end
        }
        guard let start = lines.firstIndex(where: { header($0)?.name == name && header($0)?.isArray == false }) else { return nil }
        let end = lines[(start + 1)...].firstIndex(where: { header($0) != nil }) ?? lines.count
        return (start + 1)..<end
    }

    /// Returns the text with every reference to the space name `old` changed to `new`: rules (`space = "Old"`),
    /// shortcut commands (`space --focus Old`) and display profile keys (`space.Old.layout`). `config` is the parsed
    /// `text`; each reference is changed on its own line, so the other lines keep their numbers.
    static func renamingSpaceReferences(from old: String, to new: String, config: AppConfig, of text: String) -> String {
        func isOld(_ target: SpaceTarget?) -> Bool {
            guard case .name(let name)? = target else { return false }
            return name.caseInsensitiveCompare(old) == .orderedSame
        }
        var updated = text
        for rule in config.rules where isOld(rule.space) {
            updated = setting("space", to: .string(new), inArrayTable: "rule", atLine: rule.line, of: updated)
        }
        for binding in config.shortcuts {
            let renamed: Command
            switch binding.command {
            case .focusSpace(let target, let display)? where isOld(target):
                renamed = .focusSpace(.name(new), display: display)
            case .moveWindow(let target, let follow, let wholeApp, let windowID, let display)? where isOld(target):
                renamed = .moveWindow(to: .name(new), follow: follow, wholeApp: wholeApp, windowID: windowID, display: display)
            default: continue
            }
            updated = setting(binding.key, to: .string(renamed.text), inTable: "shortcuts", of: updated)
        }
        var lines = updated.components(separatedBy: "\n")
        for entry in config.displayProfiles.flatMap(\.overrides)
        where entry.key.caseInsensitiveCompare("space.\(old).layout") == .orderedSame && lines.indices.contains(entry.line - 1) {
            lines[entry.line - 1] = "\(keyText("space.\(new).layout")) = \(serialize(entry.value))" + trailingComment(of: lines[entry.line - 1])
        }
        return lines.joined(separator: "\n")
    }

    private static func parseEntryLine(_ line: String) -> (key: String, value: TOMLValue)? {
        let document = TOMLLite.parse(line)
        guard document.issues.isEmpty, let entry = document.table("")?.entries.first else { return nil }
        return (entry.key, entry.value)
    }

    /// The comment at the end of a line including the spaces before it ("" if none).
    private static func trailingComment(of line: String) -> String {
        let code = TOMLLite.stripComment(line)
        guard code.count < line.count else { return "" }
        let trimmedCode = code.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let spacing = String(code.dropFirst(trimmedCode.count))
        return spacing + String(line.dropFirst(code.count))
    }
}
