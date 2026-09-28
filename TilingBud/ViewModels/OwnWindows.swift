// SPDX-License-Identifier: GPL-3.0-or-later
//
//  OwnWindows.swift
//  TilingBud
//
//  TilingBud's own titled windows as windows of the snapshot. The window list of the backends
//  leaves out this app's windows (Accessibility calls to the own process can hang); the store adds
//  them here from AppKit, which knows them without asking anyone.
//

import AppKit

@MainActor
enum OwnWindows {

    /// Visible titled windows of this app. Borderless ones (window borders, the stack bar) are not
    /// windows the user works in and are left out.
    static func read(api: SkyLightAPI = .system) -> [Window] {
        let windows = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized && $0.styleMask.contains(.titled) }
        guard !windows.isEmpty else { return [] }
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let spaces = SystemWindowServer(api: api).spaceIDs(forWindows: windows.map(\.windowNumber))
        return windows.compactMap { window in
            // A window on all spaces (a window rule for TilingBud) is on the shown space wherever the user is
            let isSticky = window.collectionBehavior.contains(.canJoinAllSpaces)
            guard let space = spaces[window.windowNumber]?.first ?? (isSticky ? 0 : nil) else { return nil }
            let frame = window.frame
            return Window(
                id: window.windowNumber, pid: ownPid, app: "TilingBud", title: window.title, space: space,
                frame: Window.WindowFrame(x: frame.minX, y: screenHeight - frame.maxY, w: frame.width, h: frame.height),
                hasFocus: window.isKeyWindow && NSApp.isActive, state: .shown, isSticky: isSticky)
        }
    }
}
