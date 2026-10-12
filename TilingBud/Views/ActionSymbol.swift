// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ActionSymbol.swift
//  TilingBud
//
//  TilingBud's own symbols for its commands. Each is an SVG on a 20 x 20 grid in `Assets.xcassets/Actions`
//  (`action.<case>`), drawn as a template: the screen as a frame, the window acted on filled, the others outlined, a
//  triangle for a direction. Every edge sits on a whole unit, so a symbol shown at a multiple of the grid is sharp. Open an SVG in any vector editor (Inkscape) to change it.
//

import AppKit

nonisolated enum ActionSymbol: String, CaseIterable {
    case balance, autoBalance, toggleGaps, innerGap, outerGap
    case zoomParent, zoomFullScreen, raiseFloating
    case rotate, mirrorLeftRight, mirrorTopBottom, toggleSplit
    case toggleFloat, toggleControlBar, overview
    case createSpace, destroySpace, moveToSpace, moveToDisplay
    case focusWindow, focusWest, focusEast, focusNorth, focusSouth, swapWindow, centerWindow, gridWindow, closeWindow, minimizeWindow

    /// Points of the grid the symbols are drawn on
    static let grid: CGFloat = 20

    /// Name of the image set in the asset catalog
    var assetName: String { "action.\(rawValue)" }

    /// The symbol as a template image of `size` points; nil when the asset is missing
    func image(size: CGFloat = 14) -> NSImage? {
        guard let image = NSImage(named: assetName)?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }
}
