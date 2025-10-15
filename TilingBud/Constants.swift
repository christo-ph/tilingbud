// SPDX-License-Identifier: GPL-3.0-or-later
//
//  Constants.swift
//  TilingBud
//
//  Centralized constants for layout and sizing of the menu bar status view.
//  All measurements are in points (AppKit CGFloat).
//

import Foundation
import AppKit

/// Layout constants for the menu bar status view.
/// These values control icon sizes, spacing, fonts, and limits for the menu bar UI.
enum MenuBarLayout {

    // MARK: - Icon Sizes

    /// Size of normal (unfocused) app icons in points
    static let iconSizeNormal: CGFloat = 20

    /// Size of highlighted (focused) app icons in points
    /// Slightly larger to draw attention to the currently focused window
    static let iconSizeHighlighted: CGFloat = 22

    /// Maximum icon size used for spacing calculations
    /// Set to normal size for tighter, more compact spacing
    static let iconSizeMax: CGFloat = 20

    /// Opacity for normal (unfocused) icons
    static let iconAlphaNormal: CGFloat = 0.9

    /// Opacity for highlighted (focused) icons
    /// Full opacity to emphasize the focused window
    static let iconAlphaHighlighted: CGFloat = 1.0

    // MARK: - Spacing

    /// Gap between icons in normal mode (no gap for tightest layout)
    static let iconGap: CGFloat = 0

    /// Gap between icons in compact mode (negative value creates overlapping)
    static let iconGapCompact: CGFloat = -12

    /// Total width per icon including gap in normal mode
    /// Calculated as iconSizeMax + iconGap = 20 points
    static let iconTotalWidth: CGFloat = iconSizeMax + iconGap

    /// Total width per icon in compact mode (icons overlap)
    /// Calculated as iconSizeMax + iconGapCompact = 8 points
    static let iconTotalWidthCompact: CGFloat = iconSizeMax + iconGapCompact

    /// Room at both edges of a pill, between the edge and its content (icons bring a transparent margin of their own)
    static let pillInset: CGFloat = 2

    /// Room between the label, the icons and the window title of a pill
    static let pillContentSpacing: CGFloat = 4

    /// Room between the edges of a label block and the parts on it
    static let labelBlockPadding: CGFloat = 5

    /// Left margin for the entire menu bar view
    static let menuBarLeftMargin: CGFloat = 0

    /// Right margin for the entire menu bar view
    static let menuBarRightMargin: CGFloat = 0

    /// X offset to compensate for NSStatusItem's built-in padding
    /// Negative value shifts the content left to align better
    static let statusItemXOffset: CGFloat = -4

    // MARK: - Window Title

    // MARK: - Text Styles

    /// Font for the space number in a label (e.g. "7"); the pills have no outline, so the label can use the height
    static let spaceNumberFont = NSFont.systemFont(ofSize: 15, weight: .bold)

    /// Font for the space name in a label (e.g. "Work")
    static let spaceNameFont = NSFont.systemFont(ofSize: 14, weight: .medium)

    /// Font for the switch shortcut in a space label (e.g. "⌃F1")
    static let spaceShortcutFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    /// Font for the focused window's title on its pill
    static let windowTitleFont = NSFont.systemFont(ofSize: 13, weight: .medium)

    // MARK: - Limits

    /// Maximum number of app icons to display per space
    /// Additional windows beyond this limit are shown as a count (e.g., "+3")
    static let maxIconsPerSpace = 5

    /// Height of the menu bar status view in points
    /// Must match macOS menu bar height
    static let menuBarHeight: CGFloat = 22
}

