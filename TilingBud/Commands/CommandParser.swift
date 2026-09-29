// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandParser.swift
//  TilingBud
//
//  Turns command words (from the tool's arguments, or a shortcut value split like a shell would) into
//  a `Command`.
//

import Foundation

nonisolated enum CommandError: LocalizedError, Equatable {
    /// The command was not understood; the message names the problem and the valid usage
    case usage(String)

    var errorDescription: String? {
        switch self {
        case .usage(let message): return message
        }
    }
}

nonisolated enum CommandParser {

    /// Valid usage per domain, shown with every usage error of that domain
    static let usage: [String: String] = [
        "display": "display --focus <n|next|prev|recent>",
        "space": "space --focus <index|next|prev|recent> [--display <n|next|prev|recent>] | --create | --destroy [<index>] | --swap <index|name|next|prev> | --move <index|name|next|prev> | --tile [<index>] | --balance | --raise-floating | --layout <off|bsp|main|stacked|scroll|next|prev|recent|reset> [<index>] | --layout-save [<name> [--replace] [--no-details] [--no-open] [--float-others] [--open-at-launch] [--no-keep] [<index>]] | --layout-apply <name> [<index>] | --layout-choose | --layout-clear [<index>] | --overview [<index>] | --rotate <90|180|270> | --mirror <x|y> | --main-count <+n|-n> | --main-ratio <+x|-x> | --inner-gap <n|+n|-n|reset> [--outer-gap <n|+n|-n|reset>] | --label [<name>] | --toggle auto-balance|gaps|control-bar|mission-control|show-desktop (list the spaces with query --spaces)",
        "window": "window --space <index|next|prev|recent> [--display <n|next|prev|recent>] [--follow|--no-follow] [--app] [--id <window id>] | --display <n|next|prev|recent> [--follow|--no-follow] | --toggle float [--app] [--id <window id>] [--grid <rows>:<cols>:<x>:<y>:<w>:<h>] | --menu | --toggle zoom-parent|zoom-fullscreen|split|expose | --toggle native-fullscreen [--id <window id>] | --focus <window> | --swap <window|main> | --warp <window> | --stack <window> | --unstack | --insert <direction> | --promote | --grid <rows>:<cols>:<x>:<y>:<w>:<h> | --center | --move <dx> <dy> | --close [--id <window id>] | --minimize [--id <window id>] | --deminimize --id <window id> | --resize <direction> <points> | --ratio <0.1-1|+x|-x|next|prev> | --height <0.1-0.9|+x|-x|next|prev> | --label [<name>] (a window is an id, west, east, north, south, recent, next, prev, first, last, mouse, stack.next, stack.prev, floating.next, floating.prev or a label; list the windows with query --windows)",
        "query": "query --spaces [<fields>] | --displays [<fields>] | --windows [<fields>] [--space <index>] [--all] | --window [<window id>] | --capabilities | --shortcuts | --rules | --signals; fields like id,app,floating",
        "app": "app --open <name or bundle id> [--file <path>|--url <url>] [--new] [--args <arguments…>]",
        "key": "key --send <combination> | --type <text> (a combination as in [shortcuts], like cmd+t)",
        "shortcuts": "shortcuts --mode <name|default>",
        "config": "config --reload",
        "update": "update [--check]",
        "rules": "rules --apply | --add [--one-shot] <key=value>… | --remove <index|app> (list the rules with query --rules)",
        "subscribe": "subscribe [<event>…] (the tilingbud tool only: one JSON line per event until stopped; events as in [[signal]])",
    ]

    private static var domains: String { (usage.keys.sorted() + ["refresh", "settings", "doctor", "help"]).joined(separator: ", ") }

    /// Fields `query --spaces`, `query --displays` and `query --windows` can be narrowed to (the keys of `CommandJSON`'s documents)
    static let spaceFields = ["display", "focused", "id", "index", "label", "position", "type", "visible", "windows"]
    static let displayFields = ["focused", "frame", "id", "index", "name", "spaces", "uuid"]
    static let windowFields = ["app", "floating", "focused", "frame", "id", "level", "pid", "space", "state", "sticky", "title"]

    /// The answer to `help`, or to `<domain> --help`
    static func helpText(domain: String? = nil) -> String {
        if let domain, let line = usage[domain] { return line }
        let order = ["query", "space", "window", "display", "app", "key", "shortcuts", "config", "rules", "update"]
        let lines = order.compactMap { usage[$0] } + ["refresh", "settings", "doctor", "help", "<domain> --help"]
        return "Commands (`<domain> --help` lists the options of each):\n" + lines.map { "  " + $0 }.joined(separator: "\n")
            + "\nEvery command explained: https://tilingbud.com/reference/command-line/"
    }

    /// The words TilingBud's commands start with
    static var commandWords: Set<String> { Set(usage.keys).union(["refresh", "settings", "doctor", "help"]) }

    /// Whether a shortcut value is a TilingBud command: its first word is a domain (`space --focus 2`) or `tilingbud`
    /// (a line taken over from skhd). Any other value is a shell command.
    static func isCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let first = trimmed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return first == "tilingbud" || commandWords.contains(first)
    }

    /// Parses a shortcut value or any other command string; a leading `tilingbud` (a line from skhd) is left out.
    
    static func parse(_ text: String) throws -> Command {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let tokens = try tokenize(trimmed)
        return try parse(tokens: tokens.first == "tilingbud" ? Array(tokens.dropFirst()) : tokens)
    }

    static func parse(tokens: [String]) throws -> Command {
        guard let domain = tokens.first else { throw CommandError.usage("empty command; domains: \(domains)") }
        if usage[domain] != nil, Array(tokens.dropFirst()) == ["--help"] || Array(tokens.dropFirst()) == ["-h"] {
            return .help(domain: domain)
        }
        var words = Words(tokens: Array(tokens.dropFirst()), domain: domain)
        let command: Command
        switch domain {
        case "space": command = try parseSpace(&words)
        case "window": command = try parseWindow(&words)
        case "display": command = try parseDisplay(&words)
        case "query": command = try parseQuery(&words)
        case "app": command = try parseApp(&words)
        case "key": command = try parseKey(&words)
        case "shortcuts":
            try words.expectFlag("--mode")
            let name = try words.value(for: "--mode")
            command = .setShortcutMode(name == "default" ? nil : name)
        case "config":
            try words.expectFlag("--reload")
            command = .reloadConfig
        case "rules": command = try parseRules(&words)
        case "update":
            if words.isAtEnd {
                command = .installUpdate
            } else {
                try words.expectFlag("--check")
                command = .checkForUpdate
            }
        case CommandWire.subscribeDomain:
            throw CommandError.usage("subscribe keeps its connection open for events; run it with the tilingbud tool, not as a shortcut or from the menu")
        case "refresh": command = .refresh
        case "settings": command = .openSettings
        case "doctor": command = .doctor
        case "help", "--help", "-h": command = .help(domain: nil)
        default: throw CommandError.usage("unknown domain \"\(domain)\"; domains: \(domains)")
        }
        try words.expectEnd()
        return command
    }

    // MARK: - Domains

    /// The name of a saved layout: its file name, and `slot` reads the layout's name up to the first dot
    private static func layoutName(_ words: inout Words, for flag: String) throws -> String {
        let name = try words.value(for: flag)
        guard !name.contains("."), !name.contains("/"), !name.hasPrefix("-") else {
            throw words.error("a layout name cannot contain a dot or a slash, found \"\(name)\"")
        }
        return name
    }

    private static func parseSpace(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--focus":
            let target = try words.target()
            guard words.next == "--display" else { return .focusSpace(target) }
            _ = try words.flag()
            return .focusSpace(target, display: try words.displayTarget())
        case "--create": return .createSpace
        case "--label":
            guard let name = words.optionalValue() else { return .labelSpace(nil) }
            guard Int(name) == nil, !["next", "prev", "recent"].contains(name) else {
                throw words.error("a space name cannot be a number, next, prev or recent, found \"\(name)\"")
            }
            return .labelSpace(name)
        case "--destroy": return .destroySpace(try words.optionalIndex())
        case "--swap": return .swapSpace(try words.target())
        case "--move": return .moveSpaceContent(try words.target())
        case "--tile": return .tileSpace(try words.optionalIndex())
        case "--balance": return .balanceSpace
        case "--raise-floating": return .raiseFloating
        case "--layout":
            let word = try words.value(for: "--layout")
            guard let choice = LayoutChoice(word) else {
                throw words.error("unknown layout \"\(word)\"; use \(LayoutMode.allCases.map(\.rawValue).joined(separator: ", ")), next, prev, recent, reset or save")
            }
            return .setLayout(choice, space: try words.optionalIndex())
        case "--layout-save":
            // Without a name, a window asks for it
            guard words.next != nil else { return .askToSaveLayoutPreset }
            var saving = LayoutSaving(name: try layoutName(&words, for: "--layout-save"))
            while let flag = words.next, ["--replace", "--no-details", "--no-open", "--float-others", "--open-at-launch", "--no-keep"].contains(flag) {
                _ = try words.flag()
                switch flag {
                case "--replace": saving.replace = true
                case "--no-details": saving.keepsDetails = false
                case "--no-open": saving.opensApps = false
                case "--no-keep": saving.keepsForSpace = false
                case "--open-at-launch": saving.opensAtLaunch = true
                default: saving.floatsOthers = true
                }
            }
            saving.space = try words.optionalIndex()
            return .saveLayoutPreset(saving)
        case "--layout-apply":
            let name = try layoutName(&words, for: "--layout-apply")
            return .applyLayoutPreset(name, space: try words.optionalIndex())
        case "--layout-clear": return .clearLayoutPreset(space: try words.optionalIndex())
        case "--layout-open":
            let app = try words.value(for: "--layout-open")
            return .openLayoutPlace(app: app, space: try words.optionalIndex())
        case "--overview": return .showOverview(space: try words.optionalIndex())
        case "--layout-choose": return .chooseLayoutPreset
        case "--rotate":
            let word = try words.value(for: "--rotate")
            guard let degrees = Int(word), [90, 180, 270].contains(degrees) else { throw words.error("--rotate takes 90, 180 or 270, found \"\(word)\"") }
            return .rotateSpace(degrees)
        case "--main-count":
            let word = try words.value(for: "--main-count")
            guard let delta = Int(word), delta != 0 else { throw words.error("--main-count takes a change like +1 or -1, found \"\(word)\"") }
            return .changeMainCount(delta)
        case "--main-ratio":
            let word = try words.value(for: "--main-ratio")
            guard let delta = Double(word), delta != 0, abs(delta) < 1 else { throw words.error("--main-ratio takes a change like +0.05 or -0.05, found \"\(word)\"") }
            return .changeMainRatio(delta)
        case "--mirror":
            switch try words.value(for: "--mirror") {
            // Across the axis, as in yabai: the x axis swaps top and bottom, the y axis left and right
            case "x", "x-axis": return .mirrorSpace(.vertical)
            case "y", "y-axis": return .mirrorSpace(.horizontal)
            case let word: throw words.error("--mirror takes x or y, found \"\(word)\"")
            }
        case "--toggle":
            let what = try words.value(for: "--toggle")
            switch what {
            case "auto-balance": return .toggleAutoBalance
            case "gaps": return .toggleGaps
            case "control-bar": return .toggleControlBar
            case "mission-control": return .toggleMissionControl(.missionControl)
            case "show-desktop": return .toggleMissionControl(.showDesktop)
            default: throw words.error("unknown value \"\(what)\" for --toggle; use auto-balance, gaps, control-bar, mission-control or show-desktop")
            }
        case let flag where flag == "--inner-gap" || flag == "--outer-gap":
            var changes: [String: GapChange] = [:]
            var current = flag
            while true {
                guard changes[current] == nil else { throw words.error("\(current) is given twice") }
                let word = try words.value(for: current)
                guard let change = GapChange(word) else {
                    throw words.error("\(current) takes points like 8, a change like +2 or -2, or reset, found \"\(word)\"")
                }
                changes[current] = change
                guard words.next == "--inner-gap" || words.next == "--outer-gap" else { break }
                current = try words.flag()
            }
            return .setSpaceGaps(inner: changes["--inner-gap"], outer: changes["--outer-gap"])
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    private static func parseWindow(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--toggle":
            let what = try words.value(for: "--toggle")
            switch what {
            case "zoom-parent": return .toggleZoom(fullscreen: false)
            case "zoom-fullscreen": return .toggleZoom(fullscreen: true)
            case "split": return .toggleSplit
            case "expose": return .toggleMissionControl(.expose)
            case "native-fullscreen": return .toggleNativeFullScreen(windowID: try words.optionalWindowID())
            case "all-spaces":
                var windowID: Int?
                while !words.isAtEnd {
                    switch try words.flag() {
                    case "--id": windowID = try words.number(for: "--id")
                    case let flag: throw words.error("unknown flag \"\(flag)\"")
                    }
                }
                return .toggleAllSpaces(windowID: windowID)
            case "float": break
            default: throw words.error("unknown value \"\(what)\" for --toggle; use float, all-spaces, zoom-parent, zoom-fullscreen, split, native-fullscreen or expose")
            }
            var app = false
            var windowID: Int?
            var grid: FloatingPlacement.Grid?
            while !words.isAtEnd {
                switch try words.flag() {
                case "--app": app = true
                case "--id": windowID = try words.number(for: "--id")
                case "--grid":
                    let word = try words.value(for: "--grid")
                    guard let parsed = FloatingPlacement.Grid(word) else {
                        throw words.error("--grid takes rows:cols:x:y:w:h with the cells inside the grid, like 1:2:0:0:1:1, found \"\(word)\"")
                    }
                    grid = parsed
                case let flag: throw words.error("unknown flag \"\(flag)\"")
                }
            }
            if app && grid != nil { throw words.error("--grid places one window; it cannot go with --app") }
            return .toggleFloat(app: app, windowID: windowID, grid: grid)
        case "--focus":
            return .focusWindow(try words.windowTarget(for: "--focus"))
        case "--label":
            guard let name = words.optionalValue() else { return .labelWindow(nil) }
            guard case .label? = WindowTarget(name) else {
                throw words.error("a window label cannot be a number, a direction or \(WindowTarget.selectorNames.joined(separator: ", ")), found \"\(name)\"")
            }
            return .labelWindow(name)
        case "--swap":
            if words.next == "main" {
                _ = try words.value(for: "--swap")
                return .swapWithMain
            }
            return .swapWindow(try words.windowTarget(for: "--swap"))
        case "--insert": return .preselect(try words.direction(for: "--insert"))
        case "--promote": return .promoteWindow
        case "--menu": return .windowMenu
        case "--display":
            let target = try words.displayTarget()
            var follow: Bool?
            while !words.isAtEnd {
                switch try words.flag() {
                case "--follow": follow = true
                case "--no-follow": follow = false
                case let flag: throw words.error("unknown flag \"\(flag)\"")
                }
            }
            return .moveWindowToDisplay(target, follow: follow)
        case "--grid":
            let word = try words.value(for: "--grid")
            guard let grid = FloatingPlacement.Grid(word) else {
                throw words.error("--grid takes rows:cols:x:y:w:h with the cells inside the grid, like 1:2:0:0:1:1, found \"\(word)\"")
            }
            return .gridWindow(grid)
        case "--center": return .centerWindow
        case "--move":
            let dx = try words.value(for: "--move"), dy = try words.value(for: "--move")
            guard let x = Int(dx), let y = Int(dy) else { throw words.error("--move takes two numbers of points like 40 -20, found \"\(dx) \(dy)\"") }
            return .moveWindowBy(dx: x, dy: y)
        case "--close": return .closeWindow(try words.optionalWindowID())
        case "--minimize": return .minimizeWindow(try words.optionalWindowID(), minimized: true)
        case "--deminimize":
            // A minimized window never has focus, so it is named
            try words.expectFlag("--id")
            return .minimizeWindow(try words.number(for: "--id"), minimized: false)
        case "--warp": return .warpWindow(try words.windowTarget(for: "--warp"))
        case "--stack": return .stackWindow(try words.windowTarget(for: "--stack"))
        case "--unstack": return .unstackWindow
        case "--height":
            let word = try words.value(for: "--height")
            if word == "next" || word == "prev" { return .stepHeight(forward: word == "next") }
            guard let value = Double(word), value.isFinite else { throw words.error("--height takes a share like 0.6 or a change like +0.05, found \"\(word)\"") }
            if word.hasPrefix("+") || word.hasPrefix("-") {
                guard value != 0, abs(value) < 1 else { throw words.error("--height takes a change like +0.05 or -0.05, found \"\(word)\"") }
                return .setHeight(value, relative: true)
            }
            guard (0.1...0.9).contains(value) else { throw words.error("--height takes a share from 0.1 to 0.9, found \"\(word)\"") }
            return .setHeight(value, relative: false)
        case "--ratio":
            let word = try words.value(for: "--ratio")
            if word == "next" || word == "prev" { return .stepRatio(forward: word == "next") }
            guard let value = Double(word), value.isFinite else { throw words.error("--ratio takes a share like 0.6 or a change like +0.05, found \"\(word)\"") }
            if word.hasPrefix("+") || word.hasPrefix("-") {
                guard value != 0, abs(value) < 1 else { throw words.error("--ratio takes a change like +0.05 or -0.05, found \"\(word)\"") }
                return .setRatio(value, relative: true)
            }
            // Up to 1 for a column of a `scroll` row; splits keep their shares from 0.1 to 0.9
            guard (0.1...1).contains(value) else { throw words.error("--ratio takes a share from 0.1 to 1, found \"\(word)\"") }
            return .setRatio(value, relative: false)
        case "--resize":
            let direction = try words.direction(for: "--resize")
            let word = try words.value(for: "--resize")
            guard let points = Int(word), points != 0 else { throw words.error("--resize needs a number of points like 50 or -50, found \"\(word)\"") }
            return .resizeWindow(direction, points: points)
        case "--space":
            let target = try words.target()
            var follow: Bool?
            var wholeApp = false
            var windowID: Int?
            var display: DisplayTarget?
            while !words.isAtEnd {
                switch try words.flag() {
                case "--display": display = try words.displayTarget()
                case "--follow": follow = true
                case "--no-follow": follow = false
                case "--app": wholeApp = true
                case "--id": windowID = try words.number(for: "--id")
                case let flag: throw words.error("unknown flag \"\(flag)\"")
                }
            }
            return .moveWindow(to: target, follow: follow, wholeApp: wholeApp, windowID: windowID, display: display)
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    private static func parseDisplay(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--focus": return .focusDisplay(try words.displayTarget(for: "--focus"))
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    private static func parseRules(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--apply": return .applyRules
        case "--add":
            let oneShot = words.next == "--one-shot"
            if oneShot { _ = try words.flag() }
            var pairs: [String] = []
            while let pair = words.optionalValue() {
                guard pair.contains("=") else { throw words.error("--add takes entries like app=Finder float=true, found \"\(pair)\"") }
                pairs.append(pair)
            }
            guard !pairs.isEmpty else { throw words.error("--add needs entries like app=Finder float=true") }
            return .addRule(pairs, oneShot: oneShot)
        case "--remove": return .removeRule(try words.value(for: "--remove"))
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    private static func parseQuery(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--spaces": return .querySpaces(fields: try words.fields(from: spaceFields))
        case "--displays": return .queryDisplays(fields: try words.fields(from: displayFields))
        case "--capabilities": return .queryCapabilities
        case "--shortcuts": return .queryShortcuts
        case "--rules": return .queryRules
        case "--signals": return .querySignals
        case "--window": return .inspectWindow(try words.optionalIndex())
        case "--windows":
            let fields = try words.fields(from: windowFields)
            var space: Int?
            var all = false
            while !words.isAtEnd {
                switch try words.flag() {
                case "--space": space = try words.number(for: "--space")
                case "--all": all = true
                case let flag: throw words.error("unknown flag \"\(flag)\"")
                }
            }
            return .queryWindows(space: space, fields: fields, all: all)
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    private static func parseApp(_ words: inout Words) throws -> Command {
        try words.expectFlag("--open")
        var opening = AppOpening(app: try words.value(for: "--open"))
        while !words.isAtEnd {
            switch try words.flag() {
            case "--file": opening.file = try words.value(for: "--file")
            case "--url": opening.url = try words.value(for: "--url")
            case "--new": opening.newInstance = true
            case "--args":
                // Everything after --args belongs to the app, flags included
                opening.arguments = words.rest()
                guard !opening.arguments.isEmpty else { throw words.error("--args needs at least one argument") }
            case let flag: throw words.error("unknown flag \"\(flag)\"")
            }
        }
        if opening.file != nil && opening.url != nil { throw words.error("--file and --url cannot go together") }
        return .openApp(opening)
    }

    private static func parseKey(_ words: inout Words) throws -> Command {
        switch try words.flag() {
        case "--send":
            let word = try words.value(for: "--send")
            guard let combo = KeyCombo.parse(word) else { throw words.error("\"\(word)\" is not a key combination") }
            return .sendKey(combo)
        case "--type":
            let text = words.rest().joined(separator: " ")
            guard !text.isEmpty else { throw words.error("--type needs a text") }
            return .typeText(text)
        case let flag: throw words.error("unknown flag \"\(flag)\"")
        }
    }

    // MARK: - Tokens

    /// Splits a command string into words like a shell: single and double quotes group, nothing is expanded.
    static func tokenize(_ text: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inToken = true
            } else if character.isWhitespace {
                if inToken { tokens.append(current) }
                current = ""
                inToken = false
            } else {
                current.append(character)
                inToken = true
            }
        }
        if let open = quote { throw CommandError.usage("missing closing \(open) in \"\(text)\"") }
        if inToken { tokens.append(current) }
        return tokens
    }

    /// The words after the domain, read from the front
    private struct Words {
        var tokens: [String]
        let domain: String

        var isAtEnd: Bool { tokens.isEmpty }
        /// The next word, not taken
        var next: String? { tokens.first }

        func error(_ problem: String) -> CommandError {
            .usage("\(problem); usage: \(CommandParser.usage[domain] ?? domain)")
        }

        mutating func flag() throws -> String {
            guard let word = tokens.first else { throw error("missing flag") }
            guard word.hasPrefix("--") else { throw error("expected a flag, found \"\(word)\"") }
            tokens.removeFirst()
            return word
        }

        mutating func expectFlag(_ expected: String) throws {
            let found = try flag()
            guard found == expected else { throw error("unknown flag \"\(found)\"") }
        }

        mutating func value(for flag: String) throws -> String {
            guard let word = tokens.first, !word.hasPrefix("--") else { throw error("\(flag) needs a value") }
            tokens.removeFirst()
            return word
        }

        mutating func number(for flag: String) throws -> Int {
            let word = try value(for: flag)
            guard let number = Int(word), number > 0 else { throw error("\(flag) needs a positive number, found \"\(word)\"") }
            return number
        }

        mutating func target() throws -> SpaceTarget {
            let word = try value(for: "the target")
            switch word {
            case "next": return .next
            case "prev": return .prev
            case "recent": return .recent
            default:
                if let number = Int(word) {
                    guard number > 0 else { throw error("unknown target \"\(word)\"; use a space number or name, next, prev or recent") }
                    return .index(number)
                }
                return .name(word)
            }
        }

        /// An optional comma separated list of field names; every name must be one of `known`
        mutating func fields(from known: [String]) throws -> [String] {
            guard let word = tokens.first, !word.hasPrefix("--") else { return [] }
            tokens.removeFirst()
            let fields = word.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if let unknown = fields.first(where: { !known.contains($0) }) {
                throw error("unknown field \"\(unknown)\"; fields: \(known.joined(separator: ","))")
            }
            return fields
        }

        mutating func optionalWindowID() throws -> Int? {
            guard next == "--id" else { return nil }
            _ = try flag()
            return try number(for: "--id")
        }

        mutating func windowTarget(for flag: String) throws -> WindowTarget {
            let word = try value(for: flag)
            guard let target = WindowTarget(word) else {
                throw error("unknown window \"\(word)\"; use a window id, west, east, north, south, \(WindowTarget.selectorNames.joined(separator: ", ")) or a label")
            }
            return target
        }

        mutating func direction(for flag: String) throws -> LayoutDirection {
            let word = try value(for: flag)
            guard let direction = LayoutDirection(rawValue: word) else { throw error("\(flag) takes west, east, north or south, found \"\(word)\"") }
            return direction
        }

        mutating func displayTarget(for flag: String = "--display") throws -> DisplayTarget {
            let word = try value(for: flag)
            switch word {
            case "next": return .next
            case "prev": return .prev
            case "recent": return .recent
            default:
                guard let number = Int(word), number > 0 else { throw error("unknown display \"\(word)\"; use a display number, next, prev or recent") }
                return .number(number)
            }
        }

        /// The next word unless it is a flag or there is none
        mutating func optionalValue() -> String? {
            guard let word = tokens.first, !word.hasPrefix("--") else { return nil }
            tokens.removeFirst()
            return word
        }

        mutating func optionalIndex() throws -> Int? {
            guard let word = tokens.first, !word.hasPrefix("--") else { return nil }
            tokens.removeFirst()
            guard let number = Int(word), number > 0 else { throw error("expected a space number, found \"\(word)\"") }
            return number
        }

        /// Every word that is left
        mutating func rest() -> [String] {
            defer { tokens.removeAll() }
            return tokens
        }

        func expectEnd() throws {
            if let extra = tokens.first { throw error("unexpected \"\(extra)\"") }
        }
    }
}
