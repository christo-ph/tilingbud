// SPDX-License-Identifier: GPL-3.0-or-later
//
//  VirtualSpaces.swift
//  TilingBud
//
//  Workspaces of TilingBud's own as the space provider (`spaces = "virtual"`): each display keeps the one Mission
//  Control space it shows, and TilingBud shows one of its workspaces there. The windows of the other workspaces wait at
//  a lower corner of their display with a sliver in view. Switching, moving windows and creating or removing
//  workspaces change the workspace store and then the frames to match it: a window is parked because its workspace is
//  not shown, never because of where it is.
//

import CoreGraphics
import Foundation
import os

/// What a press of the left mouse button reached
enum PressTarget: Equatable {
    case window(Int)
    /// An element of the app outside any window: Finder's desktop
    case app(pid: Int)
}

/// Where the windows of a workspace that is not shown wait
nonisolated enum WorkspaceParking {
    /// What stays in view of a parked window: 1 pt at the side, 32 pt at the bottom, as the `scroll` layout parks its
    /// columns; macOS pulls a window with less in view back
    // macos-behavior: offscreen-clamp
    static let strip = ScrollLayout.parkedStrip

    /// How far a parked window may be from its place and still count as parked (Accessibility rounds)
    static let tolerance: CGFloat = 2

    /// A window of the given size parked in the lower right corner of a display, or in the lower left when only the
    /// right side has a neighbouring display
    static func parkedFrame(size: CGSize, edges: DisplayEdges) -> CGRect {
        let parksLeft = edges.neighbours.contains(.right) && !edges.neighbours.contains(.left)
        let x = parksLeft ? edges.screen.minX + strip.width - size.width : edges.screen.maxX - strip.width
        return CGRect(x: x, y: edges.screen.maxY - strip.height, width: size.width, height: size.height)
    }

    /// A frame on a display: as it is while it is in view there, else centred on it at most the display's size
    static func onDisplay(_ frame: CGRect, edges: DisplayEdges) -> CGRect {
        let screen = edges.screen
        guard !frame.intersects(screen) || isInCorner(frame, edges: edges) else { return frame }
        let size = CGSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        return CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Whether no more of a window than the strip is in view at a side of the display. macOS may keep a parked window
    /// higher than asked (above a Dock at the bottom), which leaves the same strip in view.
    // macos-behavior: offscreen-clamp
    static func isParked(_ frame: CGRect, edges: DisplayEdges) -> Bool {
        frame.minX >= edges.screen.maxX - strip.width - tolerance || frame.maxX <= edges.screen.minX + strip.width + tolerance
    }

    /// Whether a window waits in a lower corner as a parked one does; the `scroll` layout parks its columns at the sides
    /// at their height
    // macos-behavior: offscreen-clamp
    static func isInCorner(_ frame: CGRect, edges: DisplayEdges) -> Bool {
        isParked(frame, edges: edges) && frame.minY > edges.screen.midY
    }
}

final class VirtualSpaces: SpaceProvider {

    weak var host: SpaceHost?

    private let focuser: WindowFocusing
    private let focusHistory: SpaceFocusHistory
    private let permissions: PermissionMonitor
    private let memory: WorkspaceMemory
    /// The edges of a display to park windows against, by display UUID
    private let displayEdges: (String) -> DisplayEdges?
    /// The window that gives a display the focus while it shows no window: Finder's desktop there
    private let desktopWindow: (String) -> (id: Int, pid: Int)?

    private var store = WorkspaceStore()
    /// Whether the store was taken from the memory, which happens at the first listing
    private var restoredFromMemory = false
    /// The displays of the last listing, the main display first
    private var displays: [WorkspaceDisplay] = []
    /// The workspaces of the last listing
    private var listed: [ListedSpace] = []
    /// Per display, the Mission Control desktop its workspaces live on: the one it shows, or while a full-screen space
    /// covers it, the one it showed before
    private var workspaceDesktops: [String: Int] = [:]
    /// Displays whose desktop a full-screen space covers
    private var coveredDisplays: Set<String> = []
    /// Windows a listing left out, with their workspace and kept frame: macOS leaves a window out while it goes into
    /// full screen, and it comes back with the same ID. Window IDs are not used again while the user is logged in, so the
    /// entries of closed windows stay, a few bytes each.
    private var leftOut: [Int: (workspace: Int, kept: CGRect?)] = [:]
    /// Mission Control is open: windows are neither parked nor put back meanwhile, as removing a desktop there moves its
    /// windows onto another one; once it closes, the frames are matched
    var missionControlIsOpen = false {
        didSet {
            guard oldValue, !missionControlIsOpen else { return }
            host?.snapshotChanged()
            Task { _ = await host?.currentSnapshot() }
        }
    }
    /// Per display, the Mission Control desktops it does not show: workspaces live on the shown one only
    private(set) var unusedDesktops: [String: Int] = [:]
    /// The windows of the last listing that belong to workspaces, as the window server reports them
    private var windows: [Window] = []
    /// When each window was last placed, so a listing read meanwhile does not count it as moved by its app
    private var placedAt: [Int: ContinuousClock.Instant] = [:]
    /// When each parked window was parked again after its app moved it, within the last `reparkSpan`
    private var reparks: [Int: [ContinuousClock.Instant]] = [:]
    /// Windows to park although they have a kept frame: macOS moved them to another display when theirs went away
    private var awayFromHome: Set<Int> = []
    /// The change that runs or was asked for last; the next one waits for it
    private var lastChange: Task<Void, Never>?
    /// Changes asked for and not done yet; a focus seen meanwhile may be one TilingBud caused
    private var pendingChanges = 0
    /// A listing asked for once a focus on a window parked just now can no longer be TilingBud's
    private var focusRecheck: Task<Void, Never>?
    /// The window that had the focus when a switch parked it. It keeps the focus while the workspace shown has no window
    /// and no desktop to take it, which is no focus from outside; a focus that moved on and comes back is one.
    private var focusLeftBehind: Int?
    /// Identities lent to desktops that stand in for the first space of a display that went away, by the desktop's own
    private var lentIdentities: [String: String] = [:]
    /// The window that had the focus at the last listing, to tell an app that hands the focus on from a window that
    /// closed
    private var lastFocus: (id: Int, pid: Int)?
    /// The app TilingBud gave the focus last, and when: an app activated that way may put one of its own windows in
    /// front (Finder its last window when its desktop is focused), which is no focus from outside
    private var ownFocus: (pid: Int, at: ContinuousClock.Instant)?
    /// How long an app TilingBud focused, or a press, may still move the focus to one of its windows
    static let ownFocusEcho: Duration = .milliseconds(1500)

    /// How often a parked window is parked again within `reparkSpan` before it is taken into the shown workspace
    static let reparkLimit = 3
    /// How far back the re-parks of a window count: an app that moves its window back once in a while, as after a wake,
    /// does not keep it on screen
    var reparkSpan: Duration = .seconds(10)
    /// How long after a placement a listing may still show the window where it was, and with the focus it had (macOS
    /// reports a new front process up to about a second late)
    var placementEcho: Duration = .seconds(1)

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "workspaces")

    let capabilities: [Capability: CapabilityStatus] = [
        .spaceSwitching: .available(mechanism: .spacesVirtual),
        .spaceManagement: .available(mechanism: .spacesVirtual),
        .windowMove: .available(mechanism: .spacesVirtual)
    ]
    /// Moving windows between workspaces needs Accessibility only, which the fixed needs hold
    let moveNeeds: [SystemRequirements.Need] = []
    /// A workspace holds each window once; a window on every workspace is not offered
    let onAllSpacesStatus = CapabilityStatus.unavailable(code: .allSpacesVirtual)

    var onSpaceSwitchStarting: ((_ spaceID: Int, _ focusWindowID: Int?) -> Void)?
    var onSpaceSwitchEnded: (() -> Void)?
    /// A switch only moves windows, so it never fails to arrive the way a Mission Control switch can
    var onSpaceSwitchTrouble: (() -> Void)?
    /// A switch never moves the pointer
    var pointerFollowsFocus = false

    /// Whether the left mouse button is down
    private let isMouseDown: () -> Bool
    /// What a press of the left mouse button reached a moment ago, asking the app with the given pid when something
    /// without a Dock icon covers it; nil without a press or when it cannot be told
    private let pressTarget: (Int) -> PressTarget?
    /// The IDs of the windows on screen, front to back; the listing is not in that order
    private let windowsFrontToBack: () -> [Int]

    init(focuser: WindowFocusing, focusHistory: SpaceFocusHistory, permissions: PermissionMonitor,
         memory: WorkspaceMemory, displayEdges: @escaping (String) -> DisplayEdges?,
         desktopWindow: @escaping (String) -> (id: Int, pid: Int)?, isMouseDown: @escaping () -> Bool = { false },
         pressTarget: @escaping (Int) -> PressTarget? = { _ in nil }, windowsFrontToBack: @escaping () -> [Int] = { [] }) {
        self.focuser = focuser
        self.focusHistory = focusHistory
        self.permissions = permissions
        self.memory = memory
        self.displayEdges = displayEdges
        self.desktopWindow = desktopWindow
        self.isMouseDown = isMouseDown
        self.pressTarget = pressTarget
        self.windowsFrontToBack = windowsFrontToBack
    }

    // MARK: - Listing

    func present(_ listed: [ListedSpace], windows: [Window]) -> (listed: [ListedSpace], windows: [Window]) {
        // The display macOS shows for a few seconds while the only monitor wakes has no edges, as windows cannot be
        // placed on it: a listing with it is no picture of the desktops, which come back to their monitor
        // macos-behavior: stand-in-display-while-monitor-wakes
        let listed = listed.filter { displayEdges($0.displayIdentifier) != nil }
        guard !listed.isEmpty else { return (self.listed, []) }
        let before = displays
        displays = Self.displays(in: listed)
        keepFramesOfDisplaysThatWent(from: before)
        // The desktop of each display's workspaces; windows on the other Mission Control spaces are left alone
        let desktops = listed.filter { $0.displayLocalIndex != nil }
        for desktop in desktops where desktop.space.isVisible { workspaceDesktops[desktop.displayIdentifier] = desktop.space.id }
        workspaceDesktops = workspaceDesktops.filter { display, id in
            desktops.contains { $0.displayIdentifier == display && $0.space.id == id }
        }
        coveredDisplays = Set(workspaceDesktops.keys.filter { display in
            !desktops.contains { $0.displayIdentifier == display && $0.space.isVisible }
        })
        let shownDesktops = Dictionary(workspaceDesktops.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        let own = windows.filter { shownDesktops[$0.space] != nil }
        // Workspaces use one desktop per display, also while a full-screen space covers it
        unusedDesktops = Dictionary(grouping: desktops, by: \.displayIdentifier)
            .mapValues { $0.count - 1 }.filter { $0.value > 0 }
        if !restoredFromMemory {
            restoredFromMemory = true
            store = memory.state.restored(for: own.map { Self.remembered($0) })
        }
        store.takeOver(displays.map { display in
            let onDisplay = desktops.filter { $0.displayIdentifier == display.identifier }
                .sorted { ($0.displayLocalIndex ?? 0) < ($1.displayLocalIndex ?? 0) }
            let identity = { (desktop: ListedSpace) in desktop.space.stableID.map { self.lentIdentities[$0] ?? $0 } }
            return (display: display.identifier, identities: onDisplay.compactMap(identity),
                    shown: onDisplay.first { $0.space.id == self.workspaceDesktops[display.identifier] }.flatMap(identity))
        })
        store.adopt(lentIdentities)
        store.settle(displays: displays)
        let listedIDs = Set(windows.map(\.id))
        for (id, workspace) in store.membership where !listedIDs.contains(id) {
            leftOut[id] = (workspace, store.keptFrames[id])
        }
        store.keepOnly(windows: listedIDs)
        // A window back in the listing returns to its workspace
        // macos-behavior: window-list-misses-windows
        for window in windows where store.workspace(ofWindow: window.id) == nil {
            guard let left = leftOut.removeValue(forKey: window.id),
                  store.workspaces.contains(where: { $0.id == left.workspace }) else { continue }
            store.assign(window.id, to: left.workspace)
            store.keptFrames[window.id] = left.kept
        }
        // A window on another desktop belongs to the workspace that took that desktop over: when the user removes that
        // desktop in Mission Control and macOS moves the window onto the one shown, it is in that workspace
        let identities = Dictionary(listed.compactMap { entry in entry.space.stableID.map { (entry.space.id, $0) } },
                                    uniquingKeysWith: { first, _ in first })
        for window in windows where shownDesktops[window.space] == nil && !window.isSticky && store.workspace(ofWindow: window.id) == nil {
            if let identity = identities[window.space], let workspace = store.workspace(withIdentity: identity) {
                store.assign(window.id, to: workspace)
            }
        }
        // A new window joins the workspace shown on its display
        for window in own where !window.isSticky && store.workspace(ofWindow: window.id) == nil {
            if let display = shownDesktops[window.space], let shown = store.shown[display] { store.assign(window.id, to: shown) }
        }
        self.windows = own
        self.listed = store.spaces(on: displays).map {
            ListedSpace(space: $0, displayIdentifier: $0.displayIdentifier ?? "", displayLocalIndex: $0.displayPosition)
        }
        let desktopWindows = own.compactMap { window -> Window? in
            let workspace = window.isSticky ? shownDesktops[window.space].flatMap { store.shown[$0] } : store.workspace(ofWindow: window.id)
            guard let workspace else { return nil }
            let moved = window.withSpace(WorkspaceStore.spaceID(of: workspace))
            return store.isShown(workspace, among: displays) || window.state != .shown ? moved : moved.withState(.otherSpace)
        }
        // A window in native full screen is on a Mission Control space of its own: it stays listed in its workspace, as
        // not shown there, so the menu bar and commands reach it and the layout leaves it alone
        let fullScreenSpaces = Set(listed.filter { $0.displayLocalIndex == nil }.map(\.space.id))
        let inFullScreen = windows.filter { fullScreenSpaces.contains($0.space) && !$0.isSticky }.compactMap { window in
            store.workspace(ofWindow: window.id).map { window.withSpace(WorkspaceStore.spaceID(of: $0)).withState(.otherSpace) }
        }
        let presented = desktopWindows + inFullScreen
        remember()
        // Read listings come often, so what they ask for runs after the listing, one change at a time
        if missionControlIsOpen {
            return (self.listed, presented)
        } else if let focused = focusedFromOutside() {
            // ⌘Tab, a Dock click, a notification or another app gave a parked window the focus: its workspace comes
            enqueue { await self.show(focused.workspace, focusing: focused.window) }
        } else if !placements(checkingReparks: true).isEmpty {
            // Parks what is not parked yet (a new display, a crash before) and what an app moved
            enqueue { await self.matchFrames(checkingReparks: true) }
        }
        return (self.listed, presented)
    }

    /// The windows of a workspace shown on a display that went away keep where they were there, for when it comes back;
    /// macOS moved them to another display, where they are parked
    private func keepFramesOfDisplaysThatWent(from before: [WorkspaceDisplay]) {
        let connected = Set(displays.map(\.identifier))
        for display in before where !connected.contains(display.identifier) {
            guard let shown = store.shown[display.identifier] else { continue }
            for window in windows where store.workspace(ofWindow: window.id) == shown && store.keptFrames[window.id] == nil {
                store.keptFrames[window.id] = window.cgFrame
                awayFromHome.insert(window.id)
            }
        }
    }

    /// A parked window that has the focus while no change of TilingBud's runs, and that TilingBud did not park just now
    /// (it keeps the focus until the workspace shown in its place focuses one of its own)
    private func focusedFromOutside() -> (window: Window, workspace: Int)? {
        let previous = lastFocus
        lastFocus = windows.first(where: \.hasFocus).map { (id: $0.id, pid: $0.pid) }
        if windows.first(where: \.hasFocus)?.id != focusLeftBehind { focusLeftBehind = nil }
        if let previous, let focused = windows.first(where: \.hasFocus), focused.id != previous.id, focused.pid == previous.pid,
           !windows.contains(where: { $0.id == previous.id }), let workspace = store.workspace(ofWindow: focused.id),
           !store.isShown(workspace, among: displays), let display = store.display(of: workspace, among: displays) {
            // The focused window closed and its app focused its next window, which waits in another workspace: no
            // focus from outside (macOS decides this itself with Mission Control spaces); the shown workspace keeps it
            focusLeftBehind = focused.id
            enqueue { await self.focusShownWorkspace(on: display) }
            return nil
        }
        if let ownFocus, ContinuousClock.now - ownFocus.at < Self.ownFocusEcho, let focused = windows.first(where: \.hasFocus),
           focused.pid == ownFocus.pid, let workspace = store.workspace(ofWindow: focused.id), !store.isShown(workspace, among: displays) {
            focusLeftBehind = focused.id
            return nil
        }
        guard pendingChanges == 0, let focused = windows.first(where: \.hasFocus), !focused.isSticky, focused.id != focusLeftBehind,
              let workspace = store.workspace(ofWindow: focused.id), !store.isShown(workspace, among: displays) else { return nil }
        if let placed = placedAt[focused.id], ContinuousClock.now - placed <= placementEcho {
            // Read again when it can no longer be the focus the window had before TilingBud parked it: a Command-Tab
            // right after a switch brings no other event
            if focusRecheck == nil {
                let wait = placementEcho - (ContinuousClock.now - placed)
                focusRecheck = Task { [weak self] in
                    try? await Task.sleep(for: wait + .milliseconds(50))
                    self?.focusRecheck = nil
                    self?.host?.snapshotChanged()
                    _ = await self?.host?.currentSnapshot()
                }
            }
            return nil
        }
        // A press gave the focus: on the desktop it activated Finder, which put its last window in front; on the strip of
        // a parked window it grabbed that window, which joins the shown workspace
        // macos-behavior: desktop-press-activates-finder
        let press = pressTarget(focused.pid)
        if press == .window(focused.id) {
            grab(focused.id)
            return nil
        }
        if let desktop = store.display(of: workspace, among: displays).flatMap(desktopWindow), press == .app(pid: desktop.pid),
           focused.pid == desktop.pid {
            Self.logger.info("window \(focused.id, privacy: .public) put in front by a press on the desktop: it stays parked")
            focusLeftBehind = focused.id
            return nil
        }
        // An app activated from outside (the Dock, ⌘Tab) puts its last window in front, which waits in another
        // workspace; while it has a window in the workspace its display shows, that one takes the focus instead
        if let display = store.display(of: workspace, among: displays), let shown = store.shown[display],
           let here = windows.first(where: { $0.pid == focused.pid && $0.id != focused.id && $0.state == .shown
                                              && store.workspace(ofWindow: $0.id) == shown }) {
            focusLeftBehind = focused.id
            enqueue { self.focus((id: here.id, pid: here.pid)) }
            return nil
        }
        Self.logger.info("window \(focused.id, privacy: .public) has the focus from outside (press: \(press.map { "\($0)" } ?? "none", privacy: .public)): its workspace comes")
        return (focused, workspace)
    }

    /// The displays of a listing in its order, each with whether one of its spaces has the focus
    private static func displays(in listed: [ListedSpace]) -> [WorkspaceDisplay] {
        var displays: [WorkspaceDisplay] = []
        for entry in listed {
            if let index = displays.firstIndex(where: { $0.identifier == entry.displayIdentifier }) {
                displays[index].hasFocus = displays[index].hasFocus || entry.space.hasFocus
            } else {
                displays.append(WorkspaceDisplay(identifier: entry.displayIdentifier, number: entry.space.display, hasFocus: entry.space.hasFocus))
            }
        }
        return displays
    }

    private static func remembered(_ window: Window) -> WorkspaceWindow {
        WorkspaceWindow(id: window.id, app: window.app, title: window.title, frame: window.cgFrame)
    }

    /// Keeps the workspaces and where each window is, or for a parked one where it was
    private func remember(now: Bool = false) {
        let state = WorkspaceState(store: store, windows: windows.filter { store.workspace(ofWindow: $0.id) != nil }.map { window in
            WorkspaceWindow(id: window.id, app: window.app, title: window.title, frame: store.keptFrames[window.id] ?? window.cgFrame)
        })
        if now { memory.rememberNow(state) } else { memory.remember(state) }
    }

    func lastWindow(onSpace spaceID: Int) -> SpaceFocusHistory.Entry? {
        guard let workspace = WorkspaceStore.workspace(ofSpaceID: spaceID),
              let last = focusHistory.lastFocused(onSpace: spaceID),
              store.workspace(ofWindow: last.windowID) == workspace,
              windows.contains(where: { $0.id == last.windowID }) else { return nil }
        return last
    }

    // MARK: - Frames

    /// Where a window goes to make the screen match the store
    private enum Placement {
        /// Back where it was before it was parked, on its workspace's display
        case back(CGRect)
        /// Parked; `from` is where it is now, kept unless it was parked before
        case parked(CGRect, from: CGRect)
        /// Parked again after its app moved it
        case parkedAgain(CGRect)
    }

    /// The windows of shown workspaces go where they were before they were parked, on their workspace's display, and the
    /// others are parked. With `checkingReparks`, a parked window that its app moved is parked again.
    private func placements(checkingReparks: Bool) -> [Int: Placement] {
        var placements: [Int: Placement] = [:]
        let now = ContinuousClock.now
        for window in windows where !window.isSticky && window.state == .shown {
            guard let workspace = store.workspace(ofWindow: window.id),
                  let display = store.display(of: workspace, among: displays),
                  let edges = displayEdges(display) else { continue }
            let frame = window.cgFrame
            let kept = store.keptFrames[window.id]
            if store.isShown(workspace, among: displays) {
                if let kept {
                    placements[window.id] = .back(WorkspaceParking.onDisplay(kept, edges: edges))
                } else if !frame.intersects(edges.screen) || WorkspaceParking.isInCorner(frame, edges: edges),
                          placedAt[window.id].map({ now - $0 > placementEcho }) ?? true {
                    // Off the display, or left in the parking corner after a display change
                    placements[window.id] = .back(WorkspaceParking.onDisplay(frame, edges: edges))
                }
                continue
            }
            let parked = WorkspaceParking.parkedFrame(size: (kept ?? frame).size, edges: edges)
            if kept == nil || !frame.intersects(edges.screen) || awayFromHome.contains(window.id) {
                placements[window.id] = .parked(parked, from: frame)
            } else if checkingReparks, !WorkspaceParking.isParked(frame, edges: edges),
                      placedAt[window.id].map({ now - $0 > placementEcho }) ?? true {
                placements[window.id] = .parkedAgain(parked)
            }
        }
        return placements
    }

    /// Moves the windows to their places, after keeping where each window that gets parked was: first the windows that
    /// come back, then those that go, so a display never shows no window between the two
    private func matchFrames(checkingReparks: Bool) async {
        var back: [Int: CGRect] = [:]
        var frames: [Int: CGRect] = [:]
        for (id, placement) in placements(checkingReparks: checkingReparks) {
            switch placement {
            case .back(let frame):
                store.keptFrames[id] = nil
                awayFromHome.remove(id)
                reparks[id] = nil
                back[id] = frame
            case .parked(let frame, let from):
                if store.keptFrames[id] == nil { store.keptFrames[id] = from }
                awayFromHome.remove(id)
                frames[id] = frame
            case .parkedAgain(let frame):
                let now = ContinuousClock.now
                let recent = reparks[id, default: []].filter { now - $0 < reparkSpan } + [now]
                reparks[id] = recent
                Self.logger.info("window \(id, privacy: .public) left its parked place: parked again, \(recent.count, privacy: .public) times within \(self.reparkSpan, privacy: .public)")
                if recent.count > Self.reparkLimit, let workspace = store.workspace(ofWindow: id),
                   let display = store.display(of: workspace, among: displays), let shown = store.shown[display] {
                    // An app that keeps its window on screen: the window joins the workspace shown there
                    Self.logger.info("window \(id, privacy: .public) keeps leaving its parked place: it joins the shown workspace")
                    store.assign(id, to: shown)
                    store.keptFrames[id] = nil
                    reparks[id] = nil
                } else {
                    frames[id] = frame
                }
            }
        }
        // Kept before the windows go: after a crash the next start finds them
        remember(now: true)
        guard !back.isEmpty || !frames.isEmpty else { return }
        let placed = ContinuousClock.now
        for id in Array(back.keys) + Array(frames.keys) { placedAt[id] = placed }
        if !back.isEmpty { await host?.place(back) }
        if !frames.isEmpty {
            await host?.place(frames)
            putShownWindowsInFrontOfParkedOnes()
        }
        host?.snapshotChanged()
    }

    /// An app opens a link, a file or a new tab into its front window, and a window keeps its place among its app's
    /// windows when it is parked: each app whose front window is parked gets its front window of a shown workspace in
    /// front of it, among its own windows only
    // macos-behavior: app-opens-into-front-window
    private func putShownWindowsInFrontOfParkedOnes() {
        // Per app, whether its front window is parked; a parked window is on screen with its strip
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var frontIsParked: [Int: Bool] = [:]
        for window in windowsFrontToBack().compactMap({ byID[$0] }) where !window.isSticky && window.state == .shown {
            guard let workspace = store.workspace(ofWindow: window.id) else { continue }
            let parked = !store.isShown(workspace, among: displays)
            guard let appFrontIsParked = frontIsParked[window.pid] else {
                frontIsParked[window.pid] = parked
                continue
            }
            if appFrontIsParked && !parked {
                focuser.raiseWithinItsApp(windowID: window.id, pid: window.pid)
                frontIsParked[window.pid] = false
            }
        }
    }

    /// Runs changes one after the other: each reads the frames the one before left
    private func serially<T>(_ change: @escaping () async throws -> T) async throws -> T {
        let previous = lastChange
        pendingChanges += 1
        let task = Task { () async throws -> T in
            defer { self.pendingChanges -= 1 }
            await previous?.value
            return try await change()
        }
        lastChange = Task { _ = try? await task.value }
        return try await task.value
    }

    /// A change a listing asks for, run after the changes before it
    private func enqueue(_ change: @escaping () async -> Void) {
        pendingChanges += 1
        lastChange = Task { [previous = lastChange] in
            defer { self.pendingChanges -= 1 }
            await previous?.value
            await change()
        }
    }

    /// Reads the listing again, so the store and the windows are those of now
    private func refresh() async {
        host?.snapshotChanged()
        _ = await host?.currentSnapshot()
    }

    // MARK: - Showing

    func switchToSpace(index: Int) async throws {
        if let denied = permissions.error(requiring: .accessibility) { throw denied }
        try await serially {
            await self.refresh()
            guard let target = self.listed.first(where: { $0.space.index == index }),
                  let workspace = WorkspaceStore.workspace(ofSpaceID: target.space.id) else {
                throw TilingManagerError.invalidTarget("Space \(index) does not exist")
            }
            await self.show(workspace, focusing: nil)
        }
    }

    func focusOnOtherSpace(_ window: Window, origin: Space?, generation: Int) async throws {
        try await serially {
            guard let workspace = WorkspaceStore.workspace(ofSpaceID: window.space) else {
                throw TilingManagerError.invalidTarget("Space \(window.space) does not exist")
            }
            await self.show(workspace, focusing: window)
        }
        try await host?.repeatFocusUntilItHolds(window, generation: generation)
    }

    /// Shows a workspace on its display: its windows back, the windows of the one shown there before parked, then the
    /// focus to the given window, else to the workspace's last active one, else its front window, else the display's
    /// desktop, so no parked window keeps it
    private func show(_ workspace: Int, focusing window: Window?) async {
        guard let display = store.display(of: workspace, among: displays) else { return }
        let spaceID = WorkspaceStore.spaceID(of: workspace)
        let focusTarget = window.map { (id: $0.id, pid: $0.pid) }
            ?? lastWindow(onSpace: spaceID).map { (id: $0.windowID, pid: $0.pid) }
            ?? windows.first { store.workspace(ofWindow: $0.id) == workspace && $0.state == .shown }.map { (id: $0.id, pid: $0.pid) }
        let focusedBefore = windows.first(where: \.hasFocus)?.id
        // The switch shown in advance ends once the focus is given, and with a listing read anew: a read before the focus
        // still finds it in the workspace left, and between two empty workspaces nothing moves that would make the
        // snapshot read before the switch stale; the menu bar and control bar showed the workspace left for a moment
        var announced = false
        defer {
            if announced {
                host?.snapshotChanged()
                onSpaceSwitchEnded?()
            }
        }
        if store.show(workspace, among: displays) != nil {
            focusLeftBehind = focusedBefore
            onSpaceSwitchStarting?(spaceID, focusTarget?.id)
            announced = true
            await matchFrames(checkingReparks: false)
        } else if window == nil, displays.first(where: { $0.identifier == display })?.hasFocus == true,
                  !coveredDisplays.contains(display) {
            return   // shown already where the focus is
        }
        guard let target = focusTarget ?? desktopWindow(display) else { return }
        // Focusing a window of the desktop brings the desktop forward over a full-screen space that covers it
        // macos-behavior: window-focus-shows-space
        focus(target)
    }

    private func focus(_ target: (id: Int, pid: Int)) {
        ownFocus = (target.pid, ContinuousClock.now)
        try? focuser.focus(FocusRequest(windowID: target.id, pid: target.pid, onOtherSpace: false,
                                        originSpaceID: nil, originFrontPid: nil))
    }

    /// Gives the focus to the window last active in the workspace a display shows, or to the display's desktop
    private func focusShownWorkspace(on display: String) async {
        guard let shown = store.shown[display] else { return }
        let spaceID = WorkspaceStore.spaceID(of: shown)
        guard let target = lastWindow(onSpace: spaceID).map({ (id: $0.windowID, pid: $0.pid) })
                ?? windows.first(where: { store.workspace(ofWindow: $0.id) == shown && $0.state == .shown }).map({ (id: $0.id, pid: $0.pid) })
                ?? desktopWindow(display) else { return }
        focus(target)
    }

    /// A parked window grabbed at the strip it shows joins the workspace shown on its display: the user fetches it, and
    /// what the drag leaves is placed once the button is up
    private func grab(_ id: Int) {
        guard let workspace = store.workspace(ofWindow: id), !store.isShown(workspace, among: displays),
              let display = store.display(of: workspace, among: displays), let shown = store.shown[display] else { return }
        Self.logger.info("window \(id, privacy: .public) grabbed at its parked strip: it joins the shown workspace")
        store.assign(id, to: shown)
        store.keptFrames[id] = nil
        reparks[id] = nil
        remember(now: true)
        enqueue {
            while self.isMouseDown() { try? await Task.sleep(for: .milliseconds(100)) }
            await self.refresh()
        }
    }

    // MARK: - Quitting

    var hasParkedWindows: Bool { !store.keptFrames.isEmpty }

    func putWindowsBack() async {
        _ = try? await serially {
            var frames: [Int: CGRect] = [:]
            for (id, kept) in self.store.keptFrames {
                let edges = self.store.workspace(ofWindow: id).flatMap { self.store.display(of: $0, among: self.displays) }
                    .flatMap(self.displayEdges)
                frames[id] = edges.map { WorkspaceParking.onDisplay(kept, edges: $0) } ?? kept
            }
            // The workspaces stay: the next start parks the windows of those not shown again
            self.store.keptFrames = [:]
            self.remember(now: true)
            await self.host?.place(frames)
        }
    }

    // MARK: - Moving windows

    func move(windowIDs: [Int], toSpace spaceID: Int, follow: Bool) async throws -> [Int: WindowMoveResult] {
        try await serially {
            await self.refresh()
            guard let target = WorkspaceStore.workspace(ofSpaceID: spaceID),
                  self.store.workspaces.contains(where: { $0.id == target }) else {
                throw TilingManagerError.invalidTarget("Space \(spaceID) does not exist")
            }
            let moving = self.windows.filter { windowIDs.contains($0.id) }
            guard !moving.isEmpty else { throw TilingManagerError.windowNotFound }
            if let sticky = moving.first(where: \.isSticky) {
                throw TilingManagerError.invalidTarget("Window \(sticky.id) is on all spaces")
            }
            for window in moving { self.store.assign(window.id, to: target) }
            await self.matchFrames(checkingReparks: false)
            if follow { await self.show(target, focusing: nil) }
            return Dictionary(moving.map { ($0.id, WindowMoveResult.moved) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Every window of a workspace is on the one Mission Control space of its display, so none has to go along
    func letHiddenWindowsGoAlong(in snapshot: SpaceSnapshot) async {}

    // MARK: - Workspaces

    func createSpace(onDisplay displayPosition: Int?) async throws -> Int {
        try await serially {
            await self.refresh()
            let display = displayPosition.map { position in self.displays.first { $0.number == position } }
                ?? self.displays.first(where: \.hasFocus) ?? self.displays.first
            guard let display else { throw TilingManagerError.invalidTarget("Display \(displayPosition ?? 1) does not exist") }
            let workspace = self.store.create(on: display.identifier)
            self.remember()
            self.host?.snapshotChanged()
            return WorkspaceStore.spaceID(of: workspace)
        }
    }

    func destroySpace(id: Int) async throws {
        try await serially {
            await self.refresh()
            guard let workspace = WorkspaceStore.workspace(ofSpaceID: id),
                  self.store.workspaces.contains(where: { $0.id == workspace }) else {
                throw TilingManagerError.invalidTarget("Space \(id) does not exist")
            }
            guard self.store.remove(workspace, among: self.displays) != nil else {
                throw TilingManagerError.invalidTarget("The last space of a display cannot be removed")
            }
            await self.matchFrames(checkingReparks: false)
            self.remember()
            self.host?.snapshotChanged()
        }
    }

    func moveSpace(id: Int, toDisplay identifier: String) async throws {
        try await serially {
            await self.refresh()
            guard let workspace = WorkspaceStore.workspace(ofSpaceID: id),
                  self.store.workspaces.contains(where: { $0.id == workspace }) else {
                throw TilingManagerError.invalidTarget("Space \(id) does not exist")
            }
            guard let display = self.displays.first(where: { $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame }) else {
                throw TilingManagerError.invalidTarget("Display \(identifier) is not connected")
            }
            guard self.store.display(of: workspace, among: self.displays) != display.identifier else { return }
            self.store.moveHome(of: workspace, to: display.identifier)
            self.store.settle(displays: self.displays)
            await self.matchFrames(checkingReparks: false)
            self.remember()
            self.host?.snapshotChanged()
        }
    }

    func moveSpace(id: Int, toPosition position: Int) async throws {
        try await serially {
            await self.refresh()
            guard let workspace = WorkspaceStore.workspace(ofSpaceID: id),
                  self.store.workspaces.contains(where: { $0.id == workspace }) else {
                throw TilingManagerError.invalidTarget("Space \(id) does not exist")
            }
            self.store.move(workspace, toPosition: position, among: self.displays)
            self.remember()
            self.host?.snapshotChanged()
        }
    }

    /// Creating and removing workspaces needs no Mission Control, so it cannot fail on a macOS build
    func retrySpaceEditing() {}

    /// A workspace whose display is away is listed on the main display by itself; no space stands in for it
    /// A desktop standing in for the first space of a display that went away has that space's identity, also as a
    /// workspace
    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {
        lentIdentities[ownStableID] = stableID
        store.adopt(lentIdentities)
    }

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        throw TilingManagerError.unsupported
    }
}
