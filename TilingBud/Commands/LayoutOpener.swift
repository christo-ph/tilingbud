// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutOpener.swift
//  TilingBud
//
//  Opens what the free places of a saved layout wait for: one window per place
//  and one place after the other, each waiting for its window, so two places of one app get two windows. An app that
//  does not run starts with the place's project, document or link (as `app --open` does). A place with a project
//  opens it in a window of its own first and its file in that window. A running app gets a new window
//  through the "New Window" entry of its menu, without coming to the front (which would show the space of its other
//  windows), and the document is opened into it. An app without such an entry (Reminders) brings its one window over.
//  Every window is brought to the layout's space, where it takes its place as any window that appears does.
//

import Foundation
import os

@MainActor
struct LayoutOpener {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")

    var apps: AppLauncher
    /// The windows of an app now, read from the desktop again
    var windowsOfApp: (pid_t) async -> Set<Int>
    /// Chooses the "New Window" entry of an app's menu; false when it has none
    var openNewWindow: (pid_t) -> Bool
    var closeWindow: (Int) async throws -> Void
    /// Gives the place of a window the opener made to the window the app opened its document in, before the first is
    /// closed: the document's window would join beside the others for a moment and keep that spot
    var handOver: (_ from: Int, _ to: Int) -> Void
    /// Whether a window is on the layout's space
    var isHere: (Int) -> Bool
    /// Moves a window to the layout's space when it is elsewhere; false when it is not there afterwards
    var bringHere: (Int) async -> Bool
    var timing = Timing()

    /// How long the opener waits; tests shorten it
    struct Timing {
        /// Time between two looks at the desktop while waiting
        var step: Duration = .milliseconds(250)
        /// How long an app that starts may take for its first window
        var start: Duration = .seconds(10)
        /// How long a running app may take for a new window
        var window: Duration = .seconds(3)
        /// How long an app may take to open a document in a window of its own instead of the new one
        var ownWindow: Duration = .seconds(1)
    }

    /// What opening did, by the apps of the places
    struct Report: Equatable {
        var opened: [String] = []
        /// Apps whose one window came over from another space
        var broughtOver: [String] = []
        var notOpened: [String] = []
    }

    private enum Outcome {
        case opened, broughtOver, notOpened
    }

    /// Opens a window for every place
    func open(_ places: [PlaceMatch]) async -> Report {
        var report = Report()
        for place in places {
            let outcome = await open(place)
            Self.logger.info("opening a place of \(place.app, privacy: .public): \(String(describing: outcome), privacy: .public)")
            switch outcome {
            case .opened: report.opened.append(place.app)
            case .broughtOver: report.broughtOver.append(place.app)
            case .notOpened: report.notOpened.append(place.app)
            }
        }
        return report
    }

    private func open(_ place: PlaceMatch) async -> Outcome {
        guard let app = apps.find(place.appKey) else {
            Self.logger.info("\(place.app, privacy: .public) is not installed")
            return .notOpened
        }
        guard let pid = app.pid else { return await start(app.url, place) ? .opened : .notOpened }
        let before = await windowsOfApp(pid)
        // A project or folder opens in a window of its own (Finder, an editor, a terminal); a new window from the menu
        // first would stay behind empty, or as an empty tab when the system prefers tabs. The file opens in the
        // project's window then.
        let folder = place.projectOpening ?? (place.isFolder ? place.opening : nil)
        if let folder, (try? await apps.open(app.url, folder)) != nil,
           let own = await newWindow(of: pid, besides: before, within: timing.window) {
            if place.project != nil, place.opensDocument { try? await apps.open(app.url, place.opening) }
            return await bringHere(own) ? .opened : .notOpened
        }
        guard openNewWindow(pid) else {
            Self.logger.info("\(place.app, privacy: .public) has no New Window entry; \(before.count, privacy: .public) window(s), any here: \(before.contains(where: isHere), privacy: .public)")
            // Without a "New Window" entry: an app without windows opens one when it is opened again, an app with one
            // window brings it over
            if before.isEmpty { return await start(app.url, place) ? .opened : .notOpened }
            guard before.count == 1, let only = before.first, !isHere(only) else { return .notOpened }
            return await bringHere(only) ? .broughtOver : .notOpened
        }
        guard let fresh = await newWindow(of: pid, besides: before, within: timing.window) else {
            Self.logger.info("\(place.app, privacy: .public) showed no new window after New Window")
            return .notOpened
        }
        guard await bringHere(fresh) else {
            Self.logger.info("\(place.app, privacy: .public): new window \(fresh, privacy: .public) could not be brought to the space")
            return .notOpened
        }
        guard place.opensDocument else { return .opened }
        do {
            try await apps.open(app.url, place.opening)
        } catch {
            Self.logger.info("\(place.app, privacy: .public) did not open the place's document: \(error.localizedDescription, privacy: .public)")
            return .notOpened
        }
        // An editor opens a folder in a window of its own and leaves the new window empty, so does Finder
        if let own = await newWindow(of: pid, besides: before.union([fresh]), within: timing.ownWindow) {
            handOver(fresh, own)
            try? await closeWindow(fresh)
            return await bringHere(own) ? .opened : .notOpened
        }
        return .opened
    }

    /// Starts an app with the place's project or document (or opens a running app again) and waits for its first
    /// window; a project's file then opens in it
    private func start(_ url: URL, _ place: PlaceMatch) async -> Bool {
        do {
            try await apps.open(url, place.projectOpening ?? place.opening)
        } catch {
            return false
        }
        let deadline = ContinuousClock.now + timing.start
        while ContinuousClock.now < deadline {
            if let pid = apps.find(place.appKey)?.pid, let first = await windowsOfApp(pid).min() {
                if place.project != nil, place.opensDocument { try? await apps.open(url, place.opening) }
                return await bringHere(first)
            }
            try? await Task.sleep(for: timing.step)
        }
        return false
    }

    private func newWindow(of pid: pid_t, besides known: Set<Int>, within timeout: Duration) async -> Int? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let fresh = await windowsOfApp(pid).subtracting(known).min() { return fresh }
            guard ContinuousClock.now < deadline else { return nil }
            try? await Task.sleep(for: timing.step)
        }
    }
}
