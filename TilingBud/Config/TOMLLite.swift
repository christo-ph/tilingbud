// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TOMLLite.swift
//  TilingBud
//
//  A small parser for the subset of TOML the configuration uses: comments, [tables],
//  [[arrays of tables]] and key = value with strings, integers, floats, booleans, arrays and inline tables.
//  Anything else is reported with its line number instead of being misread. The parser never
//  stops at the first error: valid lines are kept so one typo does not discard the file.
//

import Foundation

nonisolated enum TOMLValue: Hashable {
    case string(String)
    case integer(Int)
    case double(Double)
    case bool(Bool)
    case array([TOMLValue])
    /// An inline table (`{ run = "~/bin/x.sh", pass = true }`)
    case table([String: TOMLValue])

    var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    var intValue: Int? { if case .integer(let value) = self { return value }; return nil }
    var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }

    /// Numbers of either kind as Double.
    var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }

    var arrayValue: [TOMLValue]? { if case .array(let value) = self { return value }; return nil }
    var tableValue: [String: TOMLValue]? { if case .table(let value) = self { return value }; return nil }

    /// All elements as strings, nil if any element is not a string.
    var stringArray: [String]? {
        guard let items = arrayValue else { return nil }
        let strings = items.compactMap(\.stringValue)
        return strings.count == items.count ? strings : nil
    }
}

nonisolated struct TOMLEntry: Equatable {
    let key: String
    let value: TOMLValue
    let line: Int
}

/// A `[table]` or one element of a `[[array of tables]]`. The entries before the first header
/// belong to the table named "".
nonisolated struct TOMLTable: Equatable {
    let name: String
    let isArrayElement: Bool
    let line: Int
    var entries: [TOMLEntry] = []

    func entry(_ key: String) -> TOMLEntry? { entries.first { $0.key == key } }
    func value(_ key: String) -> TOMLValue? { entry(key)?.value }
}

/// A problem in the configuration file. The text is localized for Settings; keys and values in it stay as written.
/// Command replies and the log take the English text.
nonisolated struct ConfigIssue: Equatable {
    let line: Int?
    let text: LocalizedStringResource

    init(line: Int?, message: LocalizedStringResource) {
        self.line = line
        self.text = message
    }

    /// In English
    var message: String { text.english }
    var description: String { line.map { "line \($0): \(message)" } ?? message }
    /// In the app's language, for Settings
    var localizedDescription: String {
        let message = String(localized: text)
        return line.map { String(localized: "line \($0): \(message)") } ?? message
    }

    static func == (lhs: ConfigIssue, rhs: ConfigIssue) -> Bool {
        lhs.line == rhs.line && lhs.message == rhs.message
    }
}

extension LocalizedStringResource {
    /// A text that is shown as it is in every language (an error text of macOS, a name)
    nonisolated static func verbatim(_ text: String) -> LocalizedStringResource { "\(text)" }

    /// The text in English, whatever language the app runs in: command replies and the log stay English
    nonisolated var english: String {
        var resource = self
        resource.locale = Locale(identifier: "en")
        return String(localized: resource)
    }
}

nonisolated struct TOMLDocument: Equatable {
    var tables: [TOMLTable] = []
    var issues: [ConfigIssue] = []

    /// The single table with this name (not an array element).
    func table(_ name: String) -> TOMLTable? { tables.first { $0.name == name && !$0.isArrayElement } }

    /// All elements of an array of tables, in file order.
    func arrayTables(_ name: String) -> [TOMLTable] { tables.filter { $0.name == name && $0.isArrayElement } }
}

nonisolated enum TOMLLite {

    static func parse(_ text: String) -> TOMLDocument {
        var document = TOMLDocument()
        document.tables.append(TOMLTable(name: "", isArrayElement: false, line: 0))
        var current = 0
        var seenTables = Set<String>()

        let lines = text.components(separatedBy: .newlines)
        var index = 0
        while index < lines.count {
            let lineNumber = index + 1
            var line = stripComment(lines[index]).trimmingCharacters(in: .whitespaces)
            index += 1
            if line.isEmpty { continue }

            // Table headers
            if line.hasPrefix("[[") {
                guard line.hasSuffix("]]"), line.count > 4 else {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "malformed table header \(line)"))
                    continue
                }
                let name = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                guard isValidTableName(name) else {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "invalid table name \"\(name)\""))
                    current = -1
                    continue
                }
                document.tables.append(TOMLTable(name: name, isArrayElement: true, line: lineNumber))
                current = document.tables.count - 1
                continue
            }
            if line.hasPrefix("[") {
                guard line.hasSuffix("]"), line.count > 2 else {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "malformed table header \(line)"))
                    continue
                }
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                guard isValidTableName(name) else {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "invalid table name \"\(name)\""))
                    current = -1
                    continue
                }
                if !seenTables.insert(name).inserted {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "table [\(name)] is defined twice"))
                    current = -1
                    continue
                }
                document.tables.append(TOMLTable(name: name, isArrayElement: false, line: lineNumber))
                current = document.tables.count - 1
                continue
            }

            // key = value; an array may continue over several lines
            guard let equals = firstEqualsOutsideQuotes(in: line) else {
                document.issues.append(ConfigIssue(line: lineNumber, message: "expected key = value, found \"\(line)\""))
                continue
            }
            let rawKey = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            var rawValue = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            while rawValue.hasPrefix("["), bracketDepth(rawValue) > 0, index < lines.count {
                rawValue += " " + stripComment(lines[index]).trimmingCharacters(in: .whitespaces)
                index += 1
            }

            guard let key = parseKey(rawKey) else {
                document.issues.append(ConfigIssue(line: lineNumber, message: "invalid key \"\(rawKey)\""))
                continue
            }
            switch parseValue(rawValue) {
            case .success(let value):
                guard current >= 0 else { continue }   // the header of this section was invalid: skip its content
                if document.tables[current].entry(key) != nil {
                    document.issues.append(ConfigIssue(line: lineNumber, message: "\(key) is set twice"))
                } else {
                    document.tables[current].entries.append(TOMLEntry(key: key, value: value, line: lineNumber))
                }
            case .failure(let error):
                document.issues.append(ConfigIssue(line: lineNumber, message: "\(error.message) for \(key)"))
            }
            line = ""
        }
        return document
    }

    // MARK: - Pieces

    private struct ValueError: Error { let message: LocalizedStringResource }

    private static func isValidTableName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || "_-.".contains($0) }
    }

    /// Text without a trailing comment; a # inside a string does not start one.
    static func stripComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        for (offset, character) in line.enumerated() {
            if let open = quote {
                if escaped { escaped = false } else if character == "\\" && open == "\"" { escaped = true } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" {
                return String(line.prefix(offset))
            }
        }
        return line
    }

    private static func firstEqualsOutsideQuotes(in line: String) -> String.Index? {
        var quote: Character?
        for index in line.indices {
            let character = line[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "=" {
                return index
            }
        }
        return nil
    }

    private static func bracketDepth(_ text: String) -> Int {
        var depth = 0
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
            }
        }
        return depth
    }

    /// A bare or quoted key, or a dotted key of such parts (`when.builtin`, `space."My Space".layout`), which is kept as
    /// one key with the parts joined by dots; the tables that allow dotted keys split them again.
    private static func parseKey(_ raw: String) -> String? {
        var parts: [String] = []
        var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
        while !rest.isEmpty {
            let part: String
            if let quote = rest.first, quote == "\"" || quote == "'" {
                guard let close = rest.dropFirst().firstIndex(of: quote) else { return nil }
                let quoted = String(rest[rest.startIndex...close])
                if quote == "'" {
                    part = String(quoted.dropFirst().dropLast())
                } else if case .success(.string(let value)) = parseValue(quoted) {
                    part = value
                } else {
                    return nil
                }
                rest = rest[rest.index(after: close)...]
            } else {
                let end = rest.firstIndex(of: ".") ?? rest.endIndex
                part = String(rest[..<end]).trimmingCharacters(in: .whitespaces)
                guard !part.isEmpty, part.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) else { return nil }
                rest = rest[end...]
            }
            parts.append(part)
            rest = rest.drop { $0 == " " }
            guard !rest.isEmpty else { break }
            guard rest.first == "." else { return nil }
            rest = rest.dropFirst().drop { $0 == " " }
            if rest.isEmpty { return nil }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ".")
    }

    private static func parseValue(_ raw: String) -> Result<TOMLValue, ValueError> {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .failure(ValueError(message: "missing value")) }

        if text.hasPrefix("\"") { return parseBasicString(text) }
        if text.hasPrefix("'") {
            guard text.count >= 2, text.hasSuffix("'") else { return .failure(ValueError(message: "unterminated string")) }
            return .success(.string(String(text.dropFirst().dropLast())))
        }
        if text.hasPrefix("[") { return parseArray(text) }
        if text.hasPrefix("{") { return parseInlineTable(text) }
        if text == "true" { return .success(.bool(true)) }
        if text == "false" { return .success(.bool(false)) }

        let number = text.replacingOccurrences(of: "_", with: "")
        if let integer = Int(number) { return .success(.integer(integer)) }
        if let double = Double(number), number.contains(where: { $0.isNumber }) { return .success(.double(double)) }
        return .failure(ValueError(message: "unrecognized value \"\(text)\""))
    }

    private static func parseBasicString(_ text: String) -> Result<TOMLValue, ValueError> {
        var result = ""
        var iterator = text.dropFirst().makeIterator()
        var closed = false
        while let character = iterator.next() {
            if character == "\"" {
                closed = true
                if iterator.next() != nil { return .failure(ValueError(message: "unexpected text after the string")) }
                break
            }
            if character == "\\" {
                guard let escaped = iterator.next() else { return .failure(ValueError(message: "unterminated string")) }
                switch escaped {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                default: return .failure(ValueError(message: "unsupported escape \\\(escaped)"))
                }
            } else {
                result.append(character)
            }
        }
        return closed ? .success(.string(result)) : .failure(ValueError(message: "unterminated string"))
    }

    private static func parseArray(_ text: String) -> Result<TOMLValue, ValueError> {
        guard text.hasSuffix("]"), bracketDepth(text) == 0 else { return .failure(ValueError(message: "unterminated array")) }
        var items: [TOMLValue] = []
        for piece in topLevelPieces(of: String(text.dropFirst().dropLast())) {
            switch parseValue(piece) {
            case .success(let value): items.append(value)
            case .failure(let error): return .failure(error)
            }
        }
        return .success(.array(items))
    }

    /// `{ key = value, … }` on one line, as TOML allows it
    private static func parseInlineTable(_ text: String) -> Result<TOMLValue, ValueError> {
        guard text.hasSuffix("}") else { return .failure(ValueError(message: "unterminated inline table")) }
        var table: [String: TOMLValue] = [:]
        for piece in topLevelPieces(of: String(text.dropFirst().dropLast())) {
            guard let equals = firstEqualsOutsideQuotes(in: piece),
                  let key = parseKey(String(piece[..<equals])) else {
                return .failure(ValueError(message: "expected key = value in the inline table, found \"\(piece)\""))
            }
            guard table[key] == nil else { return .failure(ValueError(message: "\(key) is set twice in the inline table")) }
            switch parseValue(String(piece[piece.index(after: equals)...])) {
            case .success(let value): table[key] = value
            case .failure(let error): return .failure(error)
            }
        }
        return .success(.table(table))
    }

    /// The comma separated pieces of an array's or inline table's inside, trimmed; commas inside strings, nested arrays
    /// and inline tables do not separate
    private static func topLevelPieces(of inner: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var quote: Character?
        var depth = 0
        for character in inner {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" || character == "{" {
                depth += 1
            } else if character == "]" || character == "}" {
                depth -= 1
            } else if character == "," && depth == 0 {
                pieces.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(character)
        }
        pieces.append(current.trimmingCharacters(in: .whitespaces))
        return pieces.filter { !$0.isEmpty }
    }
}
