// SPDX-License-Identifier: GPL-3.0-or-later
//
//  Signal.swift
//  TilingBud
//
//  A signal runs a shell command when something happens to windows, spaces, displays or apps (yabai's signals).
//  Signals come only from `[[signal]]` entries of the configuration file; the command server only lists them.
//  The window and space events are the differences between two snapshots of the store, so a change is reported once,
//  whichever source delivered it, and the windows open at the start are no events.
//

import Foundation

nonisolated struct Signal: Equatable {

    enum Event: String, CaseIterable {
        case windowCreated = "window_created"
        case windowDestroyed = "window_destroyed"
        case windowFocused = "window_focused"
        case windowMoved = "window_moved"
        case windowResized = "window_resized"
        case windowMinimized = "window_minimized"
        case windowDeminimized = "window_deminimized"
        case spaceChanged = "space_changed"
        case spaceCreated = "space_created"
        case spaceDestroyed = "space_destroyed"
        case displayAdded = "display_added"
        case displayRemoved = "display_removed"
        case displayChanged = "display_changed"
        case appLaunched = "app_launched"
        case appTerminated = "app_terminated"
        case appActivated = "app_activated"
        case appHidden = "app_hidden"
        case appShown = "app_shown"
        case missionControlEntered = "mission_control_entered"
        case missionControlLeft = "mission_control_left"
        case systemWoke = "system_woke"

        /// Window and app events can be limited to apps and titles; the others ignore the filters
        var hasApp: Bool { rawValue.hasPrefix("window_") || rawValue.hasPrefix("app_") }

        /// The event's name in Settings
        var title: String {
            switch self {
            case .windowCreated: return String(localized: "Window Created")
            case .windowDestroyed: return String(localized: "Window Closed")
            case .windowFocused: return String(localized: "Window Focused")
            case .windowMoved: return String(localized: "Window Moved")
            case .windowResized: return String(localized: "Window Resized")
            case .windowMinimized: return String(localized: "Window Minimized")
            case .windowDeminimized: return String(localized: "Window Restored from the Dock")
            case .spaceChanged: return String(localized: "Space Changed")
            case .spaceCreated: return String(localized: "Space Added")
            case .spaceDestroyed: return String(localized: "Space Removed")
            case .displayAdded: return String(localized: "Display Connected")
            case .displayRemoved: return String(localized: "Display Disconnected")
            case .displayChanged: return String(localized: "Display Focused")
            case .appLaunched: return String(localized: "App Started")
            case .appTerminated: return String(localized: "App Quit")
            case .appActivated: return String(localized: "App Activated")
            case .appHidden: return String(localized: "App Hidden")
            case .appShown: return String(localized: "App Shown")
            case .missionControlEntered: return String(localized: "Mission Control Opened")
            case .missionControlLeft: return String(localized: "Mission Control Closed")
            case .systemWoke: return String(localized: "Mac Woke")
            }
        }
    }

    var event: Event
    /// The shell command, run through the user's login shell
    var action: String
    var label: String?
    var app: String?
    var exceptApps: [String] = []
    /// Regular expression on the window title
    var title: String?
    var exceptTitle: String?
    /// Line of the `[[signal]]` header in the file
    var line: Int

    static let keys: Set<String> = ["event", "action", "label", "app", "except_apps", "title", "except_title"]

    /// Whether the signal runs for an occurrence of its event: the filters as a window rule reads them
    func matches(_ occurrence: SignalOccurrence) -> Bool {
        guard occurrence.event == event else { return false }
        guard event.hasApp else { return true }
        var filter = WindowRule(line: line)
        filter.app = app
        filter.titlePattern = title
        filter.exceptApps = exceptApps
        filter.exceptTitle = exceptTitle
        return filter.matches(RuleContext(app: occurrence.app ?? "", bundleID: occurrence.bundleID, title: occurrence.title ?? ""))
    }
}

/// One thing that happened, with the values a signal's command gets
nonisolated struct SignalOccurrence: Equatable {
    var event: Signal.Event
    var windowID: Int?
    var pid: Int?
    var spaceIndex: Int?
    var spaceID: Int?
    var recentSpaceIndex: Int?
    var displayIndex: Int?
    /// The display's identifier (uuid)
    var displayID: String?
    /// For the filters only: never passed to the command and never logged
    var app: String?
    var bundleID: String?
    var title: String?

    /// The environment of the signal's command; titles and paths stay out
    var environment: [String: String] {
        var values = ["TILINGBUD_EVENT": event.rawValue]
        func put(_ key: String, _ value: CustomStringConvertible?) { if let value { values[key] = value.description } }
        put("TILINGBUD_WINDOW_ID", windowID)
        put("TILINGBUD_PROCESS_ID", pid)
        put("TILINGBUD_SPACE_INDEX", spaceIndex)
        put("TILINGBUD_SPACE_ID", spaceID)
        put("TILINGBUD_RECENT_SPACE_INDEX", recentSpaceIndex)
        put("TILINGBUD_DISPLAY_INDEX", displayIndex)
        put("TILINGBUD_DISPLAY_ID", displayID)
        return values
    }

    /// An event of a window, with its space and display in the snapshot
    static func occurrence(_ event: Signal.Event, _ window: Window, in snapshot: SpaceSnapshot) -> SignalOccurrence {
        let space = snapshot.spaces.first { $0.id == window.space }
        return SignalOccurrence(event: event, windowID: window.id, pid: window.pid, spaceIndex: space?.index, spaceID: space?.id,
                                displayIndex: space?.display, displayID: space?.displayIdentifier, app: window.app, title: window.title)
    }

    /// The window and space events between two snapshots, in the order created, destroyed, then the changes. A window
    /// that only moved or changed its size is no new snapshot: those events come from its frame events
    /// (`SignalController.windowFrameChanged`).
    static func between(_ old: SpaceSnapshot, _ new: SpaceSnapshot) -> [SignalOccurrence] {
        var occurrences: [SignalOccurrence] = []
        let oldWindows = Dictionary(old.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newWindows = Dictionary(new.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for window in new.windows where oldWindows[window.id] == nil { occurrences.append(occurrence(.windowCreated, window, in: new)) }
        for window in old.windows where newWindows[window.id] == nil { occurrences.append(occurrence(.windowDestroyed, window, in: old)) }
        for window in new.windows {
            guard let before = oldWindows[window.id] else { continue }
            // Only a window going to the Dock from the screen or back counts: a hidden app or a switch of spaces
            // also takes a window off the screen
            if before.state == .shown && window.state == .minimized {
                occurrences.append(occurrence(.windowMinimized, window, in: new))
            } else if before.state == .minimized && window.state == .shown {
                occurrences.append(occurrence(.windowDeminimized, window, in: new))
            }
        }
        if let focused = new.focusedWindow, focused.id != old.focusedWindow?.id {
            occurrences.append(occurrence(.windowFocused, focused, in: new))
        }

        let oldSpaces = Set(old.spaces.map(\.id)), newSpaces = Set(new.spaces.map(\.id))
        func spaceOccurrence(_ event: Signal.Event, _ space: Space) -> SignalOccurrence {
            SignalOccurrence(event: event, spaceIndex: space.index, spaceID: space.id, displayIndex: space.display, displayID: space.displayIdentifier)
        }
        for space in new.spaces where !oldSpaces.contains(space.id) { occurrences.append(spaceOccurrence(.spaceCreated, space)) }
        for space in old.spaces where !newSpaces.contains(space.id) { occurrences.append(spaceOccurrence(.spaceDestroyed, space)) }
        if let focused = new.focusedSpace, focused.id != old.focusedSpace?.id {
            var changed = spaceOccurrence(.spaceChanged, focused)
            changed.recentSpaceIndex = old.focusedSpace?.index
            occurrences.append(changed)
        }

        // Displays by their identifier, numbered as `display` in `query --spaces`
        func displays(_ snapshot: SpaceSnapshot) -> [String: Int] {
            Dictionary(snapshot.spaces.compactMap { space in space.displayIdentifier.map { ($0.uppercased(), space.display) } },
                       uniquingKeysWith: { first, _ in first })
        }
        let oldDisplays = displays(old), newDisplays = displays(new)
        for (id, index) in newDisplays where oldDisplays[id] == nil {
            occurrences.append(SignalOccurrence(event: .displayAdded, displayIndex: index, displayID: id))
        }
        for (id, index) in oldDisplays where newDisplays[id] == nil {
            occurrences.append(SignalOccurrence(event: .displayRemoved, displayIndex: index, displayID: id))
        }
        if let focused = new.focusedSpace?.displayIdentifier, let before = old.focusedSpace?.displayIdentifier,
           focused.caseInsensitiveCompare(before) != .orderedSame {
            occurrences.append(SignalOccurrence(event: .displayChanged, displayIndex: new.focusedSpace?.display, displayID: focused))
        }
        return occurrences
    }
}

nonisolated enum SignalParser {

    /// Reads the `[[signal]]` entries; a bad entry is reported with its line and left out
    static func parse(_ document: TOMLDocument) -> (signals: [Signal], issues: [ConfigIssue]) {
        var signals: [Signal] = []
        var issues: [ConfigIssue] = []
        for table in document.arrayTables("signal") {
            var event: Signal.Event?
            var action: String?
            var signal = Signal(event: .windowCreated, action: "", line: table.line)
            var valid = true
            func fail(_ line: Int, _ message: LocalizedStringResource) { issues.append(ConfigIssue(line: line, message: message)); valid = false }

            for entry in table.entries {
                switch entry.key {
                case "event":
                    if let found = entry.value.stringValue.flatMap(Signal.Event.init(rawValue:)) {
                        event = found
                    } else {
                        fail(entry.line, "event must be one of \(Signal.Event.allCases.map(\.rawValue).joined(separator: ", "))")
                    }
                case "action":
                    if let text = entry.value.stringValue, !text.trimmingCharacters(in: .whitespaces).isEmpty { action = text } else { fail(entry.line, "action must be a shell command") }
                case "label": if let text = entry.value.stringValue, !text.isEmpty { signal.label = text } else { fail(entry.line, "label must be a non-empty text") }
                case "app": if let text = entry.value.stringValue, !text.isEmpty { signal.app = text } else { fail(entry.line, "app must be a non-empty text") }
                case "except_apps":
                    if let names = entry.value.stringArray, !names.isEmpty, !names.contains(where: \.isEmpty) {
                        signal.exceptApps = names
                    } else {
                        fail(entry.line, "except_apps must be a list of app names or bundle identifiers, e.g. [\"Xcode\"]")
                    }
                case "title", "except_title":
                    if let pattern = entry.value.stringValue, !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil {
                        if entry.key == "title" { signal.title = pattern } else { signal.exceptTitle = pattern }
                    } else {
                        fail(entry.line, "\(entry.key) must be a valid regular expression")
                    }
                default:
                    fail(entry.line, "unknown key \(entry.key) in [[signal]]; known: \(Signal.keys.sorted().joined(separator: ", "))")
                }
            }
            if valid, event == nil { fail(table.line, "a signal needs an event") }
            if valid, action == nil { fail(table.line, "a signal needs an action: the shell command it runs") }
            guard valid, let event, let action else { continue }
            signal.event = event
            signal.action = action
            signals.append(signal)
        }
        return (signals, issues)
    }
}

/// The values of the signal form in Settings, turned into the entries written to the file
nonisolated struct SignalDraft: Equatable {
    var event = Signal.Event.spaceChanged
    var action = ""
    var label = ""
    var app = ""
    /// `except_apps`, comma separated
    var exceptApps = ""
    var title = ""
    var exceptTitle = ""

    init() {}

    init(signal: Signal) {
        event = signal.event
        action = signal.action
        label = signal.label ?? ""
        app = signal.app ?? ""
        exceptApps = signal.exceptApps.joined(separator: ", ")
        title = signal.title ?? ""
        exceptTitle = signal.exceptTitle ?? ""
    }

    /// The entries, or what is missing; the filters only for window and app events
    func entries() -> Result<[(key: String, value: TOMLValue)], SignalDraftError> {
        let command = action.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return .failure(.noAction) }
        var entries: [(key: String, value: TOMLValue)] = [("event", .string(event.rawValue)), ("action", .string(command))]
        let name = label.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { entries.append(("label", .string(name))) }
        guard event.hasApp else { return .success(entries) }
        let appName = app.trimmingCharacters(in: .whitespaces)
        if !appName.isEmpty { entries.append(("app", .string(appName))) }
        let excepted = exceptApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !excepted.isEmpty { entries.append(("except_apps", .array(excepted.map(TOMLValue.string)))) }
        for (key, value) in [("title", title), ("except_title", exceptTitle)] {
            let pattern = value.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty else { continue }
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { return .failure(.invalidTitle) }
            entries.append((key, .string(pattern)))
        }
        return .success(entries)
    }
}

nonisolated enum SignalDraftError: Error, Equatable {
    case noAction
    case invalidTitle

    var message: String {
        switch self {
        case .noAction: return String(localized: "Enter the shell command the signal runs.")
        case .invalidTitle: return String(localized: "The window title is not a valid regular expression.")
        }
    }
}
