// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SnapshotReader.swift
//  TilingBud
//
//  Reads spaces and windows from the window server and the front app's focused window from Accessibility, off the
//  main thread: a starting app answers slowly, and a read on the main thread held
//  up the menu bar and the layout pass behind it.
//

import Foundation
import CoreGraphics

nonisolated struct SnapshotReader: @unchecked Sendable {

    enum Reading {
        /// No space listing: the backend shows the on-screen windows on one pseudo-space
        case unavailable
        /// The space listing could not be parsed
        case unreadable(String)
        case read(listed: [ListedSpace], windows: [Window])
    }

    /// Longest wait for the front app's focused window
    static let focusTimeout: Float = 0.05

    let source: WindowServerSource
    let api: SkyLightAPI
    /// Facts of a window or app that rarely change, remembered for a few seconds between reads
    var facts = SnapshotFacts()
    /// The window rules, for those with `list = true`
    var rules: [WindowRule] = []
    /// Windows the user chose to arrange in Settings although they would be left out, until they close
    var arranged: Set<Int> = []

    /// - Parameters:
    ///   - mapsWindows: Whether windows can be mapped to spaces; without it the spaces have no windows
    ///   - frontmostPid: The front app, read by the caller (`NSWorkspace` belongs to the main thread)
    func read(mapsWindows: Bool, frontmostPid: Int?) -> Reading {
        guard let raw = source.displaySpaces() else { return .unavailable }
        let displays: [RawDisplay]
        do {
            displays = try SpaceListing.parse(raw)
        } catch {
            return .unreadable(error.localizedDescription)
        }

        var activeSpaceIDs: [String: Int] = [:]
        for display in displays {
            if let id = source.currentSpace(ofDisplay: display.identifier) { activeSpaceIDs[display.identifier] = id }
        }
        let listed = SpaceListing.build(
            displays: displays,
            activeSpaceIDs: activeSpaceIDs,
            focusedDisplayIdentifier: source.focusedDisplayIdentifier())
        guard mapsWindows else { return .read(listed: listed, windows: []) }

        let infos = source.allWindowInfos()
        // "Arrange" and a rule with `list = true` can list windows on the levels up to the Dock's: their spaces are read too then
        let listing = !arranged.isEmpty || rules.contains { $0.list == true }
        let candidateIDs = infos.compactMap { info -> Int? in
            guard let level = info[kCGWindowLayer as String] as? Int,
                  WindowMapping.listedLevels.contains(level) || (listing && level < WindowMapping.ruleLevelLimit) else { return nil }
            return info[kCGWindowNumber as String] as? Int
        }
        let spacesByWindow = source.spaceIDs(forWindows: candidateIDs)
        // A starting app answered in 140 to 440 ms, others in under 1 ms; without an answer the window mapping takes
        // the app's frontmost window, which is the new one
        // macos-behavior: starting-app-answers-slowly
        let focused = frontmostPid.flatMap { AXWindowAccess.focusedWindowID(pid: $0, api: api, timeout: Self.focusTimeout) }
        let windows = WindowMapping.buildWindows(
            infos: infos,
            spaces: listed,
            spaceIDsForWindow: { spacesByWindow[$0] ?? [] },
            frontmostPid: frontmostPid,
            focusedWindowID: focused,
            ownPid: Int(ProcessInfo.processInfo.processIdentifier),
            isRegularApp: { pid in facts.isRegularApp(pid) { source.isRegularApplication(pid: pid) } },
            isHiddenApp: { source.isHiddenApplication(pid: $0) },
            isHelperWindow: { id, level in
                let ignoringCycle = level == WindowMapping.belowNormalLevel
                return !facts.isTopLevel(id, ignoringCycle: ignoringCycle) {
                    source.isTopLevel(windowID: id, ignoringCycle: ignoringCycle)
                }
            },
            admitted: { [rules, arranged] id, pid, app, title in
                arranged.contains(id) || WindowRule.lists(rules, pid: pid, app: app, title: title)
            },
            isAttached: { source.isAttached(windowID: $0) })
        return .read(listed: listed, windows: windows)
    }

    /// Windows of regular apps on another level than normal windows, with their level, for `query --windows --all`:
    /// TilingBud neither lists nor arranges them. An app can put its window there for a while (Claude's main window
    /// was on level -1 until it was chosen in the Dock)
    func otherLevelWindows() -> [(window: Window, level: Int)] {
        guard case .read(let listed, _) = read(mapsWindows: false, frontmostPid: nil) else { return [] }
        let infos = source.allWindowInfos()
        var levels: [Int: Int] = [:]
        for info in infos {
            if let id = info[kCGWindowNumber as String] as? Int, let level = info[kCGWindowLayer as String] as? Int,
               !WindowMapping.listedLevels.contains(level) {
                levels[id] = level
            }
        }
        let spacesByWindow = source.spaceIDs(forWindows: Array(levels.keys))
        let windows = WindowMapping.buildWindows(
            infos: infos,
            spaces: listed,
            spaceIDsForWindow: { spacesByWindow[$0] ?? [] },
            frontmostPid: nil,
            ownPid: Int(ProcessInfo.processInfo.processIdentifier),
            isRegularApp: { source.isRegularApplication(pid: $0) },
            keepsLevel: { !WindowMapping.listedLevels.contains($0) })
        return windows.map { ($0, levels[$0.id] ?? 0) }
    }
}

/// Whether a process is a regular app and a window a window of its own, remembered for `lifetime`:
/// asked for every window on every read, they took most of a read's time (sampled:
/// the top-level query per window more than the space query), and they hardly ever change. An app that
/// turns into a regular one is seen within `lifetime`.
nonisolated final class SnapshotFacts: @unchecked Sendable {
    static let lifetime: TimeInterval = 5

    private let lock = NSLock()
    private var regularApps: [Int: (value: Bool, at: TimeInterval)] = [:]
    private var topLevel: [Int: (value: Bool, at: TimeInterval)] = [:]
    private var topLevelIgnoringCycle: [Int: (value: Bool, at: TimeInterval)] = [:]
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func isRegularApp(_ pid: Int, read: () -> Bool) -> Bool { remembered(&regularApps, pid, read) }

    func isTopLevel(_ windowID: Int, ignoringCycle: Bool = false, read: () -> Bool) -> Bool {
        ignoringCycle ? remembered(&topLevelIgnoringCycle, windowID, read) : remembered(&topLevel, windowID, read)
    }

    private func remembered(_ store: inout [Int: (value: Bool, at: TimeInterval)], _ key: Int, _ read: () -> Bool) -> Bool {
        let time = now()
        lock.lock()
        if let known = store[key], time - known.at < Self.lifetime {
            lock.unlock()
            return known.value
        }
        lock.unlock()
        let value = read()
        lock.lock()
        // Old entries go with the next fresh read, so closed windows and quit apps do not pile up
        store = store.filter { time - $0.value.at < Self.lifetime }
        store[key] = (value, time)
        lock.unlock()
        return value
    }
}
