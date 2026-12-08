// SPDX-License-Identifier: GPL-3.0-or-later
//
//  NativeManager.swift
//  TilingBud
//
//  TilingManagerProtocol without an external window manager: spaces and windows from the window
//  server (private SkyLight functions through `Managers/Native/`), control through Accessibility.
//  Window titles come from the window server with Screen Recording, otherwise through Accessibility (slower).
//

import Foundation
import AppKit
import os

/// The window manager: macOS itself, through SkyLight, Accessibility and Mission Control.
internal class NativeManager: TilingManagerProtocol {

    // MARK: - Properties

    internal var name: String { "native" }

    /// Always available: only public system APIs are used.
    internal var isAvailable: Bool { true }

    private var workspaceObservers: [NSObjectProtocol] = []

    /// Accessibility notifications of every app: windows created, closed, minimized, restored
    private var appWindowObserver: AppWindowObserver?
    /// A window moved or changed its size (Accessibility, with its ID); the layout puts it back in its place
    var windowFrameChanged: ((Int) -> Void)?
    /// Whether the layout placed the window already (after the window server's "window created" event); its
    /// Accessibility notification then needs no second pass
    var isWindowPlaced: (Int) -> Bool = { _ in false }
    /// Whether the menu bar on a display shows window titles; only then are the titles of windows on other spaces
    /// looked up, each lookup searches the app's windows and costs up to 0.25 s
    var showsTitlesOnDisplay: (String?) -> Bool = { _ in false }

    /// Merges event bursts while monitoring is active
    private var coalescer: EventCoalescer?

    /// Resolved private system functions
    private let api: SkyLightAPI

    /// Reads spaces and windows from the window server
    private let source: WindowServerSource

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


    /// Hints for the running macOS version (strategy order)
    private let versionProfile: MacOSVersionProfile

    /// Window-move status from the symbol check, before the strategies are considered; unavailable
    /// if moves cannot be verified at all
    private var moveBaseStatus: CapabilityStatus?

    /// How long to wait for a requested move to show up in the window server's data
    private let moveVerificationTimeout: Duration

    /// Decides which windows float (never tiled): floating apps, rules and per-window toggles
    let floatingPolicy = FloatingPolicy()

    /// Called before TilingBud switches to a space that is not shown, with the space and the window that will get
    /// the focus there (nil: the focus stays where it is, or macOS chooses), so the menu bar and the borders show the
    /// switch at once instead of after macOS reported it
    var onSpaceSwitchStarting: ((_ spaceID: Int, _ focusWindowID: Int?) -> Void)?
    /// Called after every `onSpaceSwitchStarting` once the switch is over, also when it failed, and the focus is given
    var onSpaceSwitchEnded: (() -> Void)?
    /// Called when several switches in a row did not arrive (macOS does not switch, often because it is busy)
    var onSpaceSwitchTrouble: (() -> Void)? {
        get { spaceSwitcher.onTrouble }
        set { spaceSwitcher.onTrouble = newValue }
    }

    /// The pointer follows the focus to another display (`[tiling] mouse_follows_focus`): a switch there leaves it on
    /// that display instead of putting it back where it was
    var pointerFollowsFocus: Bool {
        get { !spaceSwitcher.returnsPointer }
        set { spaceSwitcher.returnsPointer = !newValue }
    }

    /// Places windows of other apps
    private let tilingEngine = TilingEngine { pid in SkyLightAPI.system.isAppNotResponding(pid: pid) ?? false }

    /// Opens a window for placement; tests inject fakes
    private let makeFrameControl: @Sendable (_ windowID: Int, _ pid: Int) -> WindowFrameControl?

    /// Windows opened for placement before, so their attributes are read once per window
    private var frameControls: [Int: WindowFrameControl] = [:]

    /// Titles read through Accessibility while the window server withholds them
    private let titleCache = WindowTitleCache()
    private var titleRefreshRunning = false
    private var lastTitleRefresh: TimeInterval = 0
    private var titlesChanged: (() -> Void)?
    private var titleCoalescer: EventCoalescer?
    /// How long title change notifications are gathered before the window state is read for them
    static let titleEventDelay: TimeInterval = 1

    /// Titles of other-space windows looked up per refresh (each lookup can take ~0.25 s)
    private let otherSpaceTitleLookupsPerRefresh = 3

    /// Display of each space from the last real snapshot, for finding the usable screen area
    private var displayIdentifierBySpaceID: [Int: String] = [:]

    /// The workspaces that stand in for Mission Control's desktops, kept between launches
    private var workspaces = VirtualWorkspaces() {
        didSet {
            guard Self.keepsWorkspaces, !saveScheduled else { return }
            // Changes come in bursts (a window at a time): written once they are over
            saveScheduled = true
            Task { self.saveWorkspaces() }
        }
    }
    private var saveScheduled = false
    /// What was written last, so a read that changed only the focus writes nothing
    private var savedWorkspaces: VirtualWorkspaces?
    private static let workspacesKey = "virtualWorkspaces"
    /// The unit tests run inside the app and share its preferences: they neither read nor write the user's workspaces
    private static let keepsWorkspaces = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    private func saveWorkspaces() {
        saveScheduled = false
        var kept = workspaces
        kept.lastFocused = nil
        guard kept != savedWorkspaces, let data = try? JSONEncoder().encode(kept) else { return }
        savedWorkspaces = kept
        preferences.set(data, forKey: Self.workspacesKey)
    }

    /// True while the windows are brought in line with the workspaces after a read
    private var reconciling = false

    /// The workspace change running now: the next one starts when it is over
    private var workspaceWork: Task<Void, Never>?

    /// Windows that could not be brought from another desktop; tried once per session
    private var gatherTried: Set<Int> = []

    /// Brings windows to the front; tests inject a recording fake
    private let focuser: WindowFocusing

    /// Focus order and the window last focused per space; reports focus changes
    let focusHistory = SpaceFocusHistory()

    /// Accessibility state; operations that need it fail with a permission error without it
    private let permissions: PermissionMonitor

    /// Status of each capability; real-space listing is downgraded if the data turns out unusable
    internal private(set) var capabilities: [Capability: CapabilityStatus]

    /// When the window mapping was last tested again after it failed (see `retestWindowMapping`)
    private var lastWindowMappingTest: TimeInterval?

    /// Recently built snapshot, reused by queries arriving in quick succession
    private var cachedSnapshot: (spaces: [Space], windows: [Window], time: TimeInterval)?
    /// Counts the changes that make a snapshot old (`invalidateSnapshot`): a read that was under way meanwhile is
    /// older than the change and is read again
    private var snapshotGeneration = 0

    /// Waits of a focus on another space (see `focusWindow`)
    struct FocusTiming {
        /// How long the window's space may take to come forward after the focus
        var spaceTimeout: Duration = .milliseconds(1200)
        /// Pauses after each focus pass on the shown space (passes at 0, 0.15 and 0.45 s, last check at 0.9 s)
        var retryPauses: [Duration] = [.milliseconds(150), .milliseconds(300), .milliseconds(450)]
    }
    private let focusTiming: FocusTiming
    /// Counts focus requests, so the retries of an older one stop when a newer one starts
    private var focusGeneration = 0
    /// Finds the windows that hide with their app (`WindowState.hidesWithApp`), moved along while hidden (see
    /// `letHiddenWindowsGoAlong`)
    private let hiddenWindowFollower = HiddenWindowFollower()
    /// Whether the window has keyboard focus now (front app and its focused window)
    var hasFocus: (Window) -> Bool

    /// How long a snapshot is reused, in seconds
    private let snapshotLifetime: TimeInterval = 0.15

    /// Creates the native backend and logs the macOS build and capability status.
    ///
    /// - Parameters:
    ///   - api: Resolved private functions; tests inject reduced sets
    ///   - source: Window server reader; tests inject fixtures
    ///   - focuser: Focus implementation; tests inject a recording fake
    ///   - moveStrategies: Ways of moving windows in the order to try; nil builds the system's strategies
    ///     in the order of `versionProfile` and the system's process assignment for whole apps
    ///   - appMoveStrategy: Way of moving all windows of an app at once, used with injected `moveStrategies`
    ///   - permissions: Permission state; tests inject controlled answers
    ///   - frameControl: Opens a window for placement; nil uses Accessibility
    ///   - preferences: Where the workspaces are kept between launches
    init(
        api: SkyLightAPI = .system,
        source: WindowServerSource? = nil,
        focuser: WindowFocusing? = nil,
        moveStrategies: [WindowMoveStrategy]? = nil,
        appMoveStrategy: WindowMoveStrategy? = nil,
        versionProfile: MacOSVersionProfile = .current,
        switchDriver: SpaceSwitchDriver? = nil,
        moveVerificationTimeout: Duration = .milliseconds(600),
        focusTiming: FocusTiming = FocusTiming(),
        permissions: PermissionMonitor? = nil,
        frameControl: (@Sendable (_ windowID: Int, _ pid: Int) -> WindowFrameControl?)? = nil,
        preferences: UserDefaults = .standard
    ) {
        self.api = api
        self.preferences = preferences
        self.makeFrameControl = frameControl ?? { id, pid in AXFrameControl(windowID: id, pid: pid, api: api) }
        self.source = source ?? SystemWindowServer(api: api)
        self.focuser = focuser ?? SystemWindowFocuser(api: api)
        let readSource = self.source
        self.spaceSwitcher = SpaceSwitcher(
            driver: switchDriver ?? SystemSpaceSwitchDriver(source: self.source, focuser: self.focuser, focusHistory: focusHistory, api: api),
            order: versionProfile.spaceSwitchOrder) { display in
            readSource.currentSpace(ofDisplay: display)
        }
        self.moveVerificationTimeout = moveVerificationTimeout
        self.focusTiming = focusTiming
        let focusSource = self.source
        self.hasFocus = { window in
            focusSource.frontmostPid() == window.pid
                && AXWindowAccess.focusedWindowID(pid: window.pid, api: api) == window.id
        }
        let permissions = permissions ?? .shared
        self.permissions = permissions
        self.versionProfile = versionProfile
        var statuses = NativeCapabilities.evaluate(api: api)
        NativeCapabilities.applySelfTest(
            to: &statuses, source: self.source, ownPid: Int(ProcessInfo.processInfo.processIdentifier))
        // Workspaces switch and are added without the Dock or Mission Control
        statuses[.spaceSwitching] = .available(mechanism: .workspacesVirtual, verification: .verified)
        statuses[.spaceManagement] = .available(mechanism: .workspacesVirtual, verification: .verified)
        capabilities = statuses
        if Self.keepsWorkspaces, let data = preferences.data(forKey: Self.workspacesKey),
           let saved = try? JSONDecoder().decode(VirtualWorkspaces.self, from: data) {
            workspaces = saved
            savedWorkspaces = saved
        }
        moveBaseStatus = statuses[.windowMove]
        self.moveStrategies = moveStrategies ?? Self.systemMoveStrategies(
            profile: versionProfile, api: api, source: self.source, focuser: self.focuser,
            switcher: spaceSwitcher, permissions: permissions)
        self.appMoveStrategy = moveStrategies == nil
            ? ProcessAssignmentStrategy(assigner: SystemProcessSpaceAssigner(api: api), source: self.source)
            : appMoveStrategy
        updateMoveStatus()
        NativeCapabilities.logStatus(capabilities, api: api, profile: versionProfile)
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

    /// The single pseudo space that all windows are reported on.
    private let spaceId = 1

    // MARK: - Query Methods

    func querySnapshot() async throws -> SpaceSnapshot {
        let built = virtualize(await snapshotOffMainThread())
        return SpaceSnapshot(spaces: built.spaces, windows: built.windows)
    }

    // MARK: - Control Methods

    func switchToSpace(index: Int) async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        _ = virtualize(await snapshotOffMainThread())
        guard workspaces.ids.indices.contains(index - 1) else {
            throw TilingManagerError.invalidTarget("Space \(index) does not exist")
        }
        let workspace = workspaces.ids[index - 1]
        Logger(subsystem: "com.quantor.TilingBud", category: "switch")
            .info("switchToSpace(index: \(index, privacy: .public)) -> workspace \(workspace, privacy: .public)")
        guard let display = focusedDisplay() else { throw TilingManagerError.operationFailed("No display is known") }
        let spaceID = VirtualWorkspaces.spaceID(of: workspace)
        if let shownOn = workspaces.display(showing: workspace) {
            // Shown on another display: that display gets the focus, through Finder's desktop when it has no window
            guard shownOn != display,
                  let target = lastWindow(onSpace: spaceID).map({ (id: $0.windowID, pid: $0.pid) })
                    ?? desktopWindow(ofDisplay: shownOn) else { return }
            onSpaceSwitchStarting?(spaceID, target.id)
            defer { onSpaceSwitchEnded?() }
            try? focuser.focus(FocusRequest(windowID: target.id, pid: target.pid, onOtherSpace: false,
                                            originSpaceID: nil, originFrontPid: nil))
            return
        }
        onSpaceSwitchStarting?(spaceID, lastWindow(onSpace: spaceID)?.windowID)
        defer { onSpaceSwitchEnded?() }
        var focus: Int?
        try await serially { focus = await self.showWorkspace(workspace, on: display) }
        // Apps settle their key window a moment after the change: focused the usual way, which repeats until it holds
        if let focus { try? await focusWindow(id: focus) }
    }

    /// Finder's desktop window that covers a display. Focusing it gives an empty space on another display the focus
    /// and that display's menu bar. The helper window did not, setting the active menu bar display had no effect, and
    /// a click on the desktop (yabai's way) pushes every window aside when "Click wallpaper to reveal desktop" is on
    /// (26.6.2, SIP on, 2026-09-29).
    // macos-behavior: empty-display-focus-by-desktop-window
    private func desktopWindow(ofDisplay identifier: String) -> (id: Int, pid: Int)? {
        guard let bounds = SystemSpaceSwitchDriver.bounds(ofDisplay: identifier),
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

    /// Focuses the window last active on the space if it is still there
    /// - Returns: The window's process; nil if there is no such window
    @discardableResult
    private func focusLastWindow(onSpace spaceID: Int) -> Int? {
        guard let last = lastWindow(onSpace: spaceID) else { return nil }
        try? focuser.focus(FocusRequest(windowID: last.windowID, pid: last.pid, onOtherSpace: false,
                                        originSpaceID: nil, originFrontPid: nil))
        return last.pid
    }

    /// The window last active on the space, if it is still there
    private func lastWindow(onSpace spaceID: Int) -> SpaceFocusHistory.Entry? {
        if let workspace = VirtualWorkspaces.workspace(ofSpaceID: spaceID) {
            return focusHistory.lastFocused(onSpace: spaceID).flatMap { workspaces.assignment[$0.windowID] == workspace ? $0 : nil }
        }
        guard let last = focusHistory.lastFocused(onSpace: spaceID),
              source.spaceIDs(forWindows: [last.windowID])[last.windowID] == [spaceID] else { return nil }
        return last
    }

    /// Mission Control closed without a choice can leave an app in front with no focused window (27.0.1, seen after
    /// iTerm2 had the focus, also without TilingBud)
    // macos-behavior: mission-control-exit-focus
    func restoreFocus() async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        invalidateSnapshot()
        let current = virtualize(await snapshotOffMainThread())
        guard !current.windows.contains(where: \.hasFocus), let space = current.spaces.first(where: \.hasFocus) else { return }
        focusLastWindow(onSpace: space.id)
    }

    /// Makes a window of a shown space key without raising it (`focus_follows_mouse = "autofocus"`).
    /// - Returns: False when this is not possible; the caller focuses the usual way
    func focusWindowWithoutRaise(id: Int) -> Bool {
        guard permissions.error(requiring: .accessibility) == nil,
              let window = snapshot().windows.first(where: { $0.id == id }) else { return false }
        return focuser.focusWithoutRaise(windowID: id, pid: window.pid)
    }

    func focusWindow(id: Int) async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        // A window of a workspace that is not shown: the workspace comes first, on the display its windows wait on
        if let workspace = workspaces.assignment[id], !workspaces.isShown(workspace),
           let display = workspaces.home[workspace] ?? focusedDisplay() {
            try await serially { await self.showWorkspace(workspace, on: display) }
        }

        let current = await snapshotOffMainThread()
        guard let window = current.windows.first(where: { $0.id == id }) else {
            throw TilingManagerError.windowNotFound
        }

        let windowSpace = current.spaces.first(where: { $0.id == window.space })
        let originSpace = current.spaces.first(where: { $0.hasFocus })
        // A sticky window is on every space, so it never needs a space change
        let onOtherSpace = !window.isSticky && windowSpace?.isVisible == false
        focusGeneration += 1
        let generation = focusGeneration
        let display = listedSpaces.first(where: { $0.space.id == window.space })?.displayIdentifier

        // Fronting an app that has a window here shows that window first, and does not change the
        // space at all if the app is in front already: the space is shown first, then the window
        // focused there (measured on 26.6.2, 2026-09-28). Where the swipe switches faster than a focus slides
        // (27.0.1), the space is always shown first.
        // macos-behavior: focus-app-with-window-here
        if onOtherSpace, display != nil,
           versionProfile.switchesBySwipeFirst || SystemSpaceSwitchDriver.appsWithShownWindows(in: source).contains(window.pid) {
            try await switchAndFocus(window, generation: generation)
            return
        }

        try focuser.focus(FocusRequest(
            windowID: window.id,
            pid: window.pid,
            onOtherSpace: onOtherSpace,
            originSpaceID: originSpace?.id,
            originFrontPid: source.frontmostPid()))
        invalidateSnapshot()
        guard onOtherSpace, let display else {
            // Some apps hand the focus to another of their windows a moment after they are fronted
            try await repeatFocusUntilItHolds(window, generation: generation)
            return
        }

        // Verified like every private mechanism: the window's space has to come forward
        let deadline = ContinuousClock.now.advanced(by: focusTiming.spaceTimeout)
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

    /// Focuses the window again after each pause until it has the focus or a newer focus request started. Apps settle
    /// their main window a moment after a space change, and some hand the focus to another of their windows after
    /// being fronted (UTM to its virtual machine's window, 26.6.2, 2026-09-29).
    // macos-behavior: app-picks-its-own-key-window
    private func repeatFocusUntilItHolds(_ window: Window, generation: Int) async throws {
        for pause in focusTiming.retryPauses {
            try? await Task.sleep(for: pause)
            guard generation == focusGeneration, !hasFocus(window) else { return }
            try focuser.focus(FocusRequest(windowID: window.id, pid: window.pid, onOtherSpace: false,
                                           originSpaceID: nil, originFrontPid: nil))
        }
    }

    // MARK: - Closing and minimizing

    func closeWindow(id: Int) async throws {
        let element = try accessibilityElement(ofWindow: id)
        guard let button: AXUIElement = AXWindowAccess.attribute(kAXCloseButtonAttribute, of: element),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw TilingManagerError.operationFailed("window \(id) has no close button that can be pressed")
        }
    }

    func setWindowMinimized(id: Int, minimized: Bool) async throws {
        AXWindowAccess.setMinimized(minimized, on: try accessibilityElement(ofWindow: id))
    }

    func toggleNativeFullScreen(id: Int) async throws -> Bool {
        let element = try accessibilityElement(ofWindow: id)
        // macos-behavior: ax-full-screen
        let fullScreen = !((AXWindowAccess.attribute("AXFullScreen", of: element) as Bool?) ?? false)
        guard AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, fullScreen as CFBoolean) == .success else {
            throw TilingManagerError.operationFailed("window \(String(id)) cannot go into full screen")
        }
        return fullScreen
    }

    /// Mission Control.app opens Mission Control, with the argument 1 Show Desktop and with 2 App Exposé of the active
    /// app; opened again it ends the mode. This does not depend on the user's keyboard shortcuts.
    func showMissionControl(_ mode: MissionControlMode) async throws {
        // macos-behavior: mission-control-app-arguments
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = mode == .showDesktop ? ["1"] : mode == .expose ? ["2"] : []
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                                             configuration: configuration)
        } catch {
            throw TilingManagerError.operationFailed("Mission Control could not be opened: \(error.localizedDescription)")
        }
    }

    private func accessibilityElement(ofWindow id: Int) throws -> AXUIElement {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard let window = snapshot().windows.first(where: { $0.id == id }) else { throw TilingManagerError.windowNotFound }
        guard let element = AXWindowAccess.element(forWindowID: id, pid: window.pid, api: api) else {
            throw TilingManagerError.operationFailed("window \(id) has no Accessibility element")
        }
        return element
    }

    // MARK: - Moving windows

    func moveWindow(id: Int, toSpace spaceId: Int) async throws {
        try await moveWindow(id: id, toSpace: spaceId, follow: false)
    }

    func moveWindow(id: Int, toSpace spaceId: Int, follow: Bool) async throws {
        guard let window = virtualize(await snapshotOffMainThread()).windows.first(where: { $0.id == id }) else {
            throw TilingManagerError.windowNotFound
        }
        try await serially { try await self.assign([window], toSpace: spaceId) }
        guard follow, let workspace = VirtualWorkspaces.workspace(ofSpaceID: spaceId),
              let number = workspaces.number(of: workspace) else { return }
        try await switchToSpace(index: number)
        try await focusWindow(id: id)
    }

    func moveApplicationWindows(pid: Int, toSpace spaceId: Int) async throws -> [Int: WindowMoveResult] {
        let windows = virtualize(await snapshotOffMainThread()).windows.filter { $0.pid == pid && !$0.isSticky }
        guard !windows.isEmpty else { throw TilingManagerError.windowNotFound }
        try await serially { try await self.assign(windows, toSpace: spaceId) }
        return Dictionary(uniqueKeysWithValues: windows.map { ($0.id, WindowMoveResult.moved) })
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

    /// The status of scrolling rows by swipe, from `RowSwipe` when its event tap is created or refused; logged when it
    /// changes
    func recordRowSwipe(_ status: CapabilityStatus) {
        guard capabilities[.rowSwipe] != status else { return }
        capabilities[.rowSwipe] = status
        Self.capabilityLogger.info("rowSwipe: \(status.code?.rawValue ?? "", privacy: .public) on macOS \(MacOSVersion.current.description, privacy: .public)")
    }

    // MARK: - Move strategy state

    private static let capabilityLogger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    /// Needs of the fixed features plus those of the move strategies that can still be used. A
    /// strategy's needs are required for window move if it is the first one that will be tried,
    /// optional if it is only a later fallback.
    var requirementNeeds: [SystemRequirements.Need] {
        let feature = Capability.windowMove.displayName
        let candidates = moveStrategies.filter { failedMoveStrategies[$0.kind] == nil }
        var needs = SystemRequirements.fixedNeeds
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
        var display: String?
        if let displayPosition {
            _ = await snapshotOffMainThread()
            guard let known = listedSpaces.first(where: { $0.space.display == displayPosition })?.displayIdentifier else {
                throw TilingManagerError.invalidTarget("Display \(displayPosition) does not exist")
            }
            display = known
        }
        let workspace = workspaces.create()
        workspaces.home[workspace] = display
        workspacesChanged()
        return VirtualWorkspaces.spaceID(of: workspace)
    }

    func destroySpace(id: Int) async throws {
        guard let workspace = VirtualWorkspaces.workspace(ofSpaceID: id), workspaces.ids.contains(workspace) else {
            throw TilingManagerError.invalidTarget("Space \(id) cannot be removed")
        }
        let display = workspaces.display(showing: workspace)
        guard let heir = workspaces.remove(workspace) else {
            throw TilingManagerError.invalidTarget("The last space cannot be removed")
        }
        // The windows go to the workspace before it: shown where the removed one was, or back in view where it is shown
        try await serially {
            if let display, !self.workspaces.isShown(heir) {
                self.workspaces.shown[display] = nil
                await self.showWorkspace(heir, on: display)
            } else {
                await self.bringBack(windows: self.workspaces.assignment.filter { $0.value == heir }.map(\.key))
            }
        }
        workspacesChanged()
    }


    func moveSpace(id: Int, toDisplay identifier: String) async throws {
        guard let workspace = VirtualWorkspaces.workspace(ofSpaceID: id), workspaces.ids.contains(workspace) else {
            throw TilingManagerError.invalidTarget("Space \(id) cannot be moved")
        }
        guard let display = listedSpaces.map(\.displayIdentifier).first(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) else {
            throw TilingManagerError.invalidTarget("Display \(identifier) is not connected")
        }
        guard workspaces.display(showing: workspace) == nil else {
            throw TilingManagerError.invalidTarget("A shown space stays on its display: switch to another one there first")
        }
        workspaces.home[workspace] = display
        workspacesChanged()
    }

    func moveSpace(id: Int, toPosition position: Int) async throws {
        guard let workspace = VirtualWorkspaces.workspace(ofSpaceID: id), workspaces.ids.contains(workspace) else {
            throw TilingManagerError.invalidTarget("Space \(id) cannot be moved")
        }
        workspaces.move(workspace, toPosition: position)
        workspacesChanged()
    }

    // MARK: - Stand-ins

    /// Spaces standing in for a space whose display is away, by their own identifier: listed with the absent space's
    private var lentIdentities: [String: String] = [:]

    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {
        lentIdentities[ownStableID] = stableID
        invalidateSnapshot()
    }

    /// Where the workspaces are kept between launches
    private let preferences: UserDefaults

    // MARK: - Window properties

    var windowPropertyStatuses: [WindowProperty: CapabilityStatus] {
        [
            .onAllSpaces: api.processAssignToAllSpaces != nil && api.processAssignToSpace != nil
                ? .available(mechanism: .propertiesProcessAssignment)
                : .unavailable(code: .missingProcessAssignment),
            .alwaysOnTop: api.setFrontProcessWithOptions != nil && api.getProcessForPID != nil
                // macOS lets only the window's own app (or the Dock, with SIP partly off) change its level
                ? .unavailable(code: .alwaysOnTopForeignWindow,
                               advice: "macOS keeps only an app's own windows on top; TilingBud cannot do it for other apps")
                : .unavailable(code: .missingFrontProcess)
        ]
    }

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        guard windowPropertyStatuses[.onAllSpaces]?.isAvailable == true,
              let connection = api.mainConnectionID?() else {
            throw TilingManagerError.unsupported
        }
        // Back from all spaces, the windows go to the shown desktop and from there into the workspace
        let workspace = restoreSpaceID.flatMap(VirtualWorkspaces.workspace(ofSpaceID:))
        let restoreSpaceID = workspace == nil ? restoreSpaceID
            : listedSpaces.first(where: { $0.space.isVisible && $0.displayLocalIndex != nil })?.space.id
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
        if let workspace {
            for window in snapshot().windows where window.pid == pid { workspaces.assignment[window.id] = workspace }
        }
        invalidateSnapshot()
    }

    // MARK: - Tiling

    /// Windows left to right, then top to bottom, so an arrangement keeps the order they already have.
    nonisolated static func readingOrder(_ windows: [Window]) -> [Window] {
        windows.sorted { a, b in
            (a.frame.x, a.frame.y, a.id) < (b.frame.x, b.frame.y, b.id)
        }
    }

    /// Accessibility attributes of windows (role, subrole, minimized, full screen), read on each app's queue.
    func windowAttributes(_ windows: [Window]) async -> [Int: WindowAttributes] {
        let opened = await tilingEngine.open(windows.map { (id: $0.id, pid: $0.pid) }, make: makeFrameControl)
        frameControls.merge(opened) { _, fresh in fresh }
        return opened.mapValues(\.attributes)
    }

    /// The document or link each window shows, as its app reports it to Accessibility (`AXDocument`: a file URL for
    /// document apps, the page for some browsers); windows without one are left out. Read off the main thread.
    func documents(of windows: [Window]) async -> [Int: String] {
        let api = self.api
        let targets = windows.map { (id: $0.id, pid: $0.pid) }
        return await Task.detached {
            var found: [Int: String] = [:]
            for target in targets {
                guard let element = AXWindowAccess.element(forWindowID: target.id, pid: target.pid, api: api),
                      let document: String = AXWindowAccess.attribute(kAXDocumentAttribute, of: element), !document.isEmpty else { continue }
                found[target.id] = document
            }
            return found
        }.value
    }

    /// Whether an app refuses every Accessibility call, asked off the main thread
    func refusesAccessibility(pid: Int) async -> Bool {
        await Task.detached { AXWindowAccess.refusesAccessibility(pid: pid) }.value
    }

    /// Why a window the window server knows is not among the windows TilingBud lists, with its app, for `query
    /// --window`; nil when the window server does not know the window either
    func unlistedWindowReason(id: Int) -> String? {
        guard let info = source.allWindowInfos().first(where: { ($0[kCGWindowNumber as String] as? Int) == id }) else { return nil }
        let app = (info[kCGWindowOwnerName as String] as? String).map { " of \($0)" } ?? ""
        return "window \(id)\(app) is not listed: \(unlistedReason(id: id, info: info).text.english)"
    }

    /// The windows of regular apps, on a known space, at least `WindowMapping.minimumSide` wide and high, not fully
    /// transparent and ordered in, that TilingBud does not list for their level or their tags, the two a rule can lift;
    /// levels from the Dock's up hold menus, notices and overlays and stay out
    func unlistedWindows() -> [UnlistedWindow] {
        let known = Set(listedSpaces.map(\.space.id))
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let infos = source.allWindowInfos()
        let spaces = source.spaceIDs(forWindows: infos.compactMap { $0[kCGWindowNumber as String] as? Int })
        return infos.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != Int(ProcessInfo.processInfo.processIdentifier),
                  let app = info[kCGWindowOwnerName as String] as? String, !app.isEmpty,
                  let level = info[kCGWindowLayer as String] as? Int, level < dockLevel,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:)),
                  bounds.width >= WindowMapping.minimumSide, bounds.height >= WindowMapping.minimumSide,
                  let space = spaces[id]?.first(where: known.contains),
                  source.isRegularApplication(pid: pid), source.isOrderedIn(windowID: id) != false else { return nil }
            let title = info[kCGWindowName as String] as? String ?? ""
            let reason = unlistedReason(id: id, info: info)
            guard reason.canBeArranged, !arrangedAnyway.contains(id), !WindowRule.lists(rules, pid: pid, app: app, title: title) else { return nil }
            return UnlistedWindow(id: id, pid: pid, app: app, title: title, space: space, reason: reason)
        }
    }

    /// The check of `WindowMapping.buildWindows` that leaves a window out, in its order
    private func unlistedReason(id: Int, info: [String: Any]) -> UnlistedReason {
        if let reason = UnlistedReason.fromEntry(info) { return reason }
        if let pid = info[kCGWindowOwnerPID as String] as? Int, !source.isRegularApplication(pid: pid) { return .notRegularApp }
        let level = info[kCGWindowLayer as String] as? Int
        if !source.isTopLevel(windowID: id, ignoringCycle: level == WindowMapping.belowNormalLevel) {
            return source.isAttached(windowID: id) ? .attached : .helperTags
        }
        return .noSpace
    }

    /// Usable area of the display that shows a space (below the menu bar, beside the Dock).
    func usableArea(ofSpace spaceID: Int) -> CGRect? {
        displayIdentifierBySpaceID[spaceID].flatMap(ScreenGeometry.usableArea(forDisplayIdentifier:))
    }

    /// The frame of a space's display and the Dock's bounds on it. The Dock is asked through Accessibility at most every
    /// few seconds per display: the control bar asks on every snapshot
    // Limit: a fixed lifetime; a Dock moved or resized shows on the bar up to 5 s later
    func screenAndDock(ofSpace spaceID: Int) -> (screen: CGRect, dock: CGRect?)? {
        guard let display = displayIdentifierBySpaceID[spaceID] else { return nil }
        if let cached = dockCache[display], cached.read.duration(to: .now) < .seconds(5) { return cached.value }
        let value = ScreenGeometry.screenAndDock(forDisplayIdentifier: display)
        dockCache[display] = (.now, value)
        return value
    }
    private var dockCache: [String: (read: ContinuousClock.Instant, value: (screen: CGRect, dock: CGRect?)?)] = [:]

    /// The frame of a space's display and the edges other displays border
    func displayEdges(ofSpace spaceID: Int) -> DisplayEdges? {
        displayIdentifierBySpaceID[spaceID].flatMap(ScreenGeometry.edges(forDisplayIdentifier:))
    }

    /// Moves windows to new origins without reading them back (`TilingEngine.move`); windows not opened through
    /// Accessibility yet are left for the next placement
    func moveWindows(_ moves: [Int: (pid: Int, origin: CGPoint)]) async {
        await tilingEngine.move(moves.compactMap { id, move in
            frameControls[id].map { (id: id, pid: move.pid, control: $0, origin: move.origin) }
        })
    }

    /// Places windows at the given frames and reports what each window did.
    ///
    /// Windows are opened through Accessibility once and reused; windows that no longer exist are
    /// dropped. Windows that are not in the current snapshot or cannot be reached are `unreachable`.
    func applyFrames(_ frames: [Int: CGRect]) async throws -> [Int: PlacementResult] {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        guard capabilities[.tiling]?.isAvailable == true else { throw TilingManagerError.unsupported }

        let pidByWindow = Dictionary(await snapshotOffMainThread().windows.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
        frameControls = frameControls.filter { pidByWindow[$0.key] != nil }
        let toOpen = frames.keys.filter { frameControls[$0] == nil }.compactMap { id in pidByWindow[id].map { (id: id, pid: $0) } }
        if !toOpen.isEmpty {
            frameControls.merge(await tilingEngine.open(toOpen, make: makeFrameControl)) { first, _ in first }
        }

        var results: [Int: PlacementResult] = [:]
        var placements: [(id: Int, pid: Int, control: WindowFrameControl, frame: CGRect)] = []
        for (id, frame) in frames {
            if let control = frameControls[id], let pid = pidByWindow[id] {
                placements.append((id, pid, control, frame))
            } else {
                results[id] = .unreachable
            }
        }
        results.merge(await tilingEngine.place(placements)) { _, placed in placed }
        invalidateSnapshot()
        return results
    }

    // MARK: - Monitoring

    func startMonitoring(onChange: @escaping () -> Void) throws {
        stopMonitoring()

        // Bursts of events (a space switch triggers several) become one callback
        let coalescer = EventCoalescer(action: onChange)
        self.coalescer = coalescer
        titlesChanged = { coalescer.signal() }
        // A change event makes the cached snapshot old: kept, the refresh after the event read the state before it and
        // a new window waited for the next poll. Its time counts until a new window is placed (`doctor`).
        let changed = { [weak self] in
            self?.invalidateSnapshot()
            Responsiveness.shared.changeSignaled()
            coalescer.signal()
        }

        // A title that keeps changing (a terminal's spinner) asks for one read per `titleEventDelay`, not one per change;
        // the store shows a title-only change at most every `performance.title_update_interval`
        let titleCoalescer = EventCoalescer(interval: Self.titleEventDelay) { [weak self] in
            self?.lastTitleRefresh = 0
            changed()
        }
        self.titleCoalescer = titleCoalescer

        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]
        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in changed() }
        }

        // Window created/destroyed/ordered and space created/destroyed come from the window server
        ConnectionEventHub.shared.register(api: api)
        ConnectionEventHub.shared.setHandler { changed() }

        // The apps report new windows through Accessibility too: the window server's "window created" does not arrive
        // on every Mac; where it does, a window it brought is placed already
        // macos-behavior: no-window-created-event
        let api = self.api
        let windowObserver = AppWindowObserver(
            onEvent: { DispatchQueue.main.async { MainActor.assumeIsolated { changed() } } },
            onFrameChange: { [weak self] id in MainActor.assumeIsolated { self?.windowFrameChanged?(id) } },
            onWindowCreated: { [weak self] id in
                MainActor.assumeIsolated {
                    // macos-behavior: connection-event-numbers
                    if let id, self?.isWindowPlaced(id) == true { return }
                    changed()
                }
            },
            onTitleChange: { DispatchQueue.main.async { MainActor.assumeIsolated { titleCoalescer.signal() } } },
            windowID: { AXWindowAccess.windowID(of: $0, api: api) })
        windowObserver.start()
        appWindowObserver = windowObserver
    }

    func stopMonitoring() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers.removeAll()
        ConnectionEventHub.shared.setHandler(nil)
        appWindowObserver?.stop()
        appWindowObserver = nil
        titlesChanged = nil
        coalescer = nil
        titleCoalescer = nil
    }

    // MARK: - Private Implementation

    /// Builds (or reuses) a consistent view of spaces and windows, reading on the calling thread.
    /// Falls back to a single pseudo-space with the on-screen windows if the window
    /// server data is unavailable or unusable.
    private func snapshot() -> (spaces: [Space], windows: [Window]) {
        if let cached = freshSnapshot() { return cached }
        retestWindowMapping()
        let started = ContinuousClock.now
        let reading = listsSpaces ? reader.read(mapsWindows: mapsWindows, frontmostPid: source.frontmostPid()) : .unavailable
        return finishSnapshot(reading, started: started)
    }

    /// The same view, read off the main thread: the store refreshes on every change, and a starting app answers
    /// slowly.
    /// A change during the read (a window moved by a command) makes the read old: it is read again, up to
    /// `readAttempts` times, so an old read never replaces what a newer one would show.
    private func snapshotOffMainThread() async -> (spaces: [Space], windows: [Window]) {
        if let cached = freshSnapshot() { return cached }
        retestWindowMapping()
        var attempt = 1
        while true {
            let started = ContinuousClock.now
            let generation = snapshotGeneration
            let (reader, mapsWindows, frontmostPid) = (self.reader, self.mapsWindows, source.frontmostPid())
            let reading = listsSpaces
                ? await Task.detached(priority: .userInitiated) { reader.read(mapsWindows: mapsWindows, frontmostPid: frontmostPid) }.value
                : .unavailable
            if generation == snapshotGeneration || attempt == Self.readAttempts { return finishSnapshot(reading, started: started) }
            if let cached = freshSnapshot() { return cached }
            attempt += 1
        }
    }

    private static let readAttempts = 3

    /// Something changed that the cached snapshot does not show yet
    private func invalidateSnapshot() {
        cachedSnapshot = nil
        snapshotGeneration += 1
    }

    /// Repeats the launch self-test of the window mapping, at most every few seconds, while it failed only because no
    /// window was on a space yet: right after login macOS assigns the restored windows to their spaces a while after
    /// TilingBud starts.
    // macos-behavior: window-mapping-late-at-login
    private func retestWindowMapping() {
        guard capabilities[.windowSpaceMapping]?.code == .selfTestNoMappedWindow else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastWindowMappingTest, now - last < 5 { return }
        lastWindowMappingTest = now
        var statuses = NativeCapabilities.evaluate(api: api)
        NativeCapabilities.applySelfTest(
            to: &statuses, source: source, ownPid: Int(ProcessInfo.processInfo.processIdentifier))
        guard let status = statuses[.windowSpaceMapping], status.isAvailable else { return }
        capabilities[.windowSpaceMapping] = status
        Self.capabilityLogger.info("windowSpaceMapping: available after a repeated self-test (\(status.summary, privacy: .public))")
    }

    private var reader: SnapshotReader {
        SnapshotReader(source: source, api: api, facts: snapshotFacts, rules: rules, arranged: arrangedAnyway)
    }

    /// Windows the user chose to arrange in Settings although they would be left out; a window
    /// leaves the set when the window server no longer has it
    private var arrangedAnyway: Set<Int> = []

    /// Lists and arranges a window that would be left out for its level or its tags, until it closes
    func arrangeAnyway(_ id: Int) {
        let existing = Set(source.allWindowInfos().compactMap { $0[kCGWindowNumber as String] as? Int })
        arrangedAnyway = arrangedAnyway.intersection(existing).union([id])
        invalidateSnapshot()
    }

    /// The window rules, for those with `list = true`; set with the configuration
    var rules: [WindowRule] = [] {
        didSet { if rules != oldValue { invalidateSnapshot() } }
    }
    private let snapshotFacts = SnapshotFacts()

    /// Windows of regular apps on another level than normal windows, read off the main thread
    func otherLevelWindows() async -> [(window: Window, level: Int)] {
        let reader = self.reader
        return await Task.detached(priority: .userInitiated) { reader.otherLevelWindows() }.value
    }

    private var listsSpaces: Bool { capabilities[.spaceListing]?.isAvailable == true }

    private var mapsWindows: Bool { capabilities[.windowSpaceMapping]?.isAvailable == true }

    private func freshSnapshot() -> (spaces: [Space], windows: [Window])? {
        guard let cached = cachedSnapshot, ProcessInfo.processInfo.systemUptime - cached.time < snapshotLifetime else { return nil }
        return (cached.spaces, cached.windows)
    }

    private func finishSnapshot(_ reading: SnapshotReader.Reading, started: ContinuousClock.Instant) -> (spaces: [Space], windows: [Window]) {
        let built = buildRealSnapshot(from: reading) ?? buildFallbackSnapshot()
        Responsiveness.shared.record(ContinuousClock.now - started, for: .snapshot)
        cachedSnapshot = (built.spaces, built.windows, ProcessInfo.processInfo.systemUptime)
        return built
    }

    /// Real spaces with windows mapped to them, or nil if the data cannot be used.
    private func buildRealSnapshot(from reading: SnapshotReader.Reading) -> (spaces: [Space], windows: [Window])? {
        let listed: [ListedSpace]
        var windows: [Window]
        switch reading {
        case .unavailable:
            return nil
        case .unreadable(let detail):
            capabilities[.spaceListing] = .unavailable(code: .spaceListUnreadable, detail: detail)
            return nil
        case .read(let readListed, let readWindows):
            listed = readListed.map { listed in
                var lent = listed
                if let own = listed.space.stableID, let identifier = lentIdentities[own] {
                    lent.space.stableID = identifier
                    lent.space.isStandIn = true
                }
                return lent
            }
            windows = readWindows
        }

        listedSpaces = listed
        displayIdentifierBySpaceID = Dictionary(
            listed.map { ($0.space.id, $0.displayIdentifier) }, uniquingKeysWith: { first, _ in first })
            .merging(displayIdentifierBySpaceID.filter { VirtualWorkspaces.workspace(ofSpaceID: $0.key) != nil }) { real, _ in real }

        windows = windows.map { window in
            window.title.isEmpty ? (titleCache.title(for: window.id).map(window.withTitle) ?? window) : window
        }
        let hiding = Set(hiddenWindowFollower.hidingWindows(in: windows, frontmostPid: source.frontmostPid(), source: source).map(\.id))
        windows = windows.map { hiding.contains($0.id) ? $0.withState(.hidesWithApp) : $0 }
        // A window the app keeps ordered out for later, on this space or another, is no window of the user's: listed as
        // minimized it showed a grey icon that no click could bring up (Keychain Access). About 13 µs a
        // window, asked only for those not on screen
        // macos-behavior: ordered-out-for-later
        windows = windows.filter { window in
            guard window.state == .minimized || window.state == .otherSpace else { return true }
            return source.isKeptOrderedOut(windowID: window.id) != true
        }
        scheduleTitleRefresh(for: windows, visibleSpaceIDs: Set(listed.filter { $0.space.isVisible }.map { $0.space.id }))
        titleCache.prune(keeping: Set(windows.map(\.id)))

        let spaces = listed.map { entry -> Space in
            let space = entry.space
            let onDisplay = listed.filter { $0.displayIdentifier == entry.displayIdentifier }
            return Space(
                id: space.id, index: space.index, label: space.label, type: space.type,
                display: space.display, hasFocus: space.hasFocus, isVisible: space.isVisible,
                stableID: space.stableID, displayPosition: entry.displayLocalIndex, displayIdentifier: entry.displayIdentifier,
                missionControlPosition: onDisplay.firstIndex { $0.space.id == space.id }.map { $0 + 1 },
                isStandIn: space.isStandIn)
        }
        return (spaces, windows)
    }

    /// Reads missing titles through Accessibility in the background (only if the window server
    /// withholds them) and asks for a refresh when new ones arrived.
    private func scheduleTitleRefresh(for windows: [Window], visibleSpaceIDs: Set<Int>) {
        guard !titleRefreshRunning,
              permissions.accessibilityGranted,
              !permissions.screenRecordingGranted,
              ProcessInfo.processInfo.systemUptime - lastTitleRefresh > 2 else {
            return
        }
        titleRefreshRunning = true
        lastTitleRefresh = ProcessInfo.processInfo.systemUptime

        let onVisibleSpace = windows.filter { visibleSpaceIDs.contains($0.space) }
        let visiblePids = Set(onVisibleSpace.map(\.pid))
        let cache = titleCache
        let api = self.api
        let displays = displayIdentifierBySpaceID
        let backgroundWindows = Self.otherSpaceTitleLookups(
            in: windows, visibleSpaceIDs: visibleSpaceIDs, limit: otherSpaceTitleLookupsPerRefresh,
            hasTitle: { cache.title(for: $0) != nil },
            showsTitles: { showsTitlesOnDisplay(displays[$0]) })
            .map { (id: $0.id, pid: $0.pid) }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var found = AXTitleReader.readListedTitles(pids: visiblePids, api: api)
            for window in backgroundWindows {
                if let title = AXTitleReader.readTitle(windowID: window.id, pid: window.pid, api: api) {
                    found[window.id] = title
                }
            }
            let changed = cache.update(found)
            DispatchQueue.main.async {
                guard let self else { return }
                self.titleRefreshRunning = false
                if changed {
                    self.invalidateSnapshot()
                    self.titlesChanged?()
                }
            }
        }
    }

    /// The windows on other spaces whose titles one refresh looks up: those without a title yet, on a display whose menu
    /// bar shows titles
    static func otherSpaceTitleLookups(
        in windows: [Window], visibleSpaceIDs: Set<Int>, limit: Int,
        hasTitle: (Int) -> Bool, showsTitles: (_ space: Int) -> Bool
    ) -> [Window] {
        Array(windows
            .filter { !visibleSpaceIDs.contains($0.space) && !hasTitle($0.id) && showsTitles($0.space) }
            .prefix(limit))
    }

    /// One pseudo-space containing all on-screen windows (no real space information available).
    private func buildFallbackSnapshot() -> (spaces: [Space], windows: [Window]) {
        let pseudoSpace = ListedSpace(
            space: Space(
                id: spaceId, index: 1, label: "", type: .float, display: 1, hasFocus: true, isVisible: true),
            displayIdentifier: "",
            displayLocalIndex: 1)
        let windows = WindowMapping.buildWindows(
            infos: source.onScreenWindowInfos(),
            spaces: [pseudoSpace],
            spaceIDsForWindow: { _ in [self.spaceId] },
            frontmostPid: source.frontmostPid(),
            ownPid: Int(ProcessInfo.processInfo.processIdentifier),
            isRegularApp: { source.isRegularApplication(pid: $0) },
            isHelperWindow: { id, level in
                !source.isTopLevel(windowID: id, ignoringCycle: level == WindowMapping.belowNormalLevel)
            })
        let space = Space(
            id: spaceId, index: 1, label: "", type: .float, display: 1, hasFocus: true, isVisible: true)
        return ([space], windows)
    }
}

// MARK: - Workspaces

extension NativeManager {
    /// Workspaces in place of the desktops (`VirtualWorkspaces`); starts what makes the screen match them: parking,
    /// bringing windows from other desktops, showing the workspace of a parked window that got the focus
    private func virtualize(_ real: (spaces: [Space], windows: [Window])) -> (spaces: [Space], windows: [Window]) {
        let presented = workspaces.present(spaces: real.spaces, windows: real.windows) { window in
            guard let edges = displayIdentifierBySpaceID[window.space].flatMap(ScreenGeometry.edges(forDisplayIdentifier:)) else {
                return true
            }
            return VirtualWorkspaces.isParked(window.cgFrame, edges: edges)
        }
        for space in presented.spaces {
            if let display = space.displayIdentifier { displayIdentifierBySpaceID[space.id] = display }
        }
        focusHistory.record(presented.windows)
        if !presented.actions.isEmpty { reconcile(presented.actions, windows: real.windows) }
        return (presented.spaces, presented.windows)
    }

    /// Carries out what a read found; a batch found meanwhile waits for the next read. Each step checks again on a
    /// fresh read, as the read that found it may be older than a change that ran since
    private func reconcile(_ actions: [VirtualWorkspaces.Action], windows: [Window]) {
        guard !reconciling else { return }
        reconciling = true
        Task {
            defer { reconciling = false }
            try? await serially {
                for case .show(let workspace) in actions where !self.workspaces.isShown(workspace) {
                    if let display = self.workspaces.home[workspace] ?? self.focusedDisplay() {
                        await self.showWorkspace(workspace, on: display)
                        return
                    }
                }
                let parking = actions.compactMap { action -> Int? in
                    if case .park(let id) = action { return id }
                    return nil
                }
                if !parking.isEmpty { await self.park(parking) }
                let returning = actions.compactMap { action -> Int? in
                    if case .bringBack(let id) = action { return id }
                    return nil
                }
                if !returning.isEmpty { await self.bringBack(windows: returning) }
                let gathering = windows.filter { actions.contains(.gather(window: $0.id)) && !self.gatherTried.contains($0.id) }
                if !gathering.isEmpty { await self.gather(gathering) }
            }
        }
    }

    /// Runs workspace changes one at a time, each on a fresh read: they move windows, and two at once would act on frames
    /// the other one is changing (a window parked twice lost the frame it had)
    private func serially(_ work: @escaping () async throws -> Void) async throws {
        let previous = workspaceWork
        let task = Task { () async throws -> Void in
            await previous?.value
            self.invalidateSnapshot()
            try await work()
        }
        workspaceWork = Task { _ = try? await task.value }
        try await task.value
    }

    /// Shows a workspace on a display: the windows of the one shown there are parked, its own come back where they
    /// were
    /// - Returns: The window to focus there: its last active one, else its frontmost
    @discardableResult
    private func showWorkspace(_ workspace: Int, on display: String) async -> Int? {
        let current = await snapshotOffMainThread()
        let before = workspaces.show(workspace, on: display)
        var frames: [Int: CGRect] = [:]
        for window in current.windows where !window.isSticky && window.state == .shown {
            guard let assigned = workspaces.assignment[window.id],
                  let edges = displayIdentifierBySpaceID[window.space].flatMap(ScreenGeometry.edges(forDisplayIdentifier:)) else { continue }
            let isParked = VirtualWorkspaces.isParked(window.cgFrame, edges: edges)
            if assigned == workspace {
                // Where it was; one parked without a frame comes into the middle of the display
                let saved = workspaces.parked.removeValue(forKey: window.id)
                if saved != nil || isParked { frames[window.id] = frame(saved ?? window.cgFrame, on: display) }
            } else if assigned == before, !isParked {
                workspaces.parked[window.id] = window.cgFrame
                frames[window.id] = VirtualWorkspaces.parkingFrame(for: window.cgFrame, edges: edges)
            }
        }
        if !frames.isEmpty { _ = try? await applyFrames(frames) }
        Logger(subsystem: "com.quantor.TilingBud", category: "switch")
            .info("workspace \(workspace, privacy: .public) shown, \(frames.count, privacy: .public) windows moved")
        workspacesChanged()
        return lastWindow(onSpace: VirtualWorkspaces.spaceID(of: workspace))?.windowID
            ?? current.windows.first { workspaces.assignment[$0.id] == workspace && $0.state == .shown && !$0.isSticky }?.id
    }

    /// Parks windows whose workspace is not shown
    private func park(_ ids: [Int]) async {
        var frames: [Int: CGRect] = [:]
        for window in await snapshotOffMainThread().windows where ids.contains(window.id) && window.state == .shown {
            guard let workspace = workspaces.assignment[window.id], !workspaces.isShown(workspace),
                  let edges = displayIdentifierBySpaceID[window.space].flatMap(ScreenGeometry.edges(forDisplayIdentifier:)),
                  !VirtualWorkspaces.isParked(window.cgFrame, edges: edges) else { continue }
            workspaces.parked[window.id] = window.cgFrame
            frames[window.id] = VirtualWorkspaces.parkingFrame(for: window.cgFrame, edges: edges)
        }
        guard !frames.isEmpty else { return }
        _ = try? await applyFrames(frames)
        workspacesChanged()
    }

    /// Brings windows of shown workspaces back from their parking place: where they were, or into the middle of the
    /// display when that was lost
    private func bringBack(windows ids: [Int]) async {
        var frames: [Int: CGRect] = [:]
        for window in await snapshotOffMainThread().windows where ids.contains(window.id) && window.state == .shown {
            guard let workspace = workspaces.assignment[window.id], let display = workspaces.display(showing: workspace),
                  let edges = displayIdentifierBySpaceID[window.space].flatMap(ScreenGeometry.edges(forDisplayIdentifier:)),
                  VirtualWorkspaces.isParked(window.cgFrame, edges: edges) else { continue }
            frames[window.id] = frame(workspaces.parked.removeValue(forKey: window.id) ?? window.cgFrame, on: display)
        }
        guard !frames.isEmpty else { return }
        _ = try? await applyFrames(frames)
        workspacesChanged()
    }

    /// Puts windows into a workspace: parked when it is not shown, in view on its display when it is
    private func assign(_ windows: [Window], toSpace spaceId: Int) async throws {
        guard let workspace = VirtualWorkspaces.workspace(ofSpaceID: spaceId), workspaces.ids.contains(workspace) else {
            throw TilingManagerError.invalidTarget("Space \(spaceId) does not exist")
        }
        if let sticky = windows.first(where: \.isSticky) {
            throw TilingManagerError.invalidTarget("Window \(sticky.id) is on all spaces")
        }
        for window in windows { workspaces.assignment[window.id] = workspace }
        if let display = workspaces.display(showing: workspace) {
            let ids = Set(windows.map(\.id))
            var frames: [Int: CGRect] = [:]
            for window in await snapshotOffMainThread().windows where ids.contains(window.id) {
                let placed = frame(workspaces.parked.removeValue(forKey: window.id) ?? window.cgFrame, on: display)
                if placed != window.cgFrame { frames[window.id] = placed }
            }
            if !frames.isEmpty { _ = try? await applyFrames(frames) }
        } else {
            await park(windows.map(\.id))
        }
        workspacesChanged()
    }

    /// Brings windows from other desktops to the one shown on their display. Only the bridged move does this without
    /// showing that desktop; where it is missing the windows stay where they are
    private func gather(_ windows: [Window]) async {
        gatherTried.formUnion(windows.map(\.id))
        for (display, group) in Dictionary(grouping: windows, by: { displayIdentifierBySpaceID[$0.space] ?? "" }) {
            guard let target = listedSpaces.first(where: {
                $0.displayIdentifier == display && $0.space.isVisible && $0.displayLocalIndex != nil
            }) else { continue }
            await moveQuietly(group, to: target)
        }
        workspacesChanged()
    }

    /// A frame on the display: where it was, or in the middle of the display's usable area when it was on another one
    private func frame(_ frame: CGRect, on display: String) -> CGRect {
        guard let usable = ScreenGeometry.usableArea(forDisplayIdentifier: display),
              !usable.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return frame }
        let width = min(frame.width, usable.width), height = min(frame.height, usable.height)
        return CGRect(x: usable.midX - width / 2, y: usable.midY - height / 2, width: width, height: height)
    }

    /// The display with the focus, named as in the space list
    private func focusedDisplay() -> String? {
        let focused = source.focusedDisplayIdentifier() ?? ""
        return listedSpaces.first { $0.displayIdentifier.caseInsensitiveCompare(focused) == .orderedSame }?.displayIdentifier
            ?? listedSpaces.first(where: \.space.hasFocus)?.displayIdentifier
            ?? listedSpaces.first?.displayIdentifier
    }

    /// The workspaces changed: read again and tell the store
    private func workspacesChanged() {
        invalidateSnapshot()
        coalescer?.signal()
    }

    /// Brings every parked window back to where it was, before quitting: nothing would show them afterwards. The
    /// workspace of each window is kept for the next launch
    func revealAllWorkspaces() async {
        try? await serially {
            var frames: [Int: CGRect] = [:]
            for window in await self.snapshotOffMainThread().windows where window.state == .shown {
                guard let display = self.displayIdentifierBySpaceID[window.space],
                      let edges = ScreenGeometry.edges(forDisplayIdentifier: display),
                      VirtualWorkspaces.isParked(window.cgFrame, edges: edges) else { continue }
                frames[window.id] = self.frame(self.workspaces.parked[window.id] ?? window.cgFrame, on: display)
            }
            self.workspaces.parked = [:]
            if !frames.isEmpty { _ = try? await self.applyFrames(frames) }
        }
    }
}
