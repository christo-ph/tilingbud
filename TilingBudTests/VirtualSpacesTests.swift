// SPDX-License-Identifier: GPL-3.0-or-later
//
//  VirtualSpacesTests.swift
//  TilingBudTests
//
//  Workspaces of TilingBud's own: what the listing shows, switching, moving windows, removing workspaces and finding
//  the windows again after a crash, with a fake backend that records the frames it is asked to set.
//

import XCTest
@testable import TilingBud

private let mainScreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
private let sideScreen = CGRect(x: 1000, y: 0, width: 1000, height: 800)

private func edges(_ display: String) -> DisplayEdges? {
    switch display {
    case "MAIN": return DisplayEdges(screen: mainScreen, neighbours: [.right])
    case "SIDE": return DisplayEdges(screen: sideScreen, neighbours: [.left])
    default: return nil
    }
}

private func window(_ id: Int, space: Int, x: Double = 100, app: String = "Notes", pid: Int? = nil) -> Window {
    Window(id: id, pid: pid ?? id * 10, app: app, title: "Window \(id)", space: space,
           frame: Window.WindowFrame(x: x, y: 100, w: 400, h: 300), hasFocus: false, state: .shown, isSticky: false)
}

private func desktop(_ id: Int, display: Int, identifier: String, shown: Bool, focused: Bool = false) -> ListedSpace {
    ListedSpace(space: Space(id: id, index: id, label: "", type: .bsp, display: display, hasFocus: focused, isVisible: shown),
                displayIdentifier: identifier, displayLocalIndex: 1)
}

/// The backend: the window server's listing, the frames asked for applied at once
@MainActor
private final class FakeHost: SpaceHost {
    var listed: [ListedSpace]
    var windows: [Window]
    private(set) var placed: [[Int: CGRect]] = []
    weak var spaces: VirtualSpaces?
    private(set) var presented: (listed: [ListedSpace], windows: [Window]) = ([], [])

    init(listed: [ListedSpace], windows: [Window]) {
        self.listed = listed
        self.windows = windows
    }

    @discardableResult
    func read() -> (listed: [ListedSpace], windows: [Window]) {
        presented = spaces?.present(listed, windows: windows) ?? ([], [])
        return presented
    }

    func currentSnapshot() async -> (spaces: [Space], windows: [Window]) {
        read()
        return (presented.listed.map(\.space), presented.windows)
    }

    private(set) var snapshotChanges = 0
    func snapshotChanged() { snapshotChanges += 1 }

    func place(_ frames: [Int: CGRect]) async {
        placed.append(frames)
        windows = windows.map { window in
            guard let frame = frames[window.id] else { return window }
            return Window(id: window.id, pid: window.pid, app: window.app, title: window.title, space: window.space,
                          frame: Window.WindowFrame(x: frame.minX, y: frame.minY, w: frame.width, h: frame.height),
                          hasFocus: window.hasFocus, state: window.state, isSticky: window.isSticky)
        }
    }

    func repeatFocusUntilItHolds(_ window: Window, generation: Int) async throws {}

    func frame(of id: Int) -> CGRect? { windows.first { $0.id == id }?.cgFrame }
    func presentedWindow(_ id: Int) -> Window? { presented.windows.first { $0.id == id } }
}

private final class Focuser: WindowFocusing {
    private(set) var focused: [Int] = []
    private(set) var raisedWithinTheirApp: [Int] = []
    func focus(_ request: FocusRequest) throws { focused.append(request.windowID) }
    func raiseWithinItsApp(windowID: Int, pid: Int) { raisedWithinTheirApp.append(windowID) }
}

@MainActor
final class VirtualSpacesTests: XCTestCase {

    private var host: FakeHost!
    private var focuser: Focuser!
    private var spaces: VirtualSpaces!
    private var focusHistory: SpaceFocusHistory!

    /// The main display shows desktop 1 with windows 10 and 12 (desktop 2 is in the background with window 30), the side
    /// display shows desktop 5 with window 11
    private func make(memory: WorkspaceMemory? = nil) {
        host = FakeHost(
            listed: [desktop(1, display: 1, identifier: "MAIN", shown: true, focused: true),
                     desktop(2, display: 1, identifier: "MAIN", shown: false),
                     desktop(5, display: 2, identifier: "SIDE", shown: true)],
            windows: [window(10, space: 1), window(12, space: 1, x: 500), window(30, space: 2), window(11, space: 5, x: 1100)])
        focuser = Focuser()
        let granted = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { false }, probeAccessibility: { .working },
            promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        focusHistory = SpaceFocusHistory()
        spaces = VirtualSpaces(focuser: focuser, focusHistory: focusHistory, permissions: granted, memory: memory ?? WorkspaceMemory(file: nil),
                               displayEdges: edges, desktopWindow: { $0 == "MAIN" ? (id: 99, pid: 990) : nil },
                               pressTarget: { [unowned self] _ in self.press },
                               windowsFrontToBack: { [unowned self] in self.frontToBack ?? self.host.windows.map(\.id) })
        spaces.host = host
        host.spaces = spaces
    }

    /// What the left mouse button went down on a moment ago
    private var press: PressTarget?
    /// The windows on screen front to back, when not in the listing's order
    private var frontToBack: [Int]?

    /// Lets the frame matching that a listing started run
    private func letTheListingMatchFrames() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private let first = WorkspaceStore.spaceID(of: 1)
    private let side = WorkspaceStore.spaceID(of: 2)

    func testEachDisplayGetsAWorkspaceWithTheWindowsOfItsShownDesktop() {
        make()
        let read = host.read()
        XCTAssertEqual(read.listed.map(\.space.id), [first, side])
        XCTAssertEqual(read.listed.map(\.displayIdentifier), ["MAIN", "SIDE"])
        XCTAssertEqual(read.listed.map(\.space.hasFocus), [true, false])
        XCTAssertEqual(read.windows.map(\.id), [10, 12, 11], "window 30 is on another Mission Control space and left alone")
        XCTAssertEqual(spaces.unusedDesktops, ["MAIN": 1], "the main display's second desktop is not used")
        XCTAssertEqual(read.windows.map(\.space), [first, first, side])
        XCTAssertTrue(host.placed.isEmpty, "no window moved")
        XCTAssertEqual(spaces.capabilities[.spaceSwitching]?.code, .spacesVirtual)
    }

    func testTheMissionControlDesktopsBecomeWorkspacesWithTheirSettings() {
        make()
        host.listed = [ListedSpace(space: Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true, stableID: "DEV"),
                                   displayIdentifier: "MAIN", displayLocalIndex: 1),
                       ListedSpace(space: Space(id: 2, index: 2, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false, stableID: "MAIL"),
                                   displayIdentifier: "MAIN", displayLocalIndex: 2),
                       desktop(5, display: 2, identifier: "SIDE", shown: true)]
        let read = host.read()
        XCTAssertEqual(read.listed.map(\.space.stableID), ["DEV", "MAIL", "workspace:3"],
                       "the desktops' `[[space]]` entries apply to the workspaces that took them over")
        XCTAssertEqual(read.listed.first?.space.isVisible, true, "the desktop shown is the workspace shown")

        spaces.lendIdentity("AWAY-FIRST", toSpace: "MAIL")   // the second desktop stands in for an unplugged display's space
        XCTAssertEqual(host.read().listed.map(\.space.stableID), ["DEV", "AWAY-FIRST", "workspace:3"], "the lent identity counts")
    }

    /// Waking up, macOS showed the monitor's desktop for a few seconds on a stand-in display, and a workspace was added
    /// for it
    func testTheDisplayShownWhileTheMonitorWakesAddsNoWorkspace() async {
        make()
        let before = host.read().listed.map(\.space.id)
        let all = host.listed

        host.listed = [ListedSpace(space: Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true),
                                   displayIdentifier: "WAKING", displayLocalIndex: 1)]
        XCTAssertEqual(host.read().listed.map(\.space.id), before, "the workspaces stay as they were")
        await letTheListingMatchFrames()
        XCTAssertTrue(host.placed.isEmpty, "no window moves")

        host.listed = all
        XCTAssertEqual(host.read().listed.map(\.space.id), before, "and no workspace was added")
        await letTheListingMatchFrames()
        XCTAssertTrue(host.placed.isEmpty)
    }

    func testTheWindowOfADesktopRemovedInMissionControlWaitsParkedInTheWorkspaceOfItsDesktop() async throws {
        make()
        func named(_ desktop: ListedSpace, _ identity: String) -> ListedSpace {
            var space = desktop.space
            space.stableID = identity
            return ListedSpace(space: space, displayIdentifier: desktop.displayIdentifier, displayLocalIndex: desktop.displayLocalIndex)
        }
        host.listed = [named(host.listed[0], "DEV"), named(host.listed[1], "MAIL"), host.listed[2]]
        host.read()
        XCTAssertEqual(spaces.unusedDesktops, ["MAIN": 1])

        // The user removes the second desktop in Mission Control; macOS puts its window on the first
        spaces.missionControlIsOpen = true
        host.listed.remove(at: 1)
        host.windows = host.windows.map { $0.space == 2 ? $0.withSpace(1) : $0 }
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.placed.isEmpty, "nothing is parked while Mission Control is open")

        spaces.missionControlIsOpen = false
        await letTheListingMatchFrames()
        XCTAssertEqual(host.read().windows.first { $0.id == 30 }?.space, WorkspaceStore.spaceID(of: 2), "window 30 is in the workspace of its desktop")
        XCTAssertEqual(host.frame(of: 30)?.minX, -399, "parked once Mission Control closed")
        XCTAssertEqual(spaces.unusedDesktops, [:])
    }

    func testAWindowMovedToAHiddenWorkspaceIsParkedAndComesBackWhenItIsShown() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)

        let parked = WorkspaceParking.parkedFrame(size: CGSize(width: 400, height: 300), edges: edges("MAIN")!)
        XCTAssertEqual(parked, CGRect(x: -399, y: 768, width: 400, height: 300), "lower left: the right side has a neighbour")
        XCTAssertEqual(host.frame(of: 10), parked)
        host.read()
        XCTAssertEqual(host.presentedWindow(10)?.space, third)
        XCTAssertEqual(host.presentedWindow(10)?.state, .otherSpace)

        let index = try XCTUnwrap(host.presented.listed.first { $0.space.id == third }?.space.index)
        try await spaces.switchToSpace(index: index)
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300), "back where it was")
        XCTAssertEqual(host.frame(of: 12), parked, "the workspace shown before is parked")
        XCTAssertEqual(host.frame(of: 11), CGRect(x: 1100, y: 100, width: 400, height: 300), "the other display keeps its workspace")
        host.read()
        XCTAssertEqual(host.presented.listed.filter(\.space.isVisible).map(\.space.id), [third, side])
    }

    private func index(of spaceID: Int) -> Int {
        host.read().listed.first { $0.space.id == spaceID }?.space.index ?? 0
    }

    func testShowingBringsItsWindowsBackBeforeParkingAndFocusesItsLastActiveWindow() async throws {
        make()
        focusHistory.record(host.read().windows.map { $0.id == 12 ? $0.withFocus(true) : $0 })
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        try await spaces.switchToSpace(index: index(of: third))
        XCTAssertEqual(focuser.focused.last, 10, "its front window: none was active there yet")

        let before = host.placed.count
        try await spaces.switchToSpace(index: index(of: first))
        XCTAssertEqual(host.placed[before...].map { $0.keys.sorted() }, [[12], [10]], "the window that comes back first, then the one that goes")
        XCTAssertEqual(focuser.focused.last, 12, "the window last active there")
    }

    /// A link clicked in another app opened in a Safari window parked in another workspace: the window last in front of
    /// its app stays its front window when a switch parks it
    func testASwitchPutsEachAppsWindowInTheShownWorkspaceInFrontOfItsParkedOnes() async throws {
        make()
        host.windows = host.windows.map { $0.id == 10 ? window(10, space: 1, pid: 100) : $0 } + [window(14, space: 1, x: 700, pid: 100)]
        focusHistory.record(host.read().windows.map { $0.id == 12 ? $0.withFocus(true) : $0 })
        let other = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [14], toSpace: other, follow: false)
        try await spaces.switchToSpace(index: index(of: other))
        XCTAssertEqual(focuser.raisedWithinTheirApp, [14], "window 10, in front of its app, was parked")

        // Window 14 is in front of its app now, then it is parked; the listing keeps its order
        frontToBack = [14, 10, 12, 30, 11]
        try await spaces.switchToSpace(index: index(of: first))
        XCTAssertEqual(focuser.focused.last, 12, "the window last active there")
        XCTAssertEqual(focuser.raisedWithinTheirApp, [14, 10], "the app's window here comes in front of the one parked")
        XCTAssertFalse(focuser.raisedWithinTheirApp.contains(12), "an app with no window parked keeps its order")
    }

    func testAnEmptyWorkspaceGivesTheDisplaysDesktopTheFocus() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        try await spaces.switchToSpace(index: index(of: third))
        XCTAssertEqual(focuser.focused, [99])
        XCTAssertEqual(host.frame(of: 10)?.minX, -399)
        XCTAssertEqual(host.frame(of: 12)?.minX, -399)
    }

    func testFocusingAParkedWindowShowsItsWorkspace() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        let parked = try XCTUnwrap(host.read().windows.first { $0.id == 10 })
        try await spaces.focusOnOtherSpace(parked, origin: nil, generation: 1)
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300))
        XCTAssertEqual(focuser.focused.last, 10)
        XCTAssertEqual(host.read().listed.filter(\.space.isVisible).map(\.space.id), [third, side])
    }

    func testQuittingPutsEveryWindowBackAndTheNextStartParksThemAgain() async throws {
        let memory = WorkspaceMemory(file: nil)
        make(memory: memory)
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        XCTAssertTrue(spaces.hasParkedWindows)
        await spaces.putWindowsBack()
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300))
        XCTAssertFalse(spaces.hasParkedWindows)

        let windowsAtQuit = host.windows
        make(memory: memory)
        host.windows = windowsAtQuit
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.frame(of: 10)?.minX, -399, "its workspace is not shown")
        XCTAssertEqual(host.presentedWindow(10)?.space, third)
    }

    func testAWorkspaceMovedToAnotherDisplayTakesItsParkedWindowsThere() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        try await spaces.moveSpace(id: third, toDisplay: "SIDE")
        XCTAssertEqual(host.frame(of: 10)?.minX, 1999, "parked at the side display's free right side")
        XCTAssertEqual(host.read().listed.filter { $0.displayIdentifier == "SIDE" }.map(\.space.id), [side, third])
        try await spaces.switchToSpace(index: index(of: third))
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 1300, y: 250, width: 400, height: 300), "shown there, centred")
    }

    private func focus(_ id: Int) {
        host.windows = host.windows.map { $0.withFocus($0.id == id) }
    }

    func testAParkedWindowThatGetsTheFocusFromOutsideShowsItsWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        focus(10)   // Command-Tab to its app
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300))
        XCTAssertEqual(host.frame(of: 12)?.minX, -399)
        XCTAssertEqual(host.read().listed.filter(\.space.isVisible).map(\.space.id), [third, side])
    }

    func testAFocusFromOutsideRightAfterASwitchIsSeenOnceItCanNoLongerBeTheOldFocus() async throws {
        make()
        spaces.placementEcho = .milliseconds(100)
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        try await spaces.switchToSpace(index: index(of: third))
        focus(12)   // Command-Tab to window 12, parked just now
        host.read()
        XCTAssertEqual(host.presented.listed.filter(\.space.isVisible).map(\.space.id), [third, side], "not yet")
        try await Task.sleep(for: .milliseconds(300))
        await letTheListingMatchFrames()
        XCTAssertEqual(host.read().listed.filter(\.space.isVisible).map(\.space.id), [first, side])
        XCTAssertEqual(host.frame(of: 12), CGRect(x: 500, y: 100, width: 400, height: 300))
    }

    /// Switching to an empty workspace went back to the one before after a second, until it was switched to several
    /// times: no desktop took the focus, and the parked window that kept it counted as focused from outside
    func testAParkedWindowThatKeepsTheFocusForAnEmptyWorkspaceDoesNotBringItsWorkspaceBack() async throws {
        make()
        spaces.placementEcho = .milliseconds(50)
        host.read()
        let other = try await spaces.createSpace(onDisplay: 2)   // the side display has no desktop to focus
        focus(11)
        try await spaces.switchToSpace(index: index(of: other))
        host.read()
        try await Task.sleep(for: .milliseconds(200))
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == other && $0.space.isVisible }, "the empty workspace stays shown")

        focus(10)     // the focus moves on
        host.read()
        focus(11)     // and comes back to the parked window: from outside now
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == side && $0.space.isVisible }, "its workspace comes back")
    }

    /// Switching to an empty workspace marked it, then the workspace left, then it again: the switch shown in advance
    /// ended before the desktop had the focus, and a read in between still found the focus in the workspace left
    func testASwitchShownInAdvanceEndsOnceTheFocusIsGiven() async throws {
        make()
        host.read()
        let empty = try await spaces.createSpace(onDisplay: 1)
        var focusedWhenEnded: [Int]?
        spaces.onSpaceSwitchEnded = { [focuser] in focusedWhenEnded = focuser?.focused }
        try await spaces.switchToSpace(index: index(of: empty))
        XCTAssertEqual(focusedWhenEnded?.last, 99, "the desktop had the focus when the switch shown ended")
    }

    /// Switching between two empty workspaces showed the one left again for a moment: nothing moved, and the read after
    /// the switch got the snapshot from before it
    func testASwitchBetweenEmptyWorkspacesMarksTheSnapshotStaleBeforeItEnds() async throws {
        make()
        host.read()
        let first = try await spaces.createSpace(onDisplay: 1)
        let second = try await spaces.createSpace(onDisplay: 1)
        try await spaces.switchToSpace(index: index(of: first))
        var changesWhenEnded: Int?
        spaces.onSpaceSwitchEnded = { [host] in changesWhenEnded = host?.snapshotChanges }
        let changesBefore = host.snapshotChanges
        try await spaces.switchToSpace(index: index(of: second))
        XCTAssertGreaterThan(changesWhenEnded ?? 0, changesBefore + 1, "the listing is read anew after the switch, not only before it")
    }

    /// Switching to an empty workspace brought the workspace with Finder's windows up: the switch focused the desktop,
    /// and Finder put its last window in front, which was parked
    func testAnAppTheSwitchFocusedPuttingAParkedWindowInFrontKeepsTheShownWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        host.windows.append(Window(id: 98, pid: 990, app: "Finder", title: "Downloads", space: 1,
                                   frame: Window.WindowFrame(x: 300, y: 100, w: 400, h: 300), hasFocus: false, state: .shown, isSticky: false))
        host.read()
        let empty = try await spaces.createSpace(onDisplay: 1)
        try await spaces.switchToSpace(index: index(of: empty))
        XCTAssertEqual(focuser.focused.last, 99, "the desktop, Finder's")
        focus(98)     // Finder puts its window in front
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == empty && $0.space.isVisible }, "the empty workspace stays shown")
        XCTAssertEqual(host.frame(of: 98)?.minX, -399, "Finder's window stays parked")
    }

    /// Pulling a window out of its parked strip brought its workspace up: the press focused it, which counted as a focus
    /// from outside. Grabbed at its strip it joins the shown workspace.
    func testAParkedWindowGrabbedAtItsStripJoinsTheShownWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [12], toSpace: other, follow: false)
        host.read()
        await letTheListingMatchFrames()

        press = .window(12)    // its strip
        focus(12)     // which the press focuses
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == first && $0.space.isVisible }, "the shown workspace stays")
        XCTAssertEqual(host.read().windows.first { $0.id == 12 }?.space, first, "the window is in the shown workspace")
        XCTAssertGreaterThanOrEqual(host.frame(of: 12)?.minX ?? -1, 0, "and in view")
    }

    /// A press on the desktop brought the workspace with Finder's last window up: it activated Finder, which put that
    /// window in front. Finder clicked in the Dock still brings it.
    func testAPressOnTheDesktopKeepsTheShownWorkspaceAndTheDockStillBringsFinder() async throws {
        make()
        spaces.placementEcho = .zero
        host.windows.append(Window(id: 98, pid: 990, app: "Finder", title: "Downloads", space: 1,
                                   frame: Window.WindowFrame(x: 300, y: 100, w: 400, h: 300), hasFocus: false, state: .shown, isSticky: false))
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [98], toSpace: other, follow: false)
        host.read()
        await letTheListingMatchFrames()

        press = .app(pid: 990)  // the desktop, Finder's
        focus(98)
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == first && $0.space.isVisible }, "the shown workspace stays")
        XCTAssertEqual(host.frame(of: 98)?.minX, -399, "Finder's window stays parked")

        focus(10)
        host.read()
        press = .window(500)    // the Dock
        focus(98)
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == other && $0.space.isVisible }, "its workspace comes")
    }

    /// Clicking an app in the Dock brought the workspace of its last window up, although it had a window where the user was
    func testAnAppActivatedFromOutsideWithAWindowInTheShownWorkspaceStays() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        host.windows = host.windows.map { $0.id == 12 ? Window(id: 12, pid: 100, app: "Notes", title: "Window 12", space: 1,
                                                                frame: $0.frame, hasFocus: false, state: .shown, isSticky: false) : $0 }
        _ = try await spaces.move(windowIDs: [12], toSpace: other, follow: false)
        host.read()
        await letTheListingMatchFrames()

        focus(12)     // the app's last window, parked in the other workspace
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == first && $0.space.isVisible }, "the shown workspace stays")
        XCTAssertEqual(focuser.focused.last, 10, "the app's window in the shown workspace gets the focus")
    }

    /// Closing a Safari window brought another workspace up: Safari focused its next window, which was parked there
    func testAnAppFocusingItsNextWindowAfterOneClosedKeepsTheShownWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        // Windows 10 and 12 are windows of one app; 12 waits in the other workspace
        host.windows = host.windows.map { $0.id == 12 ? Window(id: 12, pid: 100, app: "Notes", title: "Window 12", space: 1,
                                                                frame: $0.frame, hasFocus: false, state: .shown, isSticky: false) : $0 }
        _ = try await spaces.move(windowIDs: [12], toSpace: other, follow: false)
        focus(10)
        host.read()
        await letTheListingMatchFrames()

        host.windows.removeAll { $0.id == 10 }   // window 10 closes
        focus(12)                                // and its app focuses window 12
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.read().listed.contains { $0.space.id == first && $0.space.isVisible }, "the shown workspace stays")
        XCTAssertEqual(host.frame(of: 12)?.minX, -399, "window 12 stays parked")
        XCTAssertEqual(focuser.focused.last, 99, "the shown workspace's desktop gets the focus back")
    }

    func testTheFocusAParkedWindowKeepsRightAfterASwitchIsNoFocusFromOutside() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        focus(12)
        try await spaces.switchToSpace(index: index(of: third))
        host.read()   // macOS still reports window 12 in front
        focus(99)     // and a moment later the desktop the switch focused
        await letTheListingMatchFrames()
        XCTAssertEqual(host.read().listed.filter(\.space.isVisible).map(\.space.id), [third, side])
        XCTAssertEqual(host.frame(of: 12)?.minX, -399)
    }

    func testAWindowInNativeFullScreenLeavesItsWorkspaceAndComesBack() {
        make()
        host.read()
        // Window 10 goes into full screen: its own Mission Control space, shown on the main display
        host.listed = [desktop(1, display: 1, identifier: "MAIN", shown: false),
                       desktop(2, display: 1, identifier: "MAIN", shown: false),
                       ListedSpace(space: Space(id: 9, index: 3, label: "", type: .fullscreen, display: 1, hasFocus: true, isVisible: true),
                                   displayIdentifier: "MAIN", displayLocalIndex: nil),
                       desktop(5, display: 2, identifier: "SIDE", shown: true)]
        host.windows[0] = window(10, space: 9)
        XCTAssertEqual(host.read().windows.map(\.id), [12, 11, 10], "window 12 stays in its workspace behind the full-screen space")
        XCTAssertEqual(host.presented.windows.first?.space, first)
        XCTAssertEqual(host.presentedWindow(10)?.space, first, "the full-screen window is listed in its workspace")
        XCTAssertEqual(host.presentedWindow(10)?.state, .otherSpace, "as not shown there, so the layout leaves it alone")
        XCTAssertEqual(host.presented.listed.map(\.space.id), [first, side], "the workspaces stay")
        XCTAssertEqual(spaces.unusedDesktops, ["MAIN": 1], "a full-screen space covers the used desktop, it does not free it")

        host.listed[0] = desktop(1, display: 1, identifier: "MAIN", shown: true, focused: true)
        host.listed.remove(at: 2)
        host.windows[0] = window(10, space: 1)
        XCTAssertEqual(host.read().windows.first { $0.id == 10 }?.space, first, "back in its workspace")
        XCTAssertTrue(host.placed.isEmpty)
    }

    /// A Safari window came back from full screen in the workspace shown then: macOS had left it out of a listing on
    /// its way into full screen
    func testAWindowLeftOutOfAListingOnItsWayIntoFullScreenComesBackToItsWorkspace() async throws {
        make()
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [12], toSpace: other, follow: true)
        host.read()
        await letTheListingMatchFrames()
        let parked = host.frame(of: 10)

        let leaving = host.windows.remove(at: 0)   // window 10 is missing from one listing
        host.read()
        host.windows.insert(leaving, at: 0)
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.presentedWindow(10)?.space, first, "still in its own workspace")
        XCTAssertEqual(host.frame(of: 10), parked, "and still parked")

        try await spaces.switchToSpace(index: index(of: first))
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300), "back where it was")
    }

    /// After a window went into full screen, switching workspaces did nothing: the listing had no window left
    func testSwitchingWhileAFullScreenSpaceCoversTheDesktopShowsTheWorkspaceThere() async throws {
        make()
        host.read()
        let other = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [12], toSpace: other, follow: false)
        host.read()
        await letTheListingMatchFrames()
        // Window 30's app goes into full screen on the main display
        host.listed = [desktop(1, display: 1, identifier: "MAIN", shown: false),
                       desktop(2, display: 1, identifier: "MAIN", shown: false),
                       ListedSpace(space: Space(id: 9, index: 3, label: "", type: .fullscreen, display: 1, hasFocus: true, isVisible: true),
                                   displayIdentifier: "MAIN", displayLocalIndex: nil),
                       desktop(5, display: 2, identifier: "SIDE", shown: true)]
        host.windows[2] = window(30, space: 9)
        host.read()

        try await spaces.switchToSpace(index: index(of: other))
        XCTAssertEqual(host.frame(of: 12), CGRect(x: 500, y: 100, width: 400, height: 300), "window 12 back on the desktop")
        XCTAssertEqual(host.frame(of: 10)?.minX, -399, "window 10 parked")
        XCTAssertEqual(focuser.focused.last, 12, "its focus brings the desktop forward")

        try await spaces.switchToSpace(index: index(of: other))
        XCTAssertEqual(focuser.focused.suffix(2), [12, 12], "the workspace shown behind the full-screen space comes forward too")
    }

    func testWorkspacesOfAnUnpluggedDisplayWaitParkedOnTheMainDisplayAndGoBackWhereTheyWere() async throws {
        make()
        host.read()
        let sideListing = host.listed[2]
        // Unplugged: macOS moves window 11 onto the main display's shown desktop
        host.listed.remove(at: 2)
        host.windows[3] = window(11, space: 1, x: 300)
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.presented.listed.map(\.space.id), [first, side], "listed on the main display after its own")
        XCTAssertEqual(host.presented.listed.map(\.space.displayPosition), [1, 2])
        XCTAssertEqual(host.frame(of: 11)?.minX, -399, "parked there: the main display keeps showing its own workspace")
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300))

        // Plugged in again: macOS leaves the window where it is
        host.listed.append(sideListing)
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.frame(of: 11), CGRect(x: 1100, y: 100, width: 400, height: 300), "back where it was on its display")
        XCTAssertEqual(host.read().listed.filter(\.space.isVisible).map(\.space.id), [first, side])
    }

    func testAParkedWindowMacOSKeepsHigherThanAskedCountsAsParked() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        let placements = host.placed.count
        await host.place([10: CGRect(x: -399, y: 658, width: 400, height: 300)])   // kept above the Dock
        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.placed.count, placements + 1, "not parked again: only the strip at the side is in view")
    }

    func testColumnsTheScrollLayoutParkedStayWithTheLayout() async throws {
        make()
        host.windows[1] = window(12, space: 1, x: 999)   // a column parked at the right side with 1 pt in view
        host.read()
        await letTheListingMatchFrames()
        XCTAssertTrue(host.placed.isEmpty, "a column of the shown workspace is the layout's")

        let third = try await spaces.createSpace(onDisplay: 1)
        host.read()
        let index = { (id: Int) in self.host.presented.listed.first { $0.space.id == id }?.space.index ?? 0 }
        try await spaces.switchToSpace(index: index(third))
        XCTAssertEqual(host.frame(of: 12)?.minX, -399, "parked with its workspace")
        try await spaces.switchToSpace(index: index(first))
        XCTAssertEqual(host.frame(of: 12), CGRect(x: 999, y: 100, width: 400, height: 300), "the row is as it was")
    }

    func testAWorkspaceOnAnotherDisplayParksThereAndShowsThere() async throws {
        make()
        host.read()
        let onSide = try await spaces.createSpace(onDisplay: 2)
        _ = try await spaces.move(windowIDs: [10], toSpace: onSide, follow: true)
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 1300, y: 250, width: 400, height: 300),
                       "shown on the side display, centred as it was not on it")
        XCTAssertEqual(host.frame(of: 11)?.minX, 1999, "the side display's workspace parks at its free right side")
        XCTAssertEqual(host.frame(of: 12), CGRect(x: 500, y: 100, width: 400, height: 300), "the main display is untouched")
    }

    func testRemovingAWorkspaceBringsItsWindowsToTheShownOne() async throws {
        make()
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        try await spaces.destroySpace(id: third)
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 100, y: 100, width: 400, height: 300))
        host.read()
        XCTAssertEqual(host.presentedWindow(10)?.space, first)
        XCTAssertEqual(host.presentedWindow(10)?.state, .shown)
        do {
            try await spaces.destroySpace(id: first)
            XCTFail("the last workspace of a display stays")
        } catch TilingManagerError.invalidTarget {}
    }

    func testAParkedWindowItsAppMovesIsParkedAgainAndAtLastJoinsTheShownWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        for round in 1...(VirtualSpaces.reparkLimit + 1) {
            await host.place([10: CGRect(x: 200, y: 200, width: 400, height: 300)])   // the app puts it back on screen
            host.read()
            await letTheListingMatchFrames()
            if round <= VirtualSpaces.reparkLimit {
                XCTAssertEqual(host.frame(of: 10)?.minX, -399, "parked again, round \(round)")
            }
        }
        XCTAssertEqual(host.frame(of: 10), CGRect(x: 200, y: 200, width: 400, height: 300), "left where its app keeps it")
        host.read()
        XCTAssertEqual(host.presentedWindow(10)?.space, first, "it joined the shown workspace")
    }

    /// Each wake put an app's parked window back on screen once; the re-parks of a whole day added up until the window
    /// joined the shown workspace
    func testAParkedWindowItsAppMovesOnceInAWhileStaysOnItsWorkspace() async throws {
        make()
        spaces.placementEcho = .zero
        spaces.reparkSpan = .milliseconds(50)
        host.read()
        let third = try await spaces.createSpace(onDisplay: 1)
        _ = try await spaces.move(windowIDs: [10], toSpace: third, follow: false)
        for round in 1...(VirtualSpaces.reparkLimit + 1) {
            try await Task.sleep(for: .milliseconds(100))
            await host.place([10: CGRect(x: 200, y: 200, width: 400, height: 300)])   // the app puts it back on screen
            host.read()
            await letTheListingMatchFrames()
            XCTAssertEqual(host.frame(of: 10)?.minX, -399, "parked again, round \(round)")
        }
        host.read()
        XCTAssertEqual(host.presentedWindow(10)?.space, third, "it stays on its workspace")
    }

    /// After the monitor came back from its stand-in, windows of the shown workspace waited in the parking corner, kept
    /// there or with that corner as their kept place, and neither a switch nor a Dock click brought them into view
    func testAWindowOfTheShownWorkspaceLeftInTheParkingCornerComesIntoView() async {
        var state = WorkspaceState()
        state.store.create(on: "MAIN")
        state.store.create(on: "SIDE")
        state.store.settle(displays: [WorkspaceDisplay(identifier: "MAIN", number: 1), WorkspaceDisplay(identifier: "SIDE", number: 2)])
        state.store.assign(10, to: 1)
        state.store.assign(12, to: 1)
        let corner = CGRect(x: -399, y: 658, width: 400, height: 300)   // macOS kept it above the Dock
        state.store.keptFrames[10] = corner
        state.windows = [10, 12].map { WorkspaceWindow(id: $0, app: "Notes", title: "Window \($0)", frame: corner) }
        let memory = WorkspaceMemory(file: nil)
        memory.rememberNow(state)
        make(memory: memory)
        await host.place([10: corner, 12: corner])

        host.read()
        await letTheListingMatchFrames()
        let middle = CGRect(x: 300, y: 250, width: 400, height: 300)
        XCTAssertEqual(host.frame(of: 10), middle, "its kept place is the corner")
        XCTAssertEqual(host.frame(of: 12), middle, "no kept place")
    }

    func testAfterACrashTheWindowsAreParkedAndPutBackAsTheMemoryKeptThem() async {
        // Before the crash: workspace 3 shown with window 12 brought back from its parked place, and window 10 in the
        // hidden workspace 1 still on screen
        var state = WorkspaceState()
        state.store.create(on: "MAIN")
        state.store.create(on: "SIDE")
        state.store.create(on: "MAIN")
        state.store.settle(displays: [WorkspaceDisplay(identifier: "MAIN", number: 1), WorkspaceDisplay(identifier: "SIDE", number: 2)])
        _ = state.store.show(3, among: [WorkspaceDisplay(identifier: "MAIN", number: 1), WorkspaceDisplay(identifier: "SIDE", number: 2)])
        state.store.assign(10, to: 1)
        state.store.assign(12, to: 3)
        state.store.keptFrames[12] = CGRect(x: 600, y: 50, width: 400, height: 300)
        state.windows = [WorkspaceWindow(id: 10, app: "Notes", title: "Window 10", frame: CGRect(x: 100, y: 100, width: 400, height: 300)),
                         WorkspaceWindow(id: 12, app: "Notes", title: "Window 12", frame: CGRect(x: 600, y: 50, width: 400, height: 300))]
        let memory = WorkspaceMemory(file: nil)
        memory.rememberNow(state)
        make(memory: memory)

        host.read()
        await letTheListingMatchFrames()
        XCTAssertEqual(host.frame(of: 10)?.minX, -399, "window 10 is parked: its workspace is not shown")
        XCTAssertEqual(host.frame(of: 12), CGRect(x: 600, y: 50, width: 400, height: 300), "window 12 is back")
    }
}

@MainActor
final class VirtualSpacesBackendTests: XCTestCase {
    /// One display with one desktop and two windows of one app
    private final class Source: WindowServerSource {
        let windows: [[String: Any]] = [10, 11].map { id in
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: 100, kCGWindowOwnerName as String: "App",
             kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1.0,
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 300, "Height": 200]]
        }
        func displaySpaces() -> [[String: Any]]? {
            [["Display Identifier": "MAIN", "Current Space": ["ManagedSpaceID": 1, "id64": 1, "type": 0],
              "Spaces": [["ManagedSpaceID": 1, "id64": 1, "type": 0]]]]
        }
        func currentSpace(ofDisplay identifier: String) -> Int? { 1 }
        func focusedDisplayIdentifier() -> String? { "MAIN" }
        func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { Dictionary(uniqueKeysWithValues: ids.map { ($0, [1]) }) }
        func allWindowInfos() -> [[String: Any]] { windows }
        func onScreenWindowInfos() -> [[String: Any]] { windows }
        func frontmostPid() -> Int? { 100 }
        func isRegularApplication(pid: Int) -> Bool { true }
    }

    func testTheBackendListsWorkspacesWithTheirWindows() async throws {
        let manager = NativeManager(api: .system, source: Source(), spaceMode: .virtual,
                                    workspaceMemory: WorkspaceMemory(file: nil), displayEdges: edges)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        let snapshot = try await manager.querySnapshot()
        XCTAssertEqual(snapshot.spaces.map(\.id), [WorkspaceStore.spaceID(of: 1)])
        XCTAssertEqual(snapshot.spaces.first?.stableID, "display:MAIN", "the identity of the desktop it took over, so its settings apply")
        XCTAssertEqual(Set(snapshot.windows.map(\.id)), [10, 11])
        XCTAssertTrue(snapshot.windows.allSatisfy { $0.space == WorkspaceStore.spaceID(of: 1) })
        XCTAssertEqual(manager.capabilities[.windowMove]?.code, .spacesVirtual)
        XCTAssertEqual(manager.windowPropertyStatuses[.onAllSpaces]?.code, .allSpacesVirtual)
    }

    private func granted() -> PermissionMonitor {
        PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { false }, probeAccessibility: { .working },
            promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
    }

    func testNativeSpacesPutBackWhatWorkspacesLeftParked() async throws {
        // The last session had workspaces and ended with window 10 parked; now the Mission Control spaces are in use
        var state = WorkspaceState()
        state.store.create(on: "MAIN")
        state.store.create(on: "MAIN")
        state.store.assign(10, to: 2)
        state.store.keptFrames[10] = CGRect(x: 40, y: 60, width: 300, height: 200)
        state.windows = [WorkspaceWindow(id: 10, app: "App", title: "", frame: CGRect(x: 40, y: 60, width: 300, height: 200))]
        let memory = WorkspaceMemory(file: nil)
        memory.rememberNow(state)
        let desk = Desk()
        desk.set(10, CGRect(x: 999, y: 768, width: 300, height: 200))
        let manager = NativeManager(api: .system, source: desk, permissions: granted(),
                                    frameControl: { id, _ in DeskControl(id: id, desk: desk) }, workspaceMemory: memory)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        _ = try await manager.querySnapshot()
        for _ in 0..<100 where desk.frame(10)?.minX == 999 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(desk.frame(10), CGRect(x: 40, y: 60, width: 300, height: 200))
        XCTAssertTrue(memory.state.store.keptFrames.isEmpty)
        XCTAssertEqual(memory.state.store.workspace(ofWindow: 10), 2, "the workspaces stay for the next session with them")
    }

    /// The backend with workspaces on the desk's one display, which has no neighbour
    private func workspaces(on desk: Desk) throws -> NativeManager {
        let manager = NativeManager(api: .system, source: desk, permissions: granted(),
                                    frameControl: { id, _ in DeskControl(id: id, desk: desk) }, spaceMode: .virtual,
                                    workspaceMemory: WorkspaceMemory(file: nil),
                                    displayEdges: { _ in DisplayEdges(screen: mainScreen, neighbours: []) })
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        return manager
    }

    func testARuleSendsANewWindowToAWorkspace() async throws {
        let desk = Desk()
        let manager = try workspaces(on: desk)
        _ = try await manager.createSpace(onDisplay: 1)
        let store = SpaceStore(manager: manager, windowExists: { _ in true })
        await store.refresh()
        let engine = RuleEngine(manager: manager, store: store, bundleID: { _ in nil })
        var rule = WindowRule(line: 1)
        rule.app = "App"
        rule.space = .index(2)
        engine.setRules([rule])
        engine.appliesAtLaunch = false
        await engine.handle(store.snapshot)   // the windows there before
        desk.set(12, CGRect(x: 100, y: 300, width: 300, height: 200))
        manager.snapshotChanged()   // the window server's event for the new window
        await store.refresh(force: true)
        await engine.handle(store.snapshot)
        XCTAssertEqual(desk.frame(12), CGRect(x: 999, y: 768, width: 300, height: 200), "parked with workspace 2")
        XCTAssertEqual(desk.frame(10), CGRect(x: 0, y: 0, width: 300, height: 200), "the windows there before stay")
    }

    func testTheCommandLanguageCreatesSwitchesMovesAndRemovesWorkspaces() async throws {
        let desk = Desk()
        let manager = try workspaces(on: desk)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ConfigStore(directory: directory)
        config.reload()
        let store = SpaceStore(manager: manager, windowExists: { _ in true })
        await store.refresh()
        let executor = CommandExecutor(manager: manager, store: store, config: config)
        let window10 = CGRect(x: 0, y: 0, width: 300, height: 200)
        let window11 = CGRect(x: 400, y: 0, width: 300, height: 200)

        try await executor.perform(CommandParser.parse("space --create"))
        XCTAssertEqual(store.snapshot.spaces.map(\.id), [1, 2].map(WorkspaceStore.spaceID(of:)))

        try await executor.perform(CommandParser.parse("window --space 2 --id 10"))
        XCTAssertEqual(desk.frame(10), CGRect(x: 999, y: 768, width: 300, height: 200), "parked at the lower right")
        XCTAssertEqual(store.snapshot.windows.first { $0.id == 10 }?.state, .otherSpace)

        try await executor.perform(CommandParser.parse("space --focus 2"))
        XCTAssertEqual(desk.frame(10), window10)
        XCTAssertEqual(desk.frame(11)?.minX, 999)
        XCTAssertEqual(store.snapshot.spaces.filter(\.isVisible).map(\.id), [WorkspaceStore.spaceID(of: 2)])

        try await executor.perform(CommandParser.parse("space --destroy 2"))
        XCTAssertEqual(desk.frame(11), window11, "the workspace before it is shown with its windows")
        XCTAssertEqual(desk.frame(10), window10, "the removed workspace's windows joined it")
        XCTAssertEqual(store.snapshot.spaces.map(\.id), [WorkspaceStore.spaceID(of: 1)])
    }
}

/// One display with one desktop; window frames change when the frame controls set them, as on screen
private final class Desk: WindowServerSource, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Int: CGRect] = [10: CGRect(x: 0, y: 0, width: 300, height: 200),
                                         11: CGRect(x: 400, y: 0, width: 300, height: 200)]

    func frame(_ id: Int) -> CGRect? { lock.withLock { frames[id] } }
    func set(_ id: Int, _ frame: CGRect) { lock.withLock { frames[id] = frame } }

    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": "MAIN", "Current Space": ["ManagedSpaceID": 1, "id64": 1, "type": 0],
          "Spaces": [["ManagedSpaceID": 1, "id64": 1, "type": 0]]]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { 1 }
    func focusedDisplayIdentifier() -> String? { "MAIN" }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { Dictionary(uniqueKeysWithValues: ids.map { ($0, [1]) }) }
    func allWindowInfos() -> [[String: Any]] {
        lock.withLock { frames }.sorted { $0.key < $1.key }.map { id, frame in
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: 100, kCGWindowOwnerName as String: "App",
             kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1.0,
             kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height]]
        }
    }
    func onScreenWindowInfos() -> [[String: Any]] { allWindowInfos() }
    func frontmostPid() -> Int? { 100 }
    func isRegularApplication(pid: Int) -> Bool { true }
}

private final class DeskControl: WindowFrameControl, @unchecked Sendable {
    let attributes = WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
    let id: Int
    let desk: Desk
    init(id: Int, desk: Desk) {
        self.id = id
        self.desk = desk
    }
    func currentFrame() -> CGRect? { desk.frame(id) }
    func setSize(_ size: CGSize) { desk.frame(id).map { desk.set(id, CGRect(origin: $0.origin, size: size)) } }
    func setPosition(_ position: CGPoint) { desk.frame(id).map { desk.set(id, CGRect(origin: position, size: $0.size)) } }
    func suppressAnimations() -> (() -> Void)? { nil }
}
