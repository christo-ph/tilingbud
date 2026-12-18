// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowFocusTests.swift
//  TilingBudTests
//
//  Tests for the window focus logic (request building, errors, capability status, event
//  record layout) with a recording fake, plus read-only live checks of AX element lookup.
//

import XCTest
import ApplicationServices
@testable import TilingBud

private func rawSpace(_ id: Int) -> [String: Any] { ["ManagedSpaceID": id, "id64": id, "type": 0] }

private func info(id: Int, pid: Int, app: String, onScreen: Bool, level: Int = 0, height: Int = 300, alpha: Double = 1) -> [String: Any] {
    [
        kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: app,
        kCGWindowLayer as String: level, kCGWindowIsOnscreen as String: onScreen, kCGWindowAlpha as String: alpha,
        kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 400, "Height": height]
    ]
}

/// Window server with two spaces; space 1 is shown, space 4 is in the background.
private final class TwoSpaceSource: WindowServerSource {
    var windowSpaces: [Int: [Int]] = [10: [1], 11: [4], 12: [1, 4], 13: [4], 14: [7]]
    /// The space the display shows
    var shown = 1
    /// A second display "D2" that shows space 7 with window 14
    var secondDisplay = false
    /// Windows besides the four above
    var extraInfos: [[String: Any]] = []
    func displaySpaces() -> [[String: Any]]? {
        let first: [String: Any] = ["Display Identifier": "D1", "Current Space": rawSpace(1), "Spaces": [rawSpace(1), rawSpace(4)]]
        return secondDisplay ? [first, ["Display Identifier": "D2", "Current Space": rawSpace(7), "Spaces": [rawSpace(7)]]] : [first]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { identifier == "D2" ? 7 : shown }
    func focusedDisplayIdentifier() -> String? { "D1" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { windowSpaces.filter { ids.contains($0.key) } }
    func allWindowInfos() -> [[String: Any]] {
        [info(id: 10, pid: 100, app: "Here", onScreen: true),
         info(id: 11, pid: 200, app: "There", onScreen: false),
         info(id: 12, pid: 300, app: "Everywhere", onScreen: true),
         // A second window of the app of window 10, on the other space
         info(id: 13, pid: 100, app: "Here", onScreen: false)]
            + (secondDisplay ? [info(id: 14, pid: 400, app: "Beside", onScreen: true)] : []) + extraInfos
    }
    func onScreenWindowInfos() -> [[String: Any]] { allWindowInfos() }
    /// Windows that are no windows of their own by their tags (panels, sheets), and of those the sheets
    var helpers: Set<Int> = []
    var attached: Set<Int> = []
    func isTopLevel(windowID: Int, ignoringCycle: Bool) -> Bool { !helpers.contains(windowID) }
    func isAttached(windowID: Int) -> Bool { attached.contains(windowID) }
    var frontmost = 100
    func frontmostPid() -> Int? { frontmost }
    func isRegularApplication(pid: Int) -> Bool { true }
}

private final class RecordingFocuser: WindowFocusing {
    var requests: [FocusRequest] = []
    var failure: Error?
    var onFocus: (FocusRequest) -> Void = { _ in }
    func focus(_ request: FocusRequest) throws {
        if let failure { throw failure }
        requests.append(request)
        onFocus(request)
    }
    func raiseWithinItsApp(windowID: Int, pid: Int) {}
}

/// Switches spaces by "swiping", which shows space 4 of the source.
@MainActor
private final class ShowingSwitchDriver: SpaceSwitchDriver {
    /// Never the real mouse: a button held while the tests run must not change their way
    let isMouseButtonDown = false
    let source: TwoSpaceSource
    private(set) var swipes = 0
    init(source: TwoSpaceSource) { self.source = source }
    func focusDisplay(_ identifier: String) -> () -> Void { {} }
    func focusFrontWindow(onSpace spaceID: Int) -> Bool { false }
    func postSwipe(direction: SwipeDirection, steps: Int, invertDirection: Bool) async -> Bool {
        swipes += 1
        source.shown = 4
        return true
    }
    func desktopShortcut(number: Int) -> SymbolicHotKeys.Shortcut? { nil }
    func postShortcut(_ shortcut: SymbolicHotKeys.Shortcut) -> Bool { false }
}

@MainActor
private func monitor(accessibility: Bool) -> PermissionMonitor {
    PermissionMonitor(system: PermissionMonitor.System(
        isAccessibilityGranted: { accessibility }, isScreenRecordingGranted: { false },
        probeAccessibility: { .working }, promptForAccessibility: {},
        promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
}

@MainActor
final class WindowFocusLogicTests: XCTestCase {

    private var source = TwoSpaceSource()
    private var driver: ShowingSwitchDriver!

    /// The macOS 26 order (focus a window to show its space) unless another profile is given
    private func makeManager(focuser: RecordingFocuser, accessibility: Bool = true,
                             profile: MacOSVersionProfile = .profile(for: MacOSVersion(major: 26, minor: 6))) -> NativeManager {
        source = TwoSpaceSource()
        driver = ShowingSwitchDriver(source: source)
        return NativeManager(api: .system, source: source, focuser: focuser, versionProfile: profile, switchDriver: driver,
                             focusTiming: NativeManager.FocusTiming(spaceTimeout: .milliseconds(100),
                                                                    retryPauses: [.milliseconds(10), .milliseconds(10), .milliseconds(10)]),
                             permissions: monitor(accessibility: accessibility))
    }

    func testFocusOnCurrentSpaceDoesNotChangeSpace() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        manager.hasFocus = { _ in true }

        try await manager.focusWindow(id: 10)
        XCTAssertEqual(focuser.requests, [FocusRequest(
            windowID: 10, pid: 100, onOtherSpace: false, originSpaceID: 1, originFrontPid: 100)])
    }

    /// UTM hands the focus to its virtual machine's window a moment after it is fronted (26.6.2)
    func testAWindowWhoseAppTakesTheFocusElsewhereIsFocusedAgain() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        var checks = 0
        manager.hasFocus = { _ in checks += 1; return checks == 2 }

        try await manager.focusWindow(id: 10)
        XCTAssertEqual(focuser.requests.map(\.windowID), [10, 10], "focused again once, then it held")
    }

    func testFocusOnBackgroundSpaceIsMarkedAsCrossSpaceWithOrigin() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        focuser.onFocus = { [source] _ in source.shown = 4 }
        try await manager.focusWindow(id: 11)
        XCTAssertEqual(focuser.requests.first?.onOtherSpace, true)
        XCTAssertEqual(focuser.requests.first?.originSpaceID, 1)
        XCTAssertEqual(focuser.requests.first?.pid, 200)
        XCTAssertEqual(focuser.requests.count, 1, "the space came forward: nothing more to do")
        XCTAssertEqual(driver.swipes, 0)
    }

    /// Where the swipe switches faster than a focus slides (27.0.1), the space is shown first and the window focused there
    func testWithTheSwipeFirstTheSpaceIsShownBeforeTheWindowIsFocused() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser, profile: .standard)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        manager.hasFocus = { _ in true }

        try await manager.focusWindow(id: 11)
        XCTAssertEqual(driver.swipes, 1, "the space came by swipe")
        XCTAssertEqual(focuser.requests.map(\.onOtherSpace), [false], "the window is focused on the shown space")
    }

    func testAFocusThatDoesNotShowTheSpaceSwitchesThereAndFocusesAgain() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        var checks = 0
        manager.hasFocus = { _ in checks += 1; return checks == 2 }

        try await manager.focusWindow(id: 11)
        XCTAssertEqual(driver.swipes, 1, "switched with the space switcher")
        XCTAssertEqual(focuser.requests.map(\.onOtherSpace), [true, false, false], "focused again until it had focus")
    }

    func testASwipeBringsBackTheLastActiveWindowOfTheSpace() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceSwitching]?.isAvailable != true, "space switching unavailable")
        // Window 11 was the one in use on space 4
        manager.focusHistory.record([Window(id: 11, pid: 200, app: "There", title: "", space: 4,
                                            frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300), hasFocus: true,
                                            state: .otherSpace, isSticky: false)])
        var events: [String] = []
        manager.onSpaceSwitchStarting = { space, window in events.append("start \(space) \(window.map(String.init) ?? "-")") }
        manager.onSpaceSwitchEnded = { events.append("end, \(focuser.requests.count) focus") }

        try await manager.switchToSpace(index: 2)
        XCTAssertEqual(driver.swipes, 1, "the space came by swipe")
        XCTAssertEqual(focuser.requests.last, FocusRequest(windowID: 11, pid: 200, onOtherSpace: false,
                                                           originSpaceID: nil, originFrontPid: nil))
        XCTAssertEqual(events, ["start 4 11", "end, 1 focus"], "announced with the window to get the focus, ended after the focus")
    }

    func testAWindowOnAllSpacesKeepsTheFocusThroughASwitch() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceSwitching]?.isAvailable != true, "space switching unavailable")
        manager.focusHistory.record([Window(id: 11, pid: 200, app: "There", title: "", space: 4,
                                            frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300), hasFocus: true,
                                            state: .otherSpace, isSticky: false)])
        source.frontmost = 300   // window 12, on both spaces, has the focus
        var announced: [Int?] = []
        manager.onSpaceSwitchStarting = { _, window in announced.append(window) }

        try await manager.switchToSpace(index: 2)
        XCTAssertEqual(announced, [nil], "the focus stays where it is")
        XCTAssertEqual(focuser.requests.last, FocusRequest(windowID: 12, pid: 300, onOtherSpace: false,
                                                           originSpaceID: nil, originFrontPid: nil))
        XCTAssertEqual(manager.focusHistory.lastFocused(onSpace: 4)?.windowID, 11,
                       "the space keeps its last active window for the switch after the focus left the window on all spaces")
    }

    func testTheFocusMovingToASpaceShownOnAnotherDisplayIsShownAtOnce() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        source.secondDisplay = true
        try XCTSkipIf(manager.capabilities[.spaceSwitching]?.isAvailable != true, "space switching unavailable")
        manager.focusHistory.record([Window(id: 14, pid: 400, app: "Beside", title: "", space: 7,
                                            frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300), hasFocus: true,
                                            state: .shown, isSticky: false)])
        focuser.onFocus = { [source] request in source.frontmost = request.pid }
        var events: [String] = []
        manager.onSpaceSwitchStarting = { space, window in events.append("start \(space) \(window.map(String.init) ?? "-")") }
        manager.onSpaceSwitchEnded = { [source] in events.append("end, front \(source.frontmost)") }

        try await manager.switchToSpace(index: 3)
        XCTAssertEqual(driver.swipes, 0, "the space is shown already")
        XCTAssertEqual(focuser.requests.last?.windowID, 14)
        XCTAssertEqual(events, ["start 7 14", "end, front 400"], "announced, ended once its app is in front")
    }

    func testAnAppWithAWindowHereGetsItsSpaceShownBeforeTheFocus() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        manager.hasFocus = { _ in true }

        try await manager.focusWindow(id: 13)
        XCTAssertEqual(driver.swipes, 1, "the space is shown first")
        XCTAssertEqual(focuser.requests.map(\.onOtherSpace), [false], "no fronting of the app while its window here is in front")
    }

    func testANewerFocusStopsTheRetriesOfAnOlderOne() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        var newer: Task<Void, Never>?
        manager.hasFocus = { _ in false }
        // The user picks another window while the first retry waits
        focuser.onFocus = { request in
            if request.windowID == 11, !request.onOtherSpace, newer == nil {
                newer = Task { try? await manager.focusWindow(id: 12) }
            }
        }

        try await manager.focusWindow(id: 11)
        await newer?.value
        XCTAssertEqual(focuser.requests.filter { $0.windowID == 11 }.count, 2, "one pass on the shown space, then the newer request took over")
        XCTAssertEqual(focuser.requests.last?.windowID, 12)
    }

    func testStickyWindowNeverNeedsASpaceChange() async throws {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        try await manager.focusWindow(id: 12)
        XCTAssertEqual(focuser.requests.first?.onOtherSpace, false)
    }

    func testUnknownWindowThrowsWindowNotFound() async {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser)
        do {
            try await manager.focusWindow(id: 999)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .windowNotFound = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertTrue(focuser.requests.isEmpty)
    }

    func testMissingAccessibilityThrowsPermissionErrorAndDoesNothing() async {
        let focuser = RecordingFocuser()
        let manager = makeManager(focuser: focuser, accessibility: false)
        do {
            try await manager.focusWindow(id: 10)
            XCTFail("expected an error")
        } catch let error as TilingManagerError {
            guard case .permissionDenied(.accessibility) = error else { return XCTFail("wrong error \(error)") }
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertTrue(focuser.requests.isEmpty)
    }

    func testFocuserFailureIsPropagated() async throws {
        let focuser = RecordingFocuser()
        focuser.failure = TilingManagerError.windowNotFound
        let manager = makeManager(focuser: focuser)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        do {
            try await manager.focusWindow(id: 10)
            XCTFail("expected an error")
        } catch { /* propagated */ }
    }
}

final class KeyWindowEventRecordTests: XCTestCase {

    func testRecordLayout() {
        let bytes = KeyWindowEventRecord.bytes(windowID: 0x01020304)
        XCTAssertEqual(bytes.count, 0x100)
        XCTAssertEqual(bytes[0x04], 0xf8, "declared record length")
        XCTAssertEqual(bytes[0x08], 0x01, "left mouse down only")
        XCTAssertEqual(bytes[0x3a], 0x10)
        XCTAssertEqual(Array(bytes[0x3c..<0x40]), [0x04, 0x03, 0x02, 0x01], "window ID, little endian")
    }

    func testClickPointLiesFarOutsideAnyWindow() {
        let bytes = KeyWindowEventRecord.bytes(windowID: 1)
        let x = bytes[0x20..<0x28].withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        let y = bytes[0x28..<0x30].withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        XCTAssertEqual(x, 300_000)
        XCTAssertEqual(y, 300_000)
    }
}

final class FocusCapabilityTests: XCTestCase {

    private func status(hiding hidden: Set<String>) -> CapabilityStatus? {
        let handle = dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY)
        let api = SkyLightAPI(lookup: { name in
            if hidden.contains(name) { return nil }
            return dlsym(handle, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        })
        return NativeCapabilities.evaluate(api: api)[.focus]
    }

    func testFullFocusWhenAllSymbolsResolve() throws {
        let result = try XCTUnwrap(status(hiding: []))
        XCTAssertTrue(result.isAvailable)
        XCTAssertEqual(result.code, .focusFrontProcess, "cross-space focus needs the private calls")
    }

    func testDegradesToCurrentSpaceWithoutFrontProcessCall() throws {
        let result = try XCTUnwrap(status(hiding: ["_SLPSSetFrontProcessWithOptions"]))
        XCTAssertEqual(result.code, .focusAXRaise, "current space only")
    }

    func testUnavailableWithoutWindowIDFunction() throws {
        let result = try XCTUnwrap(status(hiding: ["_AXUIElementGetWindow"]))
        XCTAssertFalse(result.isAvailable)
    }
}

@MainActor
final class AXWindowAccessTests: XCTestCase {

    func testAttributesReadTogetherDecideTiling() {
        let values: [CFTypeRef?] = ["AXWindow" as CFString, "AXStandardWindow" as CFString, kCFBooleanFalse, kCFBooleanTrue, nil]
        let attributes = AXWindowAccess.attributes(from: values, isSizeSettable: true, isEnabled: { _ in false }, isMainWindow: true)
        XCTAssertEqual(attributes, WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false,
                                                    isFullScreen: true, isResizable: true, isMainWindow: true),
                       "without a zoom button the window counts as resizable")
    }

    func testADisabledZoomButtonMarksAFixedSize() {
        let button = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let values: [CFTypeRef?] = ["AXWindow" as CFString, "AXStandardWindow" as CFString, kCFBooleanFalse, kCFBooleanFalse, button]
        let attributes = AXWindowAccess.attributes(from: values, isSizeSettable: true, isEnabled: { _ in false }, isMainWindow: nil)
        XCTAssertFalse(attributes.isResizable)
    }

    func testAttributesThatCouldNotBeReadFallBackToTheDefaults() {
        let attributes = AXWindowAccess.attributes(from: [nil, nil, nil, nil, nil], isSizeSettable: nil, isEnabled: { _ in nil },
                                                   isMainWindow: nil)
        XCTAssertEqual(attributes, WindowAttributes(role: nil, subrole: nil, isMinimized: false, isFullScreen: false))
        XCTAssertFalse(TilingEligibility.isTileable(attributes))
    }

    func testRemoteTokenLayout() {
        let token = AXWindowAccess.remoteToken(pid: 0x0102, elementID: 7)
        XCTAssertEqual(token.count, 20)
        XCTAssertEqual(Array(token[0..<4]), [0x02, 0x01, 0, 0], "pid")
        XCTAssertEqual(Array(token[4..<8]), [0, 0, 0, 0])
        XCTAssertEqual(Array(token[8..<12]), [0x6f, 0x63, 0x6f, 0x63], "marker 0x636f636f")
        XCTAssertEqual(Array(token[12..<20]), [7, 0, 0, 0, 0, 0, 0, 0], "element ID")
    }

    func testTheSearchByElementIDTakesTheWindowNotTheMenuBarThatNamesItToo() {
        // Element 2 is the app's menu bar, 42 the window, 43 a button in its title bar: all three name window 7
        let roles: [UInt64: String] = [2: kAXMenuBarRole, 42: kAXWindowRole, 43: kAXButtonRole]
        var asked: [UInt64] = []
        let found = AXWindowAccess.firstWindow(element: { roles[$0] == nil ? nil : $0 }, matches: { _ in true },
                                               role: { asked.append($0); return roles[$0] }, deadline: .distantFuture)
        XCTAssertEqual(found, 42)
        XCTAssertEqual(asked, [2, 42], "only elements that name the window are asked for their role")
    }

    func testOwnWindowsAreNeverQueried() {
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        XCTAssertNil(AXWindowAccess.element(forWindowID: 1, pid: ownPid, api: .system))
    }

    func testTheOwnProcessIsNeverAskedForItsFocusedWindow() {
        // Accessibility calls to the calling process can hang
        XCTAssertNil(AXWindowAccess.focusedWindowID(pid: Int(ProcessInfo.processInfo.processIdentifier), api: .system))
        XCTAssertNil(AXWindowAccess.focusedWindowID(pid: 1, api: SkyLightAPI(lookup: { _ in nil })), "without _AXUIElementGetWindow")
    }

    /// Read-only: resolves AX elements for real windows of other apps. Skipped when the test
    /// process is not trusted for Accessibility.
    func testLiveLookupOfWindowsOnCurrentAndOtherSpaces() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_AX"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_AX=1: the result depends on the shown space and the load")
        try XCTSkipUnless(AXIsProcessTrusted(), "the test process has no Accessibility access")
        let api = SkyLightAPI.system
        let source = SystemWindowServer(api: api)
        let displays = try SpaceListing.parse(try XCTUnwrap(source.displaySpaces()))
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        let infos = source.allWindowInfos()
        let byWindow = source.spaceIDs(forWindows: infos.compactMap { $0[kCGWindowNumber as String] as? Int })
        let windows = WindowMapping.buildWindows(
            infos: infos, spaces: listed, spaceIDsForWindow: { byWindow[$0] ?? [] }, frontmostPid: nil,
            ownPid: Int(ProcessInfo.processInfo.processIdentifier),
            isRegularApp: { source.isRegularApplication(pid: $0) })
        let visible = Set(listed.filter { $0.space.isVisible }.map { $0.space.id })

        var current = (found: 0, total: 0)
        var other = (found: 0, total: 0)
        var missing: [String] = []
        for window in windows.prefix(40) where !window.isSticky {
            let found = AXWindowAccess.element(forWindowID: window.id, pid: window.pid, api: api) != nil
            if !found { missing.append("\(window.app) \(window.id)") }
            if visible.contains(window.space) {
                current.total += 1; if found { current.found += 1 }
            } else {
                other.total += 1; if found { other.found += 1 }
            }
        }
        try LiveReport.write(
            "current: \(current.found)/\(current.total), other spaces: \(other.found)/\(other.total)\n"
                + "not found: \(missing.joined(separator: ", "))",
            to: "/tmp/tilingbud_ax_lookup.txt")
        if current.total > 0 {
            XCTAssertGreaterThan(current.found, 0, "windows on the current space must be reachable")
        }
    }
}

final class OtherLevelWindowTests: XCTestCase {
    /// Claude's main window lies on level -1 for a while: it is listed and arranged like a normal window;
    /// a window above the normal ones, such as Outlook's reminder on level 3, stays out
    func testAWindowBelowTheNormalLevelIsListedAndOneAboveIsNot() {
        let source = TwoSpaceSource()
        source.windowSpaces[20] = [1]
        source.windowSpaces[21] = [1]
        source.extraInfos = [
            info(id: 20, pid: 500, app: "Claude", onScreen: true, level: -1),
            info(id: 21, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 3),
        ]
        let reader = SnapshotReader(source: source, api: SkyLightAPI(lookup: { _ in nil }))

        let others = reader.otherLevelWindows()

        XCTAssertEqual(others.map(\.window.id), [21])
        XCTAssertEqual(others.map(\.level), [3])
        if case .read(_, let windows) = reader.read(mapsWindows: true, frontmostPid: nil) {
            XCTAssertTrue(windows.contains { $0.id == 20 }, "the window below the normal ones is listed")
            XCTAssertFalse(windows.contains { $0.id == 21 }, "the window above them is not")
        } else {
            XCTFail("the spaces should be read")
        }
    }
}

final class ListingRuleTests: XCTestCase {
    /// A rule with `list = true` lists Outlook's window on level 3 and a window its tags would leave out; a menu above
    /// the Dock's level stays out
    func testARuleListsAnAppsWindowsLeftOutForTheirLevel() {
        let source = TwoSpaceSource()
        source.windowSpaces[21] = [1]
        source.windowSpaces[22] = [1]
        source.extraInfos = [
            info(id: 21, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 3),
            info(id: 22, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 101),
        ]
        var rule = WindowRule(line: 1)
        rule.app = "Microsoft Outlook"
        rule.list = true
        let reader = SnapshotReader(source: source, api: SkyLightAPI(lookup: { _ in nil }), rules: [rule])

        guard case .read(_, let windows) = reader.read(mapsWindows: true, frontmostPid: nil) else { return XCTFail("the spaces should be read") }
        XCTAssertTrue(windows.contains { $0.id == 21 })
        XCTAssertFalse(windows.contains { $0.id == 22 }, "a menu's level stays out")
    }

    func testListIsAnActionOfARule() {
        let parsed = WindowRuleParser.parse(TOMLLite.parse("[[rule]]\napp = \"Outlook\"\nlist = true\n"))
        XCTAssertEqual(parsed.rules.first?.list, true)
        XCTAssertTrue(parsed.issues.isEmpty)
        XCTAssertFalse(WindowRuleParser.parse(TOMLLite.parse("[[rule]]\napp = \"Outlook\"\nlist = 1\n")).issues.isEmpty)
    }
}

@MainActor
final class UnlistedWindowTests: XCTestCase {
    /// Outlook's reminder on level 3 is shown with its reason; a menu above the Dock's level, a small helper window and
    /// the listed windows are not
    func testTheWindowsLeftOutAreThoseARuleCouldList() async throws {
        let source = TwoSpaceSource()
        source.windowSpaces[20] = [1]
        source.windowSpaces[21] = [1]
        source.windowSpaces[22] = [1]
        source.extraInfos = [
            info(id: 20, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 3),
            info(id: 21, pid: 502, app: "Mail", onScreen: true, level: 101),
            info(id: 22, pid: 503, app: "Safari", onScreen: true, level: 0, height: 20),
            // Finder keeps a fully transparent window on level 3
            info(id: 23, pid: 504, app: "Finder", onScreen: false, level: 3, alpha: 0),
        ]
        source.windowSpaces[23] = [1]
        let manager = NativeManager(api: .system, source: source, focuser: nil, permissions: monitor(accessibility: true))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        _ = try await manager.querySnapshot()

        let left = manager.unlistedWindows()

        XCTAssertEqual(left.map(\.id), [20])
        XCTAssertEqual(left.first?.reason, .level(3))
        XCTAssertEqual(left.first?.space, 1)
        XCTAssertTrue(left.first?.reason.canBeArranged == true)
    }

    /// "Arrange" takes in one window, without a rule: Outlook's other window on level 3 stays out
    func testArrangeTakesInOneWindowUntilItCloses() async throws {
        let source = TwoSpaceSource()
        source.windowSpaces[20] = [1]
        source.windowSpaces[24] = [1]
        source.extraInfos = [
            info(id: 20, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 3),
            info(id: 24, pid: 501, app: "Microsoft Outlook", onScreen: true, level: 3),
        ]
        let manager = NativeManager(api: .system, source: source, focuser: nil, permissions: monitor(accessibility: true))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        _ = try await manager.querySnapshot()

        manager.arrangeAnyway(20)
        let windows = try await manager.querySnapshot().windows

        XCTAssertTrue(windows.contains { $0.id == 20 })
        XCTAssertFalse(windows.contains { $0.id == 24 }, "only the window chosen")
        XCTAssertEqual(manager.unlistedWindows().map(\.id), [24])
    }

    /// TextEdit's Save sheet stays out whatever is chosen; a panel of the same app can be arranged
    func testASheetIsNeitherOfferedNorTakenIn() async throws {
        let source = TwoSpaceSource()
        source.windowSpaces[30] = [1]
        source.windowSpaces[31] = [1]
        source.extraInfos = [
            info(id: 30, pid: 601, app: "TextEdit", onScreen: true, level: 0),
            info(id: 31, pid: 601, app: "TextEdit", onScreen: true, level: 0),
        ]
        source.helpers = [30, 31]
        source.attached = [30]
        let manager = NativeManager(api: .system, source: source, focuser: nil, permissions: monitor(accessibility: true))
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        _ = try await manager.querySnapshot()

        XCTAssertEqual(manager.unlistedWindows().map(\.id), [31], "the sheet is not offered")
        XCTAssertEqual(manager.unlistedWindows().first?.reason, .helperTags)

        manager.arrangeAnyway(30)
        manager.arrangeAnyway(31)
        let windows = try await manager.querySnapshot().windows
        XCTAssertFalse(windows.contains { $0.id == 30 }, "a sheet is never taken in")
        XCTAssertTrue(windows.contains { $0.id == 31 })
    }

    func testTheReasonOfAWindowComesFromItsEntryFirst() {
        XCTAssertEqual(UnlistedReason.fromEntry(info(id: 1, pid: 1, app: "A", onScreen: true, level: 3)), .level(3))
        XCTAssertNil(UnlistedReason.fromEntry(info(id: 1, pid: 1, app: "A", onScreen: true, level: -1)), "level -1 is listed")
        XCTAssertEqual(UnlistedReason.fromEntry(info(id: 1, pid: 1, app: "A", onScreen: true, height: 20)), .small)
        XCTAssertFalse(UnlistedReason.small.canBeArranged)
        XCTAssertTrue(UnlistedReason.helperTags.canBeArranged)
        XCTAssertFalse(UnlistedReason.attached.canBeArranged)
    }
}

final class KeptElementsTests: XCTestCase {

    func testAnElementIsKeptByWindowIDAndAllAreDroppedAtTheLimit() {
        let kept = AXWindowAccess.KeptElements()
        let element = AXUIElementCreateApplication(1)
        kept.keep(element, for: 7)
        XCTAssertTrue(kept.element(for: 7).map { CFEqual($0, element) } ?? false)
        XCTAssertNil(kept.element(for: 8))
        for id in 100..<(100 + 512) { kept.keep(element, for: id) }
        XCTAssertNil(kept.element(for: 7), "emptied once full instead of growing")
    }
}
