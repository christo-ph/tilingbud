// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowRule.swift
//  TilingBud
//
//  A rule says what should happen to windows of an app (optionally narrowed by title): which
//  space they open on, whether they are tiled or left floating, whether they appear on all
//  spaces, whether they stay on top, whether they get a border, whether they are docked to an edge. Rules come from `[[rule]]` entries of the configuration.
//

import Foundation
import AppKit

/// What a rule matches against.
nonisolated struct RuleContext: Equatable {
    let app: String
    let bundleID: String?
    let title: String
    /// Whether the window is its app's main window; nil when that is not known
    var isMainWindow: Bool?
    /// The program the window's process runs (`/Applications/Mail.app/Contents/MacOS/Mail`), for an `app` given as
    /// a path; nil when it is not known
    var executablePath: String? = nil
    /// The window's Accessibility role and subrole (`AXWindow`, `AXDialog`); nil when they are not known
    var role: String? = nil
    var subrole: String? = nil
}

nonisolated struct WindowRule: Equatable {
    var app: String?
    var bundle: String?
    var titlePattern: String?
    /// True: only the app's main window, false: only its other windows
    var mainWindow: Bool?
    /// Accessibility role and subrole the window must have
    var role: String?
    var subrole: String?
    /// Apps (names or bundle identifiers) whose windows the rule leaves out
    var exceptApps: [String] = []
    /// Windows whose title matches this regular expression are left out
    var exceptTitle: String?

    /// A space number (on `display`) or a space name (`.index` or `.name`)
    var space: SpaceTarget?
    /// The display of a space number; nil is the main display
    var display: RuleDisplay?
    var floating: Bool?
    var allSpaces: Bool?
    var alwaysOnTop: Bool?
    /// False: the windows get no border
    var border: Bool?
    /// The edge the windows are docked to; implies floating
    var dock: ScreenEdge?
    /// The place of a saved layout the windows go into, on the space that keeps the layout (`slot = "mail.1"`)
    var slot: LayoutSlot?
    /// True: the app's windows that the window filter leaves out for their level or their window server tags are listed
    /// and arranged too; matched by app, bundle and title only
    var list: Bool?

    /// Line of the `[[rule]]` header in the file
    var line: Int

    static let matcherKeys: Set<String> = ["app", "bundle", "title", "main", "role", "subrole", "except_apps", "except_title"]
    static let actionKeys: Set<String> = ["space", "float", "all_spaces", "always_on_top", "border", "dock", "slot", "list"]
    /// Keys that only qualify an action (`display` belongs to `space`)
    static let modifierKeys: Set<String> = ["display"]

    /// Whether the rule applies to a window. All given matchers must match and no `except_` key may; the app name,
    /// bundle identifier, role and subrole compare case-insensitively, the titles as regular expressions. A rule with
    /// `main`, `role` or `subrole` does not match a window of which that is not known.
    func matches(_ context: RuleContext) -> Bool {
        if let mainWindow, context.isMainWindow != mainWindow { return false }
        if let app, !Self.app(app, matches: context) { return false }
        if let bundle, bundle.caseInsensitiveCompare(context.bundleID ?? "") != .orderedSame { return false }
        if let titlePattern, !Self.title(context.title, matches: titlePattern) { return false }
        if let role, role.caseInsensitiveCompare(context.role ?? "") != .orderedSame { return false }
        if let subrole, subrole.caseInsensitiveCompare(context.subrole ?? "") != .orderedSame { return false }
        if exceptApps.contains(where: { name in
            Self.app(name, matches: context) || name.caseInsensitiveCompare(context.bundleID ?? "") == .orderedSame
        }) { return false }
        if let exceptTitle, Self.title(context.title, matches: exceptTitle) { return false }
        return true
    }

    /// Whether one of `rules` with `list = true` lists a window by its app, bundle and title
    static func lists(_ rules: [WindowRule], pid: Int, app: String, title: String) -> Bool {
        let listing = rules.filter { $0.list == true }
        guard !listing.isEmpty else { return false }
        let running = NSRunningApplication(processIdentifier: pid_t(pid))
        let context = RuleContext(app: app, bundleID: running?.bundleIdentifier, title: title,
                                  executablePath: running?.executableURL?.path)
        return listing.contains { $0.matches(context) }
    }

    private static func title(_ title: String, matches pattern: String) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        return expression.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
    }

    /// An `app` starting with `/` or `~` is a program's path: the window's program, or an app bundle or folder it lies
    /// in (`~/bin/lulu`, `~/Applications/Foo.app`); a link is followed. Any other `app` is the app's name.
    static func app(_ app: String, matches context: RuleContext) -> Bool {
        guard isPath(app) else { return app.caseInsensitiveCompare(context.app) == .orderedSame }
        guard let executable = context.executablePath else { return false }
        let program = URL(fileURLWithPath: (app as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        let running = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        return running == program || running.hasPrefix(program + "/")
    }

    /// Whether an `app` value is a program's path rather than an app's name
    static func isPath(_ app: String) -> Bool {
        app.hasPrefix("/") || app.hasPrefix("~")
    }

    /// Short text for logs and Settings, e.g. `app "Slack" → space 3, all spaces`.
    var summary: String {
        var matcher: [String] = []
        if let app { matcher.append("app \"\(app)\"") }
        if let bundle { matcher.append("bundle \(bundle)") }
        if let titlePattern { matcher.append("title /\(titlePattern)/") }
        if let mainWindow { matcher.append(mainWindow ? "main window" : "other windows") }
        if let role { matcher.append("role \(role)") }
        if let subrole { matcher.append("subrole \(subrole)") }
        if !exceptApps.isEmpty { matcher.append("not \(exceptApps.joined(separator: ", "))") }
        if let exceptTitle { matcher.append("not title /\(exceptTitle)/") }
        var actions: [String] = []
        if let space { actions.append("space \(space.text)" + (display.map { " on display \($0.text)" } ?? "")) }
        if let dock { actions.append("docked \(dock.rawValue)") }
        if let floating, dock == nil || !floating { actions.append(floating ? "floating" : "tiled") }
        if let allSpaces { actions.append(allSpaces ? "all spaces" : "one space") }
        if let alwaysOnTop { actions.append(alwaysOnTop ? "always on top" : "not on top") }
        if let border { actions.append(border ? "border" : "no border") }
        return matcher.joined(separator: ", ") + " → " + actions.joined(separator: ", ")
    }
}

/// The display a rule's space is on: its number from the left (`display` of `query --spaces`) or its name
nonisolated enum RuleDisplay: Equatable {
    case number(Int)
    case name(String)

    var text: String {
        switch self {
        case .number(let number): return "\(number)"
        case .name(let name): return "\"\(name)\""
        }
    }
}

/// The combined effect of all rules that match a window; later rules override earlier ones per property.
nonisolated struct RuleOutcome: Equatable {
    var space: SpaceTarget?
    var display: RuleDisplay?
    var floating: Bool?
    var allSpaces: Bool?
    var alwaysOnTop: Bool?
    var border: Bool?
    var dock: ScreenEdge?
    var slot: LayoutSlot?
    var matchedLines: [Int] = []

    var isEmpty: Bool { matchedLines.isEmpty }

    static func combine(_ rules: [WindowRule], for context: RuleContext) -> RuleOutcome {
        var outcome = RuleOutcome()
        for rule in rules where rule.matches(context) {
            if let space = rule.space {
                outcome.space = space
                outcome.display = rule.display
            }
            if let floating = rule.floating {
                outcome.floating = floating
                // A tiled window is not docked
                if !floating { outcome.dock = nil }
            }
            if let dock = rule.dock {
                outcome.dock = dock
                outcome.floating = true
            }
            if let allSpaces = rule.allSpaces { outcome.allSpaces = allSpaces }
            if let alwaysOnTop = rule.alwaysOnTop { outcome.alwaysOnTop = alwaysOnTop }
            if let border = rule.border { outcome.border = border }
            if let slot = rule.slot { outcome.slot = slot }
            outcome.matchedLines.append(rule.line)
        }
        return outcome
    }
}

nonisolated enum WindowRuleParser {

    /// A rule given as `key=value` words (`rules --add app=Finder float=true`): `true`, `false` and whole numbers are
    /// read as such, `except_apps` as a comma separated list, everything else as text. Checked as a `[[rule]]` of the
    /// file is.
    /// - Returns: The rule and its entries in the order given, or the first problem
    static func rule(fromPairs pairs: [String]) -> Result<(rule: WindowRule, entries: [(key: String, value: TOMLValue)]), RuleWordsProblem> {
        var entries: [(key: String, value: TOMLValue)] = []
        for pair in pairs {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].range(of: "^[a-z_]+$", options: .regularExpression) != nil, !parts[1].isEmpty else {
                return .failure(RuleWordsProblem(message: "\"\(pair)\" is not an entry like app=Finder"))
            }
            let (key, text) = (parts[0], parts[1])
            let value: TOMLValue
            if key == "except_apps" {
                value = .array(text.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            } else if text == "true" || text == "false" {
                value = .bool(text == "true")
            } else if let number = Int(text) {
                value = .integer(number)
            } else {
                value = .string(text)
            }
            entries.append((key, value))
        }
        let text = "[[rule]]\n" + entries.map { "\($0.key) = \(ConfigWriter.serialize($0.value))" }.joined(separator: "\n")
        let parsed = parse(TOMLLite.parse(text))
        if let issue = parsed.issues.first { return .failure(RuleWordsProblem(message: issue.text)) }
        guard let rule = parsed.rules.first else { return .failure(RuleWordsProblem(message: "the entries make no rule")) }
        return .success((rule, entries))
    }

    /// Reads the `[[rule]]` entries. Invalid rules are reported with their line and left out.
    static func parse(_ document: TOMLDocument) -> (rules: [WindowRule], issues: [ConfigIssue]) {
        var rules: [WindowRule] = []
        var issues: [ConfigIssue] = []
        let known = WindowRule.matcherKeys.union(WindowRule.actionKeys).union(WindowRule.modifierKeys)

        for table in document.arrayTables("rule") {
            var rule = WindowRule(line: table.line)
            var valid = true

            func fail(_ line: Int, _ message: LocalizedStringResource) { issues.append(ConfigIssue(line: line, message: message)); valid = false }

            for entry in table.entries {
                switch entry.key {
                case "app": if let v = entry.value.stringValue, !v.isEmpty { rule.app = v } else { fail(entry.line, "app must be a non-empty text") }
                case "bundle": if let v = entry.value.stringValue, !v.isEmpty { rule.bundle = v } else { fail(entry.line, "bundle must be a non-empty text") }
                case "title":
                    if let pattern = entry.value.stringValue, !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil {
                        rule.titlePattern = pattern
                    } else {
                        fail(entry.line, "title must be a valid regular expression")
                    }
                case "main": if let v = entry.value.boolValue { rule.mainWindow = v } else { fail(entry.line, "main must be true or false") }
                case "role": if let v = entry.value.stringValue, !v.isEmpty { rule.role = v } else { fail(entry.line, "role must be a non-empty text such as \"AXWindow\"") }
                case "subrole": if let v = entry.value.stringValue, !v.isEmpty { rule.subrole = v } else { fail(entry.line, "subrole must be a non-empty text such as \"AXDialog\"") }
                case "except_apps":
                    if let names = entry.value.stringArray, !names.isEmpty, !names.contains(where: \.isEmpty) {
                        rule.exceptApps = names
                    } else {
                        fail(entry.line, "except_apps must be a list of app names or bundle identifiers, e.g. [\"Xcode\"]")
                    }
                case "except_title":
                    if let pattern = entry.value.stringValue, !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil {
                        rule.exceptTitle = pattern
                    } else {
                        fail(entry.line, "except_title must be a valid regular expression")
                    }
                case "space":
                    if let number = entry.value.intValue, number > 0 {
                        rule.space = .index(number)
                    } else if let name = entry.value.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                        rule.space = .name(name)
                    } else {
                        fail(entry.line, "space must be a positive number or a space name")
                    }
                case "display":
                    if let number = entry.value.intValue, number > 0 {
                        rule.display = .number(number)
                    } else if let name = entry.value.stringValue, !name.isEmpty {
                        rule.display = .name(name)
                    } else {
                        fail(entry.line, "display must be a display number or a display name")
                    }
                case "float": if let v = entry.value.boolValue { rule.floating = v } else { fail(entry.line, "float must be true or false") }
                case "all_spaces": if let v = entry.value.boolValue { rule.allSpaces = v } else { fail(entry.line, "all_spaces must be true or false") }
                case "always_on_top": if let v = entry.value.boolValue { rule.alwaysOnTop = v } else { fail(entry.line, "always_on_top must be true or false") }
                case "border": if let v = entry.value.boolValue { rule.border = v } else { fail(entry.line, "border must be true or false") }
                case "list": if let v = entry.value.boolValue { rule.list = v } else { fail(entry.line, "list must be true or false") }
                case "dock":
                    if let edge = entry.value.stringValue.flatMap(ScreenEdge.init(rawValue:)) {
                        rule.dock = edge
                    } else {
                        fail(entry.line, "dock must be \"left\", \"right\", \"top\" or \"bottom\"")
                    }
                case "slot":
                    if let slot = entry.value.stringValue.flatMap(LayoutSlot.init) {
                        rule.slot = slot
                    } else {
                        fail(entry.line, "slot must be \"<layout>.<place>\", the place by its number or its app, e.g. \"mail.1\"")
                    }
                default:
                    issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [[rule]]; known: \(known.sorted().joined(separator: ", "))"))
                    valid = false
                }
            }

            if valid, rule.app == nil, rule.bundle == nil, rule.titlePattern == nil, rule.role == nil, rule.subrole == nil {
                fail(table.line, "a rule needs app, bundle, title, role or subrole to say which windows it is for")
            }
            if valid, rule.display != nil, rule.space == nil {
                fail(table.line, "display only says where space is; the rule needs space as well")
            }
            if valid, rule.display != nil, case .name = rule.space {
                fail(table.line, "display only goes with a space number; a space name finds its space on any display")
            }
            if valid, rule.space == nil, rule.floating == nil, rule.allSpaces == nil, rule.alwaysOnTop == nil, rule.border == nil,
               rule.dock == nil, rule.slot == nil, rule.list == nil {
                fail(table.line, "a rule needs at least one of space, float, all_spaces, always_on_top, border, dock, slot, list")
            }
            if valid, rule.dock != nil, rule.floating == false {
                fail(table.line, "dock makes the window float; it cannot be combined with float = false")
            }
            if valid { rules.append(rule) }
        }
        return (rules, issues)
    }
}

/// A place of a saved layout: the layout's name and the place by its number in reading order (from 1) or by its app
nonisolated struct LayoutSlot: Equatable {
    enum Place: Equatable {
        case number(Int)
        case app(String)
    }

    let layout: String
    let place: Place

    /// `"mail.1"`, `"mail.Notes"`: the layout's name up to the first dot
    init?(_ text: String) {
        guard let dot = text.firstIndex(of: "."), dot != text.startIndex else { return nil }
        let place = String(text[text.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
        guard !place.isEmpty else { return nil }
        layout = String(text[..<dot])
        if let number = Int(place) {
            guard number > 0 else { return nil }
            self.place = .number(number)
        } else {
            self.place = .app(place)
        }
    }

    /// Whether some variant of the layout has the place
    func exists(in layout: SavedLayout) -> Bool {
        layout.variants.contains { variant in
            let places = variant.plan.orderedPlaces
            switch place {
            case .number(let number): return number <= places.count
            case .app(let app): return places.contains { $0.app.caseInsensitiveCompare(app) == .orderedSame }
            }
        }
    }
}

/// Why `key=value` words make no rule
nonisolated struct RuleWordsProblem: Error {
    let message: LocalizedStringResource
}

/// The values of the "new rule" form, turned into the entries written to the file.
struct RuleDraft: Equatable {
    enum FloatChoice: CaseIterable { case unchanged, floating, tiled }

    var app = ""
    /// Bundle identifier of a rule written in the file; kept when the rule is changed in Settings
    var bundle = ""
    var title = ""
    /// `main` of a rule written in the file; kept when the rule is changed in Settings
    var mainWindow: Bool?
    var role = ""
    var subrole = ""
    /// `except_apps`, comma separated
    var exceptApps = ""
    var exceptTitle = ""
    var moveToSpace = false
    var spaceNumber = 1
    /// A space name instead of the number; empty: the number is written
    var spaceName = ""
    /// Display of a rule written in the file; kept when the rule is changed in Settings
    var display: RuleDisplay?
    var floatChoice = FloatChoice.unchanged
    var allSpaces = false
    var alwaysOnTop = false
    var noBorder = false
    /// The edge the windows are docked to; nil: not docked
    var dock: ScreenEdge?

    init() {}

    /// A new rule for a window's app that does what TilingBud does with the window now
    init(window: Window, floating: Bool) {
        app = window.app
        floatChoice = floating ? .floating : .unchanged
        allSpaces = window.isSticky
    }

    /// The fields of an existing rule, to change it. Actions set to false in the file (`all_spaces = false`)
    /// come back as unset: Settings only writes the actions that are on.
    init(rule: WindowRule) {
        app = rule.app ?? ""
        bundle = rule.bundle ?? ""
        title = rule.titlePattern ?? ""
        mainWindow = rule.mainWindow
        role = rule.role ?? ""
        subrole = rule.subrole ?? ""
        exceptApps = rule.exceptApps.joined(separator: ", ")
        exceptTitle = rule.exceptTitle ?? ""
        switch rule.space {
        case .index(let number):
            moveToSpace = true
            spaceNumber = number
            display = rule.display
        case .name(let name):
            moveToSpace = true
            spaceName = name
        case .next, .prev, .recent, nil: break
        }
        floatChoice = rule.floating.map { $0 ? .floating : .tiled } ?? .unchanged
        allSpaces = rule.allSpaces == true
        alwaysOnTop = rule.alwaysOnTop == true
        noBorder = rule.border == false
        dock = rule.dock
        // `dock` floats the window by itself; `float = true` next to it is not written again
        if dock != nil, floatChoice == .floating { floatChoice = .unchanged }
    }

    /// The entries of the rule, or a message saying what is missing or wrong.
    func entries() -> Result<[(key: String, value: TOMLValue)], RuleDraftError> {
        var entries: [(key: String, value: TOMLValue)] = []
        let appName = app.trimmingCharacters(in: .whitespaces)
        let pattern = title.trimmingCharacters(in: .whitespaces)
        if !appName.isEmpty { entries.append(("app", .string(appName))) }
        let bundleID = bundle.trimmingCharacters(in: .whitespaces)
        if !bundleID.isEmpty { entries.append(("bundle", .string(bundleID))) }
        if !pattern.isEmpty {
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { return .failure(.invalidTitle) }
            entries.append(("title", .string(pattern)))
        }
        for (key, value) in [("role", role), ("subrole", subrole)] {
            let text = value.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { entries.append((key, .string(text))) }
        }
        guard !entries.isEmpty else { return .failure(.noMatcher) }
        if let mainWindow { entries.append(("main", .bool(mainWindow))) }
        let excepted = exceptApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !excepted.isEmpty { entries.append(("except_apps", .array(excepted.map(TOMLValue.string)))) }
        let exceptPattern = exceptTitle.trimmingCharacters(in: .whitespaces)
        if !exceptPattern.isEmpty {
            guard (try? NSRegularExpression(pattern: exceptPattern)) != nil else { return .failure(.invalidTitle) }
            entries.append(("except_title", .string(exceptPattern)))
        }

        let matcherCount = entries.count
        let name = spaceName.trimmingCharacters(in: .whitespaces)
        if moveToSpace, !name.isEmpty {
            entries.append(("space", .string(name)))
        } else if moveToSpace {
            entries.append(("space", .integer(spaceNumber)))
            switch display {
            case .number(let number): entries.append(("display", .integer(number)))
            case .name(let name): entries.append(("display", .string(name)))
            case nil: break
            }
        }
        switch floatChoice {
        case .unchanged: break
        case .floating: entries.append(("float", .bool(true)))
        case .tiled where dock == nil: entries.append(("float", .bool(false)))
        case .tiled: break
        }
        if let dock { entries.append(("dock", .string(dock.rawValue))) }
        if allSpaces { entries.append(("all_spaces", .bool(true))) }
        if alwaysOnTop { entries.append(("always_on_top", .bool(true))) }
        if noBorder { entries.append(("border", .bool(false))) }
        guard entries.count > matcherCount else { return .failure(.noAction) }
        return .success(entries)
    }
}

enum RuleDraftError: Error, Equatable {
    case noMatcher
    case invalidTitle
    case noAction

    var message: String {
        switch self {
        case .noMatcher: return String(localized: "Say which windows the rule is for: an app, a title, or both.")
        case .invalidTitle: return String(localized: "The window title is not a valid regular expression.")
        case .noAction: return String(localized: "Choose at least one thing the rule should do.")
        }
    }
}

/// A space the rule form offers: one that exists now, or a named `[[space]]` entry whose space is not there (a display
/// unplugged); `entries` are what the rule then writes (`AppConfig.ruleEntries(sendingTo:)`)
nonisolated struct RuleSpaceChoice {
    /// The space now; nil for a named entry whose space is not there
    let space: Space?
    /// The name written, or nil when the number is
    let name: String?
    let entries: [(key: String, value: TOMLValue)]

    var id: String { space.map { "space:\($0.id)" } ?? "name:\(name ?? "")" }

    /// The spaces in Mission Control's order (full-screen spaces left out), then the names of absent spaces
    static func choices(spaces: [Space], config: AppConfig) -> [RuleSpaceChoice] {
        let present = spaces.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index }.map { space in
            RuleSpaceChoice(space: space, name: config.uniqueName(of: space), entries: config.ruleEntries(sendingTo: space))
        }
        let presentNames = Set(present.compactMap { $0.name?.lowercased() })
        let absent = config.unusedSpaceEntries(spaces: spaces).compactMap(\.name)
            .filter { !presentNames.contains($0.lowercased()) }
            .map { RuleSpaceChoice(space: nil, name: $0, entries: [("space", .string($0))]) }
        return present + absent
    }
}

extension RuleDraft {
    /// Points the rule at a space as `entries` name it: by name, or by number with its display
    mutating func send(to entries: [(key: String, value: TOMLValue)]) {
        spaceName = ""
        display = nil
        for (key, value) in entries {
            if key == "space", let name = value.stringValue { spaceName = name }
            if key == "space", let number = value.intValue { spaceNumber = number }
            if key == "display", let number = value.intValue { display = .number(number) }
        }
    }

    /// Whether the rule sends windows where `entries` do; a number without a display counts on the main display
    func sends(to entries: [(key: String, value: TOMLValue)]) -> Bool {
        var other = self
        other.send(to: entries)
        guard spaceName.isEmpty, other.spaceName.isEmpty else { return spaceName.caseInsensitiveCompare(other.spaceName) == .orderedSame }
        return spaceNumber == other.spaceNumber && (display ?? .number(1)) == (other.display ?? .number(1))
    }
}
