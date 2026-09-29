// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayProfile.swift
//  TilingBud
//
//  Settings per display and per setup of displays: `[[display_profile]]` entries with a condition (`when.kind =
//  "sidecar"`, `when.displays = 1`) and values that replace those of the file for the displays they match
//  (`tiling.inner_gap = 2`, `space.Mail.layout = "stacked"`). The last matching profile wins per key.
//

import Foundation

/// What TilingBud knows about one connected display, read from macOS (`DisplayFacts.connected()`)
nonisolated struct DisplayFacts: Equatable {

    enum Kind: String, CaseIterable {
        case builtin
        case external
        /// An iPad used as display
        case sidecar
        /// Another AirPlay receiver used as display
        case airplay
    }

    var name: String
    var kind: Kind
    /// Identifies this one device
    var uuid: String
    /// Size of the area windows may use, in points (below the menu bar, beside the Dock)
    var usableSize: CGSize
    var pixelWidth: Int
    var scale: Double
    /// Diagonal in inches; nil when macOS reports no physical size
    var diagonal: Double?

    var isBuiltin: Bool { kind == .builtin }

    /// The aspect ratio (width to height) of the usable area, in the steps displays come in
    enum Shape: String, CaseIterable {
        /// At least 3: 32:9 (49" and 57" monitors)
        case superwide
        /// At least 2.1: 21:9 and 24:10 (34" and 38" monitors)
        case ultrawide
        /// At least 1.15: 16:9, 16:10, 3:2 and 4:3
        case landscape
        /// At least 0.87: 1:1 and 16:18 (LG DualUp)
        case square
        /// At least 0.45: a 16:9 or 16:10 display turned upright
        case portrait
        /// Below 0.45: an ultrawide turned upright
        case tall

        var title: String {
            switch self {
            case .superwide: String(localized: "super wide")
            case .ultrawide: String(localized: "ultra wide")
            case .landscape: String(localized: "landscape")
            case .square: String(localized: "square")
            case .portrait: String(localized: "portrait")
            case .tall: String(localized: "tall")
            }
        }
    }

    var shape: Shape {
        guard usableSize.height > 0 else { return .landscape }
        let ratio = usableSize.width / usableSize.height
        switch ratio {
        case 3...: return .superwide
        case 2.1...: return .ultrawide
        case 1.15...: return .landscape
        case 0.87...: return .square
        case 0.45...: return .portrait
        default: return .tall
        }
    }
}

extension Array where Element == DisplayFacts {
    /// A laptop whose main display (the first of the connected ones) is an external display: unplugging it makes macOS
    /// move the spaces kept for the main display, and it does not always bring them back
    var hasExternalMainDisplayBesideBuiltin: Bool {
        guard let main = first else { return false }
        return !main.isBuiltin && contains(where: \.isBuiltin)
    }
}

/// A condition on a display and the setup it is part of; every part given has to hold
nonisolated struct DisplayCondition: Equatable {

    /// How many displays are connected: exactly, at least, at most, more or fewer than
    enum Count: Equatable {
        case exactly(Int)
        case atLeast(Int)
        case atMost(Int)

        func holds(for count: Int) -> Bool {
            switch self {
            case .exactly(let number): return count == number
            case .atLeast(let number): return count >= number
            case .atMost(let number): return count <= number
            }
        }

        /// `2`, `">=2"`, `"<=1"`, `">1"`, `"<3"`
        static func parse(_ value: TOMLValue) -> Count? {
            if let number = value.intValue, number >= 0 { return .exactly(number) }
            guard let text = value.stringValue?.replacingOccurrences(of: " ", with: "") else { return nil }
            for (prefix, make) in [(">=", Count.atLeast), ("<=", Count.atMost)] {
                if text.hasPrefix(prefix), let number = Int(text.dropFirst(2)), number >= 0 { return make(number) }
            }
            if text.hasPrefix(">"), let number = Int(text.dropFirst()), number >= 0 { return .atLeast(number + 1) }
            if text.hasPrefix("<"), let number = Int(text.dropFirst()), number > 0 { return .atMost(number - 1) }
            return Int(text).flatMap { $0 >= 0 ? .exactly($0) : nil }
        }
    }

    var display: String?
    var kind: DisplayFacts.Kind?
    var builtin: Bool?
    var uuid: String?
    var shape: DisplayFacts.Shape?
    var minWidth: Double?
    var maxWidth: Double?
    var minPixels: Int?
    var maxPixels: Int?
    var scale: Double?
    var minDiagonal: Double?
    var maxDiagonal: Double?
    var displays: Count?
    var connected: [String] = []

    /// The parts, as written after `when.`
    static let parts = ["display", "kind", "builtin", "uuid", "shape", "min_width", "max_width", "min_pixels", "max_pixels",
                        "scale", "min_diagonal", "max_diagonal", "displays", "connected"]

    /// Whether the condition holds for `display` while the displays in `setup` are connected
    func holds(for display: DisplayFacts, in setup: [DisplayFacts]) -> Bool {
        if let name = self.display, name.caseInsensitiveCompare(display.name) != .orderedSame { return false }
        if let kind, kind != display.kind { return false }
        if let builtin, builtin != display.isBuiltin { return false }
        if let uuid, uuid.caseInsensitiveCompare(display.uuid) != .orderedSame { return false }
        if let shape, shape != display.shape { return false }
        if let minWidth, Double(display.usableSize.width) < minWidth { return false }
        if let maxWidth, Double(display.usableSize.width) > maxWidth { return false }
        if let minPixels, display.pixelWidth < minPixels { return false }
        if let maxPixels, display.pixelWidth > maxPixels { return false }
        if let scale, scale != display.scale { return false }
        if let minDiagonal, (display.diagonal ?? 0) < minDiagonal { return false }
        if let maxDiagonal, (display.diagonal ?? .infinity) > maxDiagonal { return false }
        if let displays, !displays.holds(for: setup.count) { return false }
        let names = setup.map { $0.name.lowercased() }
        return connected.allSatisfy { names.contains($0.lowercased()) }
    }

    /// Reads the `when.<part>` entries of a profile; problems name their line
    static func parse(_ entries: [TOMLEntry]) -> (condition: DisplayCondition, issues: [ConfigIssue]) {
        var condition = DisplayCondition()
        var issues: [ConfigIssue] = []
        for entry in entries {
            let part = String(entry.key.dropFirst("when.".count))
            func problem(_ expectation: LocalizedStringResource) { issues.append(ConfigIssue(line: entry.line, message: "when.\(part) must be \(expectation)")) }
            func number() -> Double? {
                guard let value = entry.value.doubleValue, value >= 0 else { problem("a number"); return nil }
                return value
            }
            func whole() -> Int? {
                guard let value = entry.value.intValue, value >= 0 else { problem("a whole number"); return nil }
                return value
            }
            switch part {
            case "display":
                if let name = entry.value.stringValue { condition.display = name } else { problem("a display name") }
            case "kind":
                if let kind = entry.value.stringValue.flatMap(DisplayFacts.Kind.init(rawValue:)) {
                    condition.kind = kind
                } else {
                    problem("one of \(DisplayFacts.Kind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                }
            case "builtin":
                if let value = entry.value.boolValue { condition.builtin = value } else { problem("true or false") }
            case "uuid":
                if let uuid = entry.value.stringValue { condition.uuid = uuid } else { problem("a display UUID") }
            case "shape":
                if let shape = entry.value.stringValue.flatMap(DisplayFacts.Shape.init(rawValue:)) {
                    condition.shape = shape
                } else {
                    problem("one of \(DisplayFacts.Shape.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                }
            case "min_width": condition.minWidth = number()
            case "max_width": condition.maxWidth = number()
            case "min_pixels": condition.minPixels = whole()
            case "max_pixels": condition.maxPixels = whole()
            case "scale": condition.scale = number()
            case "min_diagonal": condition.minDiagonal = number()
            case "max_diagonal": condition.maxDiagonal = number()
            case "displays":
                if let count = Count.parse(entry.value) { condition.displays = count } else { problem("a number or a range such as \">=2\"") }
            case "connected":
                if let names = entry.value.stringArray {
                    condition.connected = names
                } else if let name = entry.value.stringValue {
                    condition.connected = [name]
                } else {
                    problem("a display name or a list of them")
                }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown condition when.\(part); conditions: \(parts.joined(separator: ", "))"))
            }
        }
        return (condition, issues)
    }
}

/// One `[[display_profile]]` entry
struct DisplayProfile: Equatable {
    var name: String
    var line: Int
    var condition: DisplayCondition
    /// Values it replaces, keyed `table.key` as written (`tiling.inner_gap`), with their lines
    var overrides: [TOMLEntry]

    /// Tables whose keys a profile may replace
    static let overridableTables = ["tiling", "menu_bar", "borders", "control_bar"]

    /// Reads every `[[display_profile]]` of the file. Keys of other tables, rules and shortcuts are reported as not
    /// allowed; the rest of the profile applies.
    static func parseAll(_ document: TOMLDocument) -> (profiles: [DisplayProfile], issues: [ConfigIssue]) {
        var profiles: [DisplayProfile] = []
        var issues: [ConfigIssue] = []
        for (position, table) in document.arrayTables("display_profile").enumerated() {
            var profile = DisplayProfile(name: "profile \(position + 1)", line: table.line, condition: DisplayCondition(), overrides: [])
            var conditionEntries: [TOMLEntry] = []
            for entry in table.entries {
                if entry.key == "name" {
                    if let name = entry.value.stringValue, !name.isEmpty {
                        profile.name = name
                    } else {
                        issues.append(ConfigIssue(line: entry.line, message: "name of a display profile must be a text"))
                    }
                } else if entry.key.hasPrefix("when.") {
                    conditionEntries.append(entry)
                } else if isOverridable(entry.key) {
                    profile.overrides.append(entry)
                } else if globalKeys.contains(entry.key) {
                    issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) has one value for the whole Mac and is not allowed in a display profile"))
                } else {
                    issues.append(ConfigIssue(line: entry.line, message: "\(entry.key) is not allowed in a display profile; it can set keys of [tiling], [menu_bar], [borders] and [control_bar], space.<name>.layout and all_spaces.layout"))
                }
            }
            let parsed = DisplayCondition.parse(conditionEntries)
            profile.condition = parsed.condition
            issues += parsed.issues
            profiles.append(profile)
        }
        return (profiles, issues)
    }

    /// Keys of the overridable tables that have one value for the whole Mac: the menu bar item and following the
    /// pointer or the focus do not belong to one display
    static let globalKeys: Set<String> = ["menu_bar.show", "menu_bar.displays", "tiling.focus_follows_mouse", "tiling.mouse_follows_focus"]

    static func isOverridable(_ key: String) -> Bool {
        if key == "all_spaces.layout" { return true }
        if globalKeys.contains(key) { return false }
        if key.hasPrefix("space."), key.hasSuffix(".layout"), key.count > "space..layout".count { return true }
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, overridableTables.contains(parts[0]) else { return false }
        return AppConfig.schema[parts[0]]?.contains(parts[1]) == true
    }
}

/// The values that apply on one display: the file's, with the matching profiles applied in file order
enum ProfileResolver {

    /// The configuration for `display` while `setup` is connected, and the names of the profiles that apply.
    /// Values of a profile are checked like those of the file; a wrong one is reported by `AppConfig.from` for the
    /// file and ignored here.
    static func effective(_ document: TOMLDocument, profiles: [DisplayProfile], for display: DisplayFacts,
                          in setup: [DisplayFacts]) -> (config: AppConfig, applied: [String]) {
        let matching = profiles.filter { $0.condition.holds(for: display, in: setup) }
        var resolved = document
        var spaceLayouts: [String: LayoutMode] = [:]
        var allSpacesLayout: LayoutMode?
        for profile in matching {
            for entry in profile.overrides {
                if entry.key == "all_spaces.layout" {
                    allSpacesLayout = entry.value.stringValue.flatMap(LayoutMode.init(rawValue:)) ?? allSpacesLayout
                } else if entry.key.hasPrefix("space.") {
                    let space = String(entry.key.dropFirst("space.".count).dropLast(".layout".count))
                    if let mode = entry.value.stringValue.flatMap(LayoutMode.init(rawValue:)) { spaceLayouts[space] = mode }
                } else {
                    let parts = entry.key.split(separator: ".", maxSplits: 1).map(String.init)
                    resolved.set(parts[1], to: entry.value, line: entry.line, inTable: parts[0])
                }
            }
        }
        var config = AppConfig.from(resolved, resolvingProfiles: false).config
        config.displayProfiles = profiles
        config.profileSpaceLayouts = spaceLayouts
        config.profileAllSpacesLayout = allSpacesLayout
        return (config, matching.map(\.name))
    }

    /// Problems of the profiles' values, found by applying each profile on its own to the file
    static func issues(_ document: TOMLDocument, profiles: [DisplayProfile]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        for profile in profiles {
            var applied = document
            for entry in profile.overrides {
                if entry.key.hasSuffix(".layout"), entry.key.hasPrefix("space.") || entry.key.hasPrefix("all_spaces.") {
                    if entry.value.stringValue.flatMap(LayoutMode.init(rawValue:)) == nil {
                        issues.append(ConfigIssue(line: entry.line, message: AppConfig.layoutModeMessage))
                    }
                    continue
                }
                let parts = entry.key.split(separator: ".", maxSplits: 1).map(String.init)
                applied.set(parts[1], to: entry.value, line: entry.line, inTable: parts[0])
            }
            let lines = Set(profile.overrides.map(\.line))
            issues += AppConfig.from(applied, resolvingProfiles: false).issues.filter { $0.line.map(lines.contains) == true }
        }
        return issues
    }
}

extension TOMLDocument {
    /// Sets a key in a plain table, creating the table if the file has none
    nonisolated mutating func set(_ key: String, to value: TOMLValue, line: Int, inTable name: String) {
        let entry = TOMLEntry(key: key, value: value, line: line)
        if let index = tables.firstIndex(where: { $0.name == name && !$0.isArrayElement }) {
            if let existing = tables[index].entries.firstIndex(where: { $0.key == key }) {
                tables[index].entries[existing] = entry
            } else {
                tables[index].entries.append(entry)
            }
        } else {
            tables.append(TOMLTable(name: name, isArrayElement: false, line: line, entries: [entry]))
        }
    }
}
