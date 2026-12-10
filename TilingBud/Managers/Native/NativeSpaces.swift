// SPDX-License-Identifier: GPL-3.0-or-later
//
//  NativeSpaces.swift
//  TilingBud
//
//  The Mission Control spaces as the space provider: switching by swipe, shortcut or a window focus, moving windows
//  with the move strategies, creating, removing and moving spaces through Mission Control or the window server's
//  bridged operation, apps on all spaces, and stand-ins for a space whose display is away.
//

import Foundation
import AppKit
import os

final class NativeSpaces: SpaceProvider {

    weak var host: SpaceHost?

    /// Resolved private system functions
    private let api: SkyLightAPI
    /// Reads spaces and windows from the window server
    private let source: WindowServerSource
    /// Brings windows to the front
    private let focuser: WindowFocusing
    /// Focus order and the window last focused per space
    private let focusHistory: SpaceFocusHistory
    /// Accessibility state; operations that need it fail with a permission error without it
    private let permissions: PermissionMonitor
    /// Hints for the running macOS version (strategy order, switching before a focus)
    private let versionProfile: MacOSVersionProfile

    /// Creates and removes spaces
    private let spaceEditor: SpaceEditing
    /// Moves a space to a display at an index directly, without Mission Control; nil leaves only Mission Control
    typealias DirectSpaceMove = (_ spaceID: Int, _ display: String, _ index: Int) -> Bool
    private let directSpaceMove: DirectSpaceMove?
    /// Why the direct space move was dropped for this session; nil while it is tried or verified
    private var directSpaceMoveFailure: String?
    private var directSpaceMoveVerified = false

    /// Spaces of the last real snapshot with their display and position (for switching)
    private var listedSpaces: [ListedSpace] = []

    /// Switches spaces
    private let spaceSwitcher: SpaceSwitcher

    /// Ways of moving windows between spaces, in the order they are tried; tests inject fakes
    private var moveStrategies: [WindowMoveStrategy] = []

    /// Way of moving all windows of an app at once, tried before `moveStrategies` when every window of the app goes
    private var appMoveStrategy: WindowMoveStrategy?

    /// Strategies that had no effect in this session, with the observed result
    private var failedMoveStrategies: [WindowMoveStrategyKind: String] = [:]

    /// Strategies whose move of another app's window was seen arriving in this session
    private var verifiedMoveStrategies: Set<WindowMoveStrategyKind> = []

    /// The move that runs or was requested last; the next one waits for it
    private var lastMove: Task<Void, Never>?

    /// Window-move status from the symbol check, before the strategies are considered; unavailable
    /// if moves cannot be verified at all
    private var moveBaseStatus: CapabilityStatus?

    /// How long to wait for a requested move to show up in the window server's data
    private let moveVerificationTimeout: Duration

    /// How long the window's space may take to come forward after a focus on another space
    private let spaceTimeout: Duration

    private(set) var capabilities: [Capability: CapabilityStatus]

    var onSpaceSwitchStarting: ((_ spaceID: Int, _ focusWindowID: Int?) -> Void)?
    var onSpaceSwitchEnded: (() -> Void)?
    var onSpaceSwitchTrouble: (() -> Void)? {
        get { spaceSwitcher.onTrouble }
        set { spaceSwitcher.onTrouble = newValue }
    }

    var pointerFollowsFocus: Bool {
        get { !spaceSwitcher.returnsPointer }
        set { spaceSwitcher.returnsPointer = !newValue }
    }

    /// - Parameters:
    ///   - statuses: The capability statuses at launch; the provider keeps those it decides
    ///   - moveStrategies: Ways of moving windows in the order to try; nil builds the system's strategies
    ///     in the order of `versionProfile` and the system's process assignment for whole apps
    ///   - appMoveStrategy: Way of moving all windows of an app at once, used with injected `moveStrategies`
    init(
        api: SkyLightAPI,
        source: WindowServerSource,
        focuser: WindowFocusing,
        focusHistory: SpaceFocusHistory,
        permissions: PermissionMonitor,
        versionProfile: MacOSVersionProfile,
        statuses: [Capability: CapabilityStatus],
        moveStrategies: [WindowMoveStrategy]?,
        appMoveStrategy: WindowMoveStrategy?,
        switchDriver: SpaceSwitchDriver?,
        spaceEditor: SpaceEditing?,
        moveVerificationTimeout: Duration,
        spaceTimeout: Duration,
        spaceEditingRecord: UserDefaults,
        directSpaceMove: DirectSpaceMove?
    ) {
        self.api = api
        self.source = source
        self.focuser = focuser
        self.focusHistory = focusHistory
        self.permissions = permissions
        self.versionProfile = versionProfile
        self.directSpaceMove = directSpaceMove
        self.spaceEditingRecord = spaceEditingRecord
        self.spaceEditor = spaceEditor ?? MissionControlEditor()
        self.spaceSwitcher = SpaceSwitcher(
            driver: switchDriver ?? SystemSpaceSwitchDriver(source: source, focuser: focuser, focusHistory: focusHistory, api: api),
            order: versionProfile.spaceSwitchOrder) { display in
            source.currentSpace(ofDisplay: display)
        }
        self.moveVerificationTimeout = moveVerificationTimeout
        self.spaceTimeout = spaceTimeout
        var statuses = statuses.filter { Capability.decidedBySpaces.contains($0.key) }
        if statuses[.spaceManagement]?.isAvailable == true, let failure = spaceEditingRecord.string(forKey: Self.spaceEditingFailureKey) {
            statuses[.spaceManagement] = .unavailable(code: .spaceEditRefused, detail: failure)
        }
        capabilities = statuses
        moveBaseStatus = statuses[.windowMove]
        self.moveStrategies = moveStrategies ?? Self.systemMoveStrategies(
            profile: versionProfile, api: api, source: source, focuser: focuser,
            switcher: spaceSwitcher, permissions: permissions)
        self.appMoveStrategy = moveStrategies == nil
            ? ProcessAssignmentStrategy(assigner: SystemProcessSpaceAssigner(api: api), source: source)
            : appMoveStrategy
        updateMoveStatus()
    }

    /// The real move strategies in the profile's order, with its parameters.
    private static func systemMoveStrategies(
        profile: MacOSVersionProfile, api: SkyLightAPI, source: WindowServerSource, focuser: WindowFocusing,
        switcher: SpaceSwitcher, permissions: PermissionMonitor
    ) -> [WindowMoveStrategy] {
        profile.moveStrategyOrder.map { kind -> WindowMoveStrategy in
            switch kind {
            case .bridgedOperation:
                return BridgedMoveStrategy(mover: SystemWindowMover(api: api))
            case .dragDuringSwitch:
                return DragMoveStrategy(
                    driver: SystemWindowDragDriver(api: api, focuser: focuser, source: source, permissions: permissions),
                    source: source, switcher: switcher,
                    timing: profile.dragTiming, heldSwitchOrder: profile.heldSwitchOrder)
            case .processAssignment:
                return ProcessAssignmentStrategy(assigner: SystemProcessSpaceAssigner(api: api), source: source)
            }
        }
    }

    // MARK: - The backend

    private func snapshotOffMainThread() async -> (spaces: [Space], windows: [Window]) {
        await host?.currentSnapshot() ?? ([], [])
    }

    private func invalidateSnapshot() {
        host?.snapshotChanged()
    }

    private func repeatFocusUntilItHolds(_ window: Window, generation: Int) async throws {
        try await host?.repeatFocusUntilItHolds(window, generation: generation)
    }

    // MARK: - Listing

    func present(_ listed: [ListedSpace], windows: [Window]) -> (listed: [ListedSpace], windows: [Window]) {
        listedSpaces = listed.map { listed in
            var lent = listed
            if let own = listed.space.stableID, let identifier = lentIdentities[own] {
                lent.space.stableID = identifier
                lent.space.isStandIn = true
            }
            return lent
        }
        return (listedSpaces, windows)
    }

    // MARK: - Switching

    func switchToSpace(index: Int) async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard capabilities[.spaceSwitching]?.isAvailable == true else { throw TilingManagerError.unsupported }

        invalidateSnapshot()
        // Refreshes the spaces and records the window that has focus before leaving
        let keptFocus = stickyWindowWithFocus(in: await snapshotOffMainThread().windows)
        guard let target = listedSpaces.first(where: { $0.space.index == index }) else {
            throw TilingManagerError.invalidTarget("Space \(index) does not exist")
        }
        Logger(subsystem: "com.quantor.TilingBud", category: "switch")
            .info("switchToSpace(index: \(index, privacy: .public)) -> space id \(target.space.id, privacy: .public), position \(target.displayLocalIndex ?? -1, privacy: .public)")
        let focusedDisplay = source.focusedDisplayIdentifier()
        let onOtherDisplay = focusedDisplay.map { target.displayIdentifier.caseInsensitiveCompare($0) != .orderedSame } ?? false
        // Shown at once: a space that comes, and the focus moving to another display (also to a space shown there)
        let announced = !target.space.isVisible || onOtherDisplay
        if announced {
            onSpaceSwitchStarting?(target.space.id, keptFocus == nil ? lastWindow(onSpace: target.space.id)?.windowID : nil)
        }
        defer { if announced { onSpaceSwitchEnded?() } }
        if !target.space.isVisible { await bringHiddenWindows(to: target) }
        let mechanism = try await spaceSwitcher.switchTo(spaceID: target.space.id, in: listedSpaces)
        invalidateSnapshot()
        guard let mechanism else {
            // Already shown on another display: that display gets the focus
            if onOtherDisplay, let pid = focusWindow(onShownSpace: target) { await waitUntilInFront(pid) }
            return
        }
        recordVerifiedSwitch(by: mechanism)
        // The focus after a switch, in this order: a window on all spaces that had it keeps it (it is shown on the
        // target space too); else the space's last active window gets it back, which a switch by focusing that window
        // did already; a swipe or shortcut leaves the choice to macOS and does not move the focus to another display.
        if let keptFocus, !onOtherDisplay {
            focus(keptFocus)
        } else if mechanism != .windowFocus {
            if onOtherDisplay {
                if let pid = focusWindow(onShownSpace: target) { await waitUntilInFront(pid) }
            } else {
                focusLastWindow(onSpace: target.space.id)
            }
        }
    }

    /// macOS reports a new front process a little after it was set (0.8 s passed before the menu bar showed a focus
    /// moved to another display, 27.0.1, 2026-10-01); waits for it, at most half a second, so the read at the end of
    /// a switch sees the focus where it went
    // macos-behavior: front-process-report-delay
    private func waitUntilInFront(_ pid: Int) async {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while source.frontmostPid() != pid, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A window on all spaces that has the focus
    private enum StickyFocus {
        case window(id: Int, pid: Int)
        /// One of TilingBud's own windows (Settings with the window rule "all_spaces"); the snapshot leaves them out
        case own(NSWindow)
    }

    private func stickyWindowWithFocus(in windows: [Window]) -> StickyFocus? {
        if NSApp.isActive, let key = NSApp.keyWindow, key.collectionBehavior.contains(.canJoinAllSpaces) { return .own(key) }
        return windows.first { $0.hasFocus && $0.isSticky }.map { .window(id: $0.id, pid: $0.pid) }
    }

    private func focus(_ sticky: StickyFocus) {
        switch sticky {
        case .own(let window):
            // Through AppKit: Accessibility calls to the own process can hang
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        case .window(let id, let pid):
            try? focuser.focus(FocusRequest(windowID: id, pid: pid, onOtherSpace: false, originSpaceID: nil, originFrontPid: nil))
        }
    }

    /// Focuses the window last active on a shown space, or its front window, or Finder's desktop of its display when
    /// the space has none
    /// - Returns: The process of the window focused; nil if there was none
    @discardableResult
    private func focusWindow(onShownSpace target: ListedSpace) -> Int? {
        if let pid = focusLastWindow(onSpace: target.space.id) { return pid }
        guard let window = SystemSpaceSwitchDriver.windows(onSpace: target.space.id, in: source).first
                ?? SystemSpaceSwitchDriver.desktopWindow(ofDisplay: target.displayIdentifier, in: source) else { return nil }
        try? focuser.focus(FocusRequest(windowID: window.id, pid: window.pid, onOtherSpace: false,
                                        originSpaceID: nil, originFrontPid: nil))
        return window.pid
    }

    /// Focuses the window last active on the space if it is still there
    /// - Returns: The window's process; nil if there is no such window
    @discardableResult
    private func focusLastWindow(onSpace spaceID: Int) -> Int? {
        guard let last = lastWindow(onSpace: spaceID) else { return nil }
        try? focuser.focus(FocusRequest(windowID: last.windowID, pid: last.pid, onOtherSpace: false,
                                        originSpaceID: nil, originFrontPid: nil))
        return last.pid
    }

    func lastWindow(onSpace spaceID: Int) -> SpaceFocusHistory.Entry? {
        guard let last = focusHistory.lastFocused(onSpace: spaceID),
              source.spaceIDs(forWindows: [last.windowID])[last.windowID] == [spaceID] else { return nil }
        return last
    }

    // MARK: - Focus on another space

    func focusOnOtherSpace(_ window: Window, origin: Space?, generation: Int) async throws {
        let display = listedSpaces.first(where: { $0.space.id == window.space })?.displayIdentifier

        // Fronting an app that has a window here shows that window first, and does not change the
        // space at all if the app is in front already: the space is shown first, then the window
        // focused there (measured on 26.6.2, 2026-09-28). Where the swipe switches faster than a focus slides
        // (27.0.1), the space is always shown first.
        // macos-behavior: focus-app-with-window-here
        if display != nil,
           versionProfile.switchesBySwipeFirst || SystemSpaceSwitchDriver.appsWithShownWindows(in: source).contains(window.pid) {
            try await switchAndFocus(window, generation: generation)
            return
        }

        try focuser.focus(FocusRequest(
            windowID: window.id,
            pid: window.pid,
            onOtherSpace: true,
            originSpaceID: origin?.id,
            originFrontPid: source.frontmostPid()))
        invalidateSnapshot()
        guard let display else {
            // Some apps hand the focus to another of their windows a moment after they are fronted
            try await repeatFocusUntilItHolds(window, generation: generation)
            return
        }

        // Verified like every private mechanism: the window's space has to come forward
        let deadline = ContinuousClock.now.advanced(by: spaceTimeout)
        while ContinuousClock.now < deadline {
            if source.currentSpace(ofDisplay: display) == window.space { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
        Logger(subsystem: "com.quantor.TilingBud", category: "focus")
            .info("focusing window \(window.id, privacy: .public) did not show its space: switching there")
        try await switchAndFocus(window, generation: generation)
    }

    /// Shows the window's space with the space switcher, then focuses the window there. Apps settle
    /// their main window a moment after a space change, so the focus is repeated a few times until
    /// the window has focus or a newer focus request started (Vorssaint's `SpaceHop` does the same).
    private func switchAndFocus(_ window: Window, generation: Int) async throws {
        let mechanism = try await spaceSwitcher.switchTo(
            spaceID: window.space, in: listedSpaces)
        invalidateSnapshot()
        if let mechanism { recordVerifiedSwitch(by: mechanism) }
        try focuser.focus(FocusRequest(windowID: window.id, pid: window.pid, onOtherSpace: false,
                                       originSpaceID: nil, originFrontPid: nil))
        try await repeatFocusUntilItHolds(window, generation: generation)
    }

    // MARK: - Moving windows

    /// Runs moves one at a time, in the order they were requested. The drag strategy holds the
    /// pointer and switches spaces, so two moves at once (e.g. a rule for two new windows) would
    /// disturb each other.
    func move(windowIDs: [Int], toSpace spaceId: Int, follow: Bool) async throws -> [Int: WindowMoveResult] {
        let previous = lastMove
        let task = Task { () async throws -> [Int: WindowMoveResult] in
            await previous?.value
            return try await self.performMove(windowIDs: windowIDs, toSpace: spaceId, follow: follow)
        }
        lastMove = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Validates the target, then tries the move strategies in order until the windows arrived.
    /// Reads the windows again, as an earlier move may have changed where they are. When the windows are all windows of
    /// one app, the app move strategy comes first. With `follow`, the target space is shown afterwards.
    private func performMove(windowIDs: [Int], toSpace spaceId: Int, follow: Bool) async throws -> [Int: WindowMoveResult] {
        let current = await snapshotOffMainThread()
        let windows = current.windows.filter { windowIDs.contains($0.id) }
        guard !windows.isEmpty else { throw TilingManagerError.windowNotFound }
        updateMoveStatus()
        guard capabilities[.windowMove]?.isAvailable == true else { throw TilingManagerError.unsupported }
        guard let target = current.spaces.first(where: { $0.id == spaceId }) else {
            throw TilingManagerError.invalidTarget("Space \(spaceId) does not exist")
        }
        guard target.type != .fullscreen else {
            throw TilingManagerError.invalidTarget("Windows cannot be moved to a full-screen space")
        }
        if let sticky = windows.first(where: \.isSticky) {
            throw TilingManagerError.invalidTarget("Window \(sticky.id) is on all spaces")
        }
        guard let listedTarget = listedSpaces.first(where: { $0.space.id == spaceId }) else {
            throw TilingManagerError.invalidTarget("Space \(spaceId) is not on a known display")
        }

        var results: [Int: WindowMoveResult] = [:]
        for window in windows where window.space == spaceId { results[window.id] = .moved }
        var pending = windows.filter { $0.space != spaceId }
        var lastError: Error?

        let appWindowIDs = Set(current.windows.filter { $0.pid == windows[0].pid }.map(\.id))
        let wholeApp = Set(windows.map(\.pid)).count == 1 && appWindowIDs == Set(windows.map(\.id))
        let strategies = (wholeApp ? [appMoveStrategy].compactMap { $0 } : []) + moveStrategies

        for strategy in strategies where !pending.isEmpty && failedMoveStrategies[strategy.kind] == nil {
            guard strategy.unavailability() == nil else { continue }
            var windowWasTheProblem = false
            do {
                try await strategy.move(pending, to: listedTarget, spaces: listedSpaces, returnToOrigin: !follow)
                lastError = nil
            } catch let error as TilingManagerError {
                if case .invalidTarget = error { throw error }
                lastError = error
            } catch let error as WindowNotMovableError {
                // Says nothing about the strategy: keep it, let the next one try this window
                windowWasTheProblem = true
                lastError = TilingManagerError.operationFailed(error.text)
                Self.capabilityLogger.info("windowMove: \(strategy.kind.code.rawValue, privacy: .public) could not handle the window: \(error.reason, privacy: .public)")
            }

            let arrived = await waitForArrival(of: pending, on: spaceId)
            for window in pending where arrived.contains(window.id) { results[window.id] = .moved }
            let movedNow = pending.filter { arrived.contains($0.id) }
            pending.removeAll { arrived.contains($0.id) }

            if movedNow.contains(where: { $0.pid != Int(ProcessInfo.processInfo.processIdentifier) }) {
                markVerified(strategy.kind)
            } else if movedNow.isEmpty, !windowWasTheProblem, strategyHadNoEffect(on: pending) {
                markFailed(strategy.kind, observed: "window \(pending.map(\.id)) stayed on its space after \(strategy.kind.code.rawValue)")
            }
        }

        let desktop = desktopName(of: listedTarget)
        for window in pending {
            Self.moveLogger.info("window \(window.id, privacy: .public) did not move to space \(spaceId, privacy: .public) (\(desktop, privacy: .public))")
            results[window.id] = .failed("The system did not move window \(window.id) to \(desktop)")
        }
        invalidateSnapshot()
        // Strategies that never showed the target (the bridged operation) leave the switch to us
        if follow, pending.isEmpty, source.currentSpace(ofDisplay: listedTarget.displayIdentifier) != spaceId {
            _ = try await spaceSwitcher.switchTo(
                spaceID: spaceId, in: listedSpaces)
            invalidateSnapshot()
        }
        // The windows moved, but cleanup (switching back) failed: tell the caller
        if pending.isEmpty, let lastError { throw lastError }
        return results
    }

    /// The target as the user sees it in Mission Control: "desktop 2", with the display when there are several
    private func desktopName(of space: ListedSpace) -> String {
        let desktop = space.displayLocalIndex.map { "desktop \($0)" } ?? "a full-screen space"
        let displays = Set(listedSpaces.map(\.displayIdentifier))
        return displays.count > 1 ? "\(desktop) on display \(space.space.display)" : desktop
    }

    /// Asks where the windows are until all arrived on the space or the verification time is up.
    private func waitForArrival(of windows: [Window], on spaceId: Int) async -> Set<Int> {
        let deadline = ContinuousClock.now.advanced(by: moveVerificationTimeout)
        var arrived: Set<Int> = []
        while true {
            let locations = source.spaceIDs(forWindows: windows.map(\.id))
            for window in windows where locations[window.id] == [spaceId] { arrived.insert(window.id) }
            if arrived.count == windows.count || ContinuousClock.now >= deadline { return arrived }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// A strategy failed only if the windows still exist and are still on their original space;
    /// a window that closed meanwhile says nothing about the strategy.
    private func strategyHadNoEffect(on windows: [Window]) -> Bool {
        let locations = source.spaceIDs(forWindows: windows.map(\.id))
        return !windows.isEmpty && windows.allSatisfy { locations[$0.id] == [$0.space] }
    }

    // MARK: - Windows that hide with their app

    /// Moves the windows that hide with their app to the space shown on their display, so their app shows them there
    /// when it becomes active (a click, Cmd-Tab) instead of switching the display to their old space.
    func letHiddenWindowsGoAlong(in snapshot: SpaceSnapshot) async {
        for window in snapshot.windows where window.state == .hidesWithApp {
            guard let display = snapshot.spaces.first(where: { $0.id == window.space })?.displayIdentifier,
                  let shownSpace = snapshot.spaces.first(where: { $0.displayIdentifier == display && $0.isVisible }),
                  let shown = listedSpaces.first(where: { $0.space.id == shownSpace.id }),
                  shown.space.id != window.space, shown.space.type != .fullscreen else { continue }
            await moveQuietly([window], to: shown)
        }
    }

    /// Before a switch to the space: the app of the window that comes forward there is activated on arrival, so its
    /// windows that hide with it are moved there first
    private func bringHiddenWindows(to target: ListedSpace) async {
        let current = await snapshotOffMainThread()
        guard let pid = lastWindow(onSpace: target.space.id)?.pid
                ?? current.windows.first(where: { $0.space == target.space.id && !$0.isSticky && $0.state != .hidesWithApp })?.pid else { return }
        let hiding = current.windows.filter { $0.state == .hidesWithApp && $0.pid == pid && $0.space != target.space.id }
        if !hiding.isEmpty { await moveQuietly(hiding, to: target) }
    }

    /// Moves windows only with the bridged operation, which shows nothing; with no such way the windows stay
    private func moveQuietly(_ windows: [Window], to target: ListedSpace) async {
        guard let bridged = moveStrategies.first(where: {
            $0.kind == .bridgedOperation && failedMoveStrategies[$0.kind] == nil && $0.unavailability() == nil
        }) else { return }
        try? await bridged.move(windows, to: target, spaces: listedSpaces, returnToOrigin: true)
        let arrived = await waitForArrival(of: windows, on: target.space.id)
        invalidateSnapshot()
        Logger(subsystem: "com.quantor.TilingBud", category: "move")
            .info("windows hiding with their app \(windows.map(\.id), privacy: .public) moved along to space \(target.space.id, privacy: .public): \(arrived.count == windows.count ? "arrived" : "did not arrive", privacy: .public)")
    }

    // MARK: - Space switching state

    /// Shows the mechanism that just switched as the verified one; logged when it changes.
    private func recordVerifiedSwitch(by mechanism: SpaceSwitchMechanism) {
        let status = CapabilityStatus.available(mechanism: mechanism.code, verification: .verified)
        guard capabilities[.spaceSwitching] != status else { return }
        capabilities[.spaceSwitching] = status
        Self.capabilityLogger.info("spaceSwitching: \(mechanism.code.rawValue, privacy: .public) verified on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public)")
    }

    // MARK: - Move strategy state

    private static let capabilityLogger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")
    private static let moveLogger = Logger(subsystem: "com.quantor.TilingBud", category: "move")

    private func markVerified(_ kind: WindowMoveStrategyKind) {
        guard !verifiedMoveStrategies.contains(kind) else { return }
        verifiedMoveStrategies.insert(kind)
        failedMoveStrategies[kind] = nil
        Self.capabilityLogger.info("windowMove: \(kind.code.rawValue, privacy: .public) verified on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public)")
        updateMoveStatus()
    }

    /// Drops a strategy for the session, unless it already worked in this session or no other
    /// strategy is left: then the failure is only that window's and is reported per window.
    private func markFailed(_ kind: WindowMoveStrategyKind, observed: String) {
        let otherCandidates = moveStrategies.contains {
            $0.kind != kind && failedMoveStrategies[$0.kind] == nil && $0.unavailability() == nil
        }
        // Dropping the last usable strategy would only switch the feature off for the session
        guard !verifiedMoveStrategies.contains(kind), otherCandidates else {
            Self.capabilityLogger.info("windowMove: \(kind.code.rawValue, privacy: .public) stays in use after a failed move (verified earlier or no other strategy left): \(observed, privacy: .public)")
            return
        }
        failedMoveStrategies[kind] = observed
        Self.capabilityLogger.info("windowMove: \(kind.code.rawValue, privacy: .public) failed on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public): \(observed, privacy: .public)")
        updateMoveStatus()
    }

    /// The needs of the move strategies that can still be used. A strategy's needs are required for window move if it
    /// is the first one that will be tried, optional if it is only a later fallback.
    var moveNeeds: [SystemRequirements.Need] {
        let feature = Capability.windowMove.displayName
        let candidates = moveStrategies.filter { failedMoveStrategies[$0.kind] == nil }
        var needs: [SystemRequirements.Need] = []
        for (index, strategy) in candidates.enumerated() {
            needs += strategy.requirements.map {
                SystemRequirements.Need(requirement: $0, feature: feature, isRequired: index == 0)
            }
        }
        return needs
    }

    /// Derives the window-move status from the strategies: the first one that can still run is
    /// the one in use; unavailable with every strategy's reason if none can.
    private func updateMoveStatus() {
        if let base = moveBaseStatus, !base.isAvailable {
            capabilities[.windowMove] = base   // results cannot be verified, so no strategy is offered
            return
        }
        var reasons: [String] = []
        var advice: LocalizedStringResource?
        for strategy in moveStrategies {
            if let failed = failedMoveStrategies[strategy.kind] {
                reasons.append("\(strategy.kind.code.rawValue) failed: \(failed)")
            } else if let unavailable = strategy.unavailability() {
                reasons.append("\(strategy.kind.code.rawValue): \(unavailable.reason ?? "")")
                advice = advice ?? unavailable.advice
            } else {
                capabilities[.windowMove] = .available(
                    mechanism: strategy.kind.code,
                    verification: verifiedMoveStrategies.contains(strategy.kind) ? .verified : .unverified)
                return
            }
        }
        capabilities[.windowMove] = .unavailable(code: .moveNoneWorks, detail: reasons.joined(separator: "; "), advice: advice)
    }

    // MARK: - Space management

    func createSpace(onDisplay displayPosition: Int?) async throws -> Int {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard capabilities[.spaceManagement]?.isAvailable == true else { throw TilingManagerError.unsupported }

        _ = await snapshotOffMainThread()
        let before = Set(listedSpaces.map(\.space.id))
        let position = try displayPosition ?? focusedDisplayPosition()
        guard let display = listedSpaces.first(where: { $0.space.display == position })?.displayIdentifier else {
            throw TilingManagerError.invalidTarget("Display \(position) does not exist")
        }
        try await editingSpaces { try await spaceEditor.addSpace(onDisplay: display) }

        if let created = await waitForSpaces({ Set($0.map(\.space.id)).subtracting(before).first }) { return created }
        throw TilingManagerError.operationFailed("No new space appeared; the system may have refused (a display can hold at most 16 spaces)")
    }

    func destroySpace(id: Int) async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard capabilities[.spaceManagement]?.isAvailable == true else { throw TilingManagerError.unsupported }

        _ = await snapshotOffMainThread()
        guard let target = listedSpaces.first(where: { $0.space.id == id }) else {
            throw TilingManagerError.invalidTarget("Space \(id) does not exist")
        }
        guard target.displayLocalIndex != nil else {
            throw TilingManagerError.invalidTarget("A full-screen space cannot be removed here")
        }
        let regularOnDisplay = listedSpaces.filter { $0.displayIdentifier == target.displayIdentifier && $0.displayLocalIndex != nil }
        guard regularOnDisplay.count > 1 else {
            throw TilingManagerError.invalidTarget("The last space of a display cannot be removed")
        }
        let position = missionControlPosition(of: target)
        try await editingSpaces { try await spaceEditor.removeSpace(atPosition: position, onDisplay: target.displayIdentifier) }

        let gone: Bool = await waitForSpaces { spaces in spaces.contains(where: { $0.space.id == id }) ? nil : true } ?? false
        guard gone else { throw TilingManagerError.operationFailed("The space is still there; Mission Control did not remove it") }
    }

    /// 1-based position of a space in its display's spaces bar in Mission Control, which shows the full-screen spaces
    /// between the desktops; the listing keeps Mission Control's order
    private func missionControlPosition(of space: ListedSpace) -> Int {
        let onDisplay = listedSpaces.filter { $0.displayIdentifier == space.displayIdentifier }
        return (onDisplay.firstIndex { $0.space.id == space.space.id } ?? 0) + 1
    }

    func moveSpace(id: Int, toDisplay identifier: String) async throws {
        _ = await snapshotOffMainThread()
        guard let space = listedSpaces.first(where: { $0.space.id == id }) else {
            throw TilingManagerError.invalidTarget("Space \(id) does not exist")
        }
        guard space.displayLocalIndex != nil else {
            throw TilingManagerError.invalidTarget("A full-screen space cannot be moved")
        }
        func isTarget(_ listed: ListedSpace) -> Bool { listed.displayIdentifier.caseInsensitiveCompare(identifier) == .orderedSame }
        guard !isTarget(space) else { return }
        guard let targetDisplay = listedSpaces.first(where: isTarget)?.displayIdentifier else {
            throw TilingManagerError.invalidTarget("Display \(identifier) is not connected")
        }
        let regularOnDisplay = listedSpaces.filter { $0.displayIdentifier == space.displayIdentifier && $0.displayLocalIndex != nil }
        guard regularOnDisplay.count > 1 else {
            throw TilingManagerError.invalidTarget("The last space of a display cannot be moved")
        }
        // The window server moves the space directly; Mission Control's drag is the fallback
        if await moveSpaceDirectly(id, to: targetDisplay, isTarget: isTarget) { return }

        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard capabilities[.spaceManagement]?.isAvailable == true else { throw TilingManagerError.unsupported }
        let position = missionControlPosition(of: space)
        try await editingSpaces {
            try await spaceEditor.moveSpace(atPosition: position, onDisplay: space.displayIdentifier, toDisplay: targetDisplay)
        }

        let moved: Bool = await waitForSpaces { spaces in
            spaces.first(where: { $0.space.id == id }).map(isTarget) == true ? true : nil
        } ?? false
        guard moved else { throw TilingManagerError.operationFailed("The space is still on its display; Mission Control did not move it") }
    }

    /// Reorders a space on its display through the window server's bridged operation; there is no other way
    // macos-behavior: bridged-space-move
    func moveSpace(id: Int, toPosition position: Int) async throws {
        _ = await snapshotOffMainThread()
        guard let space = listedSpaces.first(where: { $0.space.id == id }), space.displayLocalIndex != nil else {
            throw TilingManagerError.invalidTarget("Space \(id) is no desktop")
        }
        guard let directSpaceMove, directSpaceMoveFailure == nil else { throw TilingManagerError.unsupported }
        guard directSpaceMove(id, space.displayIdentifier, position - 1) else {
            throw TilingManagerError.operationFailed("The window server did not take the space move")
        }
        let moved: Bool = await waitForSpaces { spaces in
            spaces.first(where: { $0.space.id == id })?.displayLocalIndex == position ? true : nil
        } ?? false
        guard moved else { throw TilingManagerError.operationFailed("Space \(id) did not move to position \(position)") }
    }

    /// Moves a space to the end of a display through the window server's bridged operation. A move without effect drops
    /// the way for the session.
    /// - Returns: True when the space is on the display afterwards
    // macos-behavior: bridged-space-move
    private func moveSpaceDirectly(_ id: Int, to display: String, isTarget: @escaping (ListedSpace) -> Bool) async -> Bool {
        guard let directSpaceMove, directSpaceMoveFailure == nil else { return false }
        let index = listedSpaces.filter { $0.displayIdentifier == display && $0.displayLocalIndex != nil }.count
        guard directSpaceMove(id, display, index) else {
            dropDirectSpaceMove("the bridged operation could not be issued")
            return false
        }
        let moved: Bool = await waitForSpaces { spaces in
            spaces.first(where: { $0.space.id == id }).map(isTarget) == true ? true : nil
        } ?? false
        guard moved else {
            dropDirectSpaceMove("space \(id) stayed on its display")
            return false
        }
        if !directSpaceMoveVerified {
            directSpaceMoveVerified = true
            Self.capabilityLogger.info("spaceMove: \(DiagnosticCode.spaceMoveBridged.rawValue, privacy: .public) verified on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public)")
        }
        return true
    }

    private func dropDirectSpaceMove(_ observed: String) {
        directSpaceMoveFailure = observed
        Self.capabilityLogger.info("spaceMove: \(DiagnosticCode.spaceMoveBridged.rawValue, privacy: .public) failed on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public): \(observed, privacy: .public); Mission Control for the rest of the session")
    }

    // MARK: - Stand-ins

    /// Spaces standing in for a space whose display is away, by their own identifier: listed with the absent space's
    private var lentIdentities: [String: String] = [:]

    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {
        lentIdentities[ownStableID] = stableID
        invalidateSnapshot()
    }

    // MARK: - Space editing state

    /// Where a failure of the Mission Control way is kept: per macOS build, so Settings shows the way as unavailable
    /// from the start on the next launch instead of after another press
    private let spaceEditingRecord: UserDefaults
    private static var spaceEditingFailureKey: String {
        "spaceManagementFailed.\(MacOSVersion.current.build ?? MacOSVersion.current.description)"
    }
    private static var spaceEditingVerifiedKey: String {
        "spaceManagementVerified.\(MacOSVersion.current.build ?? MacOSVersion.current.description)"
    }

    /// Runs one Mission Control edit: a success verifies the way for this macOS build, a refusal by Mission Control is
    /// tried once more. A second refusal turns the way off for this build (`retrySpaceEditing` turns it on again) only
    /// while it never worked on it; after that it fails only this edit.
    // macos-behavior: mission-control-space-editing
    private func editingSpaces(_ edit: () async throws -> Void) async throws {
        do {
            do {
                try await edit()
            } catch TilingManagerError.operationFailed(let observed), TilingManagerError.invalidTarget(let observed) {
                // A display that just went away or came back can leave Mission Control without a spaces bar for a moment
                Self.capabilityLogger.info("spaceManagement: refused once, trying again: \(observed.english, privacy: .public)")
                try? await Task.sleep(for: Self.spaceEditingRetryDelay)
                try await edit()
            }
            spaceEditingRecord.set(true, forKey: Self.spaceEditingVerifiedKey)
            let verified = CapabilityStatus.available(mechanism: capabilities[.spaceManagement]?.code, verification: .verified)
            if capabilities[.spaceManagement] != verified {
                capabilities[.spaceManagement] = verified
                Self.capabilityLogger.info("spaceManagement: Mission Control verified on macOS \(MacOSVersion.current.description, privacy: .public)")
            }
        } catch let error as TilingManagerError {
            if case .operationFailed(let observed) = error { recordSpaceEditingFailure(observed) }
            if case .invalidTarget(let observed) = error { recordSpaceEditingFailure(observed) }
            throw error
        }
    }

    /// Time for Mission Control to close before the second try
    private static let spaceEditingRetryDelay: Duration = .milliseconds(800)

    /// The observation is kept for the next launches in English, the language of the log and the compatibility notes
    private func recordSpaceEditingFailure(_ observed: LocalizedStringResource) {
        guard !spaceEditingRecord.bool(forKey: Self.spaceEditingVerifiedKey) else {
            Self.capabilityLogger.info("spaceManagement: refused twice, kept: it worked on this build before: \(observed.english, privacy: .public)")
            return
        }
        let detail = "macOS \(MacOSVersion.current.description): \(observed.english)"
        capabilities[.spaceManagement] = .unavailable(code: .spaceEditRefused, detail: detail)
        spaceEditingRecord.set(detail, forKey: Self.spaceEditingFailureKey)
        Self.capabilityLogger.info("spaceManagement: \(DiagnosticCode.spaceEditRefused.rawValue, privacy: .public) \(detail, privacy: .public)")
    }

    func retrySpaceEditing() {
        spaceEditingRecord.removeObject(forKey: Self.spaceEditingFailureKey)
        var statuses = NativeCapabilities.evaluate(api: api)
        capabilities[.spaceManagement] = statuses.removeValue(forKey: .spaceManagement)
    }

    /// Position (1-based) of the display that has focus in the display order.
    private func focusedDisplayPosition() throws -> Int {
        listedSpaces.first(where: { $0.space.hasFocus })?.space.display ?? 1
    }

    /// Reads the space list repeatedly until `extract` finds something or time is up.
    private func waitForSpaces<T>(_ extract: ([ListedSpace]) -> T?) async -> T? {
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            invalidateSnapshot()
            _ = await snapshotOffMainThread()
            if let value = extract(listedSpaces) { return value }
        }
        return nil
    }

    // MARK: - Quitting

    /// Every Mission Control desktop is a space
    let unusedDesktops: [String: Int] = [:]
    /// macOS keeps the windows on their spaces itself
    var missionControlIsOpen = false

    /// Mission Control keeps every window on screen on its space
    let hasParkedWindows = false
    func putWindowsBack() async {}

    // MARK: - All spaces

    var onAllSpacesStatus: CapabilityStatus {
        api.processAssignToAllSpaces != nil && api.processAssignToSpace != nil
            ? .available(mechanism: .propertiesProcessAssignment)
            : .unavailable(code: .missingProcessAssignment)
    }

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        guard onAllSpacesStatus.isAvailable,
              let connection = api.mainConnectionID?() else {
            throw TilingManagerError.unsupported
        }
        let status: Int32
        if enabled {
            status = api.processAssignToAllSpaces?(connection, Int32(pid)) ?? -1
        } else {
            guard let space = restoreSpaceID else {
                throw TilingManagerError.invalidTarget("Undoing \"all spaces\" needs the space to put the windows on")
            }
            status = api.processAssignToSpace?(connection, Int32(pid), UInt64(space)) ?? -1
        }
        guard status == 0 else { throw TilingManagerError.operationFailed("The system refused the change (code \(status))") }
        invalidateSnapshot()
    }
}
