// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceSwitcher.swift
//  TilingBud
//
//  Switches the shown space of a display to a given space and checks that it worked. The ways
//  are tried in the order of the version profile (default below); each one is verified by
//  reading the active space again, and the next one runs if it did not arrive.
//
//  The default profile (macOS 27 and later) tries the Dock swipe first: with progress near 0 and a high
//  velocity it switches in a short moment (a jump over three spaces is shown after 0.22 s on 27.0.1), while
//  the ways that focus a window play the full slide. The macOS 26 order, not measured with SIP on yet:
//
//  1. Window focus: bring the frontmost window of the target space forward. macOS then shows
//     that space directly, without sliding through the spaces in between: one slide of about 0.45 s
//     whatever the distance (26.6.2 and 27.0.1 with SIP on). Only possible if the space has a window.
//  2. Helper window: an invisible window of TilingBud is put on the space and focused the same way;
//     macOS shows its space directly in one slide, also for a space without windows, where the
//     swipe would slide through every space in between (about 2 s from space 1 to 11).
//  3. Dock swipe: one swipe per space to cross (a single faster swipe still crosses only one).
//     If the display moved the wrong way, the swipe direction is flipped (and remembered) and
//     the switch is repeated once; the Dock's reading of the direction has differed between
//     macOS releases, so it is learned instead of assumed.
//  4. The system's "Switch to Desktop N" shortcut, if the user enabled it; where it is enabled it
//     comes before the swipe, as it jumps directly.
//  Otherwise an error that says what to enable.
//
//  A way that had no effect at all while a later one worked is skipped for the rest of the
//  session (the swipe only while a shortcut exists for the target), so a macOS build that
//  ignores it does not cost a verification timeout on every switch.
//
//  A busy Mac shows the space seconds late: before reporting a failure the switcher waits a while
//  longer, and a switch asked for meanwhile waits for it, so no second swipe is sent from the old
//  position. Failures in a row are reported once, for the notice with recommendations.
//

import Foundation
import CoreGraphics
import AppKit
import os

/// The effects the switcher needs; a protocol so the logic can be tested without touching the desktop.
@MainActor
protocol SpaceSwitchDriver {
    /// Makes the display the one that receives gestures (moves the pointer there if it is on another display).
    /// The returned closure puts everything back.
    func focusDisplay(_ identifier: String) -> () -> Void

    /// Brings the frontmost window of the space forward, which makes macOS show that space.
    /// False if the space has no window that can be focused.
    func focusFrontWindow(onSpace spaceID: Int) -> Bool

    /// The window `focusFrontWindow` just focused did not bring its space forward.
    func windowFocusDidNotShowSpace()

    /// Puts an invisible window of TilingBud on the space and focuses it, which makes macOS show
    /// that space directly, also when it has no window. False if that is not possible.
    func focusHelperWindow(onSpace spaceID: Int) -> Bool

    /// Takes the helper window away again.
    func hideHelperWindow()

    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut?
    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool

    /// True while a mouse button is held: the Dock ignores the swipe then
    var isMouseButtonDown: Bool { get }
}

extension SpaceSwitchDriver {
    func windowFocusDidNotShowSpace() {}
    func focusHelperWindow(onSpace spaceID: Int) -> Bool { false }
    func hideHelperWindow() {}
}

/// Ways of switching the shown space, in the default order.
nonisolated enum SpaceSwitchMechanism: String, CaseIterable {
    case windowFocus
    case helperWindow
    case dockSwipe
    case desktopShortcut

    var code: DiagnosticCode {
        switch self {
        case .windowFocus: return .switchWindowFocus
        case .helperWindow: return .switchHelperWindow
        case .dockSwipe: return .switchDockSwipe
        case .desktopShortcut: return .switchDesktopShortcut
        }
    }
}

@MainActor
final class SpaceSwitcher {
    private let driver: SpaceSwitchDriver
    private let order: [SpaceSwitchMechanism]
    private let readCurrentSpace: (String) -> Int?
    private let verificationTimeout: Duration

    /// How long a window focus may take to show its space; it takes up to 0.3 s when it works
    private let windowFocusTimeout: Duration

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "switch")

    /// True once the swipe direction turned out to be the opposite of what was assumed.
    private(set) var swipeInverted = false

    /// Whether the pointer goes back to where it was after a switch on another display moved it there for the swipe
    var returnsPointer = true

    /// True once a swipe had no effect at all while the shortcut switched
    private(set) var swipeHadNoEffect = false

    /// True once focusing a window did not bring its space forward, while it never worked in this session
    private(set) var windowFocusHadNoEffect = false

    /// True once focusing a window brought its space forward in this session
    private var windowFocusWorked = false

    /// True once the helper window failed `windowFocusFailureLimit` times in a row without ever
    /// working in this session; a single failure happens (26.6.2: one of eleven jumps)
    private(set) var helperWindowHadNoEffect = false
    private var helperWindowWorked = false
    private var helperWindowFailures = 0

    /// Failed window focus switches in a row while it never worked; one window can fail for its own
    /// reasons (a Safari window without Accessibility element on 26.6.2), so one failure says little
    private var windowFocusFailures = 0

    /// Failures in a row after which a way that never worked is skipped for the session
    static let windowFocusFailureLimit = 3

    /// How long the display may take to show the space after every way was tried: a busy Mac switches late
    private let lateTimeout: Duration

    /// The switch running now: the next one starts when it is over
    private var running: Task<Void, Never>?

    /// Switches in a row that did not arrive at all
    private(set) var failuresInARow = 0

    /// Failures in a row after which `onTrouble` is called, once until a switch arrives again
    static let troubleLimit = 3

    /// Called when `troubleLimit` switches in a row did not arrive
    var onTrouble: (() -> Void)?

    /// What a series of swipes did.
    private enum SwipeOutcome {
        case arrived
        case movedElsewhere
        case noEffect
    }

    /// - Parameters:
    ///   - order: Ways to try, from the version profile
    init(driver: SpaceSwitchDriver, order: [SpaceSwitchMechanism] = SpaceSwitchMechanism.allCases,
         verificationTimeout: Duration = .seconds(1), windowFocusTimeout: Duration = .milliseconds(500),
         lateTimeout: Duration = .seconds(3), readCurrentSpace: @escaping (String) -> Int?) {
        self.driver = driver
        self.order = order
        self.verificationTimeout = verificationTimeout
        self.lateTimeout = lateTimeout
        self.windowFocusTimeout = min(windowFocusTimeout, verificationTimeout)
        self.readCurrentSpace = readCurrentSpace
    }

    /// The N of "Switch to Desktop N": macOS counts the desktops of all displays in the window server's order (main
    /// display first), not per display; nil for a full-screen space
    // macos-behavior: desktop-shortcut-counts-all-displays
    static func desktopNumber(of spaceID: Int, in spaces: [ListedSpace]) -> Int? {
        spaces.filter { $0.displayLocalIndex != nil }.firstIndex { $0.space.id == spaceID }.map { $0 + 1 }
    }

    /// Switches to the space.
    ///
    /// - Parameters:
    ///   - spaceID: Target space
    ///   - spaces: All spaces with their display and position on it
    /// - Returns: The mechanism that switched, nil if the space was already shown
    @discardableResult
    func switchTo(spaceID: Int, in spaces: [ListedSpace]) async throws -> SpaceSwitchMechanism? {
        let previous = running
        let current = Task { () async throws -> SpaceSwitchMechanism? in
            await previous?.value
            return try await perform(spaceID: spaceID, in: spaces)
        }
        running = Task { _ = try? await current.value }
        return try await current.value
    }

    private func perform(spaceID: Int, in spaces: [ListedSpace]) async throws -> SpaceSwitchMechanism? {
        guard let target = spaces.first(where: { $0.space.id == spaceID }) else {
            throw TilingManagerError.invalidTarget("Space \(spaceID) does not exist")
        }
        guard let desktopNumber = Self.desktopNumber(of: spaceID, in: spaces) else {
            throw TilingManagerError.invalidTarget("Switching to a full-screen space is not supported")
        }
        let display = target.displayIdentifier
        // Positions count every space of the display in Mission Control's order, full-screen spaces included: a swipe
        // crosses them too, and the display may be showing one when the switch starts
        // macos-behavior: space-swipe-crosses-full-screen
        let onDisplay = spaces.filter { $0.displayIdentifier == display }
        guard let targetIndex = onDisplay.firstIndex(where: { $0.space.id == spaceID }) else {
            throw TilingManagerError.invalidTarget("Space \(spaceID) does not exist")
        }
        let targetPosition = targetIndex + 1

        func position() -> Int? {
            guard let active = readCurrentSpace(display),
                  let index = onDisplay.firstIndex(where: { $0.space.id == active }) else { return nil }
            return index + 1
        }
        guard let start = position() else {
            throw TilingManagerError.operationFailed("The active space of the display is unknown")
        }
        if start == targetPosition { return nil }

        let restore = driver.focusDisplay(display)
        defer { if returnsPointer { restore() } }

        let shortcut = driver.desktopShortcut(number: desktopNumber)
        var swipeOutcome: SwipeOutcome?

        // The system's shortcut jumps straight to the space; where the profile puts the swipe behind the ways that jump
        // (macOS 26, where it slides through every space in between), the shortcut comes before the swipe
        var ways = order
        if shortcut != nil, let shortcutIndex = ways.firstIndex(of: .desktopShortcut),
           let swipeIndex = ways.firstIndex(of: .dockSwipe), shortcutIndex > swipeIndex {
            ways.remove(at: shortcutIndex)
            ways.insert(.desktopShortcut, at: swipeIndex)
        }

        for mechanism in ways {
            switch mechanism {
            case .windowFocus:
                guard !windowFocusHadNoEffect, driver.focusFrontWindow(onSpace: spaceID) else { continue }
                if await waitUntil(windowFocusTimeout, { position() == targetPosition }) {
                    Self.logger.info("switched to position \(targetPosition) by focusing a window")
                    windowFocusWorked = true
                    windowFocusFailures = 0
                    failuresInARow = 0
                    return .windowFocus
                }
                // A way that worked before failed only for this window; one that never worked is
                // dropped after a few failures in a row
                windowFocusFailures += 1
                driver.windowFocusDidNotShowSpace()
                if windowFocusWorked || windowFocusFailures < Self.windowFocusFailureLimit {
                    Self.logger.info("focusing a window did not show position \(targetPosition) this time")
                } else {
                    Self.logger.info("focusing a window did not show its space \(self.windowFocusFailures) times: trying the next way from now on")
                    windowFocusHadNoEffect = true
                }

            case .helperWindow:
                guard !helperWindowHadNoEffect, driver.focusHelperWindow(onSpace: spaceID) else { continue }
                let arrived = await waitUntil(windowFocusTimeout, { position() == targetPosition })
                // After arriving it stays key on the space until the user focuses something else
                if !arrived { driver.hideHelperWindow() }
                if arrived {
                    Self.logger.info("switched to position \(targetPosition) by focusing a helper window")
                    helperWindowWorked = true
                    helperWindowFailures = 0
                    failuresInARow = 0
                    return .helperWindow
                }
                helperWindowFailures += 1
                if helperWindowWorked || helperWindowFailures < Self.windowFocusFailureLimit {
                    Self.logger.info("the helper window did not show position \(targetPosition) this time")
                } else {
                    Self.logger.info("the helper window did not show its space \(self.helperWindowFailures) times: trying the next way from now on")
                    helperWindowHadNoEffect = true
                }

            case .dockSwipe:
                // Skipped after it once did nothing, as long as the shortcut can stand in, and while a mouse button is
                // held, when the Dock ignores it
                // macos-behavior: dock-swipe-mouse-down
                guard !(swipeHadNoEffect && shortcut != nil), !driver.isMouseButtonDown else { continue }
                let outcome = await swipe(toPosition: targetPosition, position: position)
                swipeOutcome = outcome
                if outcome == .arrived {
                    Self.logger.info("switched to position \(targetPosition) by swipe (inverted: \(self.swipeInverted, privacy: .public))")
                    swipeHadNoEffect = false
                    failuresInARow = 0
                    return .dockSwipe
                }

            case .desktopShortcut:
                guard let shortcut, driver.postShortcut(shortcut) else { continue }
                if await waitUntil({ position() == targetPosition }) {
                    Self.logger.info("switched to position \(targetPosition) by keyboard shortcut")
                    if swipeOutcome == .noEffect && !swipeHadNoEffect {
                        Self.logger.info("the swipe had no effect: using the shortcut first from now on")
                        swipeHadNoEffect = true
                    }
                    failuresInARow = 0
                    return .desktopShortcut
                }
            }
        }

        // macos-behavior: busy-mac-switches-late
        if let tried = swipeOutcome != nil ? SpaceSwitchMechanism.dockSwipe : ways.last,
           await waitUntil(lateTimeout, { position() == targetPosition }) {
            Self.logger.info("position \(targetPosition) was shown late, after every way was tried")
            failuresInARow = 0
            return tried
        }
        Self.logger.error("no mechanism switched to position \(targetPosition)")
        failuresInARow += 1
        if failuresInARow == Self.troubleLimit { onTrouble?() }
        if shortcut == nil, desktopNumber <= SymbolicHotKeys.lastDesktopNumber {
            throw TilingManagerError.operationFailed("""
                No way of switching reached the space: the Dock swipe did not switch it. Enable "Switch to Desktop \(desktopNumber)" \
                in System Settings > Keyboard > Keyboard Shortcuts > Mission Control to use it as fallback.
                """)
        }
        throw TilingManagerError.operationFailed("No way of switching reached the space: the Dock swipe did not switch it.")
    }

    /// One swipe per space to cross, learning the direction if the display moved the wrong way.
    private func swipe(toPosition targetPosition: Int, position: () -> Int?) async -> SwipeOutcome {
        guard var from = position() else { return .noEffect }
        var movedSomething = false
        // Two rounds: the second one repeats the switch after the direction was learned
        for _ in 0..<2 {
            let steps = abs(targetPosition - from)
            let direction: SwipeDirection = targetPosition > from ? .right : .left
            guard await driver.postSwipe(direction: direction, steps: steps, invertDirection: swipeInverted) else { break }

            if await waitUntil({ position() == targetPosition }) { return .arrived }
            guard let now = position(), now != from else { break }   // nothing happened
            movedSomething = true

            let movedRight = now > from
            if movedRight != (direction == .right) {
                Self.logger.info("swipe went the other way, flipping the direction")
                swipeInverted.toggle()      // it went the other way: flip and repeat from where it ended up
            }
            from = now
        }
        return movedSomething ? .movedElsewhere : .noEffect
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        await waitUntil(verificationTimeout, condition)
    }

    private func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            if condition() { return true }
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
}

/// Real effects: synthetic Dock swipes and key events, and moving the pointer to another display.
@MainActor
struct SystemSpaceSwitchDriver: SpaceSwitchDriver {
    var isMouseButtonDown: Bool { NSEvent.pressedMouseButtons != 0 }

    /// Reads windows and their spaces; without it the window-focus way is not offered
    var source: WindowServerSource?

    /// Focuses windows across spaces; without it the window-focus way is not offered
    var focuser: WindowFocusing?

    /// The window last focused per space; it is preferred over the window list's order
    var focusHistory: SpaceFocusHistory?

    /// Windows that did not bring their space forward when focused, kept for the session
    final class FailedWindows {
        var ids: Set<Int> = []
        var lastTried: Int?
    }
    let failedWindows = FailedWindows()

    /// Smallest window that counts as a document window. Panels and popovers in front of the real
    /// window (Safari 1053x161, Chrome 3485x87, a Notes panel 204x353 on 26.6.2) are smaller;
    /// Accessibility could tell them apart, but for windows on other spaces it takes 0.3-0.6 s.
    nonisolated static let minimumWindowSide: CGFloat = 300

    // macos-behavior: window-focus-shows-space
    func focusFrontWindow(onSpace spaceID: Int) -> Bool {
        guard let source, let focuser,
              let window = Self.windowToFocus(onSpace: spaceID, in: source, history: focusHistory,
                                              excluding: failedWindows.ids) else {
            return false
        }
        failedWindows.lastTried = window.id
        do {
            try focuser.focus(FocusRequest(windowID: window.id, pid: window.pid, onOtherSpace: true,
                                           originSpaceID: nil, originFrontPid: nil))
            return true
        } catch {
            return false
        }
    }

    /// The window last focused on the space if it is still there, else the first of `windows`.
    ///
    /// Nil when that window's app also has a window on a shown space: fronting the app first shows
    /// its window here, and if the app is already in front the space does not change at all
    /// (measured on 26.6.2 with Finder on both spaces, 2026-09-28). The helper window then shows the
    /// space and the switch brings the remembered window back there; another window of the space is
    /// never taken instead, that would lose the space's last active window.
    ///
    /// - Parameter excluding: Windows that did not bring their space forward before (a Safari window
    ///   without Accessibility element on 26.6.2 failed every time and cost a pause each switch)
    static func windowToFocus(onSpace spaceID: Int, in source: WindowServerSource,
                              history: SpaceFocusHistory?, excluding: Set<Int> = []) -> (id: Int, pid: Int)? {
        let shownApps = appsWithShownWindows(in: source)
        if let remembered = history?.lastFocused(onSpace: spaceID),
           source.spaceIDs(forWindows: [remembered.windowID])[remembered.windowID] == [spaceID] {
            guard !excluding.contains(remembered.windowID), !shownApps.contains(remembered.pid) else { return nil }
            return (remembered.windowID, remembered.pid)
        }
        return windows(onSpace: spaceID, in: source).first { !excluding.contains($0.id) && !shownApps.contains($0.pid) }
    }

    /// Apps with a window on a space that is shown now (on screen, not this app's own).
    nonisolated static func appsWithShownWindows(in source: WindowServerSource) -> Set<Int> {
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        return Set(source.allWindowInfos().compactMap { info -> Int? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != ownPid else { return nil }
            return pid
        })
    }

    func windowFocusDidNotShowSpace() {
        if let window = failedWindows.lastTried { failedWindows.ids.insert(window) }
    }

    /// Fronts processes with a window; without it the helper window way is not offered
    var api: SkyLightAPI?

    /// The invisible window used to jump to a space, created once
    /// Becomes the key window and stays until it stops being key. Activating TilingBud brings its key
    /// window forward: while that was the Settings window on another space, the jump did not happen;
    /// ordered out right after the jump, the Settings window became key again and macOS switched back
    /// to its space (26.6.2, 2026-09-28)
    final class HelperNSWindow: NSWindow {
        // macos-behavior: helper-window-key
        override var canBecomeKey: Bool { true }

        // macos-behavior: helper-window-stays-key
        override func resignKey() {
            super.resignKey()
            orderOut(nil)
        }
    }

    final class HelperWindow {
        lazy var window: NSWindow = {
            let window = HelperNSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            // Never in the window switcher or Mission Control's window list
            window.collectionBehavior = [.ignoresCycle]
            return window
        }()
    }
    let helper = HelperWindow()

    func focusHelperWindow(onSpace spaceID: Int) -> Bool {
        guard let api, let setFront = api.setFrontProcessWithOptions, let getProcess = api.getProcessForPID,
              api.moveWindowsToManagedSpace != nil else { return false }
        let window = helper.window
        window.makeKeyAndOrderFront(nil)
        api.moveOwnWindows([window.windowNumber], toSpace: spaceID)
        var psn = ProcessSerialNumber()
        guard getProcess(ProcessInfo.processInfo.processIdentifier, &psn) == 0 else { return false }
        // The same as for other apps' windows: front the process with the window, make it key
        _ = setFront(&psn, UInt32(truncatingIfNeeded: window.windowNumber), SkyLightAPI.frontUserGenerated)
        if let post = api.postEventRecordTo {
            var record = KeyWindowEventRecord.bytes(windowID: UInt32(truncatingIfNeeded: window.windowNumber))
            _ = post(&psn, &record)
        }
        return true
    }

    func hideHelperWindow() {
        helper.window.orderOut(nil)
    }

    /// Document-sized windows of regular apps that are on this space only (not on all spaces, not
    /// minimized: those report no space), in the window list's order (front to back; for spaces
    /// that are not shown this is only a guess of the last active window).
    static func windows(onSpace spaceID: Int, in source: WindowServerSource) -> [(id: Int, pid: Int)] {
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        let candidates: [(id: Int, pid: Int)] = source.allWindowInfos().compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != ownPid,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= minimumWindowSide, bounds.height >= minimumWindowSide else { return nil }
            return (id, pid)
        }
        let spaces = source.spaceIDs(forWindows: candidates.map(\.id))
        return candidates.filter { spaces[$0.id] == [spaceID] && source.isRegularApplication(pid: $0.pid) }
    }

    /// Velocity per crossed space that the swipe carries
    static let swipeSpeed = 2000.0

    func focusDisplay(_ identifier: String) -> () -> Void {
        // Gestures go to the display under the pointer, whichever display has the focus: move it there and put it
        // back afterwards
        // macos-behavior: dock-swipe-follows-pointer
        guard let bounds = Self.bounds(ofDisplay: identifier), let original = CGEvent(source: nil)?.location,
              !bounds.contains(original) else {
            return {}
        }
        PointerWarp.move(to: CGPoint(x: bounds.midX, y: bounds.midY))
        return { PointerWarp.move(to: original) }
    }

    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool {
        let augmented = SpaceGestureEvents.requiresAugmentation()
        let velocity = Self.swipeSpeed * Double(steps)
        // All phases of all swipes in one go, as InstantSpaceSwitcher does: a pause between them lets the Dock draw
        // every space in between (8 ms per phase showed each one on a jump over seven spaces, 27.0.1)
        // macos-behavior: dock-swipe-iohid-payload
        var events: [CGEvent] = []
        for _ in 0..<steps {
            for phase in [SpaceGestureEvents.Phase.began, .changed, .ended] {
                guard let event = SpaceGestureEvents.makeEvent(
                    phase: phase, direction: direction, velocity: velocity,
                    augmented: augmented, invertDirection: invertDirection) else { return false }
                events.append(event)
            }
        }
        events.forEach { $0.post(tap: .cgSessionEventTap) }
        return true
    }

    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? {
        SymbolicHotKeys.desktopShortcut(number: number, in: SymbolicHotKeys.systemSettings())
    }

    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool {
        SymbolicHotKeys.post(shortcut)
    }

    /// Finder's desktop window that covers a display. Focusing it gives an empty space on another display the focus
    /// and that display's menu bar. The helper window did not, setting the active menu bar display had no effect, and
    /// a click on the desktop (yabai's way) pushes every window aside when "Click wallpaper to reveal desktop" is on
    /// (26.6.2, SIP on, 2026-09-29).
    // macos-behavior: empty-display-focus-by-desktop-window
    static func desktopWindow(ofDisplay identifier: String, in source: WindowServerSource) -> (id: Int, pid: Int)? {
        guard let bounds = bounds(ofDisplay: identifier),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
        let desktopLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let finderPid = Int(finder.processIdentifier)
        for info in source.allWindowInfos() {
            guard (info[kCGWindowOwnerPID as String] as? Int) == finderPid,
                  (info[kCGWindowLayer as String] as? Int) == desktopLevel,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let frame = (info[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:)),
                  frame == bounds else { continue }
            return (id, finderPid)
        }
        return nil
    }

    /// Bounds of the display with the given UUID in global coordinates.
    nonisolated static func bounds(ofDisplay identifier: String) -> CGRect? {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        for id in ids {
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  (CFUUIDCreateString(nil, uuid) as String).caseInsensitiveCompare(identifier) == .orderedSame else { continue }
            return CGDisplayBounds(id)
        }
        return nil
    }
}
