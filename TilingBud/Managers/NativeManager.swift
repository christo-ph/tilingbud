// SPDX-License-Identifier: GPL-3.0-or-later
//
//  NativeManager.swift
//  TilingBud
//
//  TilingManagerProtocol without an external window manager: spaces and windows from the window
//  server (private SkyLight functions through `Managers/Native/`), control through Accessibility.
//  Window titles come from the window server with Screen Recording, otherwise through Accessibility (slower).
//  What depends on whose spaces they are (switching, moving windows between spaces, creating and removing spaces)
//  is the space provider's.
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

    /// Moves a space to a display at an index directly, without Mission Control; nil leaves only Mission Control
    typealias DirectSpaceMove = NativeSpaces.DirectSpaceMove

    /// Spaces of the last real snapshot with their display and position
    private var listedSpaces: [ListedSpace] = []

    /// The spaces of the space mode: listing, switching, moving windows between them, creating and removing them
    private let spaces: SpaceProvider
    /// Whose spaces this session works on; a change in the file applies at the next start
    let spaceMode: SpaceMode
    /// Windows that workspaces of TilingBud's own left parked (their session crashed, or the space mode changed since),
    /// put back after the first listing
    private var leftParked: WorkspaceMemory?

    /// Decides which windows float (never tiled): floating apps, rules and per-window toggles
    let floatingPolicy = FloatingPolicy()

    /// Called before TilingBud switches to a space that is not shown, with the space and the window that will get
    /// the focus there (nil: the focus stays where it is, or macOS chooses), so the menu bar and the borders show the
    /// switch at once instead of after macOS reported it
    var onSpaceSwitchStarting: ((_ spaceID: Int, _ focusWindowID: Int?) -> Void)? {
        get { spaces.onSpaceSwitchStarting }
        set { spaces.onSpaceSwitchStarting = newValue }
    }
    /// Called after every `onSpaceSwitchStarting` once the switch is over, also when it failed, and the focus is given
    var onSpaceSwitchEnded: (() -> Void)? {
        get { spaces.onSpaceSwitchEnded }
        set { spaces.onSpaceSwitchEnded = newValue }
    }
    /// Called when several switches in a row did not arrive (macOS does not switch, often because it is busy)
    var onSpaceSwitchTrouble: (() -> Void)? {
        get { spaces.onSpaceSwitchTrouble }
        set { spaces.onSpaceSwitchTrouble = newValue }
    }

    /// The pointer follows the focus to another display (`[tiling] mouse_follows_focus`): a switch there leaves it on
    /// that display instead of putting it back where it was
    var pointerFollowsFocus: Bool {
        get { spaces.pointerFollowsFocus }
        set { spaces.pointerFollowsFocus = newValue }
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

    /// Brings windows to the front; tests inject a recording fake
    private let focuser: WindowFocusing

    /// Focus order and the window last focused per space; reports focus changes
    let focusHistory = SpaceFocusHistory()

    /// Accessibility state; operations that need it fail with a permission error without it
    private let permissions: PermissionMonitor

    /// Status of each capability: those the space provider decides, and the others; real-space listing is downgraded if
    /// the data turns out unusable
    internal var capabilities: [Capability: CapabilityStatus] {
        ownCapabilities.merging(spaces.capabilities) { _, decidedBySpaces in decidedBySpaces }
    }
    private var ownCapabilities: [Capability: CapabilityStatus]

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
    ///   - spaceMode: The Mission Control spaces or workspaces of TilingBud's own, for the whole session
    ///   - workspaceMemory: Where the workspaces are kept across restarts; nil keeps them for the session (tests)
    ///   - displayEdges: The edges of a display that windows of hidden workspaces are parked against; nil reads the screens
    init(
        api: SkyLightAPI = .system,
        source: WindowServerSource? = nil,
        focuser: WindowFocusing? = nil,
        moveStrategies: [WindowMoveStrategy]? = nil,
        appMoveStrategy: WindowMoveStrategy? = nil,
        versionProfile: MacOSVersionProfile = .current,
        switchDriver: SpaceSwitchDriver? = nil,
        spaceEditor: SpaceEditing? = nil,
        moveVerificationTimeout: Duration = .milliseconds(600),
        focusTiming: FocusTiming = FocusTiming(),
        permissions: PermissionMonitor? = nil,
        frameControl: (@Sendable (_ windowID: Int, _ pid: Int) -> WindowFrameControl?)? = nil,
        spaceEditingRecord: UserDefaults = .standard,
        directSpaceMove: DirectSpaceMove? = { SkyLightAPI.system.performBridgedSpaceMove(spaceID: $0, toDisplay: $1, index: $2) },
        spaceMode: SpaceMode = .native,
        workspaceMemory: WorkspaceMemory? = nil,
        displayEdges: ((String) -> DisplayEdges?)? = nil
    ) {
        self.api = api
        self.makeFrameControl = frameControl ?? { id, pid in AXFrameControl(windowID: id, pid: pid, api: api) }
        let source = source ?? SystemWindowServer(api: api)
        self.source = source
        let focuser = focuser ?? SystemWindowFocuser(api: api)
        self.focuser = focuser
        self.focusTiming = focusTiming
        self.hasFocus = { window in
            source.frontmostPid() == window.pid
                && AXWindowAccess.focusedWindowID(pid: window.pid, api: api) == window.id
        }
        let permissions = permissions ?? .shared
        self.permissions = permissions
        var statuses = NativeCapabilities.evaluate(api: api)
        NativeCapabilities.applySelfTest(
            to: &statuses, source: source, ownPid: Int(ProcessInfo.processInfo.processIdentifier))
        ownCapabilities = statuses.filter { !Capability.decidedBySpaces.contains($0.key) }
        self.spaceMode = spaceMode
        switch spaceMode {
        case .native:
            spaces = NativeSpaces(
                api: api, source: source, focuser: focuser, focusHistory: focusHistory, permissions: permissions,
                versionProfile: versionProfile, statuses: statuses, moveStrategies: moveStrategies, appMoveStrategy: appMoveStrategy,
                switchDriver: switchDriver, spaceEditor: spaceEditor, moveVerificationTimeout: moveVerificationTimeout,
                spaceTimeout: focusTiming.spaceTimeout, spaceEditingRecord: spaceEditingRecord, directSpaceMove: directSpaceMove)
            if let workspaceMemory, !workspaceMemory.state.store.keptFrames.isEmpty { leftParked = workspaceMemory }
        case .virtual:
            spaces = VirtualSpaces(
                focuser: focuser, focusHistory: focusHistory, permissions: permissions, memory: workspaceMemory ?? WorkspaceMemory(file: nil),
                displayEdges: displayEdges ?? { ScreenGeometry.edges(forDisplayIdentifier: $0) },
                desktopWindow: { SystemSpaceSwitchDriver.desktopWindow(ofDisplay: $0, in: source) },
                isMouseDown: { NSEvent.pressedMouseButtons & 1 != 0 },
                pressTarget: { [api] focusedPid in Self.pressTarget(askingApp: focusedPid, api: api) },
                // macos-behavior: on-screen-list-front-to-back
                windowsFrontToBack: { source.onScreenWindowInfos().compactMap { $0[kCGWindowNumber as String] as? Int } })
        }
        spaces.host = self
        NativeCapabilities.logStatus(capabilities, api: api, profile: versionProfile)
    }

    /// What a press of the left mouse button a moment ago reached, read when the focus moves: from the window server
    /// (time since the last press, the pointer) and Accessibility (where a click at the pointer goes), not from the
    /// order in which TilingBud's own mouse events and the focus report arrive
    ///
    /// - Parameter pid: The app that took the focus, asked what it has at the pointer when nothing answers there or a
    ///   window of a process without Dock icon or menu covers it
    private static func pressTarget(askingApp pid: Int, api: SkyLightAPI) -> PressTarget? {
        let since = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        guard since < VirtualSpaces.ownFocusEcho / .seconds(1), let point = CGEvent(source: nil)?.location else { return nil }
        guard !FocusFollowsMouse.ownWindowTakesPointer() else {
            pressLogger.info("press \(since, format: .fixed(precision: 2), privacy: .public) s ago: a TilingBud window is under the pointer")
            return nil
        }
        // macos-behavior: cursor-indicator-at-pointer
        let reached = AXWindowAccess.clickTarget(at: point, api: api).flatMap { target in
            NSRunningApplication(processIdentifier: pid_t(target.pid))?.activationPolicy == .prohibited ? nil : target
        }
        guard let target = reached ?? AXWindowAccess.clickTarget(at: point, inApp: pid, api: api) else {
            pressLogger.info("press \(since, format: .fixed(precision: 2), privacy: .public) s ago at (\(Int(point.x), privacy: .public), \(Int(point.y), privacy: .public)): Accessibility tells nothing there")
            return nil
        }
        return target.windowID.map(PressTarget.window) ?? .app(pid: target.pid)
    }

    /// The single pseudo space that all windows are reported on.
    private let spaceId = 1

    // MARK: - Query Methods

    func querySnapshot() async throws -> SpaceSnapshot {
        let built = await snapshotOffMainThread()
        return SpaceSnapshot(spaces: built.spaces, windows: built.windows)
    }

    // MARK: - Control Methods

    func switchToSpace(index: Int) async throws {
        try await spaces.switchToSpace(index: index)
    }

    /// Mission Control closed without a choice can leave an app in front with no focused window (27.0.1, seen after
    /// iTerm2 had the focus, also without TilingBud)
    // macos-behavior: mission-control-exit-focus
    func restoreFocus() async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        invalidateSnapshot()
        let current = await snapshotOffMainThread()
        guard !current.windows.contains(where: \.hasFocus), let space = current.spaces.first(where: \.hasFocus),
              let last = spaces.lastWindow(onSpace: space.id) else { return }
        try? focuser.focus(FocusRequest(windowID: last.windowID, pid: last.pid, onOtherSpace: false,
                                        originSpaceID: nil, originFrontPid: nil))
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
        if onOtherSpace {
            try await spaces.focusOnOtherSpace(window, origin: originSpace, generation: generation)
            return
        }

        try focuser.focus(FocusRequest(
            windowID: window.id,
            pid: window.pid,
            onOtherSpace: false,
            originSpaceID: originSpace?.id,
            originFrontPid: source.frontmostPid()))
        invalidateSnapshot()
        // Some apps hand the focus to another of their windows a moment after they are fronted
        try await repeatFocusUntilItHolds(window, generation: generation)
    }

    /// Focuses the window again after each pause until it has the focus or a newer focus request started. Apps settle
    /// their main window a moment after a space change, and some hand the focus to another of their windows after
    /// being fronted (UTM to its virtual machine's window, 26.6.2, 2026-09-29).
    // macos-behavior: app-picks-its-own-key-window
    func repeatFocusUntilItHolds(_ window: Window, generation: Int) async throws {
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
        guard await snapshotOffMainThread().windows.contains(where: { $0.id == id }) else { throw TilingManagerError.windowNotFound }
        try await spaces.move(windowIDs: [id], toSpace: spaceId, follow: follow)[id].map { result in
            if case .failed(let reason) = result { throw TilingManagerError.operationFailed(.verbatim(reason)) }
        }
    }

    func moveApplicationWindows(pid: Int, toSpace spaceId: Int) async throws -> [Int: WindowMoveResult] {
        let ids = await snapshotOffMainThread().windows.filter { $0.pid == pid && !$0.isSticky }.map(\.id)
        guard !ids.isEmpty else { throw TilingManagerError.windowNotFound }
        return try await spaces.move(windowIDs: ids, toSpace: spaceId, follow: false)
    }

    // MARK: - Windows that hide with their app

    /// Moves the windows that hide with their app to the space shown on their display, so their app shows them there
    /// when it becomes active (a click, Cmd-Tab) instead of switching the display to their old space.
    func letHiddenWindowsGoAlong(in snapshot: SpaceSnapshot) async {
        await spaces.letHiddenWindowsGoAlong(in: snapshot)
    }

    /// Whether quitting has to put back windows of workspaces that are not shown
    var hasParkedWindows: Bool { spaces.hasParkedWindows }

    /// Per display (UUID), the Mission Control desktops the spaces leave unused (only workspaces leave any)
    var unusedDesktops: [String: Int] { spaces.unusedDesktops }

    /// Mission Control is open: workspaces park and put back no window until it closes
    var missionControlIsOpen: Bool {
        get { spaces.missionControlIsOpen }
        set { spaces.missionControlIsOpen = newValue }
    }

    /// Puts back every window parked for a workspace that is not shown
    func putWindowsBack() async {
        await spaces.putWindowsBack()
    }

    // MARK: - Capability state

    /// The status of scrolling rows by swipe, from `RowSwipe` when its event tap is created or refused; logged when it
    /// changes
    func recordRowSwipe(_ status: CapabilityStatus) {
        guard ownCapabilities[.rowSwipe] != status else { return }
        ownCapabilities[.rowSwipe] = status
        Self.capabilityLogger.info("rowSwipe: \(status.code?.rawValue ?? "", privacy: .public) on macOS \(MacOSVersion.current.description, privacy: .public)")
    }

    private static let capabilityLogger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")
    private static let pressLogger = Logger(subsystem: "com.quantor.TilingBud", category: "workspaces")

    /// Needs of the fixed features plus those of moving windows between spaces
    var requirementNeeds: [SystemRequirements.Need] {
        SystemRequirements.fixedNeeds + spaces.moveNeeds
    }

    // MARK: - Space management

    func createSpace(onDisplay displayPosition: Int?) async throws -> Int {
        try await spaces.createSpace(onDisplay: displayPosition)
    }

    func destroySpace(id: Int) async throws {
        try await spaces.destroySpace(id: id)
    }

    func moveSpace(id: Int, toDisplay identifier: String) async throws {
        try await spaces.moveSpace(id: id, toDisplay: identifier)
    }

    func moveSpace(id: Int, toPosition position: Int) async throws {
        try await spaces.moveSpace(id: id, toPosition: position)
    }

    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {
        spaces.lendIdentity(stableID, toSpace: ownStableID)
    }

    /// Offers the Mission Control way again after it failed on this macOS build.
    func retrySpaceEditing() {
        spaces.retrySpaceEditing()
    }

    // MARK: - Window properties

    var windowPropertyStatuses: [WindowProperty: CapabilityStatus] {
        [
            .onAllSpaces: spaces.onAllSpacesStatus,
            .alwaysOnTop: api.setFrontProcessWithOptions != nil && api.getProcessForPID != nil
                // macOS lets only the window's own app (or the Dock, with SIP partly off) change its level
                ? .unavailable(code: .alwaysOnTopForeignWindow,
                               advice: "macOS keeps only an app's own windows on top; TilingBud cannot do it for other apps")
                : .unavailable(code: .missingFrontProcess)
        ]
    }

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        try await spaces.setApplicationOnAllSpaces(pid: pid, enabled: enabled, restoreSpaceID: restoreSpaceID)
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
        guard ownCapabilities[.tiling]?.isAvailable == true else { throw TilingManagerError.unsupported }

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
        guard ownCapabilities[.windowSpaceMapping]?.code == .selfTestNoMappedWindow else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastWindowMappingTest, now - last < 5 { return }
        lastWindowMappingTest = now
        var statuses = NativeCapabilities.evaluate(api: api)
        NativeCapabilities.applySelfTest(
            to: &statuses, source: source, ownPid: Int(ProcessInfo.processInfo.processIdentifier))
        guard let status = statuses[.windowSpaceMapping], status.isAvailable else { return }
        ownCapabilities[.windowSpaceMapping] = status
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

    private var listsSpaces: Bool { ownCapabilities[.spaceListing]?.isAvailable == true }

    private var mapsWindows: Bool { ownCapabilities[.windowSpaceMapping]?.isAvailable == true }

    private func freshSnapshot() -> (spaces: [Space], windows: [Window])? {
        guard let cached = cachedSnapshot, ProcessInfo.processInfo.systemUptime - cached.time < snapshotLifetime else { return nil }
        return (cached.spaces, cached.windows)
    }

    private func finishSnapshot(_ reading: SnapshotReader.Reading, started: ContinuousClock.Instant) -> (spaces: [Space], windows: [Window]) {
        let real = buildRealSnapshot(from: reading)
        let built = real ?? buildFallbackSnapshot()
        if let memory = leftParked, let real {
            leftParked = nil
            Task { await putBack(leftBy: memory, windows: real.windows) }
        }
        Responsiveness.shared.record(ContinuousClock.now - started, for: .snapshot)
        cachedSnapshot = (built.spaces, built.windows, ProcessInfo.processInfo.systemUptime)
        focusHistory.record(built.windows)
        return built
    }

    /// Puts back the windows that workspaces left parked and forgets where they were; which workspace each belongs to
    /// stays for the next session with them
    private func putBack(leftBy memory: WorkspaceMemory, windows: [Window]) async {
        var state = memory.state
        let frames = state.restored(for: windows.map {
            WorkspaceWindow(id: $0.id, app: $0.app, title: $0.title, frame: $0.cgFrame)
        }).keptFrames
        state.store.keptFrames = [:]
        memory.rememberNow(state)
        _ = try? await applyFrames(frames)
    }

    /// Real spaces with windows mapped to them, or nil if the data cannot be used.
    private func buildRealSnapshot(from reading: SnapshotReader.Reading) -> (spaces: [Space], windows: [Window])? {
        let listed: [ListedSpace]
        var windows: [Window]
        switch reading {
        case .unavailable:
            return nil
        case .unreadable(let detail):
            ownCapabilities[.spaceListing] = .unavailable(code: .spaceListUnreadable, detail: detail)
            return nil
        case .read(let readListed, let readWindows):
            (listed, windows) = spaces.present(readListed, windows: readWindows)
        }

        listedSpaces = listed
        displayIdentifierBySpaceID = Dictionary(
            listed.map { ($0.space.id, $0.displayIdentifier) }, uniquingKeysWith: { first, _ in first })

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

extension NativeManager: SpaceHost {
    func currentSnapshot() async -> (spaces: [Space], windows: [Window]) {
        await snapshotOffMainThread()
    }

    func snapshotChanged() {
        invalidateSnapshot()
    }

    func place(_ frames: [Int: CGRect]) async {
        _ = try? await applyFrames(frames)
    }
}
