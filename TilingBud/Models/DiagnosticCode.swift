// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DiagnosticCode.swift
//  TilingBud
//
//  The codes a capability status carries for support: how a feature works on this Mac, or why it does not. They
//  appear only in the log and in `tilingbud doctor`, never in the interface; what each one means is written here and
//  in the table "Diagnostic codes" of docs/macos-compatibility.md.
//

import Foundation

nonisolated enum DiagnosticCode: String, CaseIterable {

    // MARK: How a feature works

    /// Spaces per display from `SLSCopyManagedDisplaySpaces`
    case spacesManagedDisplay = "spaces.managed-display"
    /// Window to space through `SLSCopySpacesForWindows`
    case mappingSpacesForWindows = "mapping.spaces-for-windows"
    /// Window to space through `SLSCopyWindowsWithOptionsAndTags`, one call per space
    case mappingWindowsPerSpace = "mapping.windows-per-space"
    /// Focus with `_SLPSSetFrontProcessWithOptions`, the key-window event record and `AXRaise`: works across spaces
    case focusFrontProcess = "focus.front-process"
    /// Focus with `AXRaise` and app activation: the shown space only
    case focusAXRaise = "focus.ax-raise"
    /// Switching tries, in the profile's order: focus a window there, the helper window, the Dock swipe, the
    /// "Switch to Desktop N" shortcut; none tried yet
    case switchStrategies = "switch.strategies"
    /// As `switch.strategies`, the Dock swipe carrying the IOHID payload (macOS 27)
    case switchStrategiesPayload = "switch.strategies-payload"
    /// Switched by focusing a window on the target space
    case switchWindowFocus = "switch.window-focus"
    /// Switched by fronting TilingBud's helper window moved to the target space
    case switchHelperWindow = "switch.helper-window"
    /// Switched by the synthetic Dock swipe
    case switchDockSwipe = "switch.dock-swipe"
    /// Switched by the "Switch to Desktop N" shortcut
    case switchDesktopShortcut = "switch.desktop-shortcut"
    /// Spaces created and removed through Mission Control's Accessibility tree (`mc.spaces.add`, `AXRemoveDesktop`)
    case spaceEditMissionControl = "space-edit.mission-control"
    /// A space moved to another display with `SLSPerformAsynchronousBridgedWindowManagementOperation` and the bridged
    /// space move class
    case spaceMoveBridged = "space-move.bridged"
    /// Moving windows needs `SLSCopySpacesForWindows` to check the result; no move strategy chosen yet
    case moveStrategies = "move.strategies"
    /// `SLSPerformAsynchronousBridgedWindowManagementOperation` with the bridged move class
    case moveBridged = "move.bridged"
    /// The window held at its title bar while "Move left/right a space" switches
    case moveDrag = "move.drag"
    /// All windows of an app moved with `SLSProcessAssignToSpace` and the assignment released with space 0
    case moveProcessAssignment = "move.process-assignment"
    /// Frames set through Accessibility and read back
    case tilingAXFrames = "tiling.ax-frames"
    /// Workspaces of TilingBud's own (`spaces = "virtual"`): switched, created and moved between by parking windows at
    /// the edge of their display through Accessibility
    case spacesVirtual = "spaces.virtual"
    /// `SLSProcessAssignToAllSpaces` / `SLSProcessAssignToSpace` per application
    case propertiesProcessAssignment = "properties.process-assignment"
    /// Overlay windows ordered next to their windows (public API)
    case bordersOverlay = "borders.overlay"
    /// Carbon hot keys (public API, no permission)
    case shortcutsCarbon = "shortcuts.carbon"
    /// An event tap for gesture and scroll wheel events (public API, Accessibility)
    case rowSwipeTap = "row-swipe.tap"

    // MARK: Why a feature does not work

    /// The window manager does not offer the feature (a test fake without the operation)
    case backendUnsupported = "backend.unsupported"
    /// Nothing decided about the feature
    case notEvaluated = "not-evaluated"
    /// `SLSMainConnectionID` missing
    case missingConnection = "missing.connection"
    /// `SLSCopyManagedDisplaySpaces` missing
    case missingSpaceList = "missing.space-list"
    /// Neither `SLSCopySpacesForWindows` nor `SLSCopyWindowsWithOptionsAndTags`
    case missingWindowSpaces = "missing.window-spaces"
    /// `_AXUIElementGetWindow` missing: no window IDs for Accessibility elements
    case missingWindowID = "missing.window-id"
    /// `SLSCopySpacesForWindows` missing: a move cannot be checked
    case missingMoveCheck = "missing.move-check"
    /// `SLSProcessAssignToAllSpaces` or `SLSProcessAssignToSpace` missing
    case missingProcessAssignment = "missing.process-assignment"
    /// `_SLPSSetFrontProcessWithOptions` or `GetProcessForPID` missing
    case missingFrontProcess = "missing.front-process"
    /// The bridged move function or class missing
    case missingBridgedMove = "missing.bridged-move"
    /// The feature needs the space list, which is not available
    case needsSpaceList = "needs.space-list"
    /// Launch self-test: the space list returned nothing
    case selfTestNoData = "self-test.no-data"
    /// Launch self-test: the space list did not parse; the detail is the parser's message
    case selfTestUnusable = "self-test.unusable"
    /// Launch self-test: a display without an identifiable active space; the detail names the display
    case selfTestNoActiveSpace = "self-test.no-active-space"
    /// Launch self-test: no application window maps to a listed space
    case selfTestNoMappedWindow = "self-test.no-mapped-window"
    /// Reading the space list failed later; the detail is the error
    case spaceListUnreadable = "space-list.unreadable"
    /// Mission Control did not do what was asked on this build; the detail is the macOS version and what was observed
    case spaceEditRefused = "space-edit.refused"
    /// The drag fallback needs Accessibility
    case dragNeedsAccessibility = "drag.needs-accessibility"
    /// The drag fallback needs "Move left/right a space" switched on
    case dragNeedsShortcut = "drag.needs-shortcut"
    /// Every move strategy failed or cannot run; the detail lists each one's code
    case moveNoneWorks = "move.none-works"
    /// The event tap for swipes could not be created (Accessibility not granted, or macOS refused it)
    case rowSwipeNoTap = "row-swipe.no-tap"
    /// Always on top for another app's window: only the window's app or the Dock's connection (universal owner,
    /// reachable with SIP partly off) can change its level; `SLSSetWindowLevel` from TilingBud returns success
    /// without effect, and raising it again after every focus change broke the focus (27.0.1, 2026-10-01)
    case alwaysOnTopForeignWindow = "always-on-top.foreign-window"
    /// On all spaces with workspaces of TilingBud's own: every window belongs to one workspace
    case allSpacesVirtual = "all-spaces.virtual"
}
