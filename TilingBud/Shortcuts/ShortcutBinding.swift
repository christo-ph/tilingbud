// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutBinding.swift
//  TilingBud
//
//  A key combination bound to what it does in `[shortcuts]` or a mode's table, how those tables are read, and how
//  recording a combination changes the bindings.
//

import Foundation

/// What a shortcut does. A shell command exists only here, never as a `Command`: only the configuration file builds
/// shortcut actions, so nothing that arrives through the command server can run one.
nonisolated indirect enum ShortcutAction: Hashable {
    case command(Command)
    /// A value that is not a TilingBud command: a command line for the user's login shell
    case shell(String)
    /// A list run in order, each step waiting for the one before; a failing step stops the rest
    case sequence([ShortcutAction])

    /// The single command it runs, nil for a shell command or a list
    var command: Command? {
        if case .command(let command) = self { return command }
        return nil
    }

    /// Every command it runs, in order (none for a shell command)
    var commands: [Command] {
        switch self {
        case .command(let command): return [command]
        case .shell: return []
        case .sequence(let steps): return steps.flatMap(\.commands)
        }
    }

    /// For the log: a shell command's text never appears, a command's text does
    var logText: String {
        switch self {
        case .command(let command): return command.text
        case .shell: return "shell command"
        case .sequence(let steps): return "[" + steps.map(\.logText).joined(separator: ", ") + "]"
        }
    }

    /// As written in the configuration (`query --shortcuts`, Settings)
    var text: String {
        switch self {
        case .command(let command): return command.text
        case .shell(let line): return line
        case .sequence(let steps): return steps.map(\.text).joined(separator: "; ")
        }
    }

    /// Readable description in the app's language
    var title: String {
        switch self {
        case .command(let command): return command.title
        case .shell(let line): return String(localized: "Run \(line)", comment: "a shell command line")
        case .sequence(let steps): return steps.map(\.title).joined(separator: ", ")
        }
    }
}

/// A shortcut from the configuration.
nonisolated struct ShortcutBinding: Equatable {
    let combo: KeyCombo
    let action: ShortcutAction
    let line: Int
    /// The key exactly as written in the file (needed to change or remove the entry)
    var key: String = ""
    /// The press still reaches the app in front after the action ran (`pass = true`)
    var passesKey = false
    /// Apps (names or bundle identifiers) the binding applies in; empty is every app
    var apps: [String] = []
    /// Apps the binding does not apply in
    var exceptApps: [String] = []
    /// The binding of `[shortcuts]` also works while a mode is on (`every_mode = true`)
    var everyMode = false

    /// The single command it runs, nil for a shell command or a list
    var command: Command? { action.command }

    init(combo: KeyCombo, action: ShortcutAction, line: Int, key: String = "") {
        self.combo = combo
        self.action = action
        self.line = line
        self.key = key
    }

    init(combo: KeyCombo, action: Command, line: Int, key: String = "") {
        self.init(combo: combo, action: .command(action), line: line, key: key)
    }

    /// Whether the binding applies while this app is in front (nil: no app is known)
    func applies(in app: AppIdentity?) -> Bool {
        guard let app else { return apps.isEmpty }
        return (apps.isEmpty || apps.contains(where: app.matches)) && !exceptApps.contains(where: app.matches)
    }
}

/// The app in front, as shortcuts name apps: by name or bundle identifier
nonisolated struct AppIdentity: Equatable {
    let name: String
    let bundleID: String?

    /// Whether a name or bundle identifier from the configuration means this app (case does not matter)
    func matches(_ written: String) -> Bool {
        written.caseInsensitiveCompare(name) == .orderedSame
            || bundleID.map { written.caseInsensitiveCompare($0) == .orderedSame } == true
    }
}

/// A named set of shortcuts (`[shortcuts.mode.<name>]`), on after `shortcuts --mode <name>`
nonisolated struct ShortcutMode: Equatable {
    let name: String
    let line: Int
    /// Every key press the mode does not bind is swallowed while it is on (`capture = true`)
    var capture = false
    var bindings: [ShortcutBinding] = []
}

/// Reads `[shortcuts]` and its modes.
nonisolated enum ShortcutTable {
    static let modePrefix = "shortcuts.mode."
    /// Keys of a table value besides the action
    private static let optionKeys: Set<String> = ["pass", "apps", "except_apps", "every_mode"]

    /// The bindings of a shortcut table in file order; `exclude_apps` and `capture` are not combinations and are read
    /// by the caller. `isMode` is false for `[shortcuts]`.
    static func bindings(of table: TOMLTable, isMode: Bool, skipping keys: Set<String>,
                         issues: inout [ConfigIssue]) -> [ShortcutBinding] {
        var seen: [KeyCombo: Int] = [:]
        var result: [ShortcutBinding] = []
        for entry in table.entries where !keys.contains(entry.key) {
            guard let combo = KeyCombo.parse(entry.key) else {
                issues.append(ConfigIssue(line: entry.line, message: "\"\(entry.key)\" is not a valid key combination (example: ctrl+alt+1)"))
                continue
            }
            let binding: ShortcutBinding
            do {
                binding = try self.binding(combo: combo, entry: entry, isMode: isMode)
            } catch let problem as ShortcutValueProblem {
                issues.append(ConfigIssue(line: entry.line, message: "\(entry.key): \(problem.text)"))
                continue
            } catch {
                issues.append(ConfigIssue(line: entry.line, message: "\(entry.key): \(error.localizedDescription)"))
                continue
            }
            if let first = seen[combo] {
                issues.append(ConfigIssue(line: entry.line, message: "\(combo.description) is already used on line \(first); this entry is ignored"))
                continue
            }
            seen[combo] = entry.line
            result.append(binding)
        }
        return result
    }

    private struct ShortcutValueProblem: LocalizedTextError {
        let text: LocalizedStringResource
    }

    private static func binding(combo: KeyCombo, entry: TOMLEntry, isMode: Bool) throws -> ShortcutBinding {
        guard let options = entry.value.tableValue else {
            return ShortcutBinding(combo: combo, action: try action(entry.value), line: entry.line, key: entry.key)
        }
        guard let value = options["command"] else {
            throw ShortcutValueProblem(text: "a table value needs command, e.g. { command = \"open ~\", pass = true }")
        }
        if let unknown = options.keys.sorted().first(where: { !optionKeys.contains($0) && $0 != "command" }) {
            throw ShortcutValueProblem(text: "unknown key \(unknown); a table value takes command, and pass, apps, except_apps, every_mode")
        }
        var binding = ShortcutBinding(combo: combo, action: try action(value), line: entry.line, key: entry.key)
        if let pass = options["pass"] {
            guard let flag = pass.boolValue else { throw ShortcutValueProblem(text: "pass must be true or false") }
            binding.passesKey = flag
        }
        if let everyMode = options["every_mode"] {
            guard let flag = everyMode.boolValue else { throw ShortcutValueProblem(text: "every_mode must be true or false") }
            guard !isMode else { throw ShortcutValueProblem(text: "every_mode belongs to a binding of [shortcuts], not of a mode") }
            binding.everyMode = flag
        }
        binding.apps = try appList(options["apps"], key: "apps")
        binding.exceptApps = try appList(options["except_apps"], key: "except_apps")
        return binding
    }

    /// A string or a list of strings
    private static func action(_ value: TOMLValue) throws -> ShortcutAction {
        if let text = value.stringValue { return try action(text) }
        if let steps = value.arrayValue, !steps.isEmpty {
            return .sequence(try steps.map { step in
                guard let text = step.stringValue else { throw ShortcutValueProblem(text: "a step of a list is a string") }
                return try action(text)
            })
        }
        throw ShortcutValueProblem(text: "the value must be a string like \"space --focus 2\" or \"open ~\", or a list of them")
    }

    /// A TilingBud command (`CommandParser.isCommand`), any other text a shell command line; a mistyped TilingBud
    /// command is reported, never handed to the shell
    static func action(_ text: String) throws -> ShortcutAction {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { throw ShortcutValueProblem(text: "the value is empty") }
        return CommandParser.isCommand(line) ? .command(try CommandParser.parse(line)) : .shell(line)
    }

    /// The value a binding is written with: its action alone, or a table with the action and its options
    static func value(of binding: ShortcutBinding) -> TOMLValue {
        let hasOptions = binding.passesKey || binding.everyMode || !binding.apps.isEmpty || !binding.exceptApps.isEmpty
        guard hasOptions else { return value(of: binding.action) }
        var table: [String: TOMLValue] = ["command": value(of: binding.action)]
        if binding.passesKey { table["pass"] = .bool(true) }
        if binding.everyMode { table["every_mode"] = .bool(true) }
        if !binding.apps.isEmpty { table["apps"] = .array(binding.apps.map(TOMLValue.string)) }
        if !binding.exceptApps.isEmpty { table["except_apps"] = .array(binding.exceptApps.map(TOMLValue.string)) }
        return .table(table)
    }

    /// An action as written: a string, or a list of strings
    static func value(of action: ShortcutAction) -> TOMLValue {
        switch action {
        case .command, .shell: return .string(action.text)
        case .sequence(let steps): return .array(steps.map(value(of:)))
        }
    }

    /// A list of app names or bundle identifiers
    static func appList(_ value: TOMLValue?, key: String) throws -> [String] {
        guard let value else { return [] }
        guard let names = value.stringArray else {
            throw ShortcutValueProblem(text: "\(key) must be a list of app names or bundle identifiers, e.g. [\"iTerm\"]")
        }
        return names
    }
}

/// What recording a combination for an action changes in `[shortcuts]`.
struct ShortcutAssignment: Equatable {
    /// Keys (as written in the file) to remove: the action's own earlier combinations, and the combination's
    /// entry when another action had it
    let removedKeys: [String]
    /// The action that had the combination before; it loses it
    let takenFrom: ShortcutAction?

    /// The combination replaces every combination the action had, and those of `sameAs`: commands that do the same
    /// in other words (a space by number and by name); another action that had it loses it.
    static func assign(_ combo: KeyCombo, to action: ShortcutAction, sameAs: Set<Command> = [],
                       bindings: [ShortcutBinding]) -> ShortcutAssignment {
        let replaced = bindings.filter { isOwn($0, action: action, sameAs: sameAs) && $0.combo != combo }.map(\.key)
        let other = bindings.first { $0.combo == combo && !isOwn($0, action: action, sameAs: sameAs) }
        return ShortcutAssignment(removedKeys: replaced + (other.map { [$0.key] } ?? []), takenFrom: other?.action)
    }

    /// Whether the binding does what the action does, itself or as one of the commands in `sameAs`
    static func isOwn(_ binding: ShortcutBinding, action: ShortcutAction, sameAs: Set<Command>) -> Bool {
        binding.action == action || binding.command.map(sameAs.contains) == true
    }
}

/// How a configured combination gets along with the rest of the system.
enum ShortcutStatus: Equatable {
    case active
    /// macOS has an enabled shortcut with the same keys (named); both are registered
    case sharedWithMacOS(String)
    /// Registering it failed: macOS or another app holds it exclusively
    case notActive
    /// Registered, but a program's event tap sees the keys first and drops them (a skhd binding in that file and line)
    case takenBy(program: String, file: String, line: Int)
    /// Registered, but its presses were seen and its hot key did not follow (`SwallowedShortcuts`); `macOS` names
    /// macOS's shortcut on the same keys, the likely taker, when there is one
    case notArriving(macOS: String?)

    /// - Parameter swallowed: Combinations (either side) whose presses do not reach TilingBud
    static func of(_ combo: KeyCombo, systemShortcuts: [KeyCombo: String], failed: Set<KeyCombo>,
                   interception: ShortcutInterception = .none, swallowed: Set<KeyCombo> = []) -> ShortcutStatus {
        if failed.contains(combo) { return .notActive }
        if let skhd = interception.skhd, let binding = interception.skhdBinding(taking: combo) {
            return .takenBy(program: skhd.name, file: interception.skhdFileName, line: binding.line)
        }
        let macOS = systemShortcuts[combo.eitherSide]
        if swallowed.contains(combo.eitherSide) { return .notArriving(macOS: macOS) }
        if let macOS { return .sharedWithMacOS(macOS) }
        return .active
    }
}
