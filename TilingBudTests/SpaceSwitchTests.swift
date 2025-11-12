// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceSwitchTests.swift
//  TilingBudTests
//
//  Tests for space switching: gesture event construction (payload layout), shortcut reading,
//  and the switcher's decisions (verification, learning the swipe direction, fallback,
//  errors, restoring the pointer) with a simulated desktop.
//

import XCTest
import CoreGraphics
@testable import TilingBud

// MARK: - Gesture events

final class SpaceGestureEventTests: XCTestCase {

    func testFixedPointConversion() {
        XCTAssertEqual(SpaceGestureEvents.fixed1616(1.0), 65536)
        XCTAssertEqual(SpaceGestureEvents.fixed1616(-0.5), -32768)
        XCTAssertEqual(SpaceGestureEvents.fixed1616(0.0), 0)
        XCTAssertEqual(SpaceGestureEvents.fixed1616(0.000001), 1, "a tiny positive value never becomes zero")
        XCTAssertEqual(SpaceGestureEvents.fixed1616(-0.000001), -1)
    }

    func testPayloadWithoutVelocityHasHeaderAndGestureOnly() {
        let payload = SpaceGestureEvents.iohidPayload(
            phase: 2, motion: 1, progress: 0.5, positionX: 0.1, positionY: 0,
            velocityX: 0, velocityY: 0, swipeMask: 0, timestamp: 0x0102030405060708)
        XCTAssertEqual(payload.count, 28 + 40)
        XCTAssertEqual(Array(payload[0..<8]), [8, 7, 6, 5, 4, 3, 2, 1], "timestamp, little endian")
        XCTAssertEqual(Array(payload[24..<28]), [1, 0, 0, 0], "one event")
        XCTAssertEqual(Array(payload[28..<32]), [40, 0, 0, 0], "gesture event size")
        XCTAssertEqual(Array(payload[32..<36]), [23, 0, 0, 0], "fluid touch gesture type")
        XCTAssertEqual(Array(payload[36..<40]), [0, 0, 0, 2], "phase travels in the top byte of the options")
    }

    func testEndedPhaseAddsVelocityEvent() {
        let payload = SpaceGestureEvents.iohidPayload(
            phase: 4, motion: 1, progress: 0, positionX: 0, positionY: 0,
            velocityX: 2.0, velocityY: 0, swipeMask: 0, timestamp: 1)
        XCTAssertEqual(payload.count, 28 + 40 + 28)
        XCTAssertEqual(Array(payload[24..<28]), [2, 0, 0, 0], "two events")
        XCTAssertEqual(Array(payload[68..<72]), [28, 0, 0, 0], "velocity event size")
        XCTAssertEqual(Array(payload[72..<76]), [9, 0, 0, 0], "velocity type")
        XCTAssertEqual(Array(payload[84..<88]), [0, 0, 2, 0], "velocity x = 2.0 in 16.16")
    }

    func testPayloadTagIsAppendedAfterEventData() throws {
        let data: [UInt8] = [0, 0, 0, 2, 0xAA, 0xBB]
        let payload: [UInt8] = [1, 2, 3]
        let result = try XCTUnwrap(SpaceGestureEvents.appendPayload(payload, toEventData: data))
        XCTAssertEqual(result, data + [0x00, 0x03, 0x10, 0x6D] + payload, "length 3, field 4205 (0x106D), big endian")
    }

    func testPayloadIsRefusedForUnknownEventDataFormat() {
        XCTAssertNil(SpaceGestureEvents.appendPayload([1], toEventData: [0, 0, 0, 3, 9]))
        XCTAssertNil(SpaceGestureEvents.appendPayload([1], toEventData: [0, 0]))
    }

    func testProgressSignFollowsDirectionAndInversion() {
        XCTAssertLessThan(SpaceGestureEvents.progress(direction: .right, augmented: true, invertDirection: false), 0)
        XCTAssertGreaterThan(SpaceGestureEvents.progress(direction: .left, augmented: true, invertDirection: false), 0)
        XCTAssertGreaterThan(SpaceGestureEvents.progress(direction: .right, augmented: false, invertDirection: false), 0)
        XCTAssertGreaterThan(SpaceGestureEvents.progress(direction: .right, augmented: true, invertDirection: true), 0,
                             "inversion flips the sign")
    }

    func testAugmentationIsRequiredFromMacOS27() {
        func profile(_ major: Int) -> MacOSVersionProfile { .profile(for: MacOSVersion(major: major, minor: 0)) }
        XCTAssertFalse(SpaceGestureEvents.requiresAugmentation(profile: profile(26)))
        XCTAssertTrue(SpaceGestureEvents.requiresAugmentation(profile: profile(27)))
        XCTAssertTrue(SpaceGestureEvents.requiresAugmentation(profile: profile(28)), "future versions follow the newest known one")
    }

    /// Building events posts nothing; it only checks that the system accepts the field layout.
    func testEventsCanBeBuiltForEveryPhaseInBothModes() throws {
        for augmented in [false, true] {
            for phase in [SpaceGestureEvents.Phase.began, .changed, .ended] {
                let event = SpaceGestureEvents.makeEvent(
                    phase: phase, direction: .right, velocity: 2000, augmented: augmented, invertDirection: false)
                let unwrapped = try XCTUnwrap(event, "phase \(phase) augmented \(augmented)")
                XCTAssertEqual(unwrapped.getIntegerValueField(SpaceGestureEvents.phaseField), phase.rawValue)
            }
        }
    }

    func testAugmentedEventCarriesTheExtraPayloadBytes() throws {
        let plain = try XCTUnwrap(SpaceGestureEvents.makeEvent(
            phase: .began, direction: .right, velocity: 0, augmented: false, invertDirection: false))
        let augmented = try XCTUnwrap(SpaceGestureEvents.makeEvent(
            phase: .began, direction: .right, velocity: 0, augmented: true, invertDirection: false))
        let plainLength = (plain.data as Data?)?.count ?? 0
        let augmentedLength = (augmented.data as Data?)?.count ?? 0
        XCTAssertGreaterThan(augmentedLength, plainLength, "the IOHID payload makes the event data longer")
    }
}

// MARK: - System shortcuts

final class SymbolicHotKeysTests: XCTestCase {

    private func settings(enabled: Any, parameters: [Any] = [65535, 20, 262144]) -> [String: Any] {
        ["120": ["enabled": enabled, "value": ["parameters": parameters, "type": "standard"]]]   // Desktop 3
    }

    func testEnabledDesktopShortcutIsRead() {
        let shortcut = SymbolicHotKeys.desktopShortcut(number: 3, in: settings(enabled: true))
        XCTAssertEqual(shortcut, SymbolicHotKeys.Shortcut(keyCode: 20, modifiers: 262144))
    }

    func testNumericEnabledFlagWorks() {
        XCTAssertNotNil(SymbolicHotKeys.desktopShortcut(number: 3, in: settings(enabled: 1)))
    }

    func testDisabledMissingAndMalformedShortcutsAreNil() {
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 3, in: settings(enabled: false)))
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 4, in: settings(enabled: true)), "Desktop 4 is not configured")
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 3, in: settings(enabled: true, parameters: [1])))
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 0, in: settings(enabled: true)))
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 17, in: settings(enabled: true)))
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 3, in: [:]))
    }

    func testSystemSettingsCanBeReadWithoutCrashing() {
        _ = SymbolicHotKeys.systemSettings()
        _ = SymbolicHotKeys.isDesktopShortcutEnabled(number: 1)
    }
}

// MARK: - Switcher logic

/// A desktop with positions 1...n on one display; the driver changes `active` the way the test scenario wants.
@MainActor
private final class SimulatedDesktop: SpaceSwitchDriver {
    enum Behavior { case correctDirection, oppositeDirection, ignored, late(Duration) }

    var active = 1                       // position (1-based) of the active space
    var behavior = Behavior.correctDirection
    var shortcuts: [Int: SymbolicHotKeys.Shortcut] = [:]
    var shortcutWorks = true
    var swipes: [(direction: SwipeDirection, steps: Int, inverted: Bool)] = []
    var shortcutsPosted: [SymbolicHotKeys.Shortcut] = []
    var pointerRestored = false
    var pointerMoved = false
    /// Positions of spaces that have a window to focus
    var spacesWithWindows: Set<Int> = []
    /// Whether focusing a window makes the display show its space
    var windowFocusWorks = true
    var focusedSpaces: [Int] = []
    var isMouseButtonDown = false
    /// Focus attempts reported as not showing their space
    var reportedFailures = 0
    func windowFocusDidNotShowSpace() { reportedFailures += 1 }
    /// Whether focusing the helper window shows its space (nil: the way is not offered)
    var helperWorks: Bool?
    private(set) var helperJumps: [Int] = []
    private(set) var helperShown = false
    func focusHelperWindow(onSpace spaceID: Int) -> Bool {
        guard let helperWorks else { return false }
        helperJumps.append(spaceID)
        helperShown = true
        if helperWorks { active = spaceID / 10 }
        return true
    }
    func hideHelperWindow() { helperShown = false }
    let count: Int
    init(count: Int) { self.count = count }

    /// The display under the pointer
    var pointerDisplay = "D1"

    func focusDisplay(_ identifier: String) -> () -> Void {
        if pointerDisplay != identifier { pointerMoved = true }
        return { [self] in pointerRestored = true }
    }

    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool {
        swipes.append((direction, steps, invertDirection))
        // What the Dock does: with the assumed sign it either follows the direction or goes the other way
        let followsDirection: Bool
        switch behavior {
        case .ignored: return true
        case .late(let delay):
            // A busy Mac: the Dock follows the swipe, but only after the delay
            let target = min(count, max(1, active + (direction == .right ? 1 : -1) * steps))
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                self.active = target
            }
            return true
        case .correctDirection: followsDirection = !invertDirection
        case .oppositeDirection: followsDirection = invertDirection
        }
        let delta = (direction == .right ? 1 : -1) * (followsDirection ? 1 : -1) * steps
        active = min(count, max(1, active + delta))
        return true
    }

    func focusFrontWindow(onSpace spaceID: Int) -> Bool {
        let position = spaceID / 10   // the tests use space ID = position * 10
        guard spacesWithWindows.contains(position) else { return false }
        focusedSpaces.append(position)
        if windowFocusWorks { active = position }
        return true
    }

    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? { shortcuts[number] }

    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool {
        shortcutsPosted.append(shortcut)
        if shortcutWorks, let number = shortcuts.first(where: { $0.value == shortcut })?.key { active = number }
        return true
    }
}

@MainActor
final class SpaceSwitcherTests: XCTestCase {

    private func listed(_ count: Int, fullscreenID: Int? = nil) -> [ListedSpace] {
        var result: [ListedSpace] = (1...count).map { position in
            ListedSpace(
                space: Space(id: position * 10, index: position, label: "", type: .float, display: 1,
                             hasFocus: false, isVisible: false),
                displayIdentifier: "D1", displayLocalIndex: position)
        }
        if let fullscreenID {
            result.append(ListedSpace(
                space: Space(id: fullscreenID, index: count + 1, label: "", type: .fullscreen, display: 1,
                             hasFocus: false, isVisible: false),
                displayIdentifier: "D1", displayLocalIndex: nil))
        }
        return result
    }

    private func makeSwitcher(_ desktop: SimulatedDesktop, order: [SpaceSwitchMechanism] = SpaceSwitchMechanism.allCases) -> SpaceSwitcher {
        SpaceSwitcher(driver: desktop, order: order, verificationTimeout: .milliseconds(150), lateTimeout: .milliseconds(300)) { _ in
            desktop.active * 10
        }
    }

    func testTheDesktopShortcutCountsTheDesktopsOfAllDisplays() {
        func space(_ id: Int, on display: String, desktop: Int?) -> ListedSpace {
            ListedSpace(space: Space(id: id, index: id, label: "", type: desktop == nil ? .fullscreen : .float, display: 1, hasFocus: false, isVisible: false),
                        displayIdentifier: display, displayLocalIndex: desktop)
        }
        let spaces = [space(1, on: "M", desktop: 1), space(2, on: "M", desktop: nil), space(3, on: "M", desktop: 2),
                      space(4, on: "S", desktop: 1), space(5, on: "S", desktop: 2)]
        XCTAssertEqual(SpaceSwitcher.desktopNumber(of: 5, in: spaces), 4, "the second display's second desktop")
        XCTAssertEqual(SpaceSwitcher.desktopNumber(of: 3, in: spaces), 2, "full-screen spaces are not counted")
        XCTAssertNil(SpaceSwitcher.desktopNumber(of: 2, in: spaces))
    }

    func testTheDefaultProfileSwipesAlsoToASpaceWithAWindow() async throws {
        let desktop = SimulatedDesktop(count: 9)
        desktop.spacesWithWindows = [8]
        let result = try await makeSwitcher(desktop, order: MacOSVersionProfile.standard.spaceSwitchOrder)
            .switchTo(spaceID: 80, in: listed(9))
        XCTAssertEqual(result, .dockSwipe)
        XCTAssertTrue(desktop.focusedSpaces.isEmpty, "no window focused to get there")
    }

    func testWhileAMouseButtonIsHeldTheSwipeIsLeftOut() async throws {
        let desktop = SimulatedDesktop(count: 9)
        desktop.spacesWithWindows = [8]
        desktop.isMouseButtonDown = true
        let result = try await makeSwitcher(desktop, order: MacOSVersionProfile.standard.spaceSwitchOrder)
            .switchTo(spaceID: 80, in: listed(9))
        XCTAssertEqual(result, .windowFocus)
        XCTAssertTrue(desktop.swipes.isEmpty)
    }

    func testSwitchesSeveralSpacesAndVerifies() async throws {
        let desktop = SimulatedDesktop(count: 5)
        try await makeSwitcher(desktop).switchTo(spaceID: 40, in: listed(5))
        XCTAssertEqual(desktop.active, 4)
        XCTAssertEqual(desktop.swipes.count, 1)
        XCTAssertEqual(desktop.swipes[0].steps, 3)
        XCTAssertEqual(desktop.swipes[0].direction, .right)
    }

    func testFromAFullScreenSpaceTheSwipeCountsIt() async throws {
        // Desktops 1 to 3, then the full-screen space the display shows (position 4, ID 40)
        let desktop = SimulatedDesktop(count: 4)
        desktop.active = 4
        let result = try await makeSwitcher(desktop).switchTo(spaceID: 10, in: listed(3, fullscreenID: 40))
        XCTAssertEqual(result, .dockSwipe)
        XCTAssertEqual(desktop.active, 1)
        XCTAssertEqual(desktop.swipes.first?.steps, 3, "the full-screen space is crossed like a desktop")
        XCTAssertEqual(desktop.swipes.first?.direction, .left)
    }

    func testSwitchesLeft() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.active = 5
        try await makeSwitcher(desktop).switchTo(spaceID: 20, in: listed(5))
        XCTAssertEqual(desktop.active, 2)
        XCTAssertEqual(desktop.swipes[0].direction, .left)
        XCTAssertEqual(desktop.swipes[0].steps, 3)
    }

    func testAlreadyActiveSpaceNeedsNothing() async throws {
        let desktop = SimulatedDesktop(count: 3)
        try await makeSwitcher(desktop).switchTo(spaceID: 10, in: listed(3))
        XCTAssertTrue(desktop.swipes.isEmpty)
        XCTAssertTrue(desktop.shortcutsPosted.isEmpty)
    }

    func testSwipeInTheWrongDirectionIsLearnedAndRepeated() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.behavior = .oppositeDirection
        desktop.active = 3
        let switcher = makeSwitcher(desktop)
        try await switcher.switchTo(spaceID: 50, in: listed(5))

        XCTAssertEqual(desktop.active, 5)
        XCTAssertTrue(switcher.swipeInverted, "the flipped direction is remembered")
        XCTAssertEqual(desktop.swipes.map(\.inverted), [false, true])
    }

    func testLearnedDirectionIsUsedFromTheStartNextTime() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.behavior = .oppositeDirection
        desktop.active = 3
        let switcher = makeSwitcher(desktop)
        try await switcher.switchTo(spaceID: 50, in: listed(5))
        desktop.swipes.removeAll()
        try await switcher.switchTo(spaceID: 10, in: listed(5))
        XCTAssertEqual(desktop.swipes.map(\.inverted), [true], "no second wrong turn")
        XCTAssertEqual(desktop.active, 1)
    }

    func testIgnoredSwipeFallsBackToTheDesktopShortcut() async throws {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .ignored
        let shortcut = SymbolicHotKeys.Shortcut(keyCode: 21, modifiers: 262144)
        desktop.shortcuts[3] = shortcut
        try await makeSwitcher(desktop).switchTo(spaceID: 30, in: listed(4))
        XCTAssertEqual(desktop.shortcutsPosted, [shortcut])
        XCTAssertEqual(desktop.active, 3)
    }

    /// A busy Mac (a call's Live Activity kept WindowServer at 115 %) showed the space seconds late
    func testASwitchShownLateIsNoFailureAndTheNextOneWaitsForIt() async throws {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .late(.milliseconds(250))
        let switcher = makeSwitcher(desktop, order: [.dockSwipe])
        async let first = switcher.switchTo(spaceID: 30, in: listed(4))
        async let second = switcher.switchTo(spaceID: 40, in: listed(4))
        let mechanisms = try await [first, second]
        XCTAssertEqual(mechanisms, [.dockSwipe, .dockSwipe])
        XCTAssertEqual(desktop.active, 4)
        XCTAssertEqual(desktop.swipes.map(\.steps), [2, 1], "the second swipe starts where the first one arrived")
        XCTAssertEqual(switcher.failuresInARow, 0)
    }

    func testThreeSwitchesInARowThatDoNotArriveAreReportedOnce() async {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .ignored
        let switcher = makeSwitcher(desktop, order: [.dockSwipe])
        var reports = 0
        switcher.onTrouble = { reports += 1 }
        for _ in 0..<4 { _ = try? await switcher.switchTo(spaceID: 30, in: listed(4)) }
        XCTAssertEqual(reports, 1)
        desktop.behavior = .correctDirection
        _ = try? await switcher.switchTo(spaceID: 30, in: listed(4))
        XCTAssertEqual(switcher.failuresInARow, 0, "a switch that arrives starts the count again")
    }

    func testSwitchReportsTheMechanismThatWorked() async throws {
        let desktop = SimulatedDesktop(count: 4)
        let switcher = makeSwitcher(desktop)
        let bySwipe = try await switcher.switchTo(spaceID: 30, in: listed(4))
        XCTAssertEqual(bySwipe, .dockSwipe)
        let nothing = try await switcher.switchTo(spaceID: 30, in: listed(4))
        XCTAssertNil(nothing, "already shown")
    }

    func testSpaceWithAWindowIsShownByFocusingItWithoutSwiping() async throws {
        let desktop = SimulatedDesktop(count: 9)
        desktop.spacesWithWindows = [8]
        let result = try await makeSwitcher(desktop).switchTo(spaceID: 80, in: listed(9))
        XCTAssertEqual(result, .windowFocus)
        XCTAssertEqual(desktop.active, 8)
        XCTAssertTrue(desktop.swipes.isEmpty, "no pass through the spaces in between")
    }

    func testEmptySpaceFallsBackToTheSwipe() async throws {
        let desktop = SimulatedDesktop(count: 5)
        let result = try await makeSwitcher(desktop).switchTo(spaceID: 40, in: listed(5))
        XCTAssertEqual(result, .dockSwipe)
        XCTAssertEqual(desktop.active, 4)
        XCTAssertTrue(desktop.focusedSpaces.isEmpty)
    }

    func testIneffectiveWindowFocusIsSkippedAfterwards() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.spacesWithWindows = [3, 5]
        desktop.windowFocusWorks = false
        let switcher = makeSwitcher(desktop)
        for _ in 0..<SpaceSwitcher.windowFocusFailureLimit - 1 {
            let first = try await switcher.switchTo(spaceID: 30, in: listed(5))
            XCTAssertEqual(first, .dockSwipe, "the swipe stands in")
            _ = try await switcher.switchTo(spaceID: 10, in: listed(5))
        }
        XCTAssertFalse(switcher.windowFocusHadNoEffect, "one window can fail for its own reasons")
        XCTAssertEqual(desktop.reportedFailures, SpaceSwitcher.windowFocusFailureLimit - 1, "each failed window is reported")
        _ = try await switcher.switchTo(spaceID: 30, in: listed(5))
        XCTAssertTrue(switcher.windowFocusHadNoEffect, "a way that failed every time is dropped")
        let tries = desktop.focusedSpaces.count
        let second = try await switcher.switchTo(spaceID: 50, in: listed(5))
        XCTAssertEqual(second, .dockSwipe)
        XCTAssertEqual(desktop.focusedSpaces.count, tries, "not tried again in this session")
    }

    func testWindowFocusThatWorkedStaysAfterOneFailure() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.spacesWithWindows = [3, 4, 5]
        let switcher = makeSwitcher(desktop)
        let first = try await switcher.switchTo(spaceID: 30, in: listed(5))
        XCTAssertEqual(first, .windowFocus)

        desktop.windowFocusWorks = false          // e.g. the front window was a panel
        let second = try await switcher.switchTo(spaceID: 50, in: listed(5))
        XCTAssertEqual(second, .dockSwipe)
        XCTAssertFalse(switcher.windowFocusHadNoEffect, "one failed window does not switch the way off")

        desktop.windowFocusWorks = true
        let third = try await switcher.switchTo(spaceID: 40, in: listed(5))
        XCTAssertEqual(third, .windowFocus)
    }

    func testTheWindowLastFocusedOnTheSpaceIsPreferred() {
        final class Source: WindowServerSource {
            var spaces: [Int: [Int]] = [1: [9], 2: [9]]
            func displaySpaces() -> [[String: Any]]? { nil }
            func currentSpace(ofDisplay identifier: String) -> Int? { nil }
            func focusedDisplayIdentifier() -> String? { nil }
            func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { spaces.filter { ids.contains($0.key) } }
            func allWindowInfos() -> [[String: Any]] {
                [1, 2].map { [kCGWindowNumber as String: $0, kCGWindowOwnerPID as String: 500, kCGWindowLayer as String: 0,
                              kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": 800]] }
            }
            func onScreenWindowInfos() -> [[String: Any]] { [] }
            func frontmostPid() -> Int? { nil }
            func isRegularApplication(pid: Int) -> Bool { true }
        }
        func window(_ id: Int, focus: Bool, sticky: Bool = false) -> Window {
            Window(id: id, pid: 500, app: "App", title: "", space: 9, frame: Window.WindowFrame(x: 0, y: 0, w: 1000, h: 800),
                   hasFocus: focus, state: .shown, isSticky: sticky)
        }
        let source = Source()
        let history = SpaceFocusHistory()
        XCTAssertEqual(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: source, history: history)?.id, 1, "nothing remembered: list order")

        history.record([window(1, focus: false), window(2, focus: true)])
        XCTAssertEqual(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: source, history: history)?.id, 2, "the one the user used last")

        history.record([window(1, focus: true, sticky: true), window(2, focus: false)])
        XCTAssertEqual(history.lastFocused(onSpace: 9)?.windowID, 2, "a window on all spaces does not replace it")

        let popover = Window(id: 3, pid: 500, app: "Safari", title: "", space: 9, frame: Window.WindowFrame(x: 0, y: 0, w: 1053, h: 161),
                             hasFocus: true, state: .shown, isSticky: false)
        history.record([window(1, focus: false), window(2, focus: false), popover])
        XCTAssertEqual(history.lastFocused(onSpace: 9)?.windowID, 2, "a popover in front of the window is not remembered")

        source.spaces[2] = [4]   // moved away since
        XCTAssertEqual(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: source, history: history)?.id, 1)
    }

    func testAWindowWhoseAppHasAWindowHereLeavesTheSwitchToTheHelperWindow() {
        // Fronting that app would show its window here first, or not switch at all while the app is
        // in front (26.6.2). Taking another window of the space instead lost the space's last active
        // window (a regression): the helper window shows the space and the remembered
        // window is focused there afterwards
        final class Source: WindowServerSource {
            func displaySpaces() -> [[String: Any]]? { nil }
            func currentSpace(ofDisplay identifier: String) -> Int? { nil }
            func focusedDisplayIdentifier() -> String? { nil }
            func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { [1: [9], 2: [9], 3: [1]].filter { ids.contains($0.key) } }
            func allWindowInfos() -> [[String: Any]] {
                [(1, 500, false), (2, 600, false), (3, 500, true)].map { id, pid, onScreen in
                    [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0,
                     kCGWindowIsOnscreen as String: onScreen, kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": 800]]
                }
            }
            func onScreenWindowInfos() -> [[String: Any]] { [] }
            func frontmostPid() -> Int? { nil }
            func isRegularApplication(pid: Int) -> Bool { true }
        }
        let history = SpaceFocusHistory()
        history.record([Window(id: 2, pid: 600, app: "Chrome", title: "", space: 9, frame: Window.WindowFrame(x: 0, y: 0, w: 1000, h: 800),
                               hasFocus: false, state: .otherSpace, isSticky: false),
                        Window(id: 1, pid: 500, app: "Finder", title: "", space: 9, frame: Window.WindowFrame(x: 0, y: 0, w: 1000, h: 800),
                               hasFocus: true, state: .otherSpace, isSticky: false)])
        XCTAssertNil(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: Source(), history: history),
                     "Finder has window 3 on the shown space: never Chrome's window 2 instead of Finder's window 1")
        XCTAssertEqual(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: Source(), history: nil)?.id, 2,
                       "nothing remembered: the first window whose app has none here")
        XCTAssertNil(SystemSpaceSwitchDriver.windowToFocus(onSpace: 9, in: Source(), history: nil, excluding: [2]),
                     "a window that did not bring its space before is not tried again")
    }

    func testPopoversInFrontOfTheWindowAreSkipped() {
        final class Source: WindowServerSource {
            func displaySpaces() -> [[String: Any]]? { nil }
            func currentSpace(ofDisplay identifier: String) -> Int? { nil }
            func focusedDisplayIdentifier() -> String? { nil }
            func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { [1: [9], 2: [9], 3: [4], 4: [9, 4], 5: [9]].filter { ids.contains($0.key) } }
            func allWindowInfos() -> [[String: Any]] {
                // Window 5 is a popover in front of the real window 1 (like Safari's)
                [5, 1, 2, 3, 4].map { id in
                    let height = id == 5 ? 161 : 800
                    return [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: 500, kCGWindowLayer as String: 0,
                            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1000, "Height": height]]
                }
            }
            func onScreenWindowInfos() -> [[String: Any]] { [] }
            func frontmostPid() -> Int? { nil }
            func isRegularApplication(pid: Int) -> Bool { true }
        }
        XCTAssertEqual(SystemSpaceSwitchDriver.windows(onSpace: 9, in: Source()).map(\.id), [1, 2],
                       "front to back, document-sized, only windows on that space alone")
    }

    func testOrderFromTheProfileIsFollowed() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.spacesWithWindows = [4]
        let switcher = SpaceSwitcher(driver: desktop, order: [.dockSwipe, .windowFocus], verificationTimeout: .milliseconds(150)) {
            _ in desktop.active * 10
        }
        let result = try await switcher.switchTo(spaceID: 40, in: listed(5))
        XCTAssertEqual(result, .dockSwipe)
        XCTAssertTrue(desktop.focusedSpaces.isEmpty)
    }

    func testAnEmptySpaceIsReachedDirectlyByTheHelperWindow() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.helperWorks = true
        let switcher = makeSwitcher(desktop)
        let result = try await switcher.switchTo(spaceID: 50, in: listed(5))
        XCTAssertEqual(result, .helperWindow)
        XCTAssertEqual(desktop.active, 5)
        XCTAssertTrue(desktop.swipes.isEmpty, "no sliding through spaces 2 to 4")
        XCTAssertTrue(desktop.helperShown, "stays key on the space: taken away, TilingBud's next window (Settings) would pull the space back")
    }

    func testAHelperWindowWithoutEffectIsDroppedOnlyAfterFailingEveryTime() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.helperWorks = false
        let switcher = makeSwitcher(desktop)
        for target in [50, 10, 40] {
            let result = try await switcher.switchTo(spaceID: target, in: listed(5))
            XCTAssertEqual(result, .dockSwipe)
        }
        XCTAssertTrue(switcher.helperWindowHadNoEffect, "three failures without a success")
        _ = try await switcher.switchTo(spaceID: 20, in: listed(5))
        XCTAssertEqual(desktop.helperJumps, [50, 10, 40], "not tried again")
        XCTAssertFalse(desktop.helperShown)
    }

    func testAHelperWindowThatWorkedStaysAfterAFailure() async throws {
        let desktop = SimulatedDesktop(count: 5)
        desktop.helperWorks = true
        let switcher = makeSwitcher(desktop)
        _ = try await switcher.switchTo(spaceID: 50, in: listed(5))
        desktop.helperWorks = false
        let failed = try await switcher.switchTo(spaceID: 10, in: listed(5))
        XCTAssertEqual(failed, .dockSwipe, "the swipe stands in this time")
        XCTAssertFalse(switcher.helperWindowHadNoEffect, "regression: one failure switched the way off")
        desktop.helperWorks = true
        let again = try await switcher.switchTo(spaceID: 40, in: listed(5))
        XCTAssertEqual(again, .helperWindow)
    }

    func testAnEnabledShortcutJumpsBeforeAnySwipe() async throws {
        let desktop = SimulatedDesktop(count: 4)
        desktop.shortcuts[3] = SymbolicHotKeys.Shortcut(keyCode: 20, modifiers: 262144)
        let switcher = makeSwitcher(desktop)

        let result = try await switcher.switchTo(spaceID: 30, in: listed(4))
        XCTAssertEqual(result, .desktopShortcut, "a direct jump instead of sliding through space 2")
        XCTAssertTrue(desktop.swipes.isEmpty)
    }

    func testDemotedSwipeIsStillUsedWhereNoShortcutExists() async throws {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .ignored
        desktop.shortcuts[3] = SymbolicHotKeys.Shortcut(keyCode: 20, modifiers: 262144)
        let switcher = makeSwitcher(desktop)
        try await switcher.switchTo(spaceID: 30, in: listed(4))

        desktop.behavior = .correctDirection
        desktop.swipes.removeAll()
        let result = try await switcher.switchTo(spaceID: 40, in: listed(4))
        XCTAssertEqual(result, .dockSwipe, "desktop 4 has no shortcut, so the swipe is tried")
        XCTAssertFalse(switcher.swipeHadNoEffect, "a working swipe is trusted again")
    }

    func testIgnoredSwipeWithoutShortcutExplainsHowToEnableIt() async {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .ignored
        do {
            try await makeSwitcher(desktop).switchTo(spaceID: 30, in: listed(4))
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed(let message) = error else { return XCTFail("wrong error \(error)") }
            XCTAssertTrue(message.english.contains("Switch to Desktop 3"), message.english)
            XCTAssertTrue(message.english.contains("Mission Control"), message.english)
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertEqual(desktop.active, 1, "nothing changed")
    }

    func testFailingShortcutAlsoReportsAnError() async {
        let desktop = SimulatedDesktop(count: 4)
        desktop.behavior = .ignored
        desktop.shortcuts[3] = SymbolicHotKeys.Shortcut(keyCode: 21, modifiers: 262144)
        desktop.shortcutWorks = false
        do {
            try await makeSwitcher(desktop).switchTo(spaceID: 30, in: listed(4))
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
    }

    func testUnknownAndFullscreenTargetsAreRejectedWithoutAnyEvent() async {
        let desktop = SimulatedDesktop(count: 3)
        let spaces = listed(3, fullscreenID: 99)
        for target in [777, 99] {
            do {
                try await makeSwitcher(desktop).switchTo(spaceID: target, in: spaces)
                XCTFail("space \(target) must be rejected")
            } catch let error as TilingManagerError {
                guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
            } catch { XCTFail("unexpected \(error)") }
        }
        XCTAssertTrue(desktop.swipes.isEmpty)
    }

    func testPointerIsRestoredAfterSuccessAndAfterFailure() async {
        let ok = SimulatedDesktop(count: 3)
        ok.pointerDisplay = "D2"
        _ = try? await makeSwitcher(ok).switchTo(spaceID: 20, in: listed(3))
        XCTAssertTrue(ok.pointerMoved)
        XCTAssertTrue(ok.pointerRestored)

        let failing = SimulatedDesktop(count: 3)
        failing.behavior = .ignored
        failing.pointerDisplay = "D2"
        _ = try? await makeSwitcher(failing).switchTo(spaceID: 20, in: listed(3))
        XCTAssertTrue(failing.pointerRestored, "restored even when the switch failed")
    }

    func testPointerStaysOnTheOtherDisplayWhenItFollowsTheFocus() async {
        let desktop = SimulatedDesktop(count: 3)
        desktop.pointerDisplay = "D2"
        let switcher = makeSwitcher(desktop)
        switcher.returnsPointer = false
        _ = try? await switcher.switchTo(spaceID: 20, in: listed(3))
        XCTAssertTrue(desktop.pointerMoved)
        XCTAssertFalse(desktop.pointerRestored)
    }

    func testUnknownActiveSpaceIsReported() async {
        let desktop = SimulatedDesktop(count: 3)
        let switcher = SpaceSwitcher(driver: desktop, verificationTimeout: .milliseconds(50)) { _ in nil }
        do {
            try await switcher.switchTo(spaceID: 20, in: listed(3))
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .operationFailed = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
    }
}

@MainActor
final class NativeSwitchToSpaceTests: XCTestCase {

    func testMissingAccessibilityIsReportedBeforeAnyEvent() async {
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { false }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let desktop = SimulatedDesktop(count: 3)
        let manager = NativeManager(switchDriver: desktop, permissions: monitor)
        do {
            try await manager.switchToSpace(index: 2)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .permissionDenied(.accessibility) = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertTrue(desktop.swipes.isEmpty)
    }

    func testIndexBeyondTheLastSpaceIsRejected() async {
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let desktop = SimulatedDesktop(count: 3)
        let manager = NativeManager(switchDriver: desktop, permissions: monitor)
        do {
            try await manager.switchToSpace(index: 9999)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .invalidTarget = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertTrue(desktop.swipes.isEmpty)
    }
}

// MARK: - Live (opt in): switches the real desktop to the neighbor and back

@MainActor
final class SpaceSwitchLiveTests: XCTestCase {

    func testLiveSwitchToNeighborAndBack() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWITCH"] == "1",
            "opt in with TEST_RUNNER_TILINGBUD_LIVE_SWITCH=1: this switches the real desktop")
        try XCTSkipUnless(AXIsProcessTrusted(), "the test process has no Accessibility access")

        let manager = NativeManager()
        try XCTSkipIf(manager.capabilities[.spaceSwitching]?.isAvailable != true, "space switching unavailable")
        let before = try await manager.querySnapshot().spaces
        let regular = before.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index }
        let current = try XCTUnwrap(regular.first(where: { $0.isVisible }), "no active space")
        try XCTSkipIf(regular.count < 2, "needs at least two spaces")
        // TILINGBUD_LIVE_SWITCH_STEPS=n switches n spaces away (default: the neighbor)
        let distance = Int(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_SWITCH_STEPS"] ?? "") ?? 1
        let neighbor = regular.first(where: { $0.index == current.index + distance })
            ?? regular.first(where: { $0.index == current.index - distance }) ?? regular.first(where: { $0.index != current.index })!

        var report = "from index \(current.index) to \(neighbor.index): "
        do {
            try await manager.switchToSpace(index: neighbor.index)
            let during = try await manager.querySnapshot().spaces
            report += "arrived: \(during.first(where: { $0.isVisible })?.index == neighbor.index) (on \(String(describing: during.first(where: { $0.isVisible })?.index))); "
        } catch {
            report += "ERROR \(error.localizedDescription); "
        }
        // Always go back to where the user was
        do {
            try await manager.switchToSpace(index: current.index)
            let after = try await manager.querySnapshot().spaces
            report += "returned: \(after.first(where: { $0.isVisible })?.index == current.index)"
        } catch {
            report += "RETURN ERROR \(error.localizedDescription)"
        }
        try LiveReport.write(report, to: "/tmp/tilingbud_switch_live.txt")
        XCTAssertTrue(report.contains("arrived: true"), report)
        XCTAssertTrue(report.contains("returned: true"), report)
    }
}

/// Opt in: clicks at screen coordinates (to click a pill of the running app) and reports the active space.
@MainActor
final class LiveClickTests: XCTestCase {

    func testLiveClickAndReportActiveSpace() async throws {
        let target = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_CLICK"]
        try XCTSkipUnless(target != nil, "opt in with TEST_RUNNER_TILINGBUD_LIVE_CLICK=x,y")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let parts = (target ?? "").split(separator: ",").compactMap { Double($0) }
        try XCTSkipUnless(parts.count == 2, "expected x,y")
        let point = CGPoint(x: parts[0], y: parts[1])

        let api = SkyLightAPI.system
        let source = SystemWindowServer(api: api)
        let displays = try SpaceListing.parse(try XCTUnwrap(source.displaySpaces()))
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        func activeIndex() -> Int? {
            let id = source.currentSpace(ofDisplay: displays[0].identifier)
            return listed.first(where: { $0.space.id == id })?.space.index
        }

        let before = activeIndex()
        let originalPointer = CGEvent(source: nil)?.location
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(2500))
        if let originalPointer { CGWarpMouseCursorPosition(originalPointer) }
        let report = "clicked \(point): before \(String(describing: before)), after \(String(describing: activeIndex()))"
        try LiveReport.write(report, to: "/tmp/tilingbud_click_live.txt")
    }
}

/// Opt in: switches the real desktop with the system's "Switch to Desktop N" keyboard shortcut and back.
@MainActor
final class LiveKeyboardSwitchTests: XCTestCase {
    func testLiveKeyboardShortcutSwitch() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_KEYBOARD_SWITCH"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_KEYBOARD_SWITCH=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let manager = NativeManager()
        let spaces = try await manager.querySnapshot().spaces
        let regular = spaces.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index }
        let current = try XCTUnwrap(regular.first(where: { $0.isVisible }))
        let settings = SymbolicHotKeys.systemSettings()
        // TILINGBUD_LIVE_KEYBOARD_SWITCH_NUMBER=n presses "Switch to Desktop n" (with two displays: does n count all spaces?)
        let chosen = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_KEYBOARD_SWITCH_NUMBER"].flatMap { Int($0) }
        guard let targetNumber = chosen ?? (1...min(regular.count, 16)).first(where: {
            $0 != current.index && SymbolicHotKeys.desktopShortcut(number: $0, in: settings) != nil
        }) else {
            throw XCTSkip("no \"Switch to Desktop N\" shortcut enabled for another space in System Settings")
        }
        let shortcut = try XCTUnwrap(SymbolicHotKeys.desktopShortcut(number: targetNumber, in: settings))

        var report = "from \(current.index) via shortcut to \(targetNumber): "
        XCTAssertTrue(SymbolicHotKeys.post(shortcut))
        var arrived = false
        for _ in 0..<60 where !arrived {
            try await Task.sleep(for: .milliseconds(50))
            arrived = try await manager.querySnapshot().spaces.first(where: { $0.isVisible })?.index == targetNumber
        }
        report += "arrived: \(arrived); "
        let shown = try await manager.querySnapshot().spaces.filter(\.isVisible)
        report += "shown: " + shown.map { "index \($0.index) display \($0.display) desktop \($0.displayPosition ?? 0)" }.joined(separator: ", ") + "; "
        try await manager.switchToSpace(index: current.index)
        let back = try await manager.querySnapshot().spaces.first(where: { $0.isVisible })?.index == current.index
        report += "returned: \(back)"
        try LiveReport.write(report, to: "/tmp/tilingbud_keyboard_switch.txt")
        XCTAssertTrue(arrived, report)
        XCTAssertTrue(back, report)
    }
}

@MainActor
final class HelperWindowTests: XCTestCase {

    /// Activating TilingBud for a jump brings its key window forward: while that was the Settings
    /// window on another space, the jump did not happen and every switch fell back to the swipe
    func testTheHelperWindowCanBeTheKeyWindow() {
        let helper = SystemSpaceSwitchDriver.HelperWindow()
        XCTAssertTrue(helper.window.canBecomeKey)
        XCTAssertTrue(helper.window.styleMask.contains(.borderless), "stays invisible")
    }

    /// The helper stays after a jump and leaves once another window or app takes the focus
    func testTheHelperWindowLeavesWhenItStopsBeingKey() {
        let helper = SystemSpaceSwitchDriver.HelperWindow()
        helper.window.orderFront(nil)
        XCTAssertTrue(helper.window.isVisible)
        helper.window.resignKey()
        XCTAssertFalse(helper.window.isVisible)
    }
}
