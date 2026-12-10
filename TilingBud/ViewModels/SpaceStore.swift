// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceStore.swift
//  TilingBud
//
//  The single source of spaces and windows for every view. Refreshing happens here and
//  nowhere else: one snapshot per refresh, concurrent requests collapse into one follow-up
//  refresh, and views are only notified when the data actually changed.
//

import Foundation
import Combine
import os

@MainActor
final class SpaceStore: ObservableObject {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "store")

    /// Latest spaces and windows; only assigned when something changed.
    @Published private(set) var snapshot = SpaceSnapshot(spaces: [], windows: []) {
        didSet { noteHistory(from: oldValue) }
    }

    /// The space each display showed before its current one, by display number (`space --focus recent`)
    private(set) var previousShownSpace: [Int: Int] = [:]
    /// The display that had the focus before the current one (`display --focus recent`)
    private(set) var previousFocusedDisplay: Int?

    private func noteHistory(from old: SpaceSnapshot) {
        func shown(_ snapshot: SpaceSnapshot) -> [Int: Int] {
            Dictionary(snapshot.spaces.filter { $0.isVisible && $0.type != .fullscreen }.map { ($0.display, $0.id) },
                       uniquingKeysWith: { first, _ in first })
        }
        let before = shown(old), now = shown(snapshot)
        for (display, space) in now where before[display].map({ $0 != space }) == true {
            previousShownSpace[display] = before[display]
        }
        if let oldDisplay = old.focusedSpace?.display, let newDisplay = snapshot.focusedSpace?.display, oldDisplay != newDisplay {
            previousFocusedDisplay = oldDisplay
        }
    }

    /// True until the first refresh has completed (successfully or not).
    @Published private(set) var isLoading = true

    /// Message of the last failed refresh; nil after a successful one. The previous
    /// snapshot stays visible while an error is shown.
    @Published private(set) var error: String?

    private let manager: TilingManagerProtocol
    private var fingerprint: Int?
    private var structuralFingerprint: Int?
    private var lastPublish: TimeInterval = 0

    /// Titles can change several times per second (spinners in terminal titles); a change of titles
    /// alone is published at most this often. Everything else is published at once.
    private(set) var titleInterval: TimeInterval
    private let now: () -> TimeInterval
    /// TilingBud's own windows, added to every snapshot
    private let readOwnWindows: () -> [Window]

    /// Names for spaces (from the configuration); they replace the backend's labels.
    private(set) var spaceNaming = SpaceNaming()
    private var refreshing = false
    /// Counts the switches shown ahead of macOS; a read started before one describes the time before it
    private var switchesShown = 0
    /// A switch is shown and macOS has not finished it: reads would describe the time before it
    private var isSwitchShown = false
    private var refreshRequestedWhileBusy = false
    private var forceRequestedWhileBusy = false

    /// How long a window that drops out of a read while the window server still has it keeps its place
    var vanishGrace: Duration = .milliseconds(800)
    /// Whether the window server still has the window
    private let windowExists: (Int) -> Bool
    /// Windows carried over from the published snapshot while missing from reads, and since when (`now`)
    private var missingSince: [Int: TimeInterval] = [:]
    private var missingRecheck: Task<Void, Never>?

    /// - Parameters:
    ///   - titleInterval: Shortest time between publishes that only changed window titles
    ///   - now: Clock in seconds; tests supply their own
    init(
        manager: TilingManagerProtocol,
        titleInterval: TimeInterval = 2,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        readOwnWindows: @escaping () -> [Window] = { [] },
        windowExists: @escaping (Int) -> Bool
    ) {
        self.manager = manager
        self.titleInterval = titleInterval
        self.now = now
        self.readOwnWindows = readOwnWindows
        self.windowExists = windowExists
    }

    /// Changes how often title-only changes are published.
    func setTitleInterval(_ seconds: TimeInterval) {
        titleInterval = seconds
    }

    /// Sets the names shown for spaces and applies them to the current data at once.
    func setSpaceNames(_ naming: SpaceNaming) {
        guard naming != spaceNaming else { return }
        spaceNaming = naming
        let relabeled = applyingLabels(to: snapshot)
        fingerprint = Self.fingerprint(of: relabeled)
        structuralFingerprint = Self.fingerprint(of: relabeled, includingTitles: false)
        snapshot = relabeled
    }

    private func applyingLabels(to snapshot: SpaceSnapshot) -> SpaceSnapshot {
        guard !spaceNaming.isEmpty || snapshot.spaces.contains(where: { !$0.label.isEmpty }) else { return snapshot }
        var result = snapshot
        result.spaces = snapshot.spaces.map { space in
            var named = space
            named.label = spaceNaming.name(of: space) ?? space.label
            named.icon = spaceNaming.icon(of: space)
            named.savedLayout = spaceNaming.savedLayout(of: space)
            return named
        }
        return result
    }

    /// Windows shown for a space: those on it plus sticky ones.
    func windows(forSpace spaceId: Int) -> [Window] {
        snapshot.windows(forSpace: spaceId)
    }

    /// The space that has focus, if any.
    var focusedSpace: Space? { snapshot.focusedSpace }

    /// The focused window on the focused space, if any.
    var focusedWindow: Window? { snapshot.focusedWindow }

    /// Shows a space switch at once, before macOS reports it: the space is shown and focused on its display, and
    /// `focusWindowID` (if given) has the focus. The next refresh replaces this with what macOS reports.
    func showSwitch(toSpace spaceID: Int, focusing focusWindowID: Int?) {
        guard let target = snapshot.spaces.first(where: { $0.id == spaceID }) else { return }
        var shown = snapshot
        shown.isPrediction = true
        shown.spaces = snapshot.spaces.map { space in
            var space = space
            space.hasFocus = space.id == spaceID
            if space.display == target.display { space.isVisible = space.id == spaceID }
            return space
        }
        if let focusWindowID {
            shown.windows = snapshot.windows.map { $0.withFocus($0.id == focusWindowID) }
            shown.ownWindows = snapshot.ownWindows.map { $0.withFocus(false) }
        }
        switchesShown += 1
        isSwitchShown = true
        snapshot = shown
    }

    /// The switch shown by `showSwitch` is over (done or failed): reads what macOS reports now and publishes it,
    /// also when it is the state before the switch
    func endShownSwitch() async {
        isSwitchShown = false
        await refresh(force: true)
    }

    /// Reads a fresh snapshot from the backend.
    ///
    /// A call made while a refresh is running does not start a second read; it makes the
    /// running refresh repeat once when it finishes, so the latest state is never missed.
    ///
    /// - Parameter force: Publish even if nothing changed (for the manual refresh action)
    func refresh(force: Bool = false) async {
        // `endShownSwitch` reads once the switch is over
        if isSwitchShown { return }
        if refreshing {
            refreshRequestedWhileBusy = true
            forceRequestedWhileBusy = forceRequestedWhileBusy || force
            return
        }

        refreshing = true
        var forceThisRound = force
        repeat {
            refreshRequestedWhileBusy = false
            forceThisRound = forceThisRound || forceRequestedWhileBusy
            forceRequestedWhileBusy = false

            do {
                let switchesBefore = switchesShown
                var latest = applyingLabels(to: try await manager.querySnapshot())
                guard switchesBefore == switchesShown, !isSwitchShown else {
                    // A switch was shown while reading: this read is older than what is shown; `endShownSwitch` reads
                    // again once it is over
                    continue
                }
                latest = keepingVanishedWindows(latest)
                latest.ownWindows = readOwnWindows()
                let newFingerprint = Self.fingerprint(of: latest)
                let newStructure = Self.fingerprint(of: latest, includingTitles: false)
                let structureChanged = newStructure != structuralFingerprint
                let titlesChanged = newFingerprint != fingerprint
                let titleDue = now() - lastPublish >= titleInterval
                if forceThisRound || structureChanged || (titlesChanged && titleDue) {
                    fingerprint = newFingerprint
                    structuralFingerprint = newStructure
                    lastPublish = now()
                    snapshot = latest
                }
                // Assigned only on a change: every assignment of a published value redraws all views watching the store
                if error != nil { error = nil }
            } catch {
                let message = error.localizedDescription
                if self.error != message { self.error = message }
            }
            if isLoading { isLoading = false }
            forceThisRound = false
        } while refreshRequestedWhileBusy
        refreshing = false
    }

    /// A read sometimes leaves out many windows that are still open, for one read (seen on 27.0.1: the menu bar lost
    /// some 15 icons for 150 ms). Windows of the published snapshot that the window server still has keep their
    /// place for `vanishGrace`; a read after it drops them if they are still missing, unless it still leaves out more
    /// than half of all windows. A kept window is shown when its space is shown now and waits on another space when its
    /// space is not: a read after a switch can leave out the windows of the space it shows.
    // macos-behavior: window-list-misses-windows
    private func keepingVanishedWindows(_ latest: SpaceSnapshot) -> SpaceSnapshot {
        let listed = Set(latest.windows.map(\.id))
        let spaces = Set(latest.spaces.map(\.id))
        let time = now()
        let grace = vanishGrace / .seconds(1)
        let missing = snapshot.windows.filter { window in
            !listed.contains(window.id) && spaces.contains(window.space) && windowExists(window.id)
        }
        // A read that leaves out most windows is no picture of the desktop (while unlocking: 31 of 39 for
        // 10 s): they are kept as long as such reads last, so the layout does not arrange what is left
        let mostMissing = missing.count * 2 > snapshot.windows.count
        let kept = missing.filter { mostMissing || time - (missingSince[$0.id] ?? time) < grace }
        missingSince = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, missingSince[$0.id] ?? time) })
        guard !kept.isEmpty else { return latest }
        let perSpace = Dictionary(grouping: kept, by: \.space).map { "space \($0.key): \($0.value.count)" }.sorted()
        Self.logger.info("a read left out \(kept.count, privacy: .public) open windows of \(self.snapshot.windows.count, privacy: .public) (\(perSpace.joined(separator: ", "), privacy: .public)); keeping them")
        if missingRecheck == nil {
            missingRecheck = Task { [weak self, vanishGrace] in
                try? await Task.sleep(for: vanishGrace)
                self?.missingRecheck = nil
                await self?.refresh()
            }
        }
        let shownSpaces = Set(latest.spaces.filter(\.isVisible).map(\.id))
        var result = latest
        result.windows += kept.map { window in
            switch window.state {
            case .otherSpace where shownSpaces.contains(window.space): return window.withState(.shown)
            case .shown where !shownSpaces.contains(window.space) && !window.isSticky: return window.withState(.otherSpace)
            default: return window
            }
        }
        return result
    }

    /// Hash of everything the views display, so unchanged data is not republished.
    static func fingerprint(of snapshot: SpaceSnapshot, includingTitles: Bool = true) -> Int {
        var hasher = Hasher()
        for space in snapshot.spaces {
            hasher.combine(space.id)
            hasher.combine(space.index)
            hasher.combine(space.label)
            hasher.combine(space.icon?.text)
            hasher.combine(space.savedLayout)
            hasher.combine(space.display)
            hasher.combine(space.hasFocus)
            hasher.combine(space.isVisible)
        }
        for window in snapshot.windows + snapshot.ownWindows {
            hasher.combine(window.id)
            hasher.combine(window.space)
            if includingTitles { hasher.combine(window.title) }
            hasher.combine(window.hasFocus)
            hasher.combine(window.isSticky)
            hasher.combine(window.state)
        }
        return hasher.finalize()
    }
}

/// Human-readable summary of what a backend can do, derived from its capabilities.
struct ManagerStatus: Equatable {
    /// One-line status, e.g. "native: 4 of 10 features available"
    let text: String

    /// False if the backend itself is unavailable
    let isHealthy: Bool

    /// Unavailable features with reasons, e.g. "Space switching: not implemented yet"
    let unavailableDetails: [String]

    static func make(
        name: String,
        isAvailable: Bool,
        capabilities: [Capability: CapabilityStatus]
    ) -> ManagerStatus {
        guard isAvailable else {
            return ManagerStatus(text: String(localized: "\(name) not found"), isHealthy: false, unavailableDetails: [])
        }
        guard !capabilities.isEmpty else {
            return ManagerStatus(text: String(localized: "\(name) connected"), isHealthy: true, unavailableDetails: [])
        }

        let available = capabilities.values.filter(\.isAvailable).count
        // The reasons name private functions and mechanisms: they stay in the log
        let details = Capability.allCases.compactMap { capability -> String? in
            guard capabilities[capability]?.isAvailable == false else { return nil }
            return String(localized: "\(capability.displayName) not available")
        }
        return ManagerStatus(
            text: String(localized: "\(name): \(available) of \(capabilities.count) features available"),
            isHealthy: true,
            unavailableDetails: details)
    }
}
