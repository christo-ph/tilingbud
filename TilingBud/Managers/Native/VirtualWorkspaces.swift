// SPDX-License-Identifier: GPL-3.0-or-later
//
//  VirtualWorkspaces.swift
//  TilingBud
//
//  Workspaces as AeroSpace has them, in place of Mission Control's desktops: every window stays on the desktop macOS
//  shows, and the windows of the workspaces that are not shown are parked at the side of their display with 1 pt in
//  view, where macOS leaves them (`offscreen-clamp`). A switch moves windows instead of asking the Dock to slide, so
//  it shows at once and does not depend on the synthetic Dock swipe.
//
//  Windows found on another desktop are gathered onto the shown one, into the workspace with that desktop's number;
//  native full-screen spaces stay what they are. The state is kept between launches, so parked windows find their
//  workspace again after a crash.
//

import Foundation
import CoreGraphics

nonisolated struct VirtualWorkspaces: Codable, Equatable {
    /// Workspace IDs in their order: the position is the number users see and type
    var ids: [Int] = []
    var nextID = 1
    /// The workspace of each window
    var assignment: [Int: Int] = [:]
    /// The workspace each display shows, by display UUID
    var shown: [String: Int] = [:]
    /// The display a workspace was last shown on
    var home: [Int: String] = [:]
    /// Where each parked window was before it was parked
    var parked: [Int: CGRect] = [:]
    /// The window that had the focus at the last read: the focus moving to a parked window (Cmd-Tab, a click in the
    /// Dock) shows that window's workspace
    var lastFocused: Int?

    /// Space IDs of workspaces start here, far above the window server's space IDs
    static let spaceIDBase = 1_000_000
    static func spaceID(of workspace: Int) -> Int { spaceIDBase + workspace }
    static func workspace(ofSpaceID id: Int) -> Int? { id > spaceIDBase ? id - spaceIDBase : nil }
    /// The identifier `[[space]] id` names a workspace by
    static func stableID(of workspace: Int) -> String { "workspace-\(workspace)" }

    /// What the window manager has to do after a read
    enum Action: Equatable {
        /// A window of a workspace that is not shown is in view: park it
        case park(window: Int)
        /// A window is on another desktop of macOS: bring it to the shown one
        case gather(window: Int)
        /// The focus went to a window of a workspace that is not shown: show it
        case show(workspace: Int)
        /// A window of a shown workspace waits at its parking place: bring it back (also one whose frame was lost)
        case bringBack(window: Int)
    }

    func isShown(_ workspace: Int) -> Bool { shown.values.contains(workspace) }

    func display(showing workspace: Int) -> String? { shown.first { $0.value == workspace }?.key }

    /// The 1-based number of a workspace
    func number(of workspace: Int) -> Int? { ids.firstIndex(of: workspace).map { $0 + 1 } }

    // MARK: - Reading

    /// Turns what macOS reports (its spaces and the windows on them) into workspaces and the windows on them.
    ///
    /// - Parameters:
    ///   - spaces: The window server's spaces, with display and visibility
    ///   - windows: Windows on them
    ///   - isParked: Whether a window is at its parking place now
    /// - Returns: Workspaces in place of the desktops, the windows on them, and what to do so the screen matches
    mutating func present(spaces: [Space], windows: [Window], isParked: (Window) -> Bool)
        -> (spaces: [Space], windows: [Window], actions: [Action]) {
        let desktops = spaces.filter { $0.type != .fullscreen }
        // The shown space of each display, in the display order
        let displays = spaces.filter(\.isVisible).sorted { $0.display < $1.display }
            .map { (identifier: $0.displayIdentifier ?? "", number: $0.display, shownSpace: $0) }

        if ids.isEmpty { for _ in 0..<max(1, desktops.count, displays.count) { _ = create() } }
        settle(displays: displays.map(\.identifier))

        let realByID = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let focusedNow = windows.first(where: \.hasFocus)?.id
        var actions: [Action] = []
        var result: [Window] = []
        for window in windows {
            // Without a display identifier (the pseudo space when the listing is unavailable) one unnamed display
            guard let real = realByID[window.space], real.type != .fullscreen else {
                result.append(window)
                continue
            }
            let display = real.displayIdentifier ?? ""
            let fallback = shown[display] ?? ids[0]
            if window.isSticky {
                result.append(window.withSpace(Self.spaceID(of: fallback)))
                continue
            }
            var workspace = assignment[window.id].flatMap { ids.contains($0) ? $0 : nil }
            if workspace == nil {
                // A window on another desktop goes to the workspace with that desktop's number, a new one to the shown
                workspace = window.state == .otherSpace
                    ? desktops.firstIndex { $0.id == real.id }.map { ids[min($0, ids.count - 1)] } ?? fallback
                    : fallback
                assignment[window.id] = workspace
            }
            let workspaceID = Self.spaceID(of: workspace!)
            if window.state == .otherSpace {
                actions.append(.gather(window: window.id))
                result.append(window.withSpace(workspaceID))
            } else if isShown(workspace!) {
                if window.state == .shown && isParked(window) { actions.append(.bringBack(window: window.id)) }
                result.append(window.withSpace(workspaceID))
            } else {
                if window.state == .shown {
                    if window.hasFocus && window.id != lastFocused {
                        actions.append(.show(workspace: workspace!))
                    } else if !isParked(window) {
                        actions.append(.park(window: window.id))
                    }
                }
                result.append(window.withSpace(workspaceID).withState(window.state == .shown ? .otherSpace : window.state))
            }
        }
        lastFocused = focusedNow
        let present = Set(windows.map(\.id))
        assignment = assignment.filter { present.contains($0.key) }
        parked = parked.filter { present.contains($0.key) }

        let focusedDisplay = displays.first { $0.shownSpace.hasFocus }?.identifier ?? displays.first?.identifier
        var listed = ids.enumerated().map { position, workspace -> Space in
            let identifier = display(showing: workspace) ?? home[workspace] ?? focusedDisplay
            let shownThere = displays.first { $0.identifier == identifier }
            let isVisible = shown[identifier ?? ""] == workspace && shownThere?.shownSpace.type != .fullscreen
            return Space(
                id: Self.spaceID(of: workspace), index: position + 1, label: "", type: .float,
                display: shownThere?.number ?? 1, hasFocus: isVisible && shownThere?.shownSpace.hasFocus == true,
                isVisible: isVisible, stableID: Self.stableID(of: workspace), displayPosition: position + 1,
                displayIdentifier: identifier, missionControlPosition: position + 1)
        }
        // Full-screen spaces after the workspaces
        for (offset, space) in spaces.filter({ $0.type == .fullscreen }).enumerated() {
            listed.append(Space(
                id: space.id, index: ids.count + offset + 1, label: space.label, type: .fullscreen, display: space.display,
                hasFocus: space.hasFocus, isVisible: space.isVisible, stableID: space.stableID, displayPosition: nil,
                displayIdentifier: space.displayIdentifier, missionControlPosition: ids.count + offset + 1))
        }
        return (listed, result, actions)
    }

    /// Every display shows a workspace: a display that came back shows the one it showed before, a new one the first
    /// that is not shown (a new workspace if all are); displays that went away show none
    private mutating func settle(displays: [String]) {
        shown = shown.filter { displays.contains($0.key) && ids.contains($0.value) }
        for display in displays where shown[display] == nil {
            let free = ids.filter { !isShown($0) }
            let workspace = free.first { home[$0] == display } ?? free.first ?? create()
            shown[display] = workspace
            home[workspace] = display
        }
    }

    // MARK: - Changes

    /// Adds a workspace at the end
    /// - Returns: Its ID
    @discardableResult
    mutating func create() -> Int {
        let id = nextID
        nextID += 1
        ids.append(id)
        return id
    }

    /// Removes a workspace; its windows go to the one before it (the next one for the first)
    /// - Returns: The workspace that took its windows, nil if it was the last one or unknown
    mutating func remove(_ workspace: Int) -> Int? {
        guard ids.count > 1, let index = ids.firstIndex(of: workspace) else { return nil }
        let heir = ids[index == 0 ? 1 : index - 1]
        ids.remove(at: index)
        assignment = assignment.mapValues { $0 == workspace ? heir : $0 }
        home[workspace] = nil
        return heir
    }

    /// Puts a workspace at a 1-based position
    mutating func move(_ workspace: Int, toPosition position: Int) {
        guard let index = ids.firstIndex(of: workspace) else { return }
        ids.remove(at: index)
        ids.insert(workspace, at: min(max(position - 1, 0), ids.count))
    }

    /// Shows a workspace on a display
    /// - Returns: The workspace the display showed before, nil if it showed this one already
    mutating func show(_ workspace: Int, on display: String) -> Int? {
        let before = shown[display]
        guard before != workspace else { return nil }
        if let other = self.display(showing: workspace) { shown[other] = before }
        shown[display] = workspace
        home[workspace] = display
        return before
    }

    // MARK: - Parking

    /// Where a window waits while its workspace is not shown: in a bottom corner of its display without a neighbouring
    /// display, 1 pt wide and 32 pt high in view, the least macOS leaves there (`offscreen-clamp`). With a display below,
    /// at its height against the side instead
    static func parkingFrame(for frame: CGRect, edges: DisplayEdges) -> CGRect {
        var parked = frame
        if edges.neighbours.contains(.right) && !edges.neighbours.contains(.left) {
            parked.origin.x = edges.screen.minX - frame.width + 1
        } else {
            parked.origin.x = edges.screen.maxX - 1
        }
        if !edges.neighbours.contains(.bottom) { parked.origin.y = edges.screen.maxY - bottomInView }
        return parked
    }

    /// What macOS keeps in view of a window placed past the bottom of its display
    static let bottomInView: CGFloat = 32

    /// Whether a window is at a parking place of its display (a pixel of rounding either way)
    static func isParked(_ frame: CGRect, edges: DisplayEdges) -> Bool {
        frame.minX >= edges.screen.maxX - 2 || frame.maxX <= edges.screen.minX + 2
    }
}
