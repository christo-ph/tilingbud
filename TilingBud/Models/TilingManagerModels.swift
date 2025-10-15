// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingManagerModels.swift
//  TilingBud
//
//  Protocol-based models for tiling manager abstraction.
//  Defines the common interface that all tiling manager implementations must follow,
//  along with shared data models for spaces and windows.
//

import Foundation
import CoreGraphics

// MARK: - Core Models

/// Represents a virtual desktop space in the tiling window manager.
/// Each space can contain multiple windows and has a specific layout type.
internal struct Space: Identifiable {
    /// Unique identifier for the space
    let id: Int

    /// Human-readable index of the space (typically 1-based)
    let index: Int

    /// Custom label/name for the space
    var label: String

    /// The symbol shown with the name (`[[space]] icon`), set with the name from the configuration
    var icon: SpaceIcon?

    /// The saved layout the space keeps (`[[space]] layout_preset`), set with the name from the configuration
    var savedLayout: String?

    /// The tiling layout algorithm used for this space
    let type: SpaceType

    /// Display/monitor number this space belongs to
    let display: Int

    /// Whether this space currently has focus
    var hasFocus: Bool

    /// Whether this space is currently visible on screen
    var isVisible: Bool

    /// Mission Control's identifier of the space, which stays with it when other spaces are added, removed or
    /// reordered (settings for a space are stored by it); nil when the backend does not know one
    var stableID: String?

    /// 1-based position among the regular spaces of its display, as Mission Control counts ("Desktop 1" on every
    /// display); the number users see and type. Nil for full-screen spaces
    var displayPosition: Int?

    /// UUID of the space's display, to match it with `DisplayFacts`; nil when the backend does not know it
    var displayIdentifier: String?

    /// 1-based position among all spaces of its display in Mission Control's order, full-screen spaces included; nil
    /// when the backend does not know it
    var missionControlPosition: Int?

    /// Whether TilingBud added this space as the stand-in for the first space of a display that went away
    var isStandIn = false

    /// The number typed for the space (commands, shortcuts): its position on its display, else its index
    var number: Int { displayPosition ?? index }

    /// The number its pill shows: the desktop number; a full-screen space, which has none, shows its place among the
    /// spaces of its display (the third space on a display with two desktops shows 3, not its index across displays)
    nonisolated var labelNumber: Int { displayPosition ?? missionControlPosition ?? index }

    /// Layout type for arranging windows within a space
    enum SpaceType: String {
        /// Binary space partitioning - windows split recursively
        case bsp

        /// Stacked layout - windows on top of each other
        case stack

        /// Floating layout - windows can be freely positioned
        case float

        /// Native macOS full-screen space (holds a single full-screen window)
        case fullscreen
    }
}

/// Represents a window managed by the tiling window manager.
/// Contains both metadata and geometric information about the window.
internal struct Window: Identifiable {
    /// Unique identifier for the window (assigned by tiling manager)
    let id: Int

    /// Process ID of the application that owns this window
    let pid: Int

    /// Name of the application (e.g., "Safari", "Terminal")
    let app: String

    /// Current window title (typically document name or page title)
    let title: String

    /// ID of the space this window belongs to (`Space.id`)
    let space: Int

    /// Position and size of the window
    let frame: WindowFrame

    /// Whether this window currently has keyboard focus
    let hasFocus: Bool

    /// Where the user can see the window: on screen, in the Dock, hidden with its app, or on another space
    let state: WindowState

    /// Whether this window appears on all spaces (sticky/pinned)
    let isSticky: Bool


    /// Geometric frame for a window's position and size
    struct WindowFrame {
        /// X coordinate (pixels from left edge of screen)
        let x: Double

        /// Y coordinate (pixels from top edge of screen)
        let y: Double

        /// Width in pixels
        let w: Double

        /// Height in pixels
        let h: Double
    }

}

/// Where the user can see a window. Decided once, while the snapshot is built; everything else reads it.
nonisolated enum WindowState: String, Equatable {
    /// On screen on a shown space
    case shown
    /// In the Dock
    case minimized
    /// Its app is hidden (Hide in its menu, Cmd-H)
    case appHidden
    /// Shown only while its app is active (`hidesOnDeactivate`, such as iTerm2's update dialog). While its app is not
    /// active it is on no space for the user: TilingBud moves it along to the space shown on its display, and no space
    /// lists it.
    case hidesWithApp
    /// On a space that is not shown
    case otherSpace
}

nonisolated extension Window {
    /// Whether the window is on screen
    var isVisible: Bool { state == .shown }

    /// Whether the window is in the Dock
    var isMinimized: Bool { state == .minimized }

    /// Copy of this window with another title.
    func withTitle(_ newTitle: String) -> Window {
        Window(
            id: id, pid: pid, app: app, title: newTitle, space: space, frame: frame,
            hasFocus: hasFocus, state: state, isSticky: isSticky)
    }

    /// Copy of this window with or without the focus.
    func withFocus(_ focused: Bool) -> Window {
        Window(
            id: id, pid: pid, app: app, title: title, space: space, frame: frame,
            hasFocus: focused, state: state, isSticky: isSticky)
    }

    /// Copy of this window in another state; a window that is not shown has no focus
    func withState(_ newState: WindowState) -> Window {
        Window(
            id: id, pid: pid, app: app, title: title, space: space, frame: frame,
            hasFocus: hasFocus && newState == .shown, state: newState, isSticky: isSticky)
    }

    /// Copy of this window assigned to another space.
    func withSpace(_ spaceId: Int) -> Window {
        Window(
            id: id, pid: pid, app: app, title: title, space: spaceId, frame: frame,
            hasFocus: hasFocus, state: state, isSticky: isSticky)
    }
}

/// Spaces and windows read together, so both describe the same moment.
internal struct SpaceSnapshot {
    var spaces: [Space]
    /// Windows of other apps; everything that arranges, moves or lists windows uses these
    var windows: [Window]
    /// TilingBud's own titled windows (Settings, permissions). Kept apart so nothing arranges,
    /// moves or reads them through Accessibility by accident; a feature that should treat them
    /// like other windows (the borders) asks for `windowsIncludingOwn`.
    var ownWindows: [Window] = []
    /// A space switch shown before macOS finished it (`SpaceStore.showSwitch`): only for showing it at once (menu bar,
    /// borders). The windows of the target space are not on screen yet, so nothing arranges or acts on it.
    var isPrediction = false

    /// `windows` and `ownWindows` front to back: a focused own window is in front of all others.
    var windowsIncludingOwn: [Window] {
        ownWindows.filter(\.hasFocus) + windows + ownWindows.filter { !$0.hasFocus }
    }

    /// Windows shown for a space: those on it plus sticky ones (visible on every space); a window that hides with its
    /// app is on none.
    func windows(forSpace spaceId: Int) -> [Window] {
        windows.filter { ($0.space == spaceId || $0.isSticky) && $0.state != .hidesWithApp }
    }

    /// The space that has focus, if any.
    var focusedSpace: Space? {
        spaces.first(where: { $0.hasFocus })
    }

    /// The focused window on the focused space, if any.
    var focusedWindow: Window? {
        guard let space = focusedSpace else { return nil }
        return windows(forSpace: space.id).first(where: { $0.hasFocus })
    }

    /// Regular spaces of a display in their order. Spaces without a number per display count together, so then every
    /// display's list holds all spaces.
    func regularSpaces(onDisplay display: Int) -> [Space] {
        let regular = spaces.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index }
        guard regular.contains(where: { $0.displayPosition != nil }) else { return regular }
        return regular.filter { $0.display == display }
    }

    /// The space with this number (as Mission Control counts on each display) on a display
    func space(number: Int, onDisplay display: Int) -> Space? {
        regularSpaces(onDisplay: display).first { $0.number == number }
    }

    /// The regular spaces whose name (`nameOf`, from `[[space]]`) is `name`, ignoring case; a reference by name is
    /// usable only when exactly one space has it
    func spaces(named name: String, nameOf: (Space) -> String?) -> [Space] {
        spaces.filter { $0.type != .fullscreen && nameOf($0)?.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The display number (`Space.display`) of the display with this UUID
    func displayNumber(identifier: String) -> Int? {
        spaces.first { $0.displayIdentifier?.caseInsensitiveCompare(identifier) == .orderedSame }?.display
    }

    /// Windows the menu bar lists for a space: `windows(forSpace:)` plus TilingBud's own (Settings)
    func listedWindows(forSpace spaceId: Int) -> [Window] {
        windowsIncludingOwn.filter { ($0.space == spaceId || $0.isSticky) && $0.state != .hidesWithApp }
    }

    /// The focused window for the menu bar, which may be TilingBud's own
    var listedFocusedWindow: Window? {
        guard let space = focusedSpace else { return nil }
        return listedWindows(forSpace: space.id).first(where: { $0.hasFocus })
    }
}

// MARK: - Tiling Manager Protocol

/// What commands and views ask of the window manager: `NativeManager` (macOS itself, the only one) and the
/// fakes of the tests.
internal protocol TilingManagerProtocol: AnyObject {

    // MARK: - Query Methods

    /// Reads spaces and windows together, as one consistent snapshot
    func querySnapshot() async throws -> SpaceSnapshot

    // MARK: - Control Methods

    /// Switches focus to a specific space by its index.
    ///
    /// - Parameter index: The space index to switch to
    /// - Throws: Implementation-specific errors (e.g., TilingManagerError)
    func switchToSpace(index: Int) async throws

    /// Focuses a specific window by its ID.
    ///
    /// - Parameter id: The window ID to focus
    /// - Throws: Implementation-specific errors (e.g., TilingManagerError)
    func focusWindow(id: Int) async throws

    /// Gives the focused space's last active window the focus when no window has it, e.g. after Mission Control
    /// closed without a choice
    func restoreFocus() async throws

    // MARK: - Monitoring

    /// Starts monitoring for window/space changes.
    /// Implementations may use polling, event listeners, or external signals.
    ///
    /// - Parameter onChange: Callback invoked when changes are detected
    /// - Throws: Implementation-specific errors if monitoring setup fails
    func startMonitoring(onChange: @escaping () -> Void) throws

    /// Stops monitoring for changes.
    func stopMonitoring()

    // MARK: - Properties

    /// Whether the manager can work
    var isAvailable: Bool { get }

    /// Name of the manager, for the log
    var name: String { get }

    // MARK: - Optional Operations

    /// Availability of each capability on the running system.
    /// The default implementation reports nothing (empty dictionary).
    var capabilities: [Capability: CapabilityStatus] { get }

    /// Permissions and system settings the backend's features depend on, per feature.
    /// The default implementation declares none.
    var requirementNeeds: [SystemRequirements.Need] { get }

    /// Moves a window to another space without changing the active space.
    ///
    /// - Parameters:
    ///   - id: The window ID to move
    ///   - spaceId: The target space ID
    /// - Throws: `TilingManagerError.unsupported` by default
    func moveWindow(id: Int, toSpace spaceId: Int) async throws

    /// Moves a window to another space and, if `follow` is true, shows that space afterwards.
    /// Used for moves the user started (shortcut, menu); rules use `moveWindow(id:toSpace:)`.
    /// The default implementation moves, then switches by the space's index.
    func moveWindow(id: Int, toSpace spaceId: Int, follow: Bool) async throws

    /// Which window properties (for rules) this backend can apply.
    /// The default implementation reports both as unavailable.
    var windowPropertyStatuses: [WindowProperty: CapabilityStatus] { get }

    /// Shows all windows of an application on every space, or puts them back on one space.
    ///
    /// - Parameters:
    ///   - pid: The application
    ///   - enabled: True for all spaces, false to undo
    ///   - restoreSpaceID: The space to put the windows on when undoing
    /// - Throws: `TilingManagerError.unsupported` by default
    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws

    /// Creates a new space on a display.
    ///
    /// - Parameter displayPosition: 1-based position of the display in the display order (nil: the focused display)
    /// - Returns: The ID of the new space
    /// - Throws: `TilingManagerError.unsupported` by default
    func createSpace(onDisplay displayPosition: Int?) async throws -> Int

    /// Removes a space; its windows move to a neighboring space.
    /// - Throws: `TilingManagerError.unsupported` by default
    func destroySpace(id: Int) async throws

    /// Closes a window the way its close button does (the app may ask to save first).
    /// - Throws: `TilingManagerError.unsupported` by default
    func closeWindow(id: Int) async throws

    /// Minimizes a window into the Dock, or restores it.
    /// - Throws: `TilingManagerError.unsupported` by default
    func setWindowMinimized(id: Int, minimized: Bool) async throws

    /// Puts a window into macOS full screen (a space of its own) or takes it out.
    /// - Returns: Whether the window is in full screen afterwards
    /// - Throws: `TilingManagerError.unsupported` by default
    func toggleNativeFullScreen(id: Int) async throws -> Bool

    /// Opens Mission Control, App Exposé of the active app or Show Desktop, or closes it when it is open.
    /// - Throws: `TilingManagerError.unsupported` by default
    func showMissionControl(_ mode: MissionControlMode) async throws

    /// Moves a space with its windows to the end of another display's spaces; it keeps its identity.
    ///
    /// - Parameter identifier: UUID of the display
    /// - Throws: `TilingManagerError.unsupported` by default
    func moveSpace(id: Int, toDisplay identifier: String) async throws

    /// Puts a space at a position among the desktops of its display (1-based); it keeps its identity.
    ///
    /// - Throws: `TilingManagerError.unsupported` by default
    func moveSpace(id: Int, toPosition position: Int) async throws

    /// Lets a space stand in for one that is away: it is listed with that space's identifier, so its name, layout and
    /// rules apply to it; nil gives it its own back. The space is named by its own identifier, which stays with it
    /// across a restart of the Mac (space IDs start again). Does nothing by default
    func lendIdentity(_ stableID: String?, toSpace ownStableID: String)

    /// Moves all windows of an application to another space.
    ///
    /// - Returns: The outcome per window ID
    /// - Throws: `TilingManagerError.unsupported` by default
    func moveApplicationWindows(pid: Int, toSpace spaceId: Int) async throws -> [Int: WindowMoveResult]

    /// Places windows at the given frames (global coordinates, origin top left) and reports for each
    /// window where it ended up, so callers can learn minimum sizes.
    ///
    /// - Throws: `TilingManagerError.unsupported` by default
    func applyFrames(_ frames: [Int: CGRect]) async throws -> [Int: PlacementResult]
}

/// What happened to one window of `applyFrames`: placed (with the frame it took), superseded by a
/// newer request, unreachable or timed out.
typealias PlacementResult = FrameOutcome

/// Defaults for the test fakes, which implement only what their tests use; `NativeManager` implements every operation
extension TilingManagerProtocol {
    var capabilities: [Capability: CapabilityStatus] { [:] }

    var requirementNeeds: [SystemRequirements.Need] { [] }

    func applyFrames(_ frames: [Int: CGRect]) async throws -> [Int: PlacementResult] {
        throw TilingManagerError.unsupported
    }

    func restoreFocus() async throws {
        throw TilingManagerError.unsupported
    }

    func moveWindow(id: Int, toSpace spaceId: Int) async throws {
        throw TilingManagerError.unsupported
    }

    func moveWindow(id: Int, toSpace spaceId: Int, follow: Bool) async throws {
        try await moveWindow(id: id, toSpace: spaceId)
        guard follow, let target = try await querySnapshot().spaces.first(where: { $0.id == spaceId }) else { return }
        try await switchToSpace(index: target.index)
    }

    var windowPropertyStatuses: [WindowProperty: CapabilityStatus] {
        [.onAllSpaces: .unavailable(code: .backendUnsupported, advice: "Not reported"),
         .alwaysOnTop: .unavailable(code: .backendUnsupported, advice: "Not reported")]
    }

    func setApplicationOnAllSpaces(pid: Int, enabled: Bool, restoreSpaceID: Int?) async throws {
        throw TilingManagerError.unsupported
    }

    func createSpace(onDisplay displayPosition: Int?) async throws -> Int {
        throw TilingManagerError.unsupported
    }

    func destroySpace(id: Int) async throws {
        throw TilingManagerError.unsupported
    }

    func moveSpace(id: Int, toDisplay identifier: String) async throws {
        throw TilingManagerError.unsupported
    }

    func lendIdentity(_ stableID: String?, toSpace ownStableID: String) {}

    func moveSpace(id: Int, toPosition position: Int) async throws {
        throw TilingManagerError.unsupported
    }

    func closeWindow(id: Int) async throws {
        throw TilingManagerError.unsupported
    }

    func setWindowMinimized(id: Int, minimized: Bool) async throws {
        throw TilingManagerError.unsupported
    }

    func toggleNativeFullScreen(id: Int) async throws -> Bool {
        throw TilingManagerError.unsupported
    }

    func showMissionControl(_ mode: MissionControlMode) async throws {
        throw TilingManagerError.unsupported
    }

    func moveApplicationWindows(pid: Int, toSpace spaceId: Int) async throws -> [Int: WindowMoveResult] {
        throw TilingManagerError.unsupported
    }
}

/// Window properties a rule can ask for.
internal enum WindowProperty: String, CaseIterable {
    case onAllSpaces
    case alwaysOnTop
}

/// What happened to one window of a move.
internal enum WindowMoveResult: Equatable {
    case moved
    case failed(String)
}

nonisolated extension Window {
    var cgFrame: CGRect { CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h) }
}

/// What `space --toggle mission-control|show-desktop` and `window --toggle expose` open
nonisolated enum MissionControlMode: String, CaseIterable, Equatable {
    case missionControl = "mission-control"
    case showDesktop = "show-desktop"
    case expose
}
