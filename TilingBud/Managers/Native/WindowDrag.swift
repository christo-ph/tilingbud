// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowDrag.swift
//  TilingBud
//
//  Building blocks for acting on windows of other apps the way a person would, with synthetic
//  pointer and key events. They are the fallback for macOS builds that block the direct
//  window-server operations (on 26.6.2 the bridged move has no effect), and they are kept apart
//  from any one feature so that a future build that blocks something else can reuse them:
//
//  - `WindowGrip`: take hold of a window at a free spot of its title bar, verify the hold,
//    hold still, release where it was taken.
//  - `HeldSpaceSwitcher`: change the shown space while a window is held, by the ways that work
//    with a pressed mouse button (the Dock swipe does not), in a given order, each verified.
//  - `DragTiming`: every pause and timeout of these sequences in one value, so a version
//    profile can tune them per macOS range.
//
//  Findings behind the choices: docs/macos-compatibility.md. The grab point, holding still during the switch, the pause after it and the event tap
//  follow Amethyst (Silica `SIWindow.moveToSpace`), which moves windows the same way.
//

import Foundation
import CoreGraphics
import ApplicationServices

/// The effects the drag building blocks need; a protocol so they can be tested without the desktop.
@MainActor
protocol WindowDragDriving {
    /// Whether Accessibility is granted and effective (frames, focus and synthetic events need it)
    var accessibilityGranted: Bool { get }

    /// Brings the window to the front and makes it key (switches to its space if needed)
    func focus(_ window: Window) throws

    /// Current frame of the window from the window server, top-left origin; nil if unknown. Not through
    /// Accessibility: the app reports its frame late, so a window that followed the grab looked unmoved
    func frame(of window: Window) -> CGRect?

    /// Right edge of the close/minimize/zoom buttons in the title bar, nil if the window reports none
    func titleBarButtonsMaxX(of window: Window) -> CGFloat?

    /// Frame of the minimize button (top-left origin), nil if the window has none
    func minimizeButtonFrame(of window: Window) -> CGRect?

    /// Roles of the app's element at a point (top-left origin) and of its parents up to the window,
    /// innermost first; nil if Accessibility does not answer
    func roles(at point: CGPoint, pid: Int) -> [String]?

    /// Whether the user still holds a modifier key (e.g. of the shortcut that started the move);
    /// a mouse-down with Control held is a secondary click
    func modifierKeysHeld() -> Bool

    func pointerLocation() -> CGPoint?
    func warpPointer(to point: CGPoint)
    func postMouse(_ type: CGEventType, at point: CGPoint)

    /// The enabled "Move left/right a space" shortcut, nil if the user disabled it
    func stepShortcut(_ step: SymbolicHotKeys.SpaceStep) -> SymbolicHotKeys.Shortcut?

    /// The enabled "Switch to Desktop N" shortcut, nil if the user did not enable it
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut?

    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut)

    func pause(_ duration: Duration) async
}

// MARK: - Timing

/// Pauses and timeouts of the drag sequences. The defaults are the shortest values that held on
/// macOS 26.6.2; a version profile can set others for its range.
nonisolated struct DragTiming: Equatable {
    /// After the window's space was brought forward or its app activated, before the press: a press while
    /// the switch animation runs, or before the app is active, only activates the app
    var afterFocus: Duration = .milliseconds(300)
    /// Pointer on the grab point before pressing
    var hover: Duration = .milliseconds(20)
    /// Pressed before the first drag event
    var press: Duration = .milliseconds(50)
    /// Between two drag events
    var dragInterval: Duration = .milliseconds(12)
    /// Drag events of 1 pt that take hold of the window. Apps that draw their own title bar
    /// (Electron: VS Code, Cursor) start the drag themselves only after about 10 pt
    // macos-behavior: drag-move-during-switch
    var grabSteps = 12
    /// Held still after a space switch is reported: the report comes when the animation starts, and a
    /// window let go before it ends stays behind (Amethyst holds 400 ms)
    var afterSwitch: Duration = .milliseconds(400)
    /// Back at the grab point before the release
    var beforeRelease: Duration = .milliseconds(30)
    /// How long one switch of the shown space may take (it is animated)
    var switchTimeout: Duration = .milliseconds(1500)
    /// How long a dropped window may take to show up on its new space
    var arrivalTimeout: Duration = .milliseconds(500)
    /// How long to wait for the user to let go of the shortcut's modifier keys
    var modifierReleaseTimeout: Duration = .milliseconds(1500)
    /// Interval of checks while waiting
    var pollInterval: Duration = .milliseconds(20)

    static let standard = DragTiming()
}

/// Waits until the condition holds or the time is up.
@MainActor
func waitUntil(_ timeout: Duration, polling interval: Duration, driver: WindowDragDriving,
               _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while true {
        if condition() { return true }
        if ContinuousClock.now >= deadline { return false }
        await driver.pause(interval)
    }
}

// MARK: - Grip

/// Takes hold of a window at its title bar, keeps it held, and lets go again.
@MainActor
final class WindowGrip {

    /// Grab point below the top edge of the window: inside the title bar of standard windows
    static let titleBarOffset: CGFloat = 12

    /// Nearest a grab point may come to the top edge, which resizes the window
    static let topEdgeMargin: CGFloat = 5

    /// A window lower than this has no usable title bar
    static let minimumHeight: CGFloat = 2 * titleBarOffset

    /// Distance of the first grab point to the right of the title bar buttons: free title bar in
    /// windows whose middle holds tabs or an address field (Safari, browsers)
    static let gapAfterButtons: CGFloat = 14

    /// Height of a standard title bar; a window whose buttons sit lower draws its own, higher one
    static let standardTitleBarHeight: CGFloat = 28

    /// How far the window may be off where it was taken when it is let go
    static let releaseTolerance: CGFloat = 2

    /// Frame reads, one poll interval apart, until a window that follows the pointer late has stopped
    static let settleChecks = 12

    /// Reads in a row without a change after which the window counts as stopped; one is not enough
    /// for an app that has not started to move it yet
    static let settledReads = 2

    /// Roles of controls that take a press themselves instead of dragging the window; a point over
    /// one of them, or over an element inside one, is no grab point
    static let controlRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXTextFieldRole, kAXPopUpButtonRole, kAXMenuButtonRole, "AXSearchField"
    ]

    private let driver: WindowDragDriving
    private let timing: DragTiming

    /// Where the window was taken, nil while nothing is held
    private(set) var point: CGPoint?

    /// The held window and its frame before it was taken
    private var held: (window: Window, frame: CGRect)?

    init(driver: WindowDragDriving, timing: DragTiming) {
        self.driver = driver
        self.timing = timing
    }

    /// Where to press, in order: the strip above the minimize button (plain title bar even in windows
    /// with a toolbar, as Amethyst grabs), right of the title bar buttons, right of them at the height
    /// of the buttons in a title bar higher than the standard one (VS Code: 35 pt), the middle of the
    /// title bar.
    static func gripPoints(frame: CGRect, buttonsMaxX: CGFloat?, minimizeButton: CGRect? = nil) -> [CGPoint] {
        var points: [CGPoint] = []
        if let minimizeButton, minimizeButton.minY > frame.minY, frame.contains(CGPoint(x: minimizeButton.midX, y: minimizeButton.minY)) {
            let y = max(frame.minY + topEdgeMargin, frame.minY + (minimizeButton.minY - frame.minY) / 2)
            points.append(CGPoint(x: minimizeButton.midX, y: y))
        }
        let y = frame.minY + titleBarOffset
        if let buttonsMaxX, buttonsMaxX > frame.minX, buttonsMaxX + gapAfterButtons < frame.maxX - gapAfterButtons {
            points.append(CGPoint(x: buttonsMaxX + gapAfterButtons, y: y))
            // The buttons sit in the middle of the title bar, so it is twice as high as their middle is low
            if let minimizeButton, 2 * (minimizeButton.midY - frame.minY) > standardTitleBarHeight, minimizeButton.midY != y {
                points.append(CGPoint(x: buttonsMaxX + gapAfterButtons, y: minimizeButton.midY))
            }
        }
        points.append(CGPoint(x: frame.midX, y: y))
        return points
    }

    /// Whether a press at a point with these roles (innermost first) goes to a control. Unknown roles
    /// (Accessibility did not answer) count as free: the press then shows whether the window follows.
    static func isOverControl(_ roles: [String]?) -> Bool {
        guard let roles else { return false }
        return roles.contains { controlRoles.contains($0) }
    }

    /// Presses on the title bar, trying each grab point until the window follows.
    ///
    /// - Returns: True if the window is held
    /// - Throws: `operationFailed` if the window has no title bar that can be dragged
    func take(_ window: Window) async throws -> Bool {
        guard let frame = driver.frame(of: window), frame.height >= Self.minimumHeight else {
            throw TilingManagerError.operationFailed("Window \(window.id) has no title bar that can be dragged")
        }
        let candidates = Self.gripPoints(frame: frame, buttonsMaxX: driver.titleBarButtonsMaxX(of: window),
                                         minimizeButton: driver.minimizeButtonFrame(of: window))
        // A press on a button of the title bar (VS Code's Quick Access in the middle) clicks it
        let points = candidates.filter { !Self.isOverControl(driver.roles(at: $0, pid: window.pid)) }
        guard !points.isEmpty else {
            throw TilingManagerError.operationFailed("Window \(window.id) has only controls where its title bar could be dragged")
        }
        for grip in points {
            if await press(window, at: grip, startFrame: frame) {
                point = grip
                held = (window, frame)
                return true
            }
        }
        return false
    }

    /// Holds the window still (no drag events: they can disturb the handover to the new space) until
    /// the condition holds or the time is up.
    func holdUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
        await waitUntil(timeout, polling: timing.pollInterval, driver: driver, condition)
    }

    /// Releases the window where it was taken, so its frame stays the same, and checks before the
    /// release (afterwards the layout may arrange it) that it is back. An app that starts the drag
    /// itself after a few points (VS Code, also Finder by 4-5 pt) leaves the window that far off; one
    /// more drag event by the difference moved it further off (27.3, 2026-12-05), so it is only reported.
    ///
    /// - Returns: False if the window was more than `releaseTolerance` off its frame before the grab
    @discardableResult
    func release() async -> Bool {
        guard let point else { return true }
        driver.postMouse(.leftMouseDragged, at: point)
        await driver.pause(timing.beforeRelease)
        var isBack = true
        // macos-behavior: drag-move-during-switch
        if let held, let now = await settledFrame(of: held.window) {
            isBack = abs(now.minX - held.frame.minX) <= Self.releaseTolerance && abs(now.minY - held.frame.minY) <= Self.releaseTolerance
        }
        driver.postMouse(.leftMouseUp, at: point)
        self.point = nil
        held = nil
        return isBack
    }

    /// The window's frame once it stopped moving: an app that drags the window itself follows the
    /// pointer late (VS Code was still on its way 30 ms after the last event)
    private func settledFrame(of window: Window) async -> CGRect? {
        var last = driver.frame(of: window)
        var unchanged = 0
        for _ in 0..<Self.settleChecks {
            await driver.pause(timing.pollInterval)
            let now = driver.frame(of: window)
            unchanged = now == last ? unchanged + 1 : 0
            if unchanged == Self.settledReads { return now }
            last = now
        }
        return last
    }

    /// Presses and drags a little; true if the window moved without changing its size (a changed
    /// size means a resize edge was hit). Releases again when it did not follow.
    private func press(_ window: Window, at grip: CGPoint, startFrame: CGRect) async -> Bool {
        driver.postMouse(.mouseMoved, at: grip)
        await driver.pause(timing.hover)
        driver.postMouse(.leftMouseDown, at: grip)
        await driver.pause(timing.press)
        for step in 1...timing.grabSteps {
            driver.postMouse(.leftMouseDragged, at: CGPoint(x: grip.x + CGFloat(step), y: grip.y))
            await driver.pause(timing.dragInterval)
        }
        if let now = driver.frame(of: window), now.minX != startFrame.minX, now.size == startFrame.size { return true }
        driver.postMouse(.leftMouseDragged, at: grip)
        driver.postMouse(.leftMouseUp, at: grip)
        return false
    }
}

// MARK: - Switching spaces while holding

/// Ways of changing the shown space while a mouse button is held (the Dock swipe does not work then).
nonisolated enum HeldSpaceSwitch: String, CaseIterable {
    /// "Switch to Desktop N": one animation to the target; only if the user enabled that shortcut
    case desktopShortcut

    /// "Move left/right a space" once per space in between; enabled by default
    case stepShortcuts
}

/// Changes the shown space of a display while a `WindowGrip` holds a window.
@MainActor
struct HeldSpaceSwitcher {
    let driver: WindowDragDriving
    let timing: DragTiming

    /// Ways to try, in order; the first one that reaches the target wins
    let order: [HeldSpaceSwitch]

    /// Switches to the space at `targetPosition`, trying each way in order.
    ///
    /// - Parameters:
    ///   - targetPosition: 1-based position of the target among the display's desktops
    ///   - position: Reads the position shown now
    ///   - grip: Keeps the window held while the space changes
    /// - Returns: The way that reached the target, nil if none did
    func travel(toPosition targetPosition: Int, position: () -> Int?, holding grip: WindowGrip) async -> HeldSpaceSwitch? {
        for way in order {
            guard position() != targetPosition else { return way }
            switch way {
            case .desktopShortcut:
                guard let shortcut = driver.desktopShortcut(number: targetPosition) else { continue }
                driver.postShortcut(shortcut)
                if await grip.holdUntil(timing.switchTimeout, { position() == targetPosition }) {
                    await driver.pause(timing.afterSwitch)
                    return way
                }

            case .stepShortcuts:
                if await step(toPosition: targetPosition, position: position, holding: grip) { return way }
            }
        }
        return nil
    }

    private func step(toPosition targetPosition: Int, position: () -> Int?, holding grip: WindowGrip) async -> Bool {
        while let current = position(), current != targetPosition {
            let direction: SymbolicHotKeys.SpaceStep = targetPosition > current ? .right : .left
            guard let shortcut = driver.stepShortcut(direction) else { return false }
            driver.postShortcut(shortcut)
            guard await grip.holdUntil(timing.switchTimeout, { position() != current }) else { return false }
        }
        guard position() == targetPosition else { return false }
        // The release only after the last animation; the steps before may follow each other at once
        await driver.pause(timing.afterSwitch)
        return true
    }
}

// MARK: - System effects

/// Real effects: Accessibility, synthetic mouse and key events, the system's shortcut settings.
@MainActor
struct SystemWindowDragDriver: WindowDragDriving {
    let api: SkyLightAPI
    let focuser: WindowFocusing
    let source: WindowServerSource
    let permissions: PermissionMonitor

    var accessibilityGranted: Bool { permissions.accessibilityGranted }

    func focus(_ window: Window) throws {
        try focuser.focus(FocusRequest(
            windowID: window.id, pid: window.pid, onOtherSpace: !window.isVisible,
            originSpaceID: nil, originFrontPid: source.frontmostPid()))
    }

    func frame(of window: Window) -> CGRect? {
        BorderController.systemLiveInfo(window.id)?.frame
    }

    func minimizeButtonFrame(of window: Window) -> CGRect? {
        guard let element = AXWindowAccess.element(forWindowID: window.id, pid: window.pid, api: api),
              let button: AXUIElement = AXWindowAccess.attribute(kAXMinimizeButtonAttribute, of: element),
              let origin = AXWindowAccess.point(kAXPositionAttribute, of: button),
              let size = AXWindowAccess.size(kAXSizeAttribute, of: button) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func roles(at point: CGPoint, pid: Int) -> [String]? {
        AXWindowAccess.roleChain(at: point, pid: pid)
    }

    func titleBarButtonsMaxX(of window: Window) -> CGFloat? {
        guard let element = AXWindowAccess.element(forWindowID: window.id, pid: window.pid, api: api) else { return nil }
        let names = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, kAXFullScreenButtonAttribute]
        let edges = names.compactMap { name -> CGFloat? in
            guard let button: AXUIElement = AXWindowAccess.attribute(name, of: element),
                  let origin = AXWindowAccess.point(kAXPositionAttribute, of: button),
                  let size = AXWindowAccess.size(kAXSizeAttribute, of: button) else { return nil }
            return origin.x + size.width
        }
        return edges.max()
    }

    func modifierKeysHeld() -> Bool {
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        return !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty
    }

    func pointerLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    func warpPointer(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
    }

    func postMouse(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            return
        }
        event.flags = []   // a plain left click, whatever keys the keyboard reports
        event.post(tap: .cghidEventTap)
    }

    func stepShortcut(_ step: SymbolicHotKeys.SpaceStep) -> SymbolicHotKeys.Shortcut? {
        SymbolicHotKeys.spaceStepShortcut(step, in: SymbolicHotKeys.systemSettings())
    }

    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? {
        SymbolicHotKeys.desktopShortcut(number: number, in: SymbolicHotKeys.systemSettings())
    }

    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) {
        // Through the same tap as the mouse events, so the switch reaches the window server in order with the hold
        SymbolicHotKeys.post(shortcut, tap: .cghidEventTap)
    }

    func pause(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }
}
