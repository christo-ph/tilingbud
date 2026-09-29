// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandCatalog.swift
//  TilingBud
//
//  The commands Settings > Shortcuts offers to bind, as a choice of a command and its argument, so no command syntax
//  has to be typed; and the recommended set of shortcuts, added in one step without touching keys already in use.
//

import Foundation

nonisolated enum CommandCatalog {

    /// A command with the choices for its argument; `choices` has one entry for a command without argument
    struct Entry: Identifiable {
        let title: String
        let choices: [(label: String, command: Command)]
        var id: String { title }
    }

    /// Titles and labels in the app's language; each choice's command text (shown under the picker) stays English
    static let entries: [Entry] = {
        let directions = LayoutDirection.allCases
        let selectors: [(String, WindowTarget)] = [
            (String(localized: "last used"), .recent), (String(localized: "next"), .next), (String(localized: "previous"), .prev),
            (String(localized: "first"), .first), (String(localized: "last"), .last), (String(localized: "under the pointer"), .mouse),
        ]
        func windows(_ make: (WindowTarget) -> Command) -> [(label: String, command: Command)] {
            directions.map { ($0.localizedName, make(.direction($0))) } + selectors.map { ($0.0, make($0.1)) }
        }
        let displays: [(String, DisplayTarget)] = [
            (String(localized: "next display"), .next), (String(localized: "previous display"), .prev),
            (String(localized: "last used display"), .recent),
        ]
        let grids = [(String(localized: "left half"), "1:2:0:0:1:1"), (String(localized: "right half"), "1:2:1:0:1:1"),
                     (String(localized: "top half"), "2:1:0:0:1:1"), (String(localized: "bottom half"), "2:1:0:1:1:1"),
                     (String(localized: "whole space"), "1:1:0:0:1:1")]
        return [
            Entry(title: String(localized: "Focus window"), choices: windows { .focusWindow($0) }
                  + [(String(localized: "next in the stack"), .focusWindow(.stack(next: true))),
                     (String(localized: "previous in the stack"), .focusWindow(.stack(next: false))),
                     (String(localized: "next floating window"), .focusWindow(.floating(next: true))),
                     (String(localized: "previous floating window"), .focusWindow(.floating(next: false)))]),
            Entry(title: String(localized: "Swap window"), choices: windows { .swapWindow($0) } + [(String(localized: "main window"), .swapWithMain)]),
            Entry(title: String(localized: "Move window into"), choices: windows { .warpWindow($0) }),
            Entry(title: String(localized: "Resize window"), choices: directions.flatMap { direction in
                [(String(localized: "\(direction.localizedName) +50"), Command.resizeWindow(direction, points: 50)),
                 (String(localized: "\(direction.localizedName) -50"), .resizeWindow(direction, points: -50))]
            }),
            Entry(title: String(localized: "Width step"), choices: [(String(localized: "next"), .stepRatio(forward: true)),
                                                                     (String(localized: "previous"), .stepRatio(forward: false))]),
            Entry(title: String(localized: "Height step in a scroll column"), choices: [(String(localized: "next"), .stepHeight(forward: true)),
                                                                                      (String(localized: "previous"), .stepHeight(forward: false))]),
            Entry(title: String(localized: "Insert next window"), choices: [(LayoutDirection.west.localizedName, .preselect(.west)),
                                                                       (LayoutDirection.east.localizedName, .preselect(.east)),
                                                                       (String(localized: "above"), .preselect(.north)),
                                                                       (String(localized: "below"), .preselect(.south))]),
            Entry(title: String(localized: "Make main window"), choices: [("", .promoteWindow)]),
            Entry(title: String(localized: "Toggle"), choices: [(String(localized: "float"), .toggleFloat()),
                                                                 (String(localized: "float for the app"), .toggleFloat(app: true)),
                                                                 (String(localized: "all spaces for the app"), .toggleAllSpaces()),
                                                                 (String(localized: "fill the parent area"), .toggleZoom(fullscreen: false)),
                                                                 (String(localized: "fill the space"), .toggleZoom(fullscreen: true)),
                                                                 (String(localized: "split direction"), .toggleSplit)]),
            Entry(title: String(localized: "Window menu"), choices: [("", .windowMenu)]),
            Entry(title: String(localized: "Close window"), choices: [("", .closeWindow(nil))]),
            Entry(title: String(localized: "Minimize window"), choices: [("", .minimizeWindow(nil, minimized: true))]),
            Entry(title: String(localized: "Move & Resize"), choices: grids.map { ($0.0, .gridWindow(FloatingPlacement.Grid($0.1)!)) }
                  + [(String(localized: "center"), .centerWindow)]),
            Entry(title: String(localized: "Move window to display"), choices: displays.flatMap { label, target in
                [(label, Command.moveWindowToDisplay(target, follow: nil)),
                 (String(localized: "\(label) and follow"), .moveWindowToDisplay(target, follow: true))]
            }),
            Entry(title: String(localized: "Focus display"), choices: displays.map { ($0.0, .focusDisplay($0.1)) }),
            Entry(title: String(localized: "Space layout"), choices: LayoutMode.allCases.map { ($0.shortName, .setLayout(.mode($0), space: nil)) }
                  + [(String(localized: "next"), .setLayout(.next, space: nil)), (String(localized: "previous"), .setLayout(.prev, space: nil)),
                     (String(localized: "last used"), .setLayout(.recent, space: nil)), (String(localized: "saved layout"), .setLayout(.reset, space: nil)),
                     (String(localized: "save for the space"), .setLayout(.save, space: nil))]),
            Entry(title: String(localized: "Switch to space"), choices: [(String(localized: "last used"), .focusSpace(.recent))]),
            Entry(title: String(localized: "Rotate space"), choices: [90, 180, 270].map { ("\($0)°", .rotateSpace($0)) }),
            Entry(title: String(localized: "Flip space"), choices: [(String(localized: "horizontally"), .mirrorSpace(.horizontal)),
                                                                      (String(localized: "vertically"), .mirrorSpace(.vertical))]),
            Entry(title: String(localized: "Main area"), choices: [(String(localized: "add a window"), .changeMainCount(1)),
                                                                   (String(localized: "remove a window"), .changeMainCount(-1)),
                                                                   (String(localized: "expand"), .changeMainRatio(0.05)),
                                                                   (String(localized: "shrink"), .changeMainRatio(-0.05))]),
            Entry(title: String(localized: "Toggle gaps"), choices: [("", .toggleGaps)]),
            Entry(title: String(localized: "Show or hide the control bar"), choices: [("", .toggleControlBar)]),
            Entry(title: String(localized: "Space gaps"), choices: [(String(localized: "none"), .setSpaceGaps(inner: .points(0), outer: .points(0))),
                                                                    (String(localized: "as configured"), .setSpaceGaps(inner: .reset, outer: .reset)),
                                                                    (String(localized: "larger"), .setSpaceGaps(inner: .by(2), outer: .by(2))),
                                                                    (String(localized: "smaller"), .setSpaceGaps(inner: .by(-2), outer: .by(-2)))]),
            Entry(title: String(localized: "Balance sizes"), choices: [("", .balanceSpace)]),
            Entry(title: String(localized: "Bring floating windows to front"), choices: [("", .raiseFloating)]),
        ]
    }()

    // MARK: - Recommended set

    /// The recommended set, on the left Option key so the right one still types `@` and
    /// the other characters of a German keyboard: focus by direction and in turn, swap, warp and resize, the space's
    /// arrangement, gaps and zoom. No layout keys: a space keeps its layout, and the control bar changes it with a
    /// click. Desktops 1 to 10 and floating are in the default file already; the set adds the
    /// spaces 7 to 10 on F1 to F4 beside the digits 1 to 6, with the default file's modifiers: ⌃ shows the space, ⌃⌥
    /// sends the window there, ⌃⌥⇧ sends it and goes along; the default file's digits 7 to 0 for those spaces give way
    /// to them (`recommendedReplaces`), so with the set every desktop has one key.
    static let recommendedLines: [(keys: String, command: String)] = {
        let keys: [(key: String, direction: String)] = [("h", "west"), ("j", "south"), ("k", "north"), ("l", "east")]
        var lines: [(keys: String, command: String)] = []
        lines += keys.map { ("lalt+\($0.key)", "window --focus \($0.direction)") }
        lines += [("lalt+o", "window --focus prev"), ("lalt+p", "window --focus next"), ("lalt+x", "window --focus recent")]
        lines += keys.map { ("lctrl+lcmd+\($0.key)", "window --swap \($0.direction)") }
        lines += [("lctrl+lcmd+x", "window --swap recent")]
        lines += keys.map { ("rctrl+\($0.key)", "window --warp \($0.direction)") }
        lines += keys.map { ("lalt+shift+\($0.key)", "window --resize \($0.direction) -80") }
        lines += [("lalt+r", "space --rotate 90"), ("lalt+m", "space --mirror x"),
                  ("lalt+a", "space --inner-gap 0 --outer-gap 0"), ("lalt+s", "space --inner-gap reset --outer-gap reset"),
                  ("lalt+d", "window --toggle zoom-parent"), ("lalt+f", "window --toggle zoom-fullscreen"),
                  ("cmd+alt+n", "space --create")]
        lines += (1...4).map { ("ctrl+f\($0)", "space --focus \($0 + 6)") }
        lines += (1...4).map { ("ctrl+alt+f\($0)", "window --space \($0 + 6)") }
        lines += (1...4).map { ("ctrl+alt+shift+f\($0)", "window --space \($0 + 6) --follow") }
        return lines
    }()

    /// The default file's shortcuts that the recommended set's F1 to F4 take over: showing desktop 7 to 10, sending a
    /// window there and going along, on the digits 7 to 0. Removed only while they still hold that command.
    static let recommendedReplaces: [(keys: String, command: Command)] = (7...10).flatMap { number -> [(String, String)] in
        let digit = number == 10 ? "0" : String(number)
        return [("ctrl+\(digit)", "space --focus \(number)"), ("ctrl+alt+\(digit)", "window --space \(number)"),
                ("ctrl+alt+shift+\(digit)", "window --space \(number) --follow")]
    }.map { ($0.0, try! CommandParser.parse($0.1)) }

    /// `recommendedLines` as commands; every line parses (`CommandCatalogTests`)
    static let recommended: [(keys: String, command: Command)] = recommendedLines.map {
        ($0.keys, try! CommandParser.parse($0.command))
    }

    /// What adding the recommended set does to the bindings: the shortcuts to add, those left out because their keys
    /// belong to another action already (named), and the default ones it replaces. Shortcuts that exist as they are
    /// count as none of them.
    typealias RecommendedPlan = (add: [(combo: KeyCombo, command: Command)],
                                 skipped: [(combo: KeyCombo, command: Command, holder: ShortcutAction)],
                                 remove: [KeyCombo])

    static func recommendedPlan(existing: [ShortcutBinding]) -> RecommendedPlan {
        let remove = recommendedReplaces.compactMap { keys, command -> KeyCombo? in
            guard let combo = KeyCombo.parse(keys) else { return nil }
            return existing.contains { $0.combo == combo && $0.command == command } ? combo : nil
        }
        var add: [(combo: KeyCombo, command: Command)] = []
        var skipped: [(combo: KeyCombo, command: Command, holder: ShortcutAction)] = []
        for (keys, command) in recommended {
            guard let combo = KeyCombo.parse(keys) else { continue }
            if let holder = existing.first(where: { $0.combo == combo }) {
                if holder.command != command { skipped.append((combo, command, holder.action)) }
            } else {
                add.append((combo, command))
            }
        }
        return (add, skipped, remove)
    }
}

/// Finds commands to bind on the Shortcuts page by words of their title, their command text or their keys
nonisolated enum CommandSearch {

    struct Candidate: Equatable {
        let title: String
        let command: Command
    }

    /// Every command Settings can bind: switching to and moving a window to each space, the catalog's commands with
    /// each argument, and commands bound in the file that are neither, each once
    static func candidates(spaceNumbers: [Int], bindings: [ShortcutBinding]) -> [Candidate] {
        var seen: Set<String> = []
        var result: [Candidate] = []
        func add(_ title: String, _ command: Command) {
            guard seen.insert(command.text).inserted else { return }
            result.append(Candidate(title: title, command: command))
        }
        for number in spaceNumbers {
            let focus = Command.focusSpace(.index(number))
            add(focus.title, focus)
            let move = Command.moveWindow(to: .index(number), follow: nil, wholeApp: false, windowID: nil)
            add(move.title, move)
        }
        for entry in CommandCatalog.entries {
            for choice in entry.choices {
                add(choice.label.isEmpty ? entry.title : "\(entry.title): \(choice.label)", choice.command)
            }
        }
        for binding in bindings { if let command = binding.command { add(command.title, command) } }
        return result
    }

    /// The candidates whose title, command text or keys contain every word of the query, ignoring case and accents
    static func matches(_ query: String, in candidates: [Candidate], bindings: [ShortcutBinding]) -> [Candidate] {
        let words = query.split(separator: " ").map { String($0) }
        guard !words.isEmpty else { return [] }
        return candidates.filter { candidate in
            let keys = bindings.filter { $0.command == candidate.command }.flatMap { [$0.combo.displayString, $0.combo.description] }
            let haystack = ([candidate.title, candidate.command.text] + keys).joined(separator: " ")
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
