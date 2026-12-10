// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DropZone.swift
//  TilingBud
//
//  Where a dragged window goes when it is released over another window of the layout. The dragged window's middle
//  decides, not the pointer: the middle of the target exchanges the two places, the triangles between the target's
//  diagonals split the target on that side (yabai's `mouse_determine_drop_action`), and the strip along an edge puts the
//  window beside everything that has the target at that edge (i3's tiling drag). Pure geometry.
//

import CoreGraphics
import Foundation

nonisolated enum DropZone: Equatable {
    /// The two windows exchange their places
    case swap
    /// The dragged window splits the target and takes its side in that direction
    case side(LayoutDirection)
    /// The dragged window goes beside these windows together in that direction, over their whole height or width (a row,
    /// a column or all windows); they keep their arrangement
    case beside(LayoutDirection, windows: Set<Int>)

    /// The middle of the target that exchanges places, as a share range on both axes. The anchor is the middle of the
    /// dragged window, which is harder to aim than the pointer, so the range is wider than the fifth (0.4...0.6) it was
    /// while the pointer decided; yabai's middle half (0.25...0.75) reached the sides too late.
    static let swapRange: ClosedRange<CGFloat> = 0.3...0.7
    /// The strip along an edge of the target that puts the window beside everything sharing that edge: this share of the
    /// target, at most `edgeStripLimit` points
    static let edgeStripShare: CGFloat = 0.15
    static let edgeStripLimit: CGFloat = 150

    /// The point of a dragged window that decides where it goes: its middle, kept inside the layout area, so that a
    /// window pushed over the area's edge points at that edge
    static func anchor(of dragged: CGRect, in area: CGRect) -> CGPoint {
        CGPoint(x: min(max(dragged.midX, area.minX), area.maxX - 1), y: min(max(dragged.midY, area.minY), area.maxY - 1))
    }

    /// The side whose edge strip of the frame holds the point; nil in the frame's inner part or outside it
    static func edgeStrip(at point: CGPoint, in frame: CGRect) -> LayoutDirection? {
        guard frame.contains(point), case .side(let side)? = zone(at: point, in: frame) else { return nil }
        let length = side.axis == .horizontal ? frame.width : frame.height
        let distance: CGFloat
        switch side {
        case .west: distance = point.x - frame.minX
        case .east: distance = frame.maxX - point.x
        case .north: distance = point.y - frame.minY
        case .south: distance = frame.maxY - point.y
        }
        return distance < min(length * edgeStripShare, edgeStripLimit) ? side : nil
    }

    /// The zone of the target frame the point lies in; nil outside the frame.
    static func zone(at point: CGPoint, in target: CGRect) -> DropZone? {
        guard target.contains(point), target.width > 0, target.height > 0 else { return nil }
        // Position inside the target, 0...1 on both axes (y grows downward, window server coordinates)
        let x = (point.x - target.minX) / target.width
        let y = (point.y - target.minY) / target.height
        if swapRange.contains(x), swapRange.contains(y) { return .swap }
        // The diagonals cut the frame into four triangles; compare the distances to the edges in shares of the frame
        let distances: [(LayoutDirection, CGFloat)] = [(.west, x), (.east, 1 - x), (.north, y), (.south, 1 - y)]
        return .side(distances.min { $0.1 < $1.1 }!.0)
    }

    /// What releasing the window does, for the preview, naming the target's app
    /// - Parameter windowCount: The managed windows of the space besides the dragged one: a group of all of them is
    ///   named "all windows"
    func explanation(targetApp app: String, windowCount: Int) -> String {
        switch self {
        case .swap: return String(localized: "Swap with \(app)")
        case .side(.west): return String(localized: "Insert left of \(app)")
        case .side(.east): return String(localized: "Insert right of \(app)")
        case .side(.north): return String(localized: "Insert above \(app)")
        case .side(.south): return String(localized: "Insert below \(app)")
        case .beside(let side, let windows) where windows.count >= windowCount:
            switch side {
            case .west: return String(localized: "Insert left of all windows")
            case .east: return String(localized: "Insert right of all windows")
            case .north: return String(localized: "Insert above all windows")
            case .south: return String(localized: "Insert below all windows")
            }
        case .beside(let side, let windows):
            switch side {
            case .west: return String(localized: "Insert left of these \(windows.count) windows")
            case .east: return String(localized: "Insert right of these \(windows.count) windows")
            case .north: return String(localized: "Insert above these \(windows.count) windows")
            case .south: return String(localized: "Insert below these \(windows.count) windows")
            }
        }
    }
}
