// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DropZone.swift
//  TilingBud
//
//  Where a dragged window goes when it is released over another window of the layout (after
//  yabai's `mouse_determine_drop_action`): the middle of the target exchanges the two places,
//  the triangles between the target's diagonals split the target on that side. Pure geometry.
//

import CoreGraphics
import Foundation

nonisolated enum DropZone: Equatable {
    /// The two windows exchange their places
    case swap
    /// The dragged window splits the target and takes its side in that direction
    case side(LayoutDirection)

    /// The middle of the target that exchanges places, as a share range on both axes. yabai uses the middle half
    /// (0.25...0.75); with it the sides were reached too late (the pointer had to go far down for the lower half).
    static let swapRange: ClosedRange<CGFloat> = 0.4...0.6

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
    func explanation(targetApp app: String) -> String {
        switch self {
        case .swap: return String(localized: "Swap with \(app)")
        case .side(.west): return String(localized: "Insert left of \(app)")
        case .side(.east): return String(localized: "Insert right of \(app)")
        case .side(.north): return String(localized: "Insert above \(app)")
        case .side(.south): return String(localized: "Insert below \(app)")
        }
    }

    /// The area the dragged window would get, for the preview: the target's half on that side, or the whole target for a
    /// swap. The final frame also depends on gaps and minimum sizes; the preview shows the share.
    func previewFrame(of target: CGRect) -> CGRect {
        switch self {
        case .swap: return target
        case .side(.west): return CGRect(x: target.minX, y: target.minY, width: target.width / 2, height: target.height)
        case .side(.east): return CGRect(x: target.midX, y: target.minY, width: target.width / 2, height: target.height)
        case .side(.north): return CGRect(x: target.minX, y: target.minY, width: target.width, height: target.height / 2)
        case .side(.south): return CGRect(x: target.minX, y: target.midY, width: target.width, height: target.height / 2)
        }
    }
}
