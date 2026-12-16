// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceProvider.swift
//  TilingBud
//
//  Whose spaces TilingBud works on: the Mission Control spaces macOS keeps, or workspaces of its own on the one space
//  each display shows, whose windows wait at the edge of their display while they are not shown.
//
//  The backend keeps what both have in common (reading the window server, frames, focus on a shown space, tiling,
//  events); a space provider does what depends on whose spaces they are. The backend creates one at start.
//

import CoreGraphics
import Foundation

/// The spaces TilingBud lists, shows and moves windows between (`spaces`)
nonisolated enum SpaceMode: String, CaseIterable, Equatable {
    /// The Mission Control spaces
    case native
    /// Workspaces of TilingBud's own
    case virtual

    /// The mode recommended for a macOS version: workspaces where windows reach another Mission Control space only by a
    /// visible drag (they move no window between Mission Control spaces)
    static func recommended(for profile: MacOSVersionProfile = .current) -> SpaceMode {
        profile.movesWindowsByDragFirst ? .virtual : .native
    }
}

extension Capability {
    /// The capabilities whose status the space provider decides
    static let decidedBySpaces: Set<Capability> = [.spaceSwitching, .spaceManagement, .windowMove]
}

/// The spaces of one space mode: listing them with their windows, showing one, moving windows between them, creating,
/// removing and moving them
protocol SpaceProvider: AnyObject {
    /// What the provider uses of the backend; set by the backend that owns it
    var host: SpaceHost? { get set }

    /// Statuses of the capabilities in `Capability.decidedBySpaces`
    var capabilities: [Capability: CapabilityStatus] { get }
    /// Permissions and system settings that moving windows between spaces needs
    var moveNeeds: [SystemRequirements.Need] { get }
    /// Whether an app can be put on all spaces
    var onAllSpacesStatus: CapabilityStatus { get }

    /// Called before a switch to a space that is not shown, with the space and the window that gets the focus there
    var onSpaceSwitchStarting: ((_ spaceID: Int, _ focusWindowID: Int?) -> Void)? { get set }
    /// Called after every `onSpaceSwitchStarting` once the switch is over, also when it failed
    var onSpaceSwitchEnded: (() -> Void)? { get set }
    /// Called when several switches in a row did not arrive
    var onSpaceSwitchTrouble: (() -> Void)? { get set }
    /// The pointer follows the focus to another display: a switch there leaves it on that display
    var pointerFollowsFocus: Bool { get set }

    /// The spaces and their windows as the snapshot lists them, from what the window server reads
    func present(_ listed: [ListedSpace], windows: [Window]) -> (listed: [ListedSpace], windows: [Window])
    /// The window last active on a space, if it is still there
    func lastWindow(onSpace spaceID: Int) -> SpaceFocusHistory.Entry?

    func switchToSpace(index: Int) async throws
    /// Shows the space of a window whose space is not shown and focuses the window there
    /// - Parameters:
    ///   - origin: The space that has the focus now
    ///   - generation: The focus request this belongs to; repeats stop when a newer one started
    func focusOnOtherSpace(_ window: Window, origin: Space?, generation: Int) async throws
    /// Moves windows to a space, one move after the other in the order they were asked for; with `follow`, the space is
    /// shown afterwards
    func move(windowIDs: [Int], toSpace spaceID: Int, follow: Bool) async throws -> [Int: WindowMoveResult]
    /// Moves the windows that hide with their app to the space shown on their display
    func letHiddenWindowsGoAlong(in snapshot: SpaceSnapshot) async

    func createSpace(onDisplay displayPosition: Int?) async throws -> Int
    func destroySpace(id: Int) async throws
    func moveSpace(id: Int, toDisplay identifier: String) async throws
    func moveSpace(id: Int, toPosition position: Int) async throws
    /// Offers creating and removing spaces again after it failed on this macOS build
    func retrySpaceEditing()
    /// Lists a space with the identity of a space whose display is away (nil ends it)
    func lendIdentity(_ stableID: String?, toSpace ownStableID: String)

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws

    /// Per display (UUID), the Mission Control desktops the spaces leave unused, for Settings to name
    var unusedDesktops: [String: Int] { get }
    /// Mission Control is open (the spaces wait with what they would change on their own until it closes)
    var missionControlIsOpen: Bool { get set }

    /// Whether windows wait out of view that quitting has to put back
    var hasParkedWindows: Bool { get }
    /// Puts every parked window back where it was, before TilingBud quits
    func putWindowsBack() async
}

/// What a space provider uses of the backend
protocol SpaceHost: AnyObject {
    /// Spaces and windows as they are now; read again when the last read is old
    func currentSnapshot() async -> (spaces: [Space], windows: [Window])
    /// Something changed that the last read does not show yet
    func snapshotChanged()
    /// Moves windows to the given frames
    func place(_ frames: [Int: CGRect]) async
    /// Focuses a window on a shown space again after each pause until it has the focus or a newer focus request started
    func repeatFocusUntilItHolds(_ window: Window, generation: Int) async throws
}
