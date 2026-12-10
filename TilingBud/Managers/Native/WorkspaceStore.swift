// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WorkspaceStore.swift
//  TilingBud
//
//  The workspaces of `spaces = "virtual"`: their order, the display each belongs on, which one each display shows,
//  which window belongs to which, and where a parked window was. A value without side effects: the space layer changes
//  it and moves the windows to match.
//
//  A workspace whose display is not connected is listed on the main display after the main display's own, and goes
//  back when its display returns.
//

import CoreGraphics

/// A connected display as the workspaces see it
nonisolated struct WorkspaceDisplay: Equatable {
    /// UUID of the display
    let identifier: String
    /// The display's number in the order of the snapshot (1 is the main display)
    let number: Int
    /// Whether the focus is on this display
    var hasFocus = false
}

nonisolated struct Workspace: Codable, Equatable {
    /// Never given to another workspace
    let id: Int
    /// UUID of the display the workspace belongs on
    var home: String
    /// The stable ID of the Mission Control desktop it took over: its `[[space]]` entry (name, layout, display) and the
    /// rules naming it apply in both space modes. Nil for a workspace created later, whose entry is `workspace:<id>`.
    var identity: String?
}

nonisolated struct WorkspaceStore: Codable, Equatable {
    /// Every workspace; their order on a display is their order here
    private(set) var workspaces: [Workspace] = []
    private(set) var nextID = 1
    /// The workspace each display shows, by display UUID; kept for a display that went away, so it shows that
    /// workspace again when it returns
    private(set) var shown: [String: Int] = [:]
    /// The workspace of each window
    private(set) var membership: [Int: Int] = [:]
    /// Where each parked window was before it was parked
    var keptFrames: [Int: CGRect] = [:]
    /// The displays whose Mission Control desktops were taken over, by UUID
    private(set) var takenOver: Set<String> = []

    // MARK: - Space values

    /// Space IDs of workspaces start above the window server's space IDs, so the two never meet
    static let spaceIDBase = 1_000_000
    static func spaceID(of workspace: Int) -> Int { spaceIDBase + workspace }
    static func workspace(ofSpaceID spaceID: Int) -> Int? { spaceID > spaceIDBase ? spaceID - spaceIDBase : nil }
    static func stableID(of number: Int) -> String { "workspace:\(number)" }
    /// Whether a `[[space]] id` is a workspace's
    static func isStableID(_ id: String) -> Bool { id.hasPrefix("workspace:") }

    /// The workspaces as spaces, display after display in the order given (the main display first): numbered on
    /// their display as desktops are, and across all displays as the index
    func spaces(on displays: [WorkspaceDisplay]) -> [Space] {
        var result: [Space] = []
        for display in displays {
            for (position, workspace) in listed(on: display.identifier, among: displays).enumerated() {
                let isVisible = shown[display.identifier] == workspace.id
                result.append(Space(
                    id: Self.spaceID(of: workspace.id), index: result.count + 1, label: "", type: .float,
                    display: display.number, hasFocus: isVisible && display.hasFocus, isVisible: isVisible,
                    stableID: workspace.identity ?? Self.stableID(of: workspace.id), displayPosition: position + 1,
                    displayIdentifier: display.identifier, missionControlPosition: position + 1))
            }
        }
        return result
    }

    // MARK: - Displays

    /// The display a workspace is listed on: its own, or the main display (the first given) while its own is not
    /// connected
    func display(of workspace: Int, among displays: [WorkspaceDisplay]) -> String? {
        guard let home = workspaces.first(where: { $0.id == workspace })?.home else { return nil }
        return displays.contains { $0.identifier == home } ? home : displays.first?.identifier
    }

    /// The workspaces listed on a display in their order: its own, and on the main display then those whose display
    /// is not connected
    func listed(on display: String, among displays: [WorkspaceDisplay]) -> [Workspace] {
        let own = workspaces.filter { $0.home == display }
        guard display == displays.first?.identifier else { return own }
        let connected = Set(displays.map(\.identifier))
        return own + workspaces.filter { !connected.contains($0.home) }
    }

    /// Every connected display shows one of the workspaces listed on it: the one it showed before, else the first; a
    /// display without any gets a new one
    mutating func settle(displays: [WorkspaceDisplay]) {
        for display in displays {
            let listed = self.listed(on: display.identifier, among: displays)
            if let current = shown[display.identifier], listed.contains(where: { $0.id == current }) { continue }
            shown[display.identifier] = listed.first?.id ?? create(on: display.identifier)
        }
    }

    /// Workspaces that took over a desktop standing in for another one take the identity it was lent (`[[space]]` entry
    /// of the space it stands in for)
    /// - Parameter lent: Per desktop identity, the identity it is lent
    mutating func adopt(_ lent: [String: String]) {
        for index in workspaces.indices {
            if let own = workspaces[index].identity, let borrowed = lent[own], !workspaces.contains(where: { $0.identity == borrowed }) {
                workspaces[index].identity = borrowed
            }
        }
    }

    /// The workspace that took over the desktop with this identity
    func workspace(withIdentity identity: String) -> Int? {
        workspaces.first { $0.identity == identity }?.id
    }

    /// Takes over the Mission Control desktops of a display the first time it is seen: a workspace for each of its
    /// desktops, in their order, with the desktop's identity, so the settings made for the desktops stay. Workspaces the
    /// display has already take the identities by position. The display shows the workspace of the desktop it shows.
    /// - Parameter desktops: Per display UUID, the stable IDs of its desktops in Mission Control's order and of the one
    ///   it shows
    mutating func takeOver(_ desktops: [(display: String, identities: [String], shown: String?)]) {
        // A listing without the desktops' identities takes over nothing, the next one may have them
        for (display, identities, shownIdentity) in desktops where !takenOver.contains(display) && !identities.isEmpty {
            takenOver.insert(display)
            let own = workspaces.indices.filter { workspaces[$0].home == display }
            for (position, identity) in identities.enumerated() where !workspaces.contains(where: { $0.identity == identity }) {
                if position < own.count {
                    if workspaces[own[position]].identity == nil { workspaces[own[position]].identity = identity }
                } else {
                    workspaces.append(Workspace(id: nextID, home: display, identity: identity))
                    nextID += 1
                }
            }
            if let shownIdentity, let workspace = workspaces.first(where: { $0.identity == shownIdentity }) {
                shown[display] = workspace.id
            }
        }
    }

    // MARK: - Changes

    /// Adds a workspace at the end of a display's workspaces
    /// - Returns: Its ID
    @discardableResult
    mutating func create(on display: String) -> Int {
        let id = nextID
        nextID += 1
        workspaces.append(Workspace(id: id, home: display))
        return id
    }

    /// Removes a workspace. Its windows go to the workspace its display shows; when that is the removed one, to the one
    /// before it (the next one for the first), which is then shown. The last workspace of a display stays.
    /// - Returns: The workspace that took its windows, nil when nothing was removed
    mutating func remove(_ id: Int, among displays: [WorkspaceDisplay]) -> Int? {
        guard let display = display(of: id, among: displays) else { return nil }
        let listed = self.listed(on: display, among: displays)
        guard listed.count > 1, let position = listed.firstIndex(where: { $0.id == id }) else { return nil }
        let heir = shown[display].flatMap { $0 == id ? nil : $0 } ?? listed[position == 0 ? 1 : position - 1].id
        workspaces.removeAll { $0.id == id }
        membership = membership.mapValues { $0 == id ? heir : $0 }
        shown = shown.filter { $0.value != id }
        if shown[display] == nil { shown[display] = heir }
        return heir
    }

    /// Puts a workspace at a 1-based position among the workspaces of its display
    mutating func move(_ id: Int, toPosition position: Int, among displays: [WorkspaceDisplay]) {
        guard let display = display(of: id, among: displays),
              let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        let moved = workspaces.remove(at: index)
        let others = listed(on: display, among: displays)
        if position >= 1, position <= others.count, let before = workspaces.firstIndex(of: others[position - 1]) {
            workspaces.insert(moved, at: before)
        } else if let last = others.last.flatMap({ workspaces.firstIndex(of: $0) }) {
            workspaces.insert(moved, at: last + 1)
        } else {
            workspaces.append(moved)
        }
    }

    /// Makes another display a workspace's own, at the end of its workspaces; the display it leaves shows another one
    /// at the next `settle`
    mutating func moveHome(of id: Int, to display: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        var moved = workspaces.remove(at: index)
        moved.home = display
        workspaces.append(moved)
        shown = shown.filter { $0.value != id }
    }

    /// Shows a workspace on the display it is listed on
    /// - Returns: That display and the workspace it showed before; nil when it shows this one already or the workspace
    ///   is unknown
    mutating func show(_ id: Int, among displays: [WorkspaceDisplay]) -> (display: String, before: Int?)? {
        guard let display = display(of: id, among: displays), shown[display] != id else { return nil }
        let before = shown[display]
        // A display that is gone keeps what it showed, to show it again when it returns
        let connected = Set(displays.map(\.identifier))
        shown = shown.filter { !connected.contains($0.key) || $0.value != id }
        shown[display] = id
        return (display, before)
    }

    /// Whether a workspace is shown on a connected display
    func isShown(_ id: Int, among displays: [WorkspaceDisplay]) -> Bool {
        display(of: id, among: displays).map { shown[$0] == id } ?? false
    }

    // MARK: - Windows

    func workspace(ofWindow window: Int) -> Int? { membership[window] }

    /// Puts a window in a workspace
    mutating func assign(_ window: Int, to workspace: Int) {
        guard workspaces.contains(where: { $0.id == workspace }) else { return }
        membership[window] = workspace
    }

    /// Moves workspaces and kept frames to the windows' new IDs (old ID → new ID); windows without one are forgotten
    mutating func renameWindows(_ newIDs: [Int: Int]) {
        membership = Dictionary(membership.compactMap { old, workspace in newIDs[old].map { ($0, workspace) } },
                                uniquingKeysWith: { first, _ in first })
        keptFrames = Dictionary(keptFrames.compactMap { old, frame in newIDs[old].map { ($0, frame) } },
                                uniquingKeysWith: { first, _ in first })
    }

    /// Forgets the windows that are gone
    mutating func keepOnly(windows: Set<Int>) {
        membership = membership.filter { windows.contains($0.key) }
        keptFrames = keptFrames.filter { windows.contains($0.key) }
    }
}
