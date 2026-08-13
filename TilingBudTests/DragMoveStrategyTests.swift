// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DragMoveStrategyTests.swift
//  TilingBudTests
//
//  Tests for the drag-during-switch move strategy against a simulated desktop: the pointer
//  holds a window, the "Move left/right a space" shortcut changes the shown space, and a held
//  window lands on the space shown when it is released.
//

import XCTest
import CoreGraphics
@testable import TilingBud

/// A simulated display with three spaces (ids 1, 4, 5 at positions 1, 2, 3).
private final class Desktop: WindowServerSource {
    let order = [1, 4, 5]
    var shown = 1
    var windowSpaces: [Int: [Int]] = [10: [1], 20: [4]]
    var frames: [Int: CGRect] = [10: CGRect(x: 100, y: 100, width: 400, height: 300),
                                 20: CGRect(x: 100, y: 100, width: 400, height: 300)]

    /// Window currently held by the pointer
    var held: Int?
    /// Grabs that do nothing before one takes hold
    var grabFailures = 0
    /// Title bar x range that holds tabs: pressing there does not take hold of the window
    var tabs: ClosedRange<CGFloat>?
    /// Whether a held window goes along when the space changes
    var heldWindowFollows = true
    /// Space the held window was picked up on
    private var pickedUpOn: Int?

    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": "D1", "Current Space": ["id64": shown, "type": 0],
          "Spaces": order.map { ["ManagedSpaceID": $0, "id64": $0, "type": 0] }]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { shown }
    func focusedDisplayIdentifier() -> String? { "D1" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { windowSpaces.filter { ids.contains($0.key) } }
    func allWindowInfos() -> [[String: Any]] { [] }
    func onScreenWindowInfos() -> [[String: Any]] { [] }
    /// App in front, set when a window is focused
    var front: Int?
    func frontmostPid() -> Int? { front }
    func isRegularApplication(pid: Int) -> Bool { true }

    var listed: [ListedSpace] {
        order.enumerated().map { index, id in
            ListedSpace(
                space: Space(id: id, index: index + 1, label: "", type: .float, display: 1,
                             hasFocus: id == shown, isVisible: id == shown),
                displayIdentifier: "D1", displayLocalIndex: index + 1)
        }
    }

    func step(_ direction: SymbolicHotKeys.SpaceStep) {
        guard let position = order.firstIndex(of: shown) else { return }
        let next = direction == .right ? min(position + 1, order.count - 1) : max(position - 1, 0)
        shown = order[next]
    }

    func mouse(_ type: CGEventType, at point: CGPoint) {
        switch type {
        case .leftMouseDown:
            let hit = frames.first { id, frame in
                windowSpaces[id] == [shown] && frame.insetBy(dx: 0, dy: -1).contains(point) && point.y < frame.minY + 24
            }
            if grabFailures > 0 { grabFailures -= 1; return }
            if let tabs, tabs.contains(point.x) { return }
            held = hit?.key
            pickedUpOn = shown
        case .leftMouseDragged:
            if let held, var frame = frames[held] {
                frame.origin.x = point.x - 200   // the grab point is the middle of the title bar
                frames[held] = frame
            }
        case .leftMouseUp:
            if let held, heldWindowFollows, shown != pickedUpOn { windowSpaces[held] = [shown] }
            held = nil
        default:
            break
        }
    }
}

@MainActor
private final class FakeDragDriver: WindowDragDriving {
    let desktop: Desktop
    var accessibilityGranted = true
    var disabledSteps: Set<Int> = []
    /// "Switch to Desktop N" shortcuts the user enabled, by desktop number
    var desktopShortcuts: [Int: SymbolicHotKeys.Shortcut] = [:]
    /// Whether a desktop shortcut changes the space while a window is held
    var desktopShortcutWorksWhileHolding = true
    var postedShortcuts: [SymbolicHotKeys.Shortcut] = []
    var pointer = CGPoint(x: 5, y: 5)
    var mouseDowns = 0
    var pressPoints: [CGPoint] = []
    var buttonsMaxX: CGFloat?
    /// Number of checks that still report a held modifier key
    var modifierChecksHeld = 0
    var modifierDownDuringPress = false
    /// Mouse events, shortcuts and pauses in order ("down", "dragged", "up", "key", "pause 400")
    var log: [String] = []

    init(_ desktop: Desktop) { self.desktop = desktop }

    func focus(_ window: Window) throws {
        if let space = desktop.windowSpaces[window.id]?.first { desktop.shown = space }
        desktop.front = window.pid
    }
    func frame(of window: Window) -> CGRect? { desktop.frames[window.id] }
    func titleBarButtonsMaxX(of window: Window) -> CGFloat? { buttonsMaxX }
    var minimizeButton: CGRect?
    func minimizeButtonFrame(of window: Window) -> CGRect? { minimizeButton }
    func modifierKeysHeld() -> Bool {
        guard modifierChecksHeld > 0 else { return false }
        modifierChecksHeld -= 1
        return true
    }
    func pointerLocation() -> CGPoint? { pointer }
    func warpPointer(to point: CGPoint) { pointer = point }
    func postMouse(_ type: CGEventType, at point: CGPoint) {
        pointer = point
        switch type {
        case .leftMouseDown: log.append("down")
        case .leftMouseDragged: log.append("dragged")
        case .leftMouseUp: log.append("up")
        default: break
        }
        if type == .leftMouseDown {
            mouseDowns += 1
            pressPoints.append(point)
            if modifierChecksHeld > 0 { modifierDownDuringPress = true }
        }
        desktop.mouse(type, at: point)
    }
    func stepShortcut(_ step: SymbolicHotKeys.SpaceStep) -> SymbolicHotKeys.Shortcut? {
        disabledSteps.contains(step.id) ? nil : step.defaultShortcut
    }
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? { desktopShortcuts[number] }
    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) {
        postedShortcuts.append(shortcut)
        log.append("key")
        if let number = desktopShortcuts.first(where: { $0.value == shortcut })?.key {
            if desktopShortcutWorksWhileHolding { desktop.shown = desktop.order[number - 1] }
            return
        }
        desktop.step(shortcut.keyCode == SymbolicHotKeys.SpaceStep.right.defaultShortcut.keyCode ? .right : .left)
    }
    func pause(_ duration: Duration) async {
        log.append("pause \(duration.components.attoseconds / 1_000_000_000_000_000)")
        await Task.yield()
    }
}

/// Switches back by "swiping" in the simulated desktop; can be told to fail.
@MainActor
private final class FakeSwitchDriver: SpaceSwitchDriver {
    /// Never the real mouse: a button held while the tests run must not change their way
    let isMouseButtonDown = false
    let desktop: Desktop
    var works = true
    init(_ desktop: Desktop) { self.desktop = desktop }

    func focusDisplay(_ identifier: String) -> () -> Void { {} }
    func focusFrontWindow(onSpace spaceID: Int) -> Bool { false }
    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool {
        guard works else { return true }
        for _ in 0..<steps { desktop.step(direction == .right ? .right : .left) }
        return true
    }
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? { nil }
    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool { false }
}

@MainActor
final class DragMoveStrategyTests: XCTestCase {

    private var desktop = Desktop()
    private var driver: FakeDragDriver!
    private var switchDriver: FakeSwitchDriver!

    private func makeStrategy() -> DragMoveStrategy {
        desktop = Desktop()
        driver = FakeDragDriver(desktop)
        switchDriver = FakeSwitchDriver(desktop)
        let desktop = self.desktop
        let switcher = SpaceSwitcher(driver: switchDriver, verificationTimeout: .milliseconds(50)) { _ in desktop.shown }
        var timing = DragTiming.standard
        timing.switchTimeout = .milliseconds(50)
        timing.arrivalTimeout = .milliseconds(50)
        timing.modifierReleaseTimeout = .milliseconds(50)
        return DragMoveStrategy(driver: driver, source: desktop, switcher: switcher, timing: timing)
    }

    private func window(_ id: Int, height: Double = 300) -> Window {
        let space = desktop.windowSpaces[id]?.first ?? 1
        return Window(id: id, pid: 500, app: "App", title: "", space: space,
                      frame: Window.WindowFrame(x: 100, y: 100, w: 400, h: height),
                      hasFocus: false, state: space == desktop.shown ? .shown : .otherSpace, isSticky: false)
    }

    private func target(_ id: Int) -> ListedSpace { desktop.listed.first { $0.space.id == id }! }

    func testMovesTheWindowTwoSpacesAndReturns() async throws {
        let strategy = makeStrategy()
        try await strategy.move([window(10)], to: target(5), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(desktop.windowSpaces[10], [5])
        XCTAssertEqual(desktop.shown, 1, "the space shown before is shown again")
        XCTAssertEqual(driver.pointer, CGPoint(x: 5, y: 5), "the pointer is back where it was")
        XCTAssertEqual(desktop.frames[10]?.minX, 100, "released at the grab point: same frame")
    }

    func testWindowOnAnotherSpaceIsBroughtForwardFirst() async throws {
        let strategy = makeStrategy()
        try await strategy.move([window(20)], to: target(1), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(desktop.windowSpaces[20], [1])
        XCTAssertEqual(desktop.shown, 1)
    }

    func testFailedGrabIsRetriedOnce() async throws {
        let strategy = makeStrategy()
        desktop.grabFailures = 1
        try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(desktop.windowSpaces[10], [4])
        XCTAssertEqual(driver.mouseDowns, 2)
    }

    func testWindowThatDoesNotFollowFailsAfterTwoAttemptsAndTheSpaceIsRestored() async throws {
        let strategy = makeStrategy()
        desktop.heldWindowFollows = false
        do {
            try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
            XCTFail("expected a failure")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        }
        XCTAssertEqual(desktop.windowSpaces[10], [1])
        XCTAssertEqual(desktop.shown, 1)
        XCTAssertEqual(driver.mouseDowns, DragMoveStrategy.attempts)
        XCTAssertNil(desktop.held, "nothing stays pressed")
    }

    func testWindowThatNeverFollowsTheGrabIsTheWindowsProblem() async throws {
        let strategy = makeStrategy()
        desktop.grabFailures = 10
        do {
            try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
            XCTFail("expected a failure")
        } catch is WindowNotMovableError {
            XCTAssertEqual(desktop.shown, 1, "nothing switched")
        }
    }

    func testFailedSwitchBackIsReported() async throws {
        let strategy = makeStrategy()
        switchDriver.works = false
        do {
            try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
            XCTFail("expected a failure")
        } catch let error as TilingManagerError {
            guard case .operationFailed(let message) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertTrue(message.english.contains("original space"), message.english)
        }
        XCTAssertEqual(desktop.windowSpaces[10], [4], "the window moved before the switch back failed")
    }

    func testGrabsRightOfTheTitleBarButtonsFirst() async throws {
        let strategy = makeStrategy()
        driver.buttonsMaxX = 170
        try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(driver.pressPoints.first, CGPoint(x: 170 + WindowGrip.gapAfterButtons, y: 112))
        XCTAssertEqual(desktop.windowSpaces[10], [4])
    }

    func testFallsBackToTheMiddleWhenTheFirstPointHoldsTabs() async throws {
        let strategy = makeStrategy()
        driver.buttonsMaxX = 170
        desktop.tabs = 150...260
        try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(driver.pressPoints.map(\.x), [184, 300], "tabs first, then the middle of the title bar")
        XCTAssertEqual(desktop.windowSpaces[10], [4])
    }

    func testWaitsUntilTheShortcutKeysAreReleased() async throws {
        let strategy = makeStrategy()
        driver.modifierChecksHeld = 3
        try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertFalse(driver.modifierDownDuringPress, "a press with Control held would be a secondary click")
        XCTAssertEqual(desktop.windowSpaces[10], [4])
    }

    /// As Amethyst: the strip above the minimize button is plain title bar, also in windows with a toolbar
    func testGrabsAboveTheMinimizeButtonFirst() {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let points = WindowGrip.gripPoints(frame: frame, buttonsMaxX: 170, minimizeButton: CGRect(x: 126, y: 118, width: 14, height: 14))
        XCTAssertEqual(points.first, CGPoint(x: 133, y: 109))
        let close = WindowGrip.gripPoints(frame: frame, buttonsMaxX: 170, minimizeButton: CGRect(x: 126, y: 104, width: 14, height: 14))
        XCTAssertEqual(close.first?.y, 105, "not onto the top edge, which resizes")
    }

    /// A drag while the space changes can disturb the handover, and a window let go before the animation ends
    /// stays behind: the window is held still, and every switch is followed by the pause before the next event
    func testHoldsStillDuringTheSwitchAndWaitsForTheAnimation() async throws {
        let strategy = makeStrategy()
        try await strategy.move([window(10)], to: target(5), spaces: desktop.listed, returnToOrigin: true)
        let afterSwitch = "pause \(DragTiming.standard.afterSwitch.components.attoseconds / 1_000_000_000_000_000)"
        let firstKey = try XCTUnwrap(driver.log.firstIndex(of: "key"))
        let release = try XCTUnwrap(driver.log.lastIndex(of: "up"))
        let whileHeld = driver.log[firstKey..<release]
        XCTAssertEqual(whileHeld.filter { $0 == "dragged" }.count, 1, "only the move back to the grab point before the release")
        XCTAssertEqual(whileHeld.filter { $0 == "key" }.count, 2)
        XCTAssertEqual(whileHeld.filter { $0 == afterSwitch }.count, 1, "once, after the last step, before the release")
        XCTAssertGreaterThan(try XCTUnwrap(whileHeld.firstIndex(of: afterSwitch)), try XCTUnwrap(whileHeld.lastIndex(of: "key")))
    }

    func testGripPointsSkipButtonsOutsideTheWindow() {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        XCTAssertEqual(WindowGrip.gripPoints(frame: frame, buttonsMaxX: nil).map(\.x), [300])
        XCTAssertEqual(WindowGrip.gripPoints(frame: frame, buttonsMaxX: 90).map(\.x), [300])
        XCTAssertEqual(WindowGrip.gripPoints(frame: frame, buttonsMaxX: 170).map(\.x), [184, 300])
    }

    func testEnabledDesktopShortcutJumpsInOneStep() async throws {
        let strategy = makeStrategy()
        let desktop3 = SymbolicHotKeys.Shortcut(keyCode: 20, modifiers: 0x40000)
        driver.desktopShortcuts = [3: desktop3]
        try await strategy.move([window(10)], to: target(5), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(desktop.windowSpaces[10], [5])
        XCTAssertEqual(driver.postedShortcuts, [desktop3], "one jump instead of two steps")
    }

    func testDesktopShortcutWithoutEffectFallsBackToSteps() async throws {
        let strategy = makeStrategy()
        driver.desktopShortcuts = [3: SymbolicHotKeys.Shortcut(keyCode: 20, modifiers: 0x40000)]
        driver.desktopShortcutWorksWhileHolding = false
        try await strategy.move([window(10)], to: target(5), spaces: desktop.listed, returnToOrigin: true)
        XCTAssertEqual(desktop.windowSpaces[10], [5])
        XCTAssertEqual(driver.postedShortcuts.count, 3, "the jump, then two steps")
    }

    func testFollowingTheWindowStaysOnTheTarget() async throws {
        let strategy = makeStrategy()
        try await strategy.move([window(10)], to: target(4), spaces: desktop.listed, returnToOrigin: false)
        XCTAssertEqual(desktop.windowSpaces[10], [4])
        XCTAssertEqual(desktop.shown, 4, "no switch back")
    }

    func testWindowWithoutTitleBarIsRejectedWithoutPressing() async throws {
        let strategy = makeStrategy()
        desktop.frames[10] = CGRect(x: 100, y: 100, width: 400, height: 10)
        do {
            try await strategy.move([window(10, height: 10)], to: target(4), spaces: desktop.listed, returnToOrigin: true)
            XCTFail("expected a failure")
        } catch let error as WindowNotMovableError {
            XCTAssertTrue(error.reason.contains("title bar"), error.reason)
        }
        XCTAssertEqual(driver.mouseDowns, 0)
    }

    func testWindowOnAnotherDisplayIsAnInvalidTarget() async throws {
        let strategy = makeStrategy()
        let elsewhere = Window(id: 30, pid: 500, app: "App", title: "", space: 99,
                               frame: Window.WindowFrame(x: 0, y: 0, w: 100, h: 100), hasFocus: false,
                               state: .otherSpace, isSticky: false)
        do {
            try await strategy.move([elsewhere], to: target(4), spaces: desktop.listed, returnToOrigin: true)
            XCTFail("expected a failure")
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        }
    }

    func testUnavailableWithoutAccessibilityOrWithADisabledShortcut() {
        let strategy = makeStrategy()
        XCTAssertNil(strategy.unavailability())

        driver.disabledSteps = [SymbolicHotKeys.SpaceStep.right.id]
        let missingShortcut = strategy.unavailability()
        XCTAssertEqual(missingShortcut?.code, .dragNeedsShortcut)
        let advice = missingShortcut?.advice?.english ?? ""
        XCTAssertTrue(advice.contains("Move right a space"), advice)
        XCTAssertFalse(advice.contains("Move left a space"), advice)

        driver.disabledSteps = []
        driver.accessibilityGranted = false
        XCTAssertEqual(strategy.unavailability()?.code, .dragNeedsAccessibility)
        XCTAssertTrue(strategy.unavailability()?.advice?.english.contains("Accessibility") ?? false)
    }

    func testDeclaresAccessibilityAndBothShortcuts() {
        XCTAssertEqual(Set(makeStrategy().requirements),
                       [.permission(.accessibility), .systemShortcut(id: 79), .systemShortcut(id: 81)])
    }
}
