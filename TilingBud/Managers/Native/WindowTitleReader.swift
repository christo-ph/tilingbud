// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowTitleReader.swift
//  TilingBud
//
//  Window titles of other apps. The window server only reports them with the Screen
//  Recording permission; without it the titles are read through Accessibility, in the
//  background, and kept in a cache the snapshots draw from.
//

import Foundation
import ApplicationServices

/// Thread-safe store of window titles by window ID.
nonisolated final class WindowTitleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var titles: [Int: String] = [:]

    func title(for windowID: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return titles[windowID]
    }

    /// Adds or replaces titles.
    /// - Returns: True if anything changed
    @discardableResult
    func update(_ new: [Int: String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var changed = false
        for (id, title) in new where titles[id] != title {
            titles[id] = title
            changed = true
        }
        return changed
    }

    /// Forgets titles of windows that no longer exist.
    func prune(keeping ids: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        titles = titles.filter { ids.contains($0.key) }
    }

    /// IDs among `ids` that have no cached title.
    func missing(from ids: [Int]) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        return ids.filter { titles[$0] == nil }
    }
}

nonisolated enum AXTitleReader {

    /// Titles of the windows each app lists (the windows on the current space), one app per
    /// task, each app limited by `timeout` seconds per call.
    static func readListedTitles(pids: Set<Int>, api: SkyLightAPI, timeout: Float = 0.2) -> [Int: String] {
        guard let getWindow = api.axUIElementGetWindow, AXIsProcessTrusted() else { return [:] }
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        let targets = pids.filter { $0 != ownPid }.sorted()

        let lock = NSLock()
        var result: [Int: String] = [:]
        DispatchQueue.concurrentPerform(iterations: targets.count) { index in
            let app = AXUIElementCreateApplication(pid_t(targets[index]))
            AXUIElementSetMessagingTimeout(app, timeout)
            guard let windows: [AXUIElement] = AXWindowAccess.attribute(kAXWindowsAttribute, of: app) else { return }
            var found: [Int: String] = [:]
            for window in windows {
                var id: UInt32 = 0
                guard getWindow(window, &id) == .success,
                      let title: String = AXWindowAccess.attribute(kAXTitleAttribute, of: window), !title.isEmpty else { continue }
                found[Int(id)] = title
            }
            lock.lock(); result.merge(found) { _, new in new }; lock.unlock()
        }
        return result
    }

    /// Title of one window that may be on another space; slower (element search), so callers
    /// limit how many they ask for.
    static func readTitle(windowID: Int, pid: Int, api: SkyLightAPI) -> String? {
        guard let element = AXWindowAccess.element(forWindowID: windowID, pid: pid, api: api),
              let title: String = AXWindowAccess.attribute(kAXTitleAttribute, of: element), !title.isEmpty else { return nil }
        return title
    }
}

/// What the UI shows for a window whose title is unknown.
nonisolated enum WindowDisplay {
    static func title(of window: Window) -> String {
        window.title.isEmpty ? window.app : window.title
    }
}
