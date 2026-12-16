// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RuleEngine.swift
//  TilingBud
//
//  Applies window rules. Windows that exist when the app starts are left alone (rules act when a
//  window appears); "Apply Rules Now" applies them to every current window. What a backend cannot
//  do is reported per rule instead of failing the whole rule.
//

import Foundation
import AppKit
import Combine
import os

@MainActor
final class RuleEngine: ObservableObject {

    struct Report: Identifiable, Equatable {
        let id = UUID()
        let ruleLine: Int
        let text: LocalizedStringResource
        let isProblem: Bool

        /// In English (log, tests)
        var message: String { text.english }

        static func == (lhs: Report, rhs: Report) -> Bool {
            lhs.ruleLine == rhs.ruleLine && lhs.message == rhs.message && lhs.isProblem == rhs.isProblem
        }
    }

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "rules")

    /// What happened when rules were applied, newest last (kept short).
    @Published private(set) var reports: [Report] = []

    private(set) var rules: [WindowRule] = []

    private let manager: TilingManagerProtocol
    private let store: SpaceStore
    private let bundleID: (Int) -> String?
    /// The program a process runs, by its pid, for rules whose `app` is a path
    private let executablePath: (Int) -> String?

    /// Windows seen at the first snapshot: rules act on them only when `appliesAtLaunch` is on or
    /// on "apply now".
    private var baseline: Set<Int>?

    /// Whether rules also apply to the windows that are open when TilingBud starts
    /// (`apply_rules_at_launch`); set before the first snapshot arrives
    var appliesAtLaunch = true

    /// Moves to the rule's space that failed, per window: tried again a few times, not at once
    private var failedMoves: [Int: (count: Int, at: Date)] = [:]
    static let moveRetryLimit = 3
    static let moveRetryDelay: TimeInterval = 5
    private let now: () -> Date
    /// The connected displays, main display first, to find a rule's display by name and the main display
    private let displays: () -> [DisplayFacts]
    /// The name a space has in `[[space]]`, for rules that name their space
    private let spaceName: (Space) -> String?
    /// The space that keeps a saved layout (`layout_preset`), for rules with a `slot` and no `space`
    var spaceKeeping: (_ layout: String, SpaceSnapshot) -> Space? = { _, _ in nil }
    /// Hands a window to the place of a saved layout it is to take once it is on that space
    var placeInSlot: (_ windowID: Int, LayoutSlot) -> Void = { _, _ in }
    /// Whether a saved layout keeps the window on its space (it took a place there, or a free place waits for it): a
    /// rule's space does not move it then
    var isKeptByLayout: (Window) -> Bool = { _ in false }
    /// The space with a free place for a window that opened elsewhere: a kept saved layout's place goes before any
    /// rule's space, a remembered one after a rule naming a space
    var spaceWaitingForWindow: (Window) -> LayoutManager.WaitingSpace? = { _ in nil }
    /// When a process started; nil when it is not known
    private let launchDate: (Int) -> Date?
    /// When the engine started: the apps started up to `restoreWindow` before or after it are those macOS reopens at login
    private let startedAt: Date
    /// How long before or after TilingBud's start an app may have started for its windows to go back to their remembered
    /// space: macOS reopened every app within 7 s
    static let restoreWindow: TimeInterval = 120
    /// New windows already sent to the space of a saved layout waiting for them
    private var sentToLayout: Set<Int> = []
    /// Windows already seen once: only on its first sight does a window go back to its remembered space, so a window
    /// the user moves afterwards is not sent back to the place it left (such as the window the CLI live test moves)
    private var seenForRestore: Set<Int> = []
    /// The outcome already applied to a window
    private var applied: [Int: RuleOutcome] = [:]
    /// Windows a rule moved, by the ID of their space, until a snapshot shows them there
    private var movingTo: [Int: Int] = [:]
    /// Applications whose "all spaces" state was set by a rule
    private var allSpacesApplied: [Int: Bool] = [:]

    init(
        manager: TilingManagerProtocol,
        store: SpaceStore,
        bundleID: @escaping (Int) -> String? = { NSRunningApplication(processIdentifier: pid_t($0))?.bundleIdentifier },
        executablePath: @escaping (Int) -> String? = { ProcessLookup.executablePath(of: pid_t($0)) },
        now: @escaping () -> Date = Date.init,
        displays: (() -> [DisplayFacts])? = nil,
        spaceName: @escaping (Space) -> String? = { _ in nil },
        launchDate: @escaping (Int) -> Date? = { NSRunningApplication(processIdentifier: pid_t($0))?.launchDate }
    ) {
        self.launchDate = launchDate
        self.startedAt = now()
        self.manager = manager
        self.store = store
        self.bundleID = bundleID
        self.executablePath = executablePath
        self.now = now
        self.displays = displays ?? { DisplayFacts.connected() }
        self.spaceName = spaceName
    }

    /// The display number of a rule's display: the named or numbered one while it is connected, else the main display
    func displayNumber(for display: RuleDisplay?, in snapshot: SpaceSnapshot) -> Int? {
        let connected = displays()
        let main = connected.first.flatMap { snapshot.displayNumber(identifier: $0.uuid) } ?? snapshot.spaces.map(\.display).min()
        switch display {
        case .number(let number):
            return snapshot.spaces.contains { $0.display == number } ? number : main
        case .name(let name):
            let named = connected.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            return named.flatMap { snapshot.displayNumber(identifier: $0.uuid) } ?? main
        case nil:
            return main
        }
    }

    /// Why a rule's space cannot be found
    enum MissingSpace: Error, Equatable {
        case number(Int)
        /// No space or `count` spaces have the name
        case name(String, count: Int)
    }

    /// The space a rule names: a number on the rule's display, or the one space with that name on any display
    func targetSpace(_ space: SpaceTarget, display: RuleDisplay?, in snapshot: SpaceSnapshot) -> Result<Space, MissingSpace> {
        switch space {
        case .name(let name):
            let named = snapshot.spaces(named: name, nameOf: spaceName)
            guard named.count == 1, let target = named.first else { return .failure(.name(name, count: named.count)) }
            return .success(target)
        case .index(let number):
            guard let displayNumber = displayNumber(for: display, in: snapshot),
                  let target = snapshot.space(number: number, onDisplay: displayNumber) else { return .failure(.number(number)) }
            return .success(target)
        case .next, .prev, .recent:
            // Not written in rules: the parser reads a number or a name
            return .failure(.name(space.text, count: 0))
        }
    }

    // MARK: - Rules

    func setRules(_ newRules: [WindowRule]) {
        guard newRules != rules else { return }
        // A window opened since the start whose outcome the new rules change gets it with the next snapshot; one whose
        // outcome stays is left where the user may have put it since
        rules = newRules
    }

    /// Which window properties the backend can apply (shown next to the rule form).
    var propertyStatuses: [WindowProperty: CapabilityStatus] { manager.windowPropertyStatuses }

    /// - Parameter attributes: The window's Accessibility attributes, when known; only rules with `main`, `role` or
    ///   `subrole` look at them
    func context(for window: Window, attributes: WindowAttributes? = nil) -> RuleContext {
        RuleContext(app: window.app, bundleID: bundleID(window.pid), title: window.title, isMainWindow: attributes?.isMainWindow,
                    executablePath: rules.contains { $0.app.map(WindowRule.isPath) == true } ? executablePath(window.pid) : nil,
                    role: attributes?.role, subrole: attributes?.subrole)
    }

    func outcome(for window: Window, attributes: WindowAttributes? = nil) -> RuleOutcome {
        RuleOutcome.combine(rules, for: context(for: window, attributes: attributes))
    }

    /// Whether the rules make the window float (true) or be tiled (false); nil if no rule says. A window the rules put
    /// on all spaces always floats: the layout never arranges a window on all spaces, also not in the moment before
    /// macOS has put it there. A new window a rule sends to another space floats until it was moved: arranged first,
    /// the space it opened on would make room and close the gap again a moment later.
    func isFloating(_ window: Window, attributes: WindowAttributes? = nil) -> Bool? {
        let outcome = outcome(for: window, attributes: attributes)
        return outcome.allSpaces == true || awaitsMove(window, outcome) ? true : outcome.floating
    }

    /// Not applied yet, or moved and not seen on its space yet (the snapshot after the move still lists it where it opened)
    private func awaitsMove(_ window: Window, _ outcome: RuleOutcome) -> Bool {
        if let target = movingTo[window.id] { return target != window.space }
        guard let baseline, !baseline.contains(window.id), applied[window.id] != outcome,
              outcome.slot != nil || !isKeptByLayout(window),
              let target = destination(of: outcome, in: store.snapshot), case .success(let space) = target.result else { return false }
        return space.id != window.space
    }

    // MARK: - Applying

    /// Called for every new snapshot: applies rules to windows that appeared since the start (and to
    /// the windows open at the start when `appliesAtLaunch` is on), and tries failed moves again.
    func handle(_ snapshot: SpaceSnapshot) async {
        let ids = Set(snapshot.windows.map(\.id))
        if baseline == nil { baseline = appliesAtLaunch ? [] : ids }
        let known = baseline ?? []
        for window in snapshot.windows where !known.contains(window.id) && !window.isSticky {
            if await sendToWaitingLayout(window) { continue }
            let outcome = self.outcome(for: window)
            if outcome.isEmpty || applied[window.id] == outcome { continue }
            if let failure = failedMoves[window.id], now().timeIntervalSince(failure.at) < Self.moveRetryDelay { continue }
            applied[window.id] = outcome
            let moved = await apply(outcome, to: window, in: snapshot)
            if moved {
                failedMoves[window.id] = nil
            } else {
                // A safety net: the window could not be moved now (its space would not come forward,
                // the app was busy); another snapshot tries again, a few times
                let count = (failedMoves[window.id]?.count ?? 0) + 1
                failedMoves[window.id] = (count, now())
                if count < Self.moveRetryLimit { applied[window.id] = nil }
            }
        }
        applied = applied.filter { ids.contains($0.key) }
        sentToLayout = sentToLayout.filter { ids.contains($0) }
        seenForRestore = seenForRestore.filter { ids.contains($0) }
        failedMoves = failedMoves.filter { ids.contains($0.key) }
        let spaceOf = Dictionary(snapshot.windows.map { ($0.id, $0.space) }, uniquingKeysWith: { first, _ in first })
        movingTo = movingTo.filter { window, target in spaceOf[window].map { $0 != target } ?? false }
    }

    /// Moves a new window to the space whose saved layout waits for it, or back to the space it was on before a restart,
    /// once; true when it went (or goes) there
    private func sendToWaitingLayout(_ window: Window) async -> Bool {
        if sentToLayout.contains(window.id) { return true }
        let firstSight = seenForRestore.insert(window.id).inserted
        let outcome = outcome(for: window)
        guard movingTo[window.id] == nil, !isKeptByLayout(window), outcome.slot == nil,
              let waiting = spaceWaitingForWindow(window) else { return false }
        // A remembered place is only the last state: a rule naming a space wins, and it brings back only the
        // windows of apps that started with TilingBud (at login)
        if waiting.source == .remembered {
            guard firstSight, outcome.space == nil, startedWithTilingBud(window.pid) else { return false }
        }
        let reason = waiting.source == .keptLayout ? "moved to the space whose saved layout waits for it" : "moved back to the space it was on before the restart"
        sentToLayout.insert(window.id)
        movingTo[window.id] = waiting.space
        do {
            try await manager.moveWindow(id: window.id, toSpace: waiting.space)
            Self.logger.info("\(window.app, privacy: .public): \(reason, privacy: .public)")
        } catch {
            movingTo[window.id] = nil
            Self.logger.error("\(window.app, privacy: .public): could not be \(reason, privacy: .public)")
        }
        return true
    }

    /// Whether the app started within `restoreWindow` before or after TilingBud, as macOS reopens apps at login. An app
    /// that ran long before kept its windows on their spaces: only TilingBud started again.
    private func startedWithTilingBud(_ pid: Int) -> Bool {
        guard let launched = launchDate(pid) else { return false }
        return abs(launched.timeIntervalSince(startedAt)) <= Self.restoreWindow
    }

    /// Applies the rules to every window that exists now.
    func applyNow() async {
        let snapshot = store.snapshot
        for window in snapshot.windows where !window.isSticky {
            let outcome = self.outcome(for: window)
            guard !outcome.isEmpty else { continue }
            applied[window.id] = outcome
            allSpacesApplied[window.pid] = nil     // do it again on request
            await apply(outcome, to: window, in: snapshot)
        }
        await store.refresh()
    }

    /// Applies a rule that is not kept (`rules --add --one-shot`) to the windows that match it now: their space and all
    /// spaces. Floating is up to the caller, as the rule is not among the rules the layout asks.
    /// - Returns: The windows it matched
    func applyOnce(_ rule: WindowRule) async -> [Window] {
        let snapshot = store.snapshot
        let matched = snapshot.windows.filter { !$0.isSticky && rule.matches(context(for: $0)) }
        for window in matched {
            allSpacesApplied[window.pid] = nil
            await apply(RuleOutcome.combine([rule], for: context(for: window)), to: window, in: snapshot)
        }
        await store.refresh()
        return matched
    }

    /// Applies an outcome to one window.
    ///
    /// - Returns: False if the window should have moved to the rule's space and did not
    @discardableResult
    private func apply(_ outcome: RuleOutcome, to window: Window, in snapshot: SpaceSnapshot) async -> Bool {
        var moved = true
        let line = outcome.matchedLines.last ?? 0
        let name = "\(window.app)"

        if let destination = destination(of: outcome, in: snapshot) {
            let space = destination.text
            switch destination.result {
            case .success(let target):
                if window.space != target.id, outcome.slot == nil, isKeptByLayout(window) {
                    report(line, "\(name): stays on its space, the saved layout there keeps it in its place", problem: false)
                } else if window.space != target.id {
                    // Set before the move: the layout may handle a snapshot while the move is under way
                    movingTo[window.id] = target.id
                    do {
                        try await manager.moveWindow(id: window.id, toSpace: target.id)
                        report(line, "\(name): moved to space \(space)", problem: false)
                    } catch {
                        movingTo[window.id] = nil
                        moved = false
                        report(line, "\(name): could not move to space \(space): \(error.text)", problem: true)
                    }
                }
                if let slot = outcome.slot { placeInSlot(window.id, slot) }
            case .failure(.number(let number)):
                report(line, "\(name): space \(number) does not exist", problem: true)
            case .failure(.name(let spaceName, count: 0)):
                report(line, "\(name): no space is named \"\(spaceName)\"", problem: true)
            case .failure(.name(let spaceName, let count)):
                report(line, "\(name): \(count) spaces are named \"\(spaceName)\"", problem: true)
            }
        }

        if let allSpaces = outcome.allSpaces, allSpacesApplied[window.pid] != allSpaces {
            allSpacesApplied[window.pid] = allSpaces
            let status = manager.windowPropertyStatuses[.onAllSpaces] ?? .unavailable(code: .backendUnsupported)
            if let reason = status.reason {
                report(line, "\(name): all spaces not applied: \(reason)", problem: true)
            } else {
                do {
                    try await manager.setApplicationOnAllSpaces(pid: window.pid, enabled: allSpaces, restoreSpaceID: window.space)
                    report(line, allSpaces ? "\(name): now assigned to all spaces" : "\(name): back on one space", problem: false)
                } catch {
                    report(line, "\(name): all spaces failed: \(error.text)", problem: true)
                }
            }
        }

        if outcome.alwaysOnTop == true, let reason = manager.windowPropertyStatuses[.alwaysOnTop]?.reason {
            report(line, "\(name): always on top not applied: \(reason)", problem: true)
        }
        return moved
    }

    /// Where an outcome sends a window: the rule's space, else the space that keeps the layout of its slot; nil when
    /// it sends it nowhere
    private func destination(of outcome: RuleOutcome, in snapshot: SpaceSnapshot) -> (text: String, result: Result<Space, MissingSpace>)? {
        if let space = outcome.space { return (space.text, targetSpace(space, display: outcome.display, in: snapshot)) }
        guard let slot = outcome.slot else { return nil }
        // Reported by the configuration check: no space keeps the layout
        guard let keeping = spaceKeeping(slot.layout, snapshot) else { return nil }
        return ("\(keeping.index)", .success(keeping))
    }

    private func report(_ line: Int, _ text: LocalizedStringResource, problem: Bool) {
        let entry = Report(ruleLine: line, text: text, isProblem: problem)
        Self.logger.info("rule line \(line, privacy: .public): \(entry.message, privacy: .public)")
        if reports.contains(entry) { return }
        reports.append(entry)
        if reports.count > 30 { reports.removeFirst(reports.count - 30) }
    }
}
