// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingTests.swift
//  TilingBudTests
//
//  Tests for the tiling pieces: BSP layout, coordinate conversion, eligibility, and the
//  engine's frame sequence, read-back, isolation of unresponsive apps and superseding.
//

import XCTest
@testable import TilingBud

/// The balanced arrangement of "Tile Current Space": a tree built from the windows in order.
final class BalancedLayoutTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 800)

    private func layout(_ ids: [Int], in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps) -> [Int: CGRect] {
        LayoutTree(balanced: ids, in: area).solve(in: area, innerGap: innerGap, outerGap: outerGap).frames
    }

    private func assertNoOverlapAndInside(_ frames: [Int: CGRect], area: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let rects = Array(frames.values)
        for (i, a) in rects.enumerated() {
            XCTAssertTrue(area.contains(a), "\(a) leaves the area", file: file, line: line)
            for b in rects[(i + 1)...] {
                XCTAssertTrue(a.intersection(b).isNull || a.intersection(b).isEmpty, "\(a) overlaps \(b)", file: file, line: line)
            }
        }
    }

    func testOneWindowFillsAreaMinusOuterGap() {
        let frames = layout([1], in: area, innerGap: 8, outerGap: 10)
        XCTAssertEqual(frames[1], CGRect(x: 10, y: 35, width: 980, height: 780))
    }

    func testTwoWindowsSplitSideBySideWithGap() {
        let frames = layout([1, 2], in: area, innerGap: 10, outerGap: 0)
        XCTAssertEqual(frames[1], CGRect(x: 0, y: 25, width: 495, height: 800))
        XCTAssertEqual(frames[2], CGRect(x: 505, y: 25, width: 495, height: 800))
    }

    func testThreeFiveAndSevenWindowsDoNotOverlapAndStayInsideTheArea() {
        for count in [3, 4, 5, 7, 12] {
            let frames = layout(Array(1...count), in: area, innerGap: 8, outerGap: 8)
            XCTAssertEqual(frames.count, count)
            assertNoOverlapAndInside(frames, area: area)
        }
    }

    func testGapsBetweenNeighboursAreExact() {
        let frames = layout([1, 2, 3], in: area, innerGap: 12, outerGap: 0)
        // Windows 1 and 2 share the left half (stacked, the half is taller than wide), window 3 the right half
        XCTAssertEqual(frames[3]!.minX - frames[1]!.maxX, 12, accuracy: 0.5)
        XCTAssertEqual(frames[2]!.minY - frames[1]!.maxY, 12, accuracy: 0.5)
        XCTAssertEqual(frames[1]!.minX, frames[2]!.minX)
        XCTAssertEqual(frames[3]!.height, 800, "the single window takes the full height")
    }

    func testTallAreaStacksWindows() {
        let tall = CGRect(x: 0, y: 0, width: 400, height: 1000)
        let frames = layout([1, 2], in: tall, innerGap: 0, outerGap: 0)
        XCTAssertEqual(frames[1]!.minY, 0)
        XCTAssertEqual(frames[2]!.minY, 500)
        XCTAssertEqual(frames[1]!.width, 400)
    }

    func testNoWindowsOrNoRoomGiveNothing() {
        XCTAssertTrue(layout([], in: area, innerGap: 8, outerGap: 8).isEmpty)
        XCTAssertTrue(layout([1], in: CGRect(x: 0, y: 0, width: 10, height: 10), innerGap: 8, outerGap: 8).isEmpty)
    }
}

final class ScreenGeometryTests: XCTestCase {

    func testPrimaryDisplayConversion() {
        // AppKit: visible area above a 70 pt Dock, below a 38 pt menu bar of a 1000 pt high screen
        let appKit = CGRect(x: 0, y: 70, width: 1600, height: 892)
        let converted = ScreenGeometry.windowRect(fromAppKit: appKit, primaryDisplayHeight: 1000)
        XCTAssertEqual(converted, CGRect(x: 0, y: 38, width: 1600, height: 892))
    }

    func testSecondDisplayAbovePrimaryHasNegativeY() {
        // A display standing above the primary one lies at negative y in window coordinates
        let above = CGRect(x: 0, y: 1000, width: 1200, height: 800)
        let converted = ScreenGeometry.windowRect(fromAppKit: above, primaryDisplayHeight: 1000)
        XCTAssertEqual(converted.minY, -800)
        XCTAssertEqual(converted.height, 800)
    }

    func testSecondDisplayToTheLeftKeepsNegativeX() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let converted = ScreenGeometry.windowRect(fromAppKit: left, primaryDisplayHeight: 1440)
        XCTAssertEqual(converted, CGRect(x: -1920, y: 360, width: 1920, height: 1080))
    }

    @MainActor
    func testLivePrimaryDisplayHasAUsableAreaBelowTheMenuBar() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let identifier = try XCTUnwrap(ScreenGeometry.displayIdentifier(of: screen))
        let area = try XCTUnwrap(ScreenGeometry.usableArea(forDisplayIdentifier: identifier))
        XCTAssertGreaterThan(area.minY, 0, "the menu bar is excluded")
        XCTAssertLessThanOrEqual(area.height, screen.frame.height)
        XCTAssertNil(ScreenGeometry.usableArea(forDisplayIdentifier: "not-a-display"))
    }
}

final class TilingEligibilityTests: XCTestCase {

    private let standard = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)

    func testStandardWindowIsTileable() {
        XCTAssertTrue(TilingEligibility.isTileable(standard))
    }

    func testDialogsSheetsAndPanelsAreNot() {
        for subrole in ["AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXSheet", "AXUnknown"] {
            var attributes = standard
            attributes.subrole = subrole
            XCTAssertFalse(TilingEligibility.isTileable(attributes), subrole)
        }
    }

    func testMinimizedAndFullScreenAreNot() {
        var minimized = standard; minimized.isMinimized = true
        var fullScreen = standard; fullScreen.isFullScreen = true
        XCTAssertFalse(TilingEligibility.isTileable(minimized))
        XCTAssertFalse(TilingEligibility.isTileable(fullScreen))
    }

    func testMissingRoleMeansNotTileable() {
        XCTAssertFalse(TilingEligibility.isTileable(
            WindowAttributes(role: nil, subrole: nil, isMinimized: false, isFullScreen: false)))
    }
}

// MARK: - Engine

private final class FakeControl: WindowFrameControl, @unchecked Sendable {
    let attributes = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
    private let lock = NSLock()
    private(set) var calls: [String] = []
    private var frame = CGRect(x: 0, y: 0, width: 300, height: 300)
    /// Smallest size the app accepts
    var minimumSize = CGSize.zero
    /// Blocks every call until the semaphore is signalled
    var gate: DispatchSemaphore?
    var animationsWereOn = true
    private(set) var animationsRestored = false

    private func record(_ call: String) { lock.lock(); calls.append(call); lock.unlock() }
    func currentFrame() -> CGRect? { frame }
    func setSize(_ size: CGSize) {
        gate?.wait()
        record("size")
        frame.size = CGSize(width: max(size.width, minimumSize.width), height: max(size.height, minimumSize.height))
    }
    func setPosition(_ position: CGPoint) { record("position"); frame.origin = position }
    /// The app has `AXEnhancedUserInterface` on; false is an app without it
    var hasEnhancedUserInterface = true
    func suppressAnimations() -> (() -> Void)? {
        record("animations off")
        guard hasEnhancedUserInterface else { return nil }
        return { [self] in animationsRestored = animationsWereOn; record("animations restored") }
    }
}

final class TilingEngineTests: XCTestCase {

    func testAnAppWithoutEnhancedUserInterfaceIsAskedOnceASecondWhileItsWindowsOnlyMove() async {
        let plain = FakeControl()
        plain.hasEnhancedUserInterface = false
        let enhanced = FakeControl()
        let engine = TilingEngine()
        for step in 1...3 {
            await engine.move([(id: 1, pid: 10, control: plain, origin: CGPoint(x: step, y: 0)),
                               (id: 2, pid: 20, control: enhanced, origin: CGPoint(x: step, y: 0))])
        }
        XCTAssertEqual(plain.calls, ["animations off", "position", "position", "position"])
        XCTAssertEqual(enhanced.calls.filter { $0 == "animations off" }.count, 3, "an app with it is switched off every time")
    }

    func testAGrowingWindowIsMovedFirstWithAnimationsSuppressed() {
        let control = FakeControl()
        let result = FrameSetter.apply(CGRect(x: 10, y: 20, width: 400, height: 300), to: control)
        XCTAssertEqual(control.calls, ["animations off", "position", "size", "animations restored"])
        XCTAssertTrue(result.fits())
        XCTAssertTrue(control.animationsRestored, "the app's previous animation setting is restored")
    }

    func testAShrinkingWindowIsSizedFirst() {
        let control = FakeControl()
        let result = FrameSetter.apply(CGRect(x: 100, y: 20, width: 200, height: 300), to: control)
        XCTAssertEqual(control.calls, ["animations off", "size", "position", "animations restored"])
        XCTAssertTrue(result.fits())
    }

    func testAWindowGrowingOneWayAndShrinkingTheOtherGetsThreeWrites() {
        let control = FakeControl()
        let result = FrameSetter.apply(CGRect(x: 0, y: 0, width: 500, height: 200), to: control)
        XCTAssertEqual(control.calls, ["animations off", "size", "position", "size", "animations restored"])
        XCTAssertTrue(result.fits())
    }

    func testAWindowThatKeepsItsSizeIsOnlyMoved() {
        let control = FakeControl()
        let result = FrameSetter.apply(CGRect(x: 500, y: 20, width: 300, height: 300), to: control)
        XCTAssertEqual(control.calls, ["animations off", "position", "animations restored"])
        XCTAssertTrue(result.fits())
    }

    func testMinimumSizeIsReportedNotAssumed() {
        let control = FakeControl()
        control.minimumSize = CGSize(width: 500, height: 400)
        let result = FrameSetter.apply(CGRect(x: 0, y: 0, width: 200, height: 150), to: control)
        XCTAssertFalse(result.fits())
        XCTAssertEqual(result.actual?.size, CGSize(width: 500, height: 400))
    }

    func testAnAppShownAsNotRespondingIsSkippedWithoutAnAccessibilityCall() async {
        let engine = TilingEngine(isAppNotResponding: { $0 == 100 })
        let hung = FakeControl(), other = FakeControl()
        let outcomes = await engine.place([
            (id: 1, pid: 100, control: hung, frame: CGRect(x: 0, y: 0, width: 400, height: 300)),
            (id: 2, pid: 200, control: other, frame: CGRect(x: 400, y: 0, width: 400, height: 300))
        ])
        XCTAssertEqual(outcomes[1], .appNotResponding)
        XCTAssertTrue(hung.calls.isEmpty, "the hung app is not asked at all")
        guard case .placed(let placed)? = outcomes[2] else { return XCTFail("the other app's window is placed: \(outcomes)") }
        XCTAssertTrue(placed.fits())
    }

    func testPlacesWindowsOfDifferentAppsAndReportsOutcomes() async {
        let engine = TilingEngine()
        let a = FakeControl(), b = FakeControl()
        let outcomes = await engine.place([
            (id: 1, pid: 100, control: a, frame: CGRect(x: 0, y: 0, width: 400, height: 300)),
            (id: 2, pid: 200, control: b, frame: CGRect(x: 400, y: 0, width: 400, height: 300))
        ])
        guard case .placed(let first)? = outcomes[1], case .placed(let second)? = outcomes[2] else {
            return XCTFail("both windows must be placed: \(outcomes)")
        }
        XCTAssertTrue(first.fits())
        XCTAssertTrue(second.fits())
    }

    func testUnresponsiveAppDoesNotDelayOtherApps() async {
        let engine = TilingEngine()
        let hung = FakeControl()
        hung.gate = DispatchSemaphore(value: 0)      // never answers until released
        let healthy = FakeControl()

        let started = Date()
        let outcomes = await engine.place([
            (id: 1, pid: 100, control: hung, frame: CGRect(x: 0, y: 0, width: 400, height: 300)),
            (id: 2, pid: 200, control: healthy, frame: CGRect(x: 400, y: 0, width: 400, height: 300))
        ], timeout: 0.4)
        let elapsed = Date().timeIntervalSince(started)
        hung.gate?.signal(); hung.gate?.signal()     // let the stuck worker finish

        XCTAssertEqual(outcomes[1], .timedOut)
        if case .placed? = outcomes[2] {} else { XCTFail("the healthy app's window must be placed: \(String(describing: outcomes[2]))") }
        XCTAssertLessThan(elapsed, 1.5)
    }

    func testNewerRequestSupersedesAPendingOne() async {
        let engine = TilingEngine()
        let blocker = FakeControl()
        blocker.gate = DispatchSemaphore(value: 0)
        let window = FakeControl()

        // A stuck job occupies the queue of app 100, so the following requests stay pending
        async let blocked = engine.place([(id: 99, pid: 100, control: blocker, frame: CGRect(x: 0, y: 0, width: 100, height: 100))], timeout: 1)
        try? await Task.sleep(for: .milliseconds(100))
        async let older = engine.place([(id: 1, pid: 100, control: window, frame: CGRect(x: 0, y: 0, width: 100, height: 100))], timeout: 1)
        try? await Task.sleep(for: .milliseconds(100))
        async let newer = engine.place([(id: 1, pid: 100, control: window, frame: CGRect(x: 50, y: 50, width: 200, height: 200))], timeout: 1)
        try? await Task.sleep(for: .milliseconds(200))
        blocker.gate?.signal(); blocker.gate?.signal()

        let (olderResult, newerResult) = await (older, newer)
        _ = await blocked
        XCTAssertEqual(olderResult[1], .superseded)
        if case .placed(let result)? = newerResult[1] {
            XCTAssertEqual(result.requested, CGRect(x: 50, y: 50, width: 200, height: 200))
        } else {
            XCTFail("the newer request must run: \(String(describing: newerResult[1]))")
        }
    }

    func testOpenReturnsOnlyReachableWindows() async {
        let engine = TilingEngine()
        let controls = await engine.open([(id: 1, pid: 100), (id: 2, pid: 200)]) { id, _ in
            id == 1 ? FakeControl() : nil
        }
        XCTAssertEqual(Set(controls.keys), [1])
    }
}

/// Window server with two windows of one app on the shown space; tests remove windows to close them.
private final class TwoWindowSource: WindowServerSource {
    var windows: [[String: Any]] = [10, 11].map { id in
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: 100, kCGWindowOwnerName as String: "App",
         kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1.0,
         kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 300, "Height": 200]]
    }
    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": "D1", "Current Space": ["ManagedSpaceID": 1, "id64": 1, "type": 0],
          "Spaces": [["ManagedSpaceID": 1, "id64": 1, "type": 0]]]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { 1 }
    func focusedDisplayIdentifier() -> String? { "D1" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { Dictionary(uniqueKeysWithValues: ids.map { ($0, [1]) }) }
    func allWindowInfos() -> [[String: Any]] { windows }
    func onScreenWindowInfos() -> [[String: Any]] { windows }
    func frontmostPid() -> Int? { 100 }
    func isRegularApplication(pid: Int) -> Bool { true }
}

@MainActor
final class ApplyFramesTests: XCTestCase {

    private func granted() -> PermissionMonitor {
        PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
    }

    func testPlacesReachableWindowsAndReportsTheOthersUnreachable() async throws {
        let source = TwoWindowSource()
        let control = FakeControl()
        control.minimumSize = CGSize(width: 500, height: 0)
        let opened = OpenCounter()
        let manager = NativeManager(api: .system, source: source, permissions: granted()) { id, _ in
            opened.count(id)
            return id == 10 ? control : nil
        }
        let request = CGRect(x: 40, y: 60, width: 400, height: 300)
        let results = try await manager.applyFrames([10: request, 11: request, 99: request])

        guard case .placed(let placed)? = results[10] else { return XCTFail("window 10 not placed: \(String(describing: results[10]))") }
        XCTAssertEqual(placed.actual?.width, 500, "the frame the window took, for its minimum size")
        XCTAssertEqual(results[11], .unreachable, "cannot be opened")
        XCTAssertEqual(results[99], .unreachable, "not in the snapshot")

        _ = try await manager.applyFrames([10: request])
        XCTAssertEqual(opened.ids.filter { $0 == 10 }.count, 1, "opened once, then reused")

        source.windows.removeAll { ($0[kCGWindowNumber as String] as? Int) == 10 }
        let afterClose = try await manager.applyFrames([10: request])
        XCTAssertEqual(afterClose[10], .unreachable, "a closed window is dropped")
    }

    func testWithoutAccessibilityNothingIsPlaced() async {
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { false }, isScreenRecordingGranted: { false },
            probeAccessibility: { .working }, promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let manager = NativeManager(api: .system, source: TwoWindowSource(), permissions: monitor) { _, _ in FakeControl() }
        do {
            _ = try await manager.applyFrames([10: .zero])
            XCTFail("expected a permission error")
        } catch TilingManagerError.permissionDenied(.accessibility) {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testReadingOrderKeepsASideBySidePairInPlace() {
        func window(_ id: Int, x: Double, y: Double) -> Window {
            Window(id: id, pid: 1, app: "App", title: "", space: 1, frame: Window.WindowFrame(x: x, y: y, w: 400, h: 300),
                   hasFocus: false, state: .shown, isSticky: false)
        }
        // The right window has the lower ID and sits a little higher
        let ordered = NativeManager.readingOrder([window(20, x: 0, y: 30), window(10, x: 500, y: 25)])
        XCTAssertEqual(ordered.map(\.id), [20, 10])
        let frames = LayoutTree(balanced: ordered.map(\.id), in: CGRect(x: 0, y: 0, width: 1000, height: 600))
            .solve(in: CGRect(x: 0, y: 0, width: 1000, height: 600), innerGap: 0, outerGap: 0).frames
        XCTAssertLessThan(frames[20]!.minX, frames[10]!.minX, "the left window stays left")
    }
}

/// Records which windows were opened, from the engine's queues.
private final class OpenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [Int] = []
    var ids: [Int] { lock.lock(); defer { lock.unlock() }; return opened }
    func count(_ id: Int) { lock.lock(); opened.append(id); lock.unlock() }
}

@MainActor
final class FloatingPolicyTests: XCTestCase {

    private let standard = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)

    private func window(_ id: Int, app: String = "Editor") -> Window {
        Window(id: id, pid: 1, app: app, title: "", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300),
               hasFocus: false, state: .shown, isSticky: false)
    }

    func testEachSourceAndTheirOrder() {
        let policy = FloatingPolicy()
        XCTAssertFalse(policy.isFloating(window(1), attributes: standard))

        policy.ruleOutcome = { window, _ in window.id == 1 ? true : (window.id == 2 ? false : nil) }
        XCTAssertTrue(policy.isFloating(window(1), attributes: standard), "a rule floats")
        XCTAssertFalse(policy.isFloating(window(2, app: "Calculator"), attributes: standard), "a rule tiles")

        policy.setFloats(false, for: window(1))
        XCTAssertFalse(policy.isFloating(window(1), attributes: standard), "the toggle wins over the rule")
        policy.setFloats(true, for: window(1))
        XCTAssertTrue(policy.isFloating(window(1), attributes: standard))
    }

    func testWindowsThatCannotBeTiledAlwaysFloat() {
        let policy = FloatingPolicy()
        let sheet = WindowAttributes(role: "AXWindow", subrole: "AXDialog", isMinimized: false, isFullScreen: false)
        policy.setFloats(false, for: window(1))
        XCTAssertTrue(policy.isFloating(window(1), attributes: sheet), "a dialog never tiles, whatever the toggle says")
        XCTAssertFalse(policy.isFloating(window(1), attributes: nil), "unknown attributes: the toggle decides")
    }

    func testAWindowWhoseSizeCannotBeSetFloatsFromTheStart() {
        let policy = FloatingPolicy()
        var fixed = standard
        fixed.isResizable = false
        XCTAssertTrue(policy.isFloating(window(1), attributes: fixed))
        XCTAssertEqual(policy.decision(for: window(1), attributes: fixed).explanation, "floats: its size cannot be set")

        // Activity Monitor has no full-screen button, but its size can be set: it is tiled
        XCTAssertTrue(standard.isResizable)
        XCTAssertFalse(policy.isFloating(window(2, app: "Activity Monitor"), attributes: standard))

        // The toggle cannot make a window tileable whose size cannot be set
        policy.setFloats(false, for: window(1))
        XCTAssertTrue(policy.isFloating(window(1), attributes: fixed), "not tileable: the toggle does not tile it")
    }

    func testRulesGetTheAttributesOfTheWindow() {
        let policy = FloatingPolicy()
        var seenMain: [Bool?] = []
        policy.ruleOutcome = { _, attributes in seenMain.append(attributes?.isMainWindow); return nil }
        var main = standard
        main.isMainWindow = true
        _ = policy.isFloating(window(1), attributes: main)
        _ = policy.isFloating(window(2), attributes: nil)
        XCTAssertEqual(seenMain.count, 2)
        XCTAssertEqual(seenMain[0], true)
        XCTAssertNil(seenMain[1] ?? nil, "attributes not read yet: the main window is not known")
    }

    func testTogglesOfClosedWindowsAreForgotten() {
        let policy = FloatingPolicy()
        policy.setFloats(true, for: window(1))
        policy.setFloats(true, for: window(2))
        policy.forgetWindows(except: [2])
        XCTAssertEqual(Array(policy.windowToggles.keys), [2])
    }
}
