// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BorderTests.swift
//  TilingBudTests
//
//  Tests for the window borders: colors, configuration, geometry, target selection and the
//  controller (creating, following, hiding and removing borders) with fake overlays.
//

import XCTest
@testable import TilingBud

final class HexColorTests: XCTestCase {

    func testParsesSixAndEightDigitColorsWithOrWithoutHash() throws {
        let blue = try XCTUnwrap(HexColor.parse("#4C9AFF"))
        XCTAssertEqual(blue.red, 0x4C / 255.0, accuracy: 0.001)
        XCTAssertEqual(blue.green, 0x9A / 255.0, accuracy: 0.001)
        XCTAssertEqual(blue.alpha, 1)
        XCTAssertEqual(HexColor.parse("4c9aff"), blue)

        let translucent = try XCTUnwrap(HexColor.parse("#FF000080"))
        XCTAssertEqual(translucent.alpha, 0x80 / 255.0, accuracy: 0.001)
    }

    func testRejectsMalformedColors() {
        for text in ["", "#12", "#12345", "#GGGGGG", "red", "#1234567", "#12345678A"] {
            XCTAssertNil(HexColor.parse(text), text)
        }
    }

    func testTextRoundTrips() throws {
        for text in ["#4C9AFF", "#FF0000", "#00000080"] {
            XCTAssertEqual(try XCTUnwrap(HexColor.parse(text)).text, text)
        }
    }
}

@MainActor
final class BorderConfigTests: XCTestCase {

    private func parse(_ text: String) -> (config: BorderConfig, issues: [ConfigIssue]) {
        BorderConfig.parse(TOMLLite.parse(text).table("borders"))
    }

    func testDefaultsAreOnWithAnOrangeToRedGradient() throws {
        let config = parse("").config
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.focusedColor, .gradient(topLeft: try XCTUnwrap(HexColor.parse("#F5AF19")),
                                                      bottomRight: try XCTUnwrap(HexColor.parse("#F12711"))))
        XCTAssertEqual(config.width, 4)
        XCTAssertNil(config.unfocusedColor)
        XCTAssertNil(config.radius, "automatic: the version profile decides")
        XCTAssertEqual(config.order, .below, "behind the window: never covers its content or popovers")
    }

    func testGradientAndOrder() throws {
        let result = parse("[borders]\nfocused_color = [\"#FF7E5F\", \"#96C93D\"]\norder = \"above\"\n")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        let gradient = BorderPaint.gradient(topLeft: try XCTUnwrap(HexColor.parse("#FF7E5F")),
                                            bottomRight: try XCTUnwrap(HexColor.parse("#96C93D")))
        XCTAssertEqual(result.config.focusedColor, gradient)
        XCTAssertEqual(result.config.order, .above)
        XCTAssertEqual(gradient.tomlValue, .array([.string("#FF7E5F"), .string("#96C93D")]), "written back as it was read")

        let wrong = parse("[borders]\nfocused_color = [\"#FF7E5F\"]\norder = \"behind\"\n")
        XCTAssertEqual(wrong.issues.map(\.line), [2, 3])
    }

    func testAllKeysAreRead() throws {
        let result = parse("""
        [borders]
        enabled = true
        width = 6
        radius = 20
        focused_color = "#FF0000"
        unfocused_color = "#80808080"
        """)
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertTrue(result.config.enabled)
        XCTAssertEqual(result.config.width, 6)
        XCTAssertEqual(result.config.radius, 20)
        XCTAssertEqual(result.config.focusedColor, .solid(try XCTUnwrap(HexColor.parse("#FF0000"))))
        XCTAssertEqual(result.config.unfocusedColor, .solid(try XCTUnwrap(HexColor.parse("#80808080"))))
    }

    func testFollowWithoutEvents() {
        let result = parse("[borders]\nfollow_without_events = true\n")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertTrue(result.config.followWithoutEvents)
        XCTAssertFalse(parse("").config.followWithoutEvents)
        XCTAssertEqual(parse("[borders]\nfollow_without_events = 5\n").issues.count, 1)
    }

    func testWrongValuesAreReportedAndKeepDefaults() {
        let result = parse("""
        [borders]
        enabled = "yes"
        width = 99
        focused_color = "blue"
        exclude = "Zoom"
        colour = 1
        """)
        XCTAssertEqual(result.issues.map(\.line), [2, 3, 4, 5, 6])
        XCTAssertEqual(result.config, BorderConfig())
    }

    func testThroughTheAppConfigWithoutDuplicateIssues() {
        let result = AppConfig.from(TOMLLite.parse("[borders]\nenabled = true\ncolour = 1\n"))
        XCTAssertTrue(result.config.borders.enabled)
        XCTAssertEqual(result.issues.count, 1, "an unknown key is reported once: \(result.issues)")
    }
}

final class BorderGeometryTests: XCTestCase {

    func testOverlayFrameGrowsByTheLineWidthAndFlipsToAppKitCoordinates() {
        // A 400x300 window at the top left of a 1000 pt high screen, 20 pt below the top
        let frame = BorderGeometry.overlayFrame(forWindow: CGRect(x: 100, y: 20, width: 400, height: 300), width: 4, primaryDisplayHeight: 1000)
        XCTAssertEqual(frame, CGRect(x: 96, y: 676, width: 408, height: 308))
    }

    func testStrokeSitsHalfALineWidthInsideTheOverlay() {
        let stroke = BorderGeometry.strokeRect(overlaySize: CGSize(width: 408, height: 308), width: 4)
        XCTAssertEqual(stroke, CGRect(x: 2, y: 2, width: 404, height: 304))
        XCTAssertEqual(BorderGeometry.strokeRadius(windowRadius: 16, width: 4), 18)
    }
}

private func window(_ id: Int, app: String = "App", space: Int = 1, focus: Bool = false, minimized: Bool = false,
                    sticky: Bool = false, visible: Bool = true, unfocusedApp: Bool = false,
                    w: Double = 400, h: Double = 300, x: Double = 0, y: Double = 0) -> Window {
    Window(id: id, pid: unfocusedApp ? 2 : 1, app: app, title: "", space: space, frame: Window.WindowFrame(x: x, y: y, w: w, h: h),
           hasFocus: focus, state: minimized ? .minimized : visible ? .shown : .otherSpace, isSticky: sticky)
}

final class BorderTargetTests: XCTestCase {

    private func config(unfocused: Bool = false) -> BorderConfig {
        var config = BorderConfig()
        config.enabled = true
        if unfocused { config.unfocusedColor = .solid(HexColor(red: 0.5, green: 0.5, blue: 0.5)) }
        return config
    }

    func testEachWindowTakesTheValuesOfItsDisplay() {
        // Space 2 is on a display whose profile turns the unfocused border on
        let windows = [window(1, focus: true), window(2), window(3, space: 2)]
        let targets = BorderTargets.select(windows: windows, visibleSpaceIDs: [1, 2],
                                           config: { $0.space == 2 ? self.config(unfocused: true) : self.config() })
        XCTAssertEqual(targets.map(\.windowID), [1, 3], "2 has no unfocused border on display 1")
        var off = config(); off.enabled = false
        XCTAssertEqual(BorderTargets.select(windows: windows, visibleSpaceIDs: [1, 2], config: { $0.space == 2 ? off : self.config() })
            .map(\.windowID), [1])
    }

    func testDisabledGivesNoTargets() {
        var off = config(); off.enabled = false
        XCTAssertTrue(BorderTargets.select(windows: [window(1, focus: true)], visibleSpaceIDs: [1], config: off).isEmpty)
    }

    func testOnlyTheFocusedWindowByDefault() {
        let targets = BorderTargets.select(windows: [window(1, focus: true), window(2)], visibleSpaceIDs: [1], config: config())
        XCTAssertEqual(targets.map(\.windowID), [1])
        XCTAssertEqual(targets.first?.focused, true)
    }

    func testUnfocusedColorAddsTheOtherWindows() {
        let targets = BorderTargets.select(windows: [window(1, focus: true), window(2), window(3)], visibleSpaceIDs: [1], config: config(unfocused: true))
        XCTAssertEqual(Set(targets.map(\.windowID)), [1, 2, 3])
        XCTAssertEqual(targets.filter(\.focused).map(\.windowID), [1])
    }

    func testMinimizedTinyWithoutBorderAndOtherSpaceWindowsAreSkipped() {
        let windows = [
            window(1, focus: true),
            window(2, minimized: true), window(4, w: 20, h: 20),
            window(5, app: "Zoom"), window(6, space: 2), window(7, visible: false)
        ]
        // A rule says Zoom gets no border
        let targets = BorderTargets.select(windows: windows, visibleSpaceIDs: [1], config: config(unfocused: true),
                                           isWithoutBorder: { $0.app == "Zoom" })
        XCTAssertEqual(targets.map(\.windowID), [1])
    }

    func testStickyWindowsGetABorderOnAllSpaces() {
        // A window on all spaces is assigned to the shown space when listed
        let targets = BorderTargets.select(windows: [window(3, focus: true, sticky: true), window(4, unfocusedApp: true)],
                                           visibleSpaceIDs: [1], config: config(unfocused: true))
        XCTAssertEqual(targets.map(\.space), [.all, .one(1)])
    }

    func testAWindowOnAllSpacesGetsABorderWhateverSpaceItReports() {
        // TilingBud's own window on all spaces reports no space of its own
        let own = window(3, space: 0, focus: true, sticky: true)
        XCTAssertEqual(BorderTargets.select(windows: [own], visibleSpaceIDs: [1], config: config(unfocused: false)).map(\.space), [.all])
    }

}

@MainActor
private final class FakeOverlay: BorderOverlay {
    var frame: CGRect?
    var orderedAbove: Int?
    var orderUsed: BorderOrder?
    var paint: BorderPaint?
    var isHidden = false
    var isClosed = false
    var showCalls = 0
    var space: BorderSpace?
    var markedEdge: LayoutDirection?
    var moveCalls = 0
    let windowNumber = 0
    func move(to origin: CGPoint) { frame?.origin = origin; moveCalls += 1 }
    func show(frame: CGRect, paint: BorderPaint, width: CGFloat, radius: CGFloat, markedEdge: LayoutDirection?) {
        self.frame = frame; self.paint = paint; self.markedEdge = markedEdge; showCalls += 1; isHidden = false
    }
    func place(on space: BorderSpace) { self.space = space }
    func order(_ order: BorderOrder, relativeTo windowID: Int) { orderedAbove = windowID; orderUsed = order }
    func hide() { isHidden = true }
    func close() { isClosed = true }
}

@MainActor
private final class FakeFactory: BorderOverlayFactory {
    var made: [FakeOverlay] = []
    func makeOverlay() -> BorderOverlay { let overlay = FakeOverlay(); made.append(overlay); return overlay }
}

@MainActor
final class BorderControllerTests: XCTestCase {

    private func space(_ id: Int, visible: Bool) -> Space {
        Space(id: id, index: id, label: "", type: .float, display: 1, hasFocus: visible, isVisible: visible)
    }

    private func snapshot(_ windows: [Window]) -> SpaceSnapshot { SpaceSnapshot(spaces: [space(1, visible: true), space(2, visible: false)], windows: windows) }

    private func make(live: [Int: LiveWindowInfo] = [:], unfocused: Bool = false) -> (BorderController, FakeFactory, () -> [Int: LiveWindowInfo]) {
        let factory = FakeFactory()
        let liveState = live
        let controller = BorderController(factory: factory, liveInfo: { liveState[$0] }, primaryDisplayHeight: { 1000 }, windowProperties: { _ in nil })
        var config = BorderConfig(); config.enabled = true
        if unfocused { config.unfocusedColor = .solid(HexColor(red: 0.5, green: 0.5, blue: 0.5)) }
        controller.configOfSpace = { _ in config }
        return (controller, factory, { liveState })
    }

    func testBorderIsCreatedOrderedAboveItsWindowAndPositioned() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertEqual(factory.made[0].orderedAbove, 7)
        XCTAssertEqual(factory.made[0].frame, CGRect(x: 96, y: 676, width: 408, height: 308))
    }

    func testThePreselectedSideIsMarkedOnTheBorder() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(7, focus: true)]))
        XCTAssertNil(factory.made[0].markedEdge)
        controller.preselections = [7: .south]
        controller.update(with: snapshot([window(7, focus: true)]))
        XCTAssertEqual(factory.made[0].markedEdge, .south, "drawn again with the mark")
        controller.preselections = [:]
        controller.update(with: snapshot([window(7, focus: true)]))
        XCTAssertNil(factory.made[0].markedEdge, "gone when the mark is")
    }

    func testAZoomedWindowHasATwiceAsWideBorder() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))
        let normal = factory.made[0].frame
        controller.zoomedWindows = [7]
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))
        XCTAssertGreaterThan(factory.made[0].frame?.width ?? 0, normal?.width ?? 0, "the wider border reaches further out")
    }

    func testTheMarkLineRunsInsideTheStrokeBetweenTheCorners() {
        let stroke = CGRect(x: 2, y: 2, width: 100, height: 60)
        XCTAssertEqual(BorderGeometry.markLine(for: .north, stroke: stroke, width: 4, radius: 10),
                       [CGPoint(x: 12, y: 58), CGPoint(x: 92, y: 58)], "north is the top of the layer")
        XCTAssertEqual(BorderGeometry.markLine(for: .west, stroke: stroke, width: 4, radius: 10),
                       [CGPoint(x: 6, y: 12), CGPoint(x: 6, y: 52)])
    }

    func testFocusMovingToAnotherWindowMovesTheBorder() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(1, focus: true), window(2)]))
        XCTAssertEqual(controller.overlayCount, 1)
        controller.update(with: snapshot([window(1), window(2, focus: true)]))
        XCTAssertEqual(controller.overlayCount, 1, "the old border is removed, a new one exists")
        XCTAssertTrue(factory.made[0].isClosed)
        XCTAssertEqual(factory.made.last?.orderedAbove, 2)
    }

    func testTilingBudsOwnWindowGetsTheFocusBorderWhileItHasFocus() {
        let (controller, factory, _) = make()
        var withSettings = snapshot([window(1), window(2)])
        withSettings.ownWindows = [window(90, app: "TilingBud", focus: true)]
        controller.update(with: withSettings)
        XCTAssertEqual(controller.overlayCount, 1)
        XCTAssertEqual(factory.made.last?.orderedAbove, 90)

        withSettings.ownWindows = [window(90, app: "TilingBud")]
        withSettings.windows = [window(1, focus: true), window(2)]
        controller.update(with: withSettings)
        XCTAssertEqual(factory.made.last?.orderedAbove, 1, "focus left the Settings window")
    }

    func testUnfocusedColorGivesEveryWindowItsOwnBorder() {
        let (controller, factory, _) = make(unfocused: true)
        controller.update(with: snapshot([window(1, focus: true), window(2), window(3)]))
        XCTAssertEqual(controller.overlayCount, 3)
        XCTAssertEqual(Set(factory.made.compactMap(\.orderedAbove)), [1, 2, 3])
    }

    func testSnapshotFramesGiveWayToTheLiveFrame() {
        // A snapshot taken while a space transition runs lists the window at its animated position
        let (controller, factory, _) = make(live: [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)])
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: -3000, y: 20)]))
        XCTAssertEqual(factory.made[0].frame, CGRect(x: 96, y: 676, width: 408, height: 308))
    }

    func testTickFollowsAWindowThatMoved() {
        let (controller, factory, _) = make(live: [7: LiveWindowInfo(frame: CGRect(x: 300, y: 50, width: 400, height: 300), isOnScreen: true)])
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))
        controller.tick()
        XCTAssertEqual(factory.made[0].frame, CGRect(x: 296, y: 646, width: 408, height: 308), "moved with the window")
    }

    func testAMoveAtTheSameSizeMovesTheBorderWithoutDrawingItAgain() {
        var live = [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)]
        let factory = FakeFactory()
        let controller = BorderController(factory: factory, liveInfo: { live[$0] }, primaryDisplayHeight: { 1000 }, windowProperties: { _ in nil })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))

        live[7] = LiveWindowInfo(frame: CGRect(x: 300, y: 50, width: 400, height: 300), isOnScreen: true)
        controller.windowChanged(7)
        XCTAssertEqual(factory.made[0].showCalls, 1, "moved, not drawn again")
        XCTAssertEqual(factory.made[0].moveCalls, 1)
        XCTAssertEqual(factory.made[0].frame, CGRect(x: 296, y: 646, width: 408, height: 308))

        live[7] = LiveWindowInfo(frame: CGRect(x: 300, y: 50, width: 500, height: 300), isOnScreen: true)
        controller.windowChanged(7)
        XCTAssertEqual(factory.made[0].showCalls, 2, "a new size is drawn again")
    }

    func testFollowerMovesTheBorderOfAMovedWindowAtTheSameSizeOnly() {
        var windowFrame = CGRect(x: 300, y: 50, width: 400, height: 300)
        var moves: [(Int, CGPoint)] = []
        let follower = BorderFollower(bounds: { $0 == 7 ? windowFrame : nil }, move: { moves.append(($0, $1)); return true })
        follower.follow(7, border: 42, width: 4, windowSize: CGSize(width: 400, height: 300))

        XCTAssertTrue(follower.windowMoved(7))
        XCTAssertEqual(moves.first?.0, 42)
        XCTAssertEqual(moves.first?.1, CGPoint(x: 296, y: 46), "the border's top left, one width outside the window")
        XCTAssertFalse(follower.windowMoved(8), "no border")

        windowFrame.size.width = 500
        XCTAssertFalse(follower.windowMoved(7), "resized: left to the main thread")
        follower.stopFollowing(7)
        windowFrame.size.width = 400
        XCTAssertFalse(follower.windowMoved(7))
        XCTAssertEqual(moves.count, 1)
    }

    func testUnchangedWindowIsNotRedrawnOnEveryTick() {
        let (controller, factory, _) = make(live: [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)])
        controller.update(with: snapshot([window(7, focus: true, w: 400, h: 300, x: 100, y: 20)]))
        for _ in 0..<10 { controller.tick() }
        XCTAssertEqual(factory.made[0].showCalls, 1)
    }

    func testBorderIsHiddenWhileItsWindowIsNotOnScreenAndComesBack() {
        var live = [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)]
        let factory = FakeFactory()
        let controller = BorderController(factory: factory, liveInfo: { live[$0] }, primaryDisplayHeight: { 1000 }, windowProperties: { _ in nil })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20)]))
        controller.tick()
        XCTAssertFalse(factory.made[0].isHidden)

        live[7] = LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: false)
        controller.tick()
        XCTAssertTrue(factory.made[0].isHidden, "hidden, minimized or its app hidden")

        live[7] = LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)
        controller.tick()
        XCTAssertFalse(factory.made[0].isHidden)
    }

    func testBorderDrawnAheadStaysOnItsSpaceUntilItsWindowAppears() {
        // A switch to space 2 is shown before macOS shows the space: the window there is not on screen yet
        var live = [8: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: false)]
        let factory = FakeFactory()
        let controller = BorderController(factory: factory, liveInfo: { live[$0] }, primaryDisplayHeight: { 1000 }, windowProperties: { _ in nil })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        let switching = SpaceSnapshot(spaces: [space(1, visible: false), space(2, visible: true)],
                                      windows: [window(8, space: 2, focus: true, x: 100, y: 20)])
        controller.update(with: switching)
        controller.tick()
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertFalse(factory.made[0].isHidden, "not hidden before its window was on screen")
        XCTAssertEqual(factory.made[0].space, .one(2), "on the space about to be shown")

        live[8] = LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)
        controller.tick()
        XCTAssertEqual(factory.made[0].showCalls, 1, "the same border, not drawn again")
    }

    func testBordersAreHiddenWhileSuspendedAndComeBackAtTheirWindows() {
        let (controller, factory, _) = make(live: [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)])
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20)]))
        controller.isSuspended = true
        XCTAssertTrue(factory.made[0].isHidden)
        controller.tick()
        controller.windowChanged(7)
        XCTAssertTrue(factory.made[0].isHidden, "neither the timer nor a window event shows a suspended border")

        controller.isSuspended = false
        XCTAssertFalse(factory.made[0].isHidden)
        XCTAssertEqual(factory.made[0].orderedAbove, 7)
    }

    func testMissionControlIsOpenWhileOneOfItsWindowsCoversADisplay() {
        let display = CGRect(x: 0, y: 0, width: 3008, height: 1692)
        func window(_ owner: String, layer: Int, _ frame: CGRect) -> [String: Any] {
            [kCGWindowOwnerName as String: owner, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
        }
        let closed = [window("WindowManager", layer: -2147483624, display), window("WindowManager", layer: 14, CGRect(x: 0, y: 0, width: 3008, height: 96)),
                      window("Safari", layer: 19, display)]
        XCTAssertFalse(MissionControlState.isOpen(windows: closed, displayFrames: [display]))
        XCTAssertTrue(MissionControlState.isOpen(windows: closed + [window("WindowManager", layer: 19, display)], displayFrames: [display]))
        XCTAssertFalse(MissionControlState.isOpen(windows: [window("Dock", layer: 20, display)], displayFrames: [display]),
                       "an automatically hidden Dock covers the display at layer 20 while it is shown")
        XCTAssertFalse(MissionControlState.isOpen(windows: [window("Dock", layer: 20, CGRect(x: 0, y: 1600, width: 800, height: 92))], displayFrames: [display]),
                       "the Dock itself is no Mission Control")
    }

    func testRadiusComesFromTheWindowServerAndTheConfigurationOverridesIt() {
        var asked: [Int] = []
        let controller = BorderController(
            factory: FakeFactory(), liveInfo: { _ in nil }, primaryDisplayHeight: { 1000 },
            windowProperties: { id in
                asked.append(id)
                return id == 3 ? nil : WindowServerProperties(cornerRadius: id == 1 ? 26 : 20, isDocumentWindow: true)
            })
        func target(_ id: Int) -> BorderTarget { BorderTarget(windowID: id, pid: 9, space: .one(1), focused: true, frame: .zero) }
        XCTAssertEqual(controller.radius(of: target(1)), 26)
        XCTAssertEqual(controller.radius(of: target(2)), 20)
        XCTAssertEqual(controller.radius(of: target(1)), 26)
        XCTAssertEqual(asked, [1, 2], "asked once per window")
        XCTAssertEqual(controller.radius(of: target(3)), BorderController.fallbackRadius, "nothing reported")

        var config = BorderConfig(); config.radius = 10
        controller.configOfSpace = { _ in config }
        XCTAssertEqual(controller.radius(of: target(1)), 10)
    }

    func testOwnFloatingWindowGetsABorderAlthoughTheWindowServerCallsItNoDocumentWindow() {
        // Measured on 27.0.1: the Settings window at the floating level (rule "always_on_top") has the floating and
        // ignores-cycle tags and no document tag
        let factory = FakeFactory()
        let controller = BorderController(
            factory: factory, liveInfo: { _ in nil }, primaryDisplayHeight: { 1000 },
            windowProperties: { _ in WindowServerProperties(cornerRadius: 16, isDocumentWindow: false) })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        var withSettings = snapshot([window(1)])
        withSettings.ownWindows = [window(90, app: "TilingBud", focus: true)]
        controller.update(with: withSettings)
        XCTAssertEqual(factory.made.map(\.orderedAbove), [90])
    }

    func testBorderIsOrderedAsConfiguredAndReorderedWhenItsWindowIsRaised() {
        let (controller, factory, _) = make(live: [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)])
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20)]))
        XCTAssertEqual(factory.made[0].orderUsed, .below)
        factory.made[0].orderedAbove = nil
        controller.windowChanged(7)                  // raised: same frame, new position in the window order
        XCTAssertEqual(factory.made[0].orderedAbove, 7)
        XCTAssertEqual(factory.made[0].showCalls, 1, "not redrawn")
        factory.made[0].orderedAbove = nil
        controller.tick()                            // nothing moved: no window server call
        XCTAssertNil(factory.made[0].orderedAbove)
    }

    func testMoveEventsMoveTheBorderAtOnceAndOnlyBorderedWindowsAreWatched() {
        var watched: [[Int]] = []
        var live = [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)]
        let factory = FakeFactory()
        let controller = BorderController(factory: factory, liveInfo: { live[$0] }, primaryDisplayHeight: { 1000 },
                                          windowProperties: { _ in nil }, watchWindows: { watched.append($0); return true })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20), window(8)]))
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20), window(8)]))
        XCTAssertEqual(watched, [[7]], "asked once, for the bordered window only")

        live[7] = LiveWindowInfo(frame: CGRect(x: 300, y: 50, width: 400, height: 300), isOnScreen: true)
        controller.windowChanged(7)
        XCTAssertEqual(factory.made[0].frame, CGRect(x: 296, y: 646, width: 408, height: 308))
        controller.windowChanged(8)                  // not bordered: nothing happens
        XCTAssertEqual(factory.made.count, 1)
    }

    func testWithoutMoveEventsTheTimerSlowsDownAtRestAndSpeedsUpOnAMove() {
        var live = [7: LiveWindowInfo(frame: CGRect(x: 100, y: 20, width: 400, height: 300), isOnScreen: true)]
        let controller = BorderController(factory: FakeFactory(), liveInfo: { live[$0] }, primaryDisplayHeight: { 1000 },
                                          windowProperties: { _ in nil }, watchWindows: { _ in false })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20)]))
        XCTAssertEqual(controller.followInterval, BorderController.movingInterval)
        for _ in 0...BorderConfig.followRate { controller.tick() }
        XCTAssertEqual(controller.followInterval, BorderController.quietInterval, "a second without movement: 5 times a second")
        live[7] = LiveWindowInfo(frame: CGRect(x: 300, y: 20, width: 400, height: 300), isOnScreen: true)
        controller.tick()
        XCTAssertEqual(controller.followInterval, BorderController.movingInterval, "a move: the follow rate again")
    }

    func testNoTimerWhileTheMacIsAwayAndHalfTheRateInLowPowerMode() {
        let controller = BorderController(factory: FakeFactory(), liveInfo: { _ in nil }, primaryDisplayHeight: { 1000 },
                                          windowProperties: { _ in nil }, watchWindows: { _ in false })
        var config = BorderConfig(); config.enabled = true
        controller.configOfSpace = { _ in config }
        controller.update(with: snapshot([window(7, focus: true, x: 100, y: 20)]))
        controller.isLowPower = true
        XCTAssertEqual(controller.followInterval ?? 0, BorderController.movingInterval * 2, accuracy: 0.0001)
        controller.isPaused = true
        XCTAssertNil(controller.followInterval, "displays asleep or the session locked: no timer")
        controller.isPaused = false
        XCTAssertNotNil(controller.followInterval)
    }

    func testAWindowMovedToAnotherSpaceTakesItsBorderAlong() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(1, focus: true)]))
        XCTAssertEqual(factory.made[0].space, .one(1))
        let moved = SpaceSnapshot(spaces: [space(1, visible: false), space(2, visible: true)], windows: [window(1, space: 2, focus: true)])
        controller.update(with: moved)
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertEqual(factory.made[0].space, .one(2))
    }

    func testRealOverlayBelongsToOneSpaceUnlessItsWindowIsOnAll() {
        let overlay = WindowBorderOverlay(api: SkyLightAPI(lookup: { _ in nil }))
        defer { overlay.close() }
        overlay.place(on: .one(1))
        XCTAssertFalse(overlay.collectionBehavior.contains(.canJoinAllSpaces), "slides with its space during a switch")
        XCTAssertTrue(overlay.collectionBehavior.contains(.stationary),
                      "stays on its space when TilingBud is activated; a transient border floated to the new space")
        overlay.place(on: .all)
        XCTAssertTrue(overlay.collectionBehavior.contains(.canJoinAllSpaces))
    }

    func testRealOverlayNeverAnimates() {
        let overlay = WindowBorderOverlay(api: SkyLightAPI(lookup: { _ in nil }))
        defer { overlay.close() }
        XCTAssertEqual(overlay.animationBehavior, .none)
    }

    func testBordersOfWindowsThatAreGoneOrOnOtherSpacesAreRemoved() {
        let (controller, factory, _) = make(unfocused: true)
        controller.update(with: snapshot([window(1, focus: true), window(2)]))
        controller.update(with: snapshot([window(1, focus: true)]))
        XCTAssertEqual(controller.overlayCount, 1)
        XCTAssertTrue(factory.made.contains { $0.isClosed })
        controller.update(with: snapshot([window(1, space: 2, focus: true)]))   // now on a space that is not shown
        XCTAssertEqual(controller.overlayCount, 0)
    }

    func testDisablingRemovesAllBorders() {
        let (controller, factory, _) = make(unfocused: true)
        controller.update(with: snapshot([window(1, focus: true), window(2)]))
        var off = controller.configOfSpace(1); off.enabled = false
        controller.configOfSpace = { _ in off }
        controller.update(with: snapshot([window(1, focus: true), window(2)]))
        XCTAssertEqual(controller.overlayCount, 0)
        XCTAssertTrue(factory.made.allSatisfy(\.isClosed))
    }

    func testChangingTheColorRedrawsTheBorder() {
        let (controller, factory, _) = make()
        controller.update(with: snapshot([window(1, focus: true)]))
        var changed = controller.configOfSpace(1); changed.focusedColor = .solid(HexColor(red: 1, green: 0, blue: 0))
        controller.configOfSpace = { _ in changed }
        controller.update(with: snapshot([window(1, focus: true)]))
        XCTAssertEqual(factory.made[0].showCalls, 2)
        XCTAssertEqual(factory.made[0].paint, changed.focusedColor)
    }

    func testRealOverlayWindowIsClickThroughAndStaysOutOfTheWindowSwitcher() {
        let overlay = WindowBorderOverlay(api: SkyLightAPI(lookup: { _ in nil }))
        defer { overlay.close() }
        XCTAssertTrue(overlay.ignoresMouseEvents)
        XCTAssertFalse(overlay.canBecomeKey)
        XCTAssertTrue(overlay.collectionBehavior.contains(.ignoresCycle))
        XCTAssertFalse(overlay.hasShadow)
    }
}

final class WindowServerPropertiesTests: XCTestCase {

    func testDocumentWindowsFromTheTagsReadOn26() {
        // Tags and attributes as the window server reported them on macOS 26.6.2 (25G83)
        XCTAssertTrue(WindowServerProperties.isDocumentWindow(tags: 0x100482801, attributes: 0x3, parentID: 0), "System Settings")
        XCTAssertTrue(WindowServerProperties.isDocumentWindow(tags: 0x300000100082409, attributes: 0x3, parentID: 0), "Chrome")
        XCTAssertFalse(WindowServerProperties.isDocumentWindow(tags: 0x2021000c2202, attributes: 0x3, parentID: 0), "a TilingBud border")
    }

    func testAttachedParentedAndCycleIgnoringWindowsAreHelpers() {
        let document: UInt64 = WindowServerProperties.documentTag | WindowServerProperties.visibleTag
        XCTAssertTrue(WindowServerProperties.isDocumentWindow(tags: document, attributes: 0, parentID: 0))
        XCTAssertFalse(WindowServerProperties.isDocumentWindow(tags: document, attributes: 0, parentID: 42), "has a parent")
        XCTAssertFalse(WindowServerProperties.isDocumentWindow(tags: document | WindowServerProperties.attachedTag, attributes: 0, parentID: 0), "sheet")
        XCTAssertFalse(WindowServerProperties.isDocumentWindow(tags: document | WindowServerProperties.ignoresCycleTag, attributes: 0, parentID: 0), "panel")
        XCTAssertFalse(WindowServerProperties.isDocumentWindow(tags: WindowServerProperties.documentTag, attributes: 0, parentID: 0), "not visible")
        let modal = WindowServerProperties.floatingTag | WindowServerProperties.modalTag | WindowServerProperties.visibleTag
        XCTAssertTrue(WindowServerProperties.isDocumentWindow(tags: modal, attributes: 0, parentID: 0), "floating modal dialog")
    }

    /// Claude's main window on level -1 and a VS Code window, as read on 27.0.1 (26A434) on 2026-11-19: Claude's leaves
    /// the window out of cycling too (bit 18), which a window below the normal level may
    func testAWindowBelowTheNormalLevelMayBeLeftOutOfCycling() {
        let bits: (Set<Int>) -> UInt64 = { $0.reduce(0) { $0 | (1 << UInt64($1)) } }
        let claude = bits([0, 10, 13, 18, 19, 32, 56, 57])
        let code = bits([0, 10, 13, 19, 32, 56, 57])
        XCTAssertTrue(WindowServerProperties.isTopLevel(tags: code, parentID: 0))
        XCTAssertFalse(WindowServerProperties.isTopLevel(tags: claude, parentID: 0), "left out of cycling on level 0")
        XCTAssertTrue(WindowServerProperties.isTopLevel(tags: claude, parentID: 0, ignoringCycle: true))
        XCTAssertFalse(WindowServerProperties.isTopLevel(tags: claude, parentID: 42, ignoringCycle: true), "still not with a parent")
        XCTAssertTrue(WindowServerProperties.isAttached(tags: code, parentID: 42), "a window with a parent")
        XCTAssertTrue(WindowServerProperties.isAttached(tags: WindowServerProperties.attachedTag, parentID: 0), "a sheet")
        XCTAssertFalse(WindowServerProperties.isAttached(tags: claude, parentID: 0))
    }

    func testMissingFunctionsGiveNoProperties() {
        XCTAssertNil(WindowServerProperties.read(windowID: 1, api: SkyLightAPI(lookup: { _ in nil })))
    }
}

@MainActor
final class MissionControlMonitorTests: XCTestCase {

    func testReportsOpeningAndClosingOnceEach() {
        var open = false
        var reported: [Bool] = []
        let monitor = MissionControlMonitor(isOpenNow: { open }, onChange: { reported.append($0) })
        monitor.check()
        open = true
        monitor.check()
        monitor.check()
        open = false
        monitor.check()
        XCTAssertEqual(reported, [true, false])
    }

    func testAChangeEventChecksNowAndOnceAfterTheLastOfABurst() {
        var checks = 0
        var pending: [() -> Void] = []
        let monitor = MissionControlMonitor(isOpenNow: { checks += 1; return false },
                                            schedule: { _, work in pending.append(work) }, onChange: { _ in })
        monitor.start()
        checks = 0
        monitor.changeEvent()
        monitor.changeEvent()
        XCTAssertEqual(checks, 2, "each event checks at once")
        pending.forEach { $0() }
        XCTAssertEqual(checks, 3, "only the check after the last event runs")
    }

    func testNoTimerRunsWhileClosedAndNoCheckWhileStopped() {
        var open = false
        var checks = 0
        let monitor = MissionControlMonitor(isOpenNow: { checks += 1; return open },
                                            schedule: { _, work in work() }, onChange: { _ in })
        monitor.start()
        XCTAssertFalse(monitor.checksWhileOpen)
        open = true
        monitor.changeEvent()
        XCTAssertTrue(monitor.checksWhileOpen, "asked five times a second while open")
        open = false
        monitor.check()
        XCTAssertFalse(monitor.checksWhileOpen)
        monitor.stop()
        checks = 0
        monitor.changeEvent()
        XCTAssertEqual(checks, 0)
    }
}
