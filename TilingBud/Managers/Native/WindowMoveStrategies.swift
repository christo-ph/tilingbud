// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMoveStrategies.swift
//  TilingBud
//
//  The ways of moving a window to another space. `NativeManager` tries them in the order of
//  the version profile, verifies every attempt by asking where the windows are, and drops a
//  strategy for the session when it had no effect.
//
//  1. Bridged move operation: the window server moves the window, instantly and invisibly.
//     Works on macOS 27; accepted without effect on macOS 26.6.2.
//  2. Drag during a space switch: hold the window at its title bar while the shown space
//     changes, drop it, optionally switch back. Visible, about 1 s, needs only Accessibility and
//     the system's space shortcuts. Built from the reusable blocks in WindowDrag.swift.
//  3. Process assignment: the window server puts every window of an app on the space, then the
//     assignment is released. Instant and invisible, but only for moves of all windows of an app.
//

import Foundation
import CoreGraphics
import ApplicationServices
import os

/// A failure that says something about one window, not about the strategy: the window could not be
/// brought forward, has no title bar to hold, or did not follow the grab. The strategy stays in use.
nonisolated struct WindowNotMovableError: LocalizedTextError {
    let text: LocalizedStringResource

    init(reason: LocalizedStringResource) {
        text = reason
    }

    /// In English (log)
    var reason: String { text.english }
}

/// A way of moving windows to another space. The caller verifies where the windows ended up.
@MainActor
protocol WindowMoveStrategy {
    var kind: WindowMoveStrategyKind { get }

    /// Permissions and system settings the strategy depends on
    var requirements: [SystemRequirement] { get }

    /// Why the strategy cannot run on this system right now (an unavailable status), nil if it can
    func unavailability() -> CapabilityStatus?

    /// Moves the windows to the target space.
    ///
    /// - Parameters:
    ///   - windows: Windows to move, none of them already on the target
    ///   - target: Target space with its display and position
    ///   - spaces: All spaces of the last snapshot
    ///   - returnToOrigin: Whether a strategy that has to show the target space on its way shows the
    ///     original space again afterwards (false when the user follows the window)
    /// - Throws: When the request could not be issued or cleanup failed; the windows may have moved anyway
    func move(_ windows: [Window], to target: ListedSpace, spaces: [ListedSpace], returnToOrigin: Bool) async throws
}

// MARK: - Bridged operation

@MainActor
// macos-behavior: bridged-window-move
struct BridgedMoveStrategy: WindowMoveStrategy {
    let mover: WindowMoving

    var kind: WindowMoveStrategyKind { .bridgedOperation }

    var requirements: [SystemRequirement] { [] }

    func unavailability() -> CapabilityStatus? {
        mover.isSupported ? nil : .unavailable(code: .missingBridgedMove)
    }

    func move(_ windows: [Window], to target: ListedSpace, spaces: [ListedSpace], returnToOrigin: Bool) async throws {
        guard mover.requestMove(windowIDs: windows.map(\.id), toSpaceID: target.space.id) else {
            throw TilingManagerError.operationFailed("The system did not accept the move request")
        }
    }
}

// MARK: - Process assignment

/// Moves every window of one app: assigns the app to the target space, waits until the windows are there and releases
/// the assignment (space 0), so new windows of the app open on the shown space again. The caller uses it only when all
/// windows of the app go to the target.
@MainActor
// macos-behavior: process-assign-to-space
struct ProcessAssignmentStrategy: WindowMoveStrategy {
    let assigner: ProcessSpaceAssigning
    let source: WindowServerSource

    /// How long the windows may take to show up on the target before the assignment is released
    var arrivalTimeout: Duration = .milliseconds(600)

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "move")

    var kind: WindowMoveStrategyKind { .processAssignment }

    var requirements: [SystemRequirement] { [] }

    func unavailability() -> CapabilityStatus? {
        assigner.isSupported ? nil : .unavailable(code: .missingProcessAssignment)
    }

    func move(_ windows: [Window], to target: ListedSpace, spaces: [ListedSpace], returnToOrigin: Bool) async throws {
        let pids = Set(windows.map(\.pid))
        guard pids.count == 1, let pid = pids.first else {
            throw TilingManagerError.operationFailed("The system did not accept the move request")
        }
        guard let status = assigner.assign(pid: pid, toSpace: target.space.id) else {
            throw TilingManagerError.operationFailed("The system did not accept the move request")
        }
        defer { release(pid) }
        guard status == 0 else {
            Self.logger.info("assigning process \(pid, privacy: .public) to space \(target.space.id, privacy: .public) returned \(status, privacy: .public)")
            throw TilingManagerError.operationFailed("The system did not accept the move request")
        }
        // The assignment also catches windows that open while it is set: release it as soon as the windows are there
        let ids = windows.map(\.id)
        let deadline = ContinuousClock.now.advanced(by: arrivalTimeout)
        while ContinuousClock.now < deadline {
            let locations = source.spaceIDs(forWindows: ids)
            if ids.allSatisfy({ locations[$0] == [target.space.id] }) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func release(_ pid: Int) {
        let status = assigner.assign(pid: pid, toSpace: 0)
        if status != 0 {
            Self.logger.error("releasing the space assignment of process \(pid, privacy: .public) returned \(status.map(String.init) ?? "nothing", privacy: .public)")
        }
    }
}

// MARK: - Drag during a space switch

@MainActor
final class DragMoveStrategy: WindowMoveStrategy {

    /// Whole sequences tried per window; a failed attempt leaves the window where it was
    // macos-behavior: drag-move-during-switch
    static let attempts = 2

    private let driver: WindowDragDriving
    private let source: WindowServerSource
    private let switcher: SpaceSwitcher
    private let timing: DragTiming
    private let heldSwitcher: HeldSpaceSwitcher

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "move")

    /// - Parameters:
    ///   - switcher: Switches back to the original space (without a held window, so by swipe)
    ///   - timing: Pauses and timeouts, from the version profile
    ///   - heldSwitchOrder: Ways to change the space while holding, from the version profile
    init(driver: WindowDragDriving, source: WindowServerSource, switcher: SpaceSwitcher,
         timing: DragTiming = .standard, heldSwitchOrder: [HeldSpaceSwitch] = HeldSpaceSwitch.allCases) {
        self.driver = driver
        self.source = source
        self.switcher = switcher
        self.timing = timing
        self.heldSwitcher = HeldSpaceSwitcher(driver: driver, timing: timing, order: heldSwitchOrder)
    }

    var kind: WindowMoveStrategyKind { .dragDuringSwitch }

    var requirements: [SystemRequirement] {
        [.permission(.accessibility),
         .systemShortcut(id: SymbolicHotKeys.SpaceStep.left.id),
         .systemShortcut(id: SymbolicHotKeys.SpaceStep.right.id)]
    }

    func unavailability() -> CapabilityStatus? {
        guard driver.accessibilityGranted else {
            return .unavailable(code: .dragNeedsAccessibility, advice: "Needs Accessibility access")
        }
        let disabled = [SymbolicHotKeys.SpaceStep.left, .right].filter { driver.stepShortcut($0) == nil }
        guard !disabled.isEmpty else { return nil }
        let names = disabled.map { "\"\(SymbolicHotKeys.knownNames[$0.id] ?? "")\"" }.formatted(.list(type: .and))
        return .unavailable(code: .dragNeedsShortcut, detail: names,
                            advice: "Needs the keyboard shortcut \(names) (System Settings > Keyboard > Keyboard Shortcuts > Mission Control)")
    }

    func move(_ windows: [Window], to target: ListedSpace, spaces: [ListedSpace], returnToOrigin: Bool) async throws {
        guard let targetPosition = target.displayLocalIndex else {
            throw TilingManagerError.invalidTarget("Windows cannot be moved to a full-screen space")
        }
        let display = target.displayIdentifier
        let onDisplay = spaces.filter { $0.displayIdentifier == display && $0.displayLocalIndex != nil }
        for window in windows where !onDisplay.contains(where: { $0.space.id == window.space }) {
            throw TilingManagerError.invalidTarget(
                "Window \(window.id) is on another display; the drag fallback moves windows only between spaces of one display")
        }

        let shownBefore = source.currentSpace(ofDisplay: display)
        let pointerBefore = driver.pointerLocation()

        var moveError: Error?
        for window in windows {
            do {
                try await move(window, toPosition: targetPosition, targetID: target.space.id, display: display, onDisplay: onDisplay)
            } catch {
                moveError = moveError ?? error
            }
        }

        if let pointerBefore { driver.warpPointer(to: pointerBefore) }
        // Put the user back where they were, unless they follow the window (or nothing moved and
        // the target is shown anyway)
        let stayOnTarget = !returnToOrigin && moveError == nil
        if !stayOnTarget, let shownBefore, source.currentSpace(ofDisplay: display) != shownBefore {
            do {
                try await switcher.switchTo(spaceID: shownBefore, in: spaces)
            } catch {
                Self.logger.error("could not return to space \(shownBefore, privacy: .public): \(error.localizedDescription, privacy: .public)")
                throw TilingManagerError.operationFailed("Could not return to the original space: \(error.text)")
            }
            if let pointerBefore { driver.warpPointer(to: pointerBefore) }
        }
        if let moveError { throw moveError }
    }

    /// Runs the whole sequence for one window, up to `attempts` times.
    private func move(_ window: Window, toPosition targetPosition: Int, targetID: Int, display: String,
                      onDisplay: [ListedSpace]) async throws {
        func position() -> Int? {
            guard let active = source.currentSpace(ofDisplay: display) else { return nil }
            return onDisplay.first(where: { $0.space.id == active })?.displayLocalIndex
        }
        func windowPosition() -> Int? {
            onDisplay.first(where: { $0.space.id == window.space })?.displayLocalIndex
        }
        func wait(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
            await waitUntil(timeout, polling: timing.pollInterval, driver: driver, condition)
        }

        // Started by a shortcut, its keys may still be down: wait so the press is a plain click
        _ = await wait(timing.modifierReleaseTimeout) { !driver.modifierKeysHeld() }

        /// Whether the window was held in any attempt; if never, the failure is the window's
        var everHeld = false

        for attempt in 1...Self.attempts {
            // A window moved by shortcut is usually the focused one here already: no switch or activation to wait for
            let wasInFront = source.frontmostPid() == window.pid && position() == windowPosition()
            try driver.focus(window)
            guard await wait(timing.switchTimeout, { position() == windowPosition() }) else {
                throw WindowNotMovableError(reason: "The space of window \(window.id) did not come forward")
            }
            // The first press on an app that is not active only activates it
            if !wasInFront {
                _ = await wait(timing.switchTimeout) { source.frontmostPid() == window.pid }
                await driver.pause(timing.afterFocus)
            }
            let grip = WindowGrip(driver: driver, timing: timing)
            let held: Bool
            do {
                held = try await grip.take(window)
            } catch {
                throw WindowNotMovableError(reason: error.text)
            }
            guard held else {
                Self.logger.info("attempt \(attempt, privacy: .public): window \(window.id, privacy: .public) did not follow the grab")
                continue
            }
            everHeld = true
            let way = await heldSwitcher.travel(toPosition: targetPosition, position: position, holding: grip)
            if !(await grip.release()) {
                Self.logger.info("window \(window.id, privacy: .public) was let go away from where it was taken")
            }
            let arrived = await wait(timing.arrivalTimeout) {
                source.spaceIDs(forWindows: [window.id])[window.id] == [targetID]
            }
            if arrived {
                Self.logger.info("moved window \(window.id, privacy: .public) by drag with \(way?.rawValue ?? "-", privacy: .public) (attempt \(attempt, privacy: .public))")
                return
            }
            Self.logger.info("attempt \(attempt, privacy: .public): window \(window.id, privacy: .public) did not arrive on space \(targetID, privacy: .public)")
        }
        guard everHeld else {
            throw WindowNotMovableError(reason: "Window \(window.id) did not follow the grab at its title bar")
        }
        throw TilingManagerError.operationFailed("Window \(window.id) could not be dragged to the target space")
    }
}
