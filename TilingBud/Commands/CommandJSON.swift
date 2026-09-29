// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandJSON.swift
//  TilingBud
//
//  The JSON documents of the `query` commands. The field names are a contract with scripts, so they are
//  written by these mirror types and never by encoding the internal models (a rename there cannot change them).
//

import AppKit

enum CommandJSON {

    struct SpaceDocument: Encodable, Equatable {
        let id: Int
        /// Position over all displays (Mission Control's order)
        let index: Int
        /// Number on its display, as Mission Control counts and commands take it
        let position: Int
        let label: String
        let display: Int
        /// The layout the space is arranged in (`off`, `bsp`, `main`, `stacked`, the names `space --layout` takes), or
        /// `fullscreen`
        let type: String
        let focused: Bool
        let visible: Bool
        let windows: [Int]
    }

    struct DisplayDocument: Encodable, Equatable {
        /// The display's id in the window server (`CGDirectDisplayID`); changes when it is plugged in again
        let id: Int
        /// The number commands take (`display --focus 2`) and `display` in `query --spaces`
        let index: Int
        let uuid: String
        let name: String
        /// In points from the top left of the main display
        let frame: FrameDocument
        /// The `index` of each of its spaces
        let spaces: [Int]
        let focused: Bool
    }

    /// What the window server and AppKit tell about a connected display
    struct DisplayDescription: Equatable {
        let id: Int
        let name: String
        let frame: CGRect

        static func connected(uuid: String) -> DisplayDescription? {
            for screen in NSScreen.screens {
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                      let created = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
                      (CFUUIDCreateString(nil, created) as String).caseInsensitiveCompare(uuid) == .orderedSame else { continue }
                return DisplayDescription(id: number.intValue, name: screen.localizedName, frame: CGDisplayBounds(number.uint32Value))
            }
            return nil
        }
    }

    struct FrameDocument: Encodable, Equatable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }

    struct WindowDocument: Encodable, Equatable {
        let id: Int
        let pid: Int
        let app: String
        let title: String
        let space: Int
        let frame: FrameDocument
        let focused: Bool
        /// `WindowState`: shown, minimized, appHidden, hidesWithApp or otherSpace
        let state: String
        /// Not arranged by its space's layout; null where the space has none (layout `off`, full screen)
        let floating: Bool?
        let sticky: Bool
        /// Only for a window on another level than normal windows (`query --windows --all`), which TilingBud leaves alone
        let level: Int?

        private enum CodingKeys: String, CodingKey { case id, pid, app, title, space, frame, focused, state, floating, sticky, level }

        /// `floating` is always there, null where the layout has no answer; `level` only where it applies
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(pid, forKey: .pid)
            try container.encode(app, forKey: .app)
            try container.encode(title, forKey: .title)
            try container.encode(space, forKey: .space)
            try container.encode(frame, forKey: .frame)
            try container.encode(focused, forKey: .focused)
            try container.encode(state, forKey: .state)
            try container.encode(floating, forKey: .floating)
            try container.encode(sticky, forKey: .sticky)
            try container.encodeIfPresent(level, forKey: .level)
        }
    }

    struct ShortcutDocument: Encodable, Equatable {
        /// The combination as written in the file
        let keys: String
        /// What it runs, as written (`run: …` for a shell command, steps separated by `; `)
        let action: String
        let line: Int
        /// The mode it belongs to, null for `[shortcuts]`
        let mode: String?

        private enum CodingKeys: String, CodingKey { case keys, action, line, mode }

        /// `mode` is written as null rather than left out, so scripts can read it without checking
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(keys, forKey: .keys)
            try container.encode(action, forKey: .action)
            try container.encode(line, forKey: .line)
            try container.encode(mode, forKey: .mode)
        }
    }

    struct ShortcutsDocument: Encodable, Equatable {
        /// The mode that is on, null for the shortcuts of `[shortcuts]`
        let mode: String?
        let modes: [String]
        let shortcuts: [ShortcutDocument]

        private enum CodingKeys: String, CodingKey { case mode, modes, shortcuts }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(mode, forKey: .mode)
            try container.encode(modes, forKey: .modes)
            try container.encode(shortcuts, forKey: .shortcuts)
        }
    }

    /// How a feature works stays out: that is for `doctor`
    struct CapabilityDocument: Encodable, Equatable {
        let available: Bool
        /// What the user can do when it is not available, if anything
        let reason: String?
    }

    /// The bindings of `[shortcuts]` and of every mode, and the mode that is on
    static func shortcuts(_ bindings: [ShortcutBinding], modes: [ShortcutMode], active: String?) throws -> Data {
        func document(_ binding: ShortcutBinding, mode: String?) -> ShortcutDocument {
            ShortcutDocument(keys: binding.key, action: binding.action.text, line: binding.line, mode: mode)
        }
        return try encode(ShortcutsDocument(
            mode: active, modes: modes.map(\.name),
            shortcuts: bindings.map { document($0, mode: nil) } + modes.flatMap { mode in mode.bindings.map { document($0, mode: mode.name) } }))
    }

    /// All spaces; `layoutMode` gives the layout each space is arranged in, else the space's type is reported
    static func spaces(_ snapshot: SpaceSnapshot, layoutMode: ((Space) -> LayoutMode)? = nil) throws -> Data {
        try encode(snapshot.spaces.sorted { ($0.display, $0.index) < ($1.display, $1.index) }.map { space in
            let type = space.type == .fullscreen ? space.type.rawValue : layoutMode.map { $0(space).rawValue } ?? space.type.rawValue
            return SpaceDocument(id: space.id, index: space.index, position: space.number, label: space.label, display: space.display, type: type,
                          focused: space.hasFocus, visible: space.isVisible, windows: snapshot.windows(forSpace: space.id).map(\.id))
        })
    }

    /// The displays that have spaces, by their number; a display AppKit does not know (being plugged out) has an empty
    /// name and frame
    static func displays(_ snapshot: SpaceSnapshot, describe: (String) -> DisplayDescription?) throws -> Data {
        let byDisplay = Dictionary(grouping: snapshot.spaces, by: \.display)
        return try encode(byDisplay.keys.sorted().map { number in
            let spaces = byDisplay[number]!.sorted { $0.index < $1.index }
            let uuid = spaces.compactMap(\.displayIdentifier).first ?? ""
            let description = describe(uuid)
            let frame = description?.frame ?? .zero
            return DisplayDocument(id: description?.id ?? 0, index: number, uuid: uuid, name: description?.name ?? "",
                                   frame: FrameDocument(x: frame.minX, y: frame.minY, w: frame.width, h: frame.height),
                                   spaces: spaces.map(\.index), focused: spaces.contains(where: \.hasFocus))
        })
    }

    /// All windows, or those of one space plus the sticky ones (shown on every space). `floating` is "not
    /// arranged by the layout" (`LayoutManager.isArranged`), null where the layout has no answer.
    /// `otherLevel` are the windows on another level, listed after the others
    static func windows(_ snapshot: SpaceSnapshot, space spaceID: Int?, isArranged: ((Window) -> Bool?)? = nil,
                        otherLevel: [(window: Window, level: Int)] = []) throws -> Data {
        let windows = spaceID.map { snapshot.windows(forSpace: $0) } ?? snapshot.windows
        let others = otherLevel.filter { spaceID == nil || $0.window.space == spaceID || $0.window.isSticky }
        return try encode(windows.map { windowDocument($0, isArranged: isArranged) }
                          + others.map { windowDocument($0.window, level: $0.level) })
    }

    /// Every capability by its name; one that is not reported is listed as not available
    static func capabilities(_ statuses: [Capability: CapabilityStatus]) throws -> Data {
        var documents: [String: CapabilityDocument] = [:]
        for capability in Capability.allCases {
            let status = statuses[capability] ?? .unavailable(code: .backendUnsupported, advice: "Not reported")
            documents[capability.rawValue] = CapabilityDocument(available: status.isAvailable, reason: status.advice?.english)
        }
        return try encode(documents)
    }

    /// The window rules in file order, each with its index (what `rules --remove` takes), the line of its header and its
    /// entries as written
    static func rules(_ rules: [WindowRule], in text: String) throws -> Data {
        let tables = Dictionary(TOMLLite.parse(text).arrayTables("rule").map { ($0.line, $0) }, uniquingKeysWith: { first, _ in first })
        let documents: [[String: Any]] = rules.enumerated().map { index, rule in
            let entries = tables[rule.line]?.entries ?? []
            return ["index": index + 1, "line": rule.line,
                    "entries": Dictionary(entries.map { ($0.key, jsonValue($0.value)) }, uniquingKeysWith: { first, _ in first })]
        }
        return try JSONSerialization.data(withJSONObject: documents, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    struct SignalDocument: Encodable, Equatable {
        /// Position in the file, from 1
        let index: Int
        let line: Int
        let event: String
        let action: String
        let label: String?
        let app: String?
        let exceptApps: [String]
        let title: String?
        let exceptTitle: String?

        private enum CodingKeys: String, CodingKey {
            case index, line, event, action, label, app, title
            case exceptApps = "except_apps"
            case exceptTitle = "except_title"
        }
    }

    /// The signals in file order
    static func signals(_ signals: [Signal]) throws -> Data {
        try encode(signals.enumerated().map { index, signal in
            SignalDocument(index: index + 1, line: signal.line, event: signal.event.rawValue, action: signal.action, label: signal.label,
                           app: signal.app, exceptApps: signal.exceptApps, title: signal.title, exceptTitle: signal.exceptTitle)
        })
    }

    private static func jsonValue(_ value: TOMLValue) -> Any {
        switch value {
        case .string(let text): return text
        case .integer(let number): return number
        case .double(let number): return number
        case .bool(let flag): return flag
        case .array(let items): return items.map(jsonValue)
        case .table(let table): return table.mapValues(jsonValue)
        }
    }

    /// The objects of a JSON array narrowed to `fields` (yabai's `query --windows id,app`); all fields when empty
    static func selecting(_ fields: [String], from array: Data) throws -> Data {
        guard !fields.isEmpty, let objects = try JSONSerialization.jsonObject(with: array) as? [[String: Any]] else { return array }
        let narrowed = objects.map { $0.filter { fields.contains($0.key) } }
        return try JSONSerialization.data(withJSONObject: narrowed, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    fileprivate static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

extension CommandJSON {

    /// `query --window`: what TilingBud sees of one window and what it does with it
    struct WindowInspection: Encodable, Equatable {
        struct Accessibility: Encodable, Equatable {
            let role: String?
            let subrole: String?
            let minimized: Bool
            let fullScreen: Bool
        }

        struct WindowServer: Encodable, Equatable {
            /// A top-level document window or modal dialog, not a popover, sheet, menu or panel (borders use it)
            let documentWindow: Bool
            let cornerRadius: Double?
        }

        struct Layout: Encodable, Equatable {
            /// The layout of the window's space (`off`, `bsp`, `main`, `stacked`)
            let mode: String
            /// Whether the layout places this window
            let arranged: Bool
            /// Why it is arranged or left alone
            let reason: String
        }

        struct Rules: Encodable, Equatable {
            /// Lines of the `[[rule]]` entries that match, in file order
            let lines: [Int]
            let floating: Bool?
            /// A space number, or a space name as a string
            let space: SpaceTarget?
            let allSpaces: Bool?
            let alwaysOnTop: Bool?
        }

        let window: WindowDocument
        let bundle: String?
        /// The number of the window's space
        let spaceIndex: Int?
        /// Nil when Accessibility could not read the window
        let accessibility: Accessibility?
        /// Nil when the window server query is not available
        let windowServer: WindowServer?
        let layout: Layout
        let rules: Rules
    }

    static func windowDocument(_ window: Window, isArranged: ((Window) -> Bool?)? = nil, level: Int? = nil) -> WindowDocument {
        WindowDocument(id: window.id, pid: window.pid, app: window.app, title: window.title, space: window.space,
                       frame: FrameDocument(x: window.frame.x, y: window.frame.y, w: window.frame.w, h: window.frame.h),
                       focused: window.hasFocus, state: window.state.rawValue,
                       floating: isArranged?(window).map { !$0 }, sticky: window.isSticky, level: level)
    }

    static func inspection(_ inspection: WindowInspection) throws -> Data {
        try encode(inspection)
    }
}

/// A rule's space in JSON: its number as a number, its name as a string
extension SpaceTarget: Encodable {
    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if case .index(let number) = self { try container.encode(number) } else { try container.encode(text) }
    }
}
