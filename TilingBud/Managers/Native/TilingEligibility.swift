// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingEligibility.swift
//  TilingBud
//
//  Decides which windows take part in a layout. Dialogs, sheets, floating panels, windows whose size
//  cannot be set, minimized and full-screen windows, and apps the user marked as floating are left alone.
//

import Foundation

/// Accessibility attributes that decide whether a window can be tiled.
nonisolated struct WindowAttributes: Equatable {
    var role: String?
    var subrole: String?
    var isMinimized: Bool
    var isFullScreen: Bool
    /// False when the app does not allow the window's size to be set or disables its zoom button (a dialog or other
    /// fixed-size window); true when it is not known
    var isResizable: Bool = true
    /// Whether the window is its app's main window; nil when the app reports none or it cannot be read
    var isMainWindow: Bool?
}

nonisolated enum TilingEligibility {

    static let windowRole = "AXWindow"
    static let standardWindowSubrole = "AXStandardWindow"

    static func isTileable(_ attributes: WindowAttributes) -> Bool {
        attributes.role == windowRole
            && attributes.subrole == standardWindowSubrole
            && !attributes.isMinimized
            && !attributes.isFullScreen
            && attributes.isResizable
    }
}
