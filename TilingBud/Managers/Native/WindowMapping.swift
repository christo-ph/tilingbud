// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMapping.swift
//  TilingBud
//
//  Builds Window models from the window server's window list and assigns each
//  window to its space. Pure logic over plain dictionaries for testability.
//

import Foundation
import CoreGraphics

nonisolated enum WindowMapping {

    /// Windows smaller than this in either dimension are treated as helper windows
    static let minimumSide: CGFloat = 50

    /// The window levels TilingBud lists and arranges: normal windows on level 0, and level -1 below them, where an app
    /// can put its window for a while (Claude's main window, until it is chosen in the Dock)
    static let listedLevels: Set<Int> = [0, belowNormalLevel]

    /// The level below the normal windows that `listedLevels` takes in; such a window comes up when its app is reopened
    static let belowNormalLevel = -1

    /// Levels from the Dock's up hold menus, notices and overlays: neither "Arrange" nor a rule with `list = true` lists them
    static let ruleLevelLimit = Int(CGWindowLevelForKey(.dockWindow))

    /// Builds the windows that belong to a known space.
    ///
    /// Only regular application windows (`listedLevels`) with a name and bounds are kept, and
    /// only if the window server places them on at least one known space; helper windows
    /// without a space are dropped. A window that is on more than one space is sticky.
    /// `Window.space` holds the managed space ID, which stays stable when spaces are reordered.
    ///
    /// A window on a shown space that is not on screen is minimized, or hidden with its app when the app is hidden
    /// (`WindowState`); a window that hides while its app is inactive is told apart later, by `HiddenWindowFollower`.
    ///
    /// The window server lists many helper windows next to real ones. They are dropped when
    /// they are fully transparent, smaller than 50 points in either dimension, owned by a
    /// process that is not a regular application (background services, agents), or not windows of their own (sheets,
    /// panels, popovers, hidden helper windows such as Safari's address bar suggestions). This is the one place that
    /// decides which windows exist for TilingBud; every listing reads the result.
    ///
    /// - Parameters:
    ///   - infos: Entries of `CGWindowListCopyWindowInfo` (all windows, front to back)
    ///   - spaces: Known spaces
    ///   - spaceIDsForWindow: Space IDs the window server reports for a window ID
    ///   - frontmostPid: PID of the frontmost application
    ///   - focusedWindowID: The frontmost app's focused window from Accessibility; nil takes its first on-screen window.
    ///     A focused window on a level that is not listed (a reminder floating above the others) leaves every listed
    ///     window without the focus
    ///   - ownPid: PID of this app; its windows are excluded
    ///   - isHelperWindow: Whether a window, by its ID and level, is not a window of its own (sheet, panel, popover,
    ///     helper); asked last, for the windows that passed every other check
    ///   - keepsLevel: Which window levels are kept; `listedLevels` unless asked for the others
    ///   - admitted: Whether the window (id, pid, app, title) is listed although its level, below `ruleLevelLimit`, or its
    ///     tags would leave it out: chosen with "Arrange" in Settings, or by a rule with `list = true`
    ///   - isAttached: Whether a window is a sheet or belongs to another window; never admitted, asked only for an
    ///     admitted helper window
    static func buildWindows(
        infos: [[String: Any]],
        spaces: [ListedSpace],
        spaceIDsForWindow: (Int) -> [Int],
        frontmostPid: Int?,
        focusedWindowID: Int? = nil,
        ownPid: Int,
        isRegularApp: (Int) -> Bool = { _ in true },
        isHiddenApp: (Int) -> Bool = { _ in false },
        isHelperWindow: (_ id: Int, _ level: Int) -> Bool = { _, _ in false },
        keepsLevel: (Int) -> Bool = { listedLevels.contains($0) },
        admitted: (_ id: Int, _ pid: Int, _ app: String, _ title: String) -> Bool = { _, _, _, _ in false },
        isAttached: (_ id: Int) -> Bool = { _ in true }
    ) -> [Window] {
        let knownSpaceIDs = Set(spaces.map { $0.space.id })
        let visibleSpaceIDs = Set(spaces.filter { $0.space.isVisible }.map { $0.space.id })
        var windows: [Window] = []

        for info in infos {
            guard let level = info[kCGWindowLayer as String] as? Int,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int, pid != ownPid,
                  let app = info[kCGWindowOwnerName as String] as? String, !app.isEmpty,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let title = info[kCGWindowName as String] as? String ?? ""
            guard keepsLevel(level) || (level < ruleLevelLimit && admitted(id, pid, app, title)),
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  bounds.width >= minimumSide, bounds.height >= minimumSide,
                  isRegularApp(pid), !isHelperWindow(id, level) || (admitted(id, pid, app, title) && !isAttached(id)) else {
                continue
            }

            let windowSpaces = spaceIDsForWindow(id).filter { knownSpaceIDs.contains($0) }
            guard let firstSpace = windowSpaces.first else { continue }

            let isSticky = windowSpaces.count > 1
            let spaceID = windowSpaces.first(where: { visibleSpaceIDs.contains($0) }) ?? firstSpace
            let onScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false

            windows.append(Window(
                id: id,
                pid: pid,
                app: app,
                title: title,
                space: spaceID,
                frame: Window.WindowFrame(
                    x: bounds.origin.x, y: bounds.origin.y, w: bounds.size.width, h: bounds.size.height),
                hasFocus: false,
                state: onScreen ? .shown
                    : !visibleSpaceIDs.contains(spaceID) ? .otherSpace
                    : isHiddenApp(pid) ? .appHidden : .minimized,
                isSticky: isSticky
            ))
        }
        let focusOnUnlistedLevel = focusedWindowID.map { focused in
            !windows.contains { $0.id == focused } && infos.contains { info in
                info[kCGWindowNumber as String] as? Int == focused
                    && (info[kCGWindowLayer as String] as? Int).map { !keepsLevel($0) } ?? false
            }
        } ?? false
        return focusOnUnlistedLevel ? windows : withFocus(windows, frontmostPid: frontmostPid, focusedWindowID: focusedWindowID)
    }

    /// Marks the focused window among the kept ones: the app's focused window by Accessibility; when that is not one of
    /// them (none read, or a sheet or popover in front) the first on-screen window of the frontmost app, as the
    /// list is ordered front to back. The order alone was wrong for UTM: its key window stayed behind its virtual
    /// machine's window, which `stacked` then brought forward (26.6.2, 2026-09-29).
    // macos-behavior: app-picks-its-own-key-window
    private static func withFocus(_ windows: [Window], frontmostPid: Int?, focusedWindowID: Int?) -> [Window] {
        let focusedID = windows.first { $0.id == focusedWindowID && $0.pid == frontmostPid }?.id
            ?? windows.first { $0.pid == frontmostPid && $0.isVisible }?.id
        return windows.map { $0.id == focusedID ? $0.withFocus(true) : $0 }
    }
}
