// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowServerSource.swift
//  TilingBud
//
//  Reads spaces and windows from the window server. A protocol so the native
//  backend can be tested with fixture data and with "capability missing" behavior.
//

import Foundation
import CoreGraphics
import AppKit

nonisolated protocol WindowServerSource {
    /// Raw display/space dictionaries, or nil if the space listing function is unavailable
    func displaySpaces() -> [[String: Any]]?

    /// Space ID currently shown on the display, from the dedicated call; nil if unavailable
    func currentSpace(ofDisplay identifier: String) -> Int?

    /// UUID of the display with menu bar focus, if known
    func focusedDisplayIdentifier() -> String?

    /// Space IDs the window server places each window on. Windows without a space,
    /// or all windows if the query is unavailable, are missing from the result.
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]]

    /// All windows (including off-screen ones), front to back
    func allWindowInfos() -> [[String: Any]]

    /// Windows currently on screen, front to back (used for the pseudo-space fallback)
    func onScreenWindowInfos() -> [[String: Any]]

    /// PID of the frontmost application
    func frontmostPid() -> Int?

    /// Whether the process is a regular application (shows in the Dock), as opposed to
    /// a background service or agent whose windows are helper windows
    func isRegularApplication(pid: Int) -> Bool

    /// Whether the window is a window of its own, not a sheet, panel, popover or hidden helper window
    /// (`WindowServerProperties.isTopLevel`); true when it cannot be read. `ignoringCycle` for a window below the normal
    /// level, which its app leaves out of window cycling too
    func isTopLevel(windowID: Int, ignoringCycle: Bool) -> Bool

    /// Whether the window is a sheet or belongs to another window (`WindowServerProperties.isAttached`); true when it
    /// cannot be read, so that nothing takes in a window it cannot tell apart
    func isAttached(windowID: Int) -> Bool

    /// Whether the window is ordered in, on whichever space; nil when it cannot be read
    func isOrderedIn(windowID: Int) -> Bool?

    /// Whether the app keeps the window ordered out for later, neither shown nor minimized; nil when it cannot be read
    func isKeptOrderedOut(windowID: Int) -> Bool?

    /// Whether the app is hidden (Hide in its menu, Cmd-H)
    func isHiddenApplication(pid: Int) -> Bool
}

nonisolated extension WindowServerSource {
    func isTopLevel(windowID: Int, ignoringCycle: Bool) -> Bool { true }
    func isAttached(windowID: Int) -> Bool { false }
    func isOrderedIn(windowID: Int) -> Bool? { nil }
    func isKeptOrderedOut(windowID: Int) -> Bool? { nil }
    func isHiddenApplication(pid: Int) -> Bool { false }
}

/// Window server access through the resolved private functions and public CoreGraphics.
nonisolated struct SystemWindowServer: WindowServerSource {
    let api: SkyLightAPI

    /// Whether the window server still has the window (public API, one window)
    static func windowExists(_ id: Int) -> Bool {
        description(of: id) != nil
    }

    /// Whether the window server shows the window now (public API, one window)
    static func isOnScreen(_ id: Int) -> Bool {
        description(of: id)?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// The level of one window (public API), nil when the window server no longer has it
    static func level(of id: Int) -> Int? {
        description(of: id)?[kCGWindowLayer as String] as? Int
    }

    /// The window server's description of one window (public API), nil when it no longer has it
    private static func description(of id: Int) -> [String: Any]? {
        guard let windowID = UInt(exactly: id) else { return nil }
        var value = UnsafeRawPointer(bitPattern: windowID)
        guard let array = CFArrayCreate(nil, &value, 1, nil),
              let descriptions = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return nil }
        return descriptions.first
    }

    /// Options for the window-to-space query: all space kinds
    private let allSpacesMask: Int32 = 7

    /// Options for the per-space window query. On macOS 27 (26A428) option 0x1 returns a
    /// superset of all windows of a space (later filtered to application windows), while
    /// 0x2 misses windows that the per-window query places on the space.
    // macos-behavior: space-window-query-option
    private let windowQueryOptions: Int32 = 0x1

    private var connection: Int32? { api.mainConnectionID?() }

    func displaySpaces() -> [[String: Any]]? {
        guard let connection, let copy = api.copyManagedDisplaySpaces else { return nil }
        return copy(connection)?.takeRetainedValue() as? [[String: Any]]
    }

    func currentSpace(ofDisplay identifier: String) -> Int? {
        guard let connection, let current = api.managedDisplayGetCurrentSpace else { return nil }
        let id = current(connection, identifier as CFString)
        return id == 0 ? nil : Int(id)
    }

    func focusedDisplayIdentifier() -> String? {
        guard let connection, let copy = api.copyActiveMenuBarDisplayIdentifier else { return nil }
        return copy(connection)?.takeRetainedValue() as String?
    }

    /// Each space asked for its windows, the relation inverted: one query per space instead of one per window
    /// (`SLSCopySpacesForWindows` with several IDs only returns the union). Measured 2026-11-16 on 27.0.1 (26A434),
    /// SIP on, 378 windows on 10 spaces: 0.27 ms against 5.6 ms, the same spaces for every window; the safety-net read
    /// runs every second, and the query per window was its largest part. The per-space query leaves out a window on
    /// all spaces (a Preview window with `all_spaces` got no space and so no border): every window it does
    /// not place is asked on its own, as when the per-space query is missing.
    // macos-behavior: space-windows-query
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] {
        guard let connection else { return [:] }
        var result: [Int: [Int]] = [:]
        if api.copyWindowsWithOptionsAndTags != nil, let raw = displaySpaces(), let displays = try? SpaceListing.parse(raw) {
            let wanted = Set(ids)
            for space in displays.flatMap(\.spaces) {
                for windowID in windowIDs(inSpace: space.id) where wanted.contains(windowID) {
                    result[windowID, default: []].append(space.id)
                }
            }
        }
        guard let copy = api.copySpacesForWindows else { return result }
        for id in ids where result[id] == nil {
            let spaces = (copy(connection, allSpacesMask, [id] as CFArray)?.takeRetainedValue() as? [NSNumber])?
                .map(\.intValue) ?? []
            if !spaces.isEmpty { result[id] = spaces }
        }
        return result
    }

    func allWindowInfos() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    func onScreenWindowInfos() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
    }

    func frontmostPid() -> Int? {
        Self.frontmostPid()
    }

    /// The front app's process. Launch Services can lack the pid of an app another process started (an app started by
    /// its own launcher is frontmost with pid -1, 27.3, 2026-12-08), which left no window focused. Its pid is then the
    /// owner's of its frontmost window on screen
    // macos-behavior: frontmost-app-without-pid
    nonisolated static func frontmostPid() -> Int? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.processIdentifier > 0 { return Int(app.processIdentifier) }
        let infos = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return infos.first {
            ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerName as String] as? String) == app.localizedName
        }?[kCGWindowOwnerPID as String] as? Int
    }

    func isRegularApplication(pid: Int) -> Bool {
        NSRunningApplication(processIdentifier: pid_t(pid))?.activationPolicy == .regular
    }

    func isTopLevel(windowID: Int, ignoringCycle: Bool) -> Bool {
        WindowServerProperties.isTopLevel(windowID: windowID, ignoringCycle: ignoringCycle, api: api) ?? true
    }

    func isAttached(windowID: Int) -> Bool {
        WindowServerProperties.isAttached(windowID: windowID, api: api) ?? true
    }

    func isOrderedIn(windowID: Int) -> Bool? {
        WindowServerProperties.isOrderedIn(windowID: windowID, api: api)
    }

    func isKeptOrderedOut(windowID: Int) -> Bool? {
        WindowServerProperties.isKeptOrderedOut(windowID: windowID, api: api)
    }

    func isHiddenApplication(pid: Int) -> Bool {
        NSRunningApplication(processIdentifier: pid_t(pid))?.isHidden ?? false
    }

    /// Window IDs the window server places on a space, via the per-space query.
    /// Used as fallback and to cross-check the per-window query.
    func windowIDs(inSpace spaceID: Int) -> [Int] {
        guard let connection, let copy = api.copyWindowsWithOptionsAndTags else { return [] }
        var setTags: UInt64 = 0
        var clearTags: UInt64 = 0
        let result = copy(connection, 0, [spaceID] as CFArray, windowQueryOptions, &setTags, &clearTags)?
            .takeRetainedValue() as? [NSNumber]
        return result?.map(\.intValue) ?? []
    }
}
