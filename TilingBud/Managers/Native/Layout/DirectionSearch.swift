// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DirectionSearch.swift
//  TilingBud
//
//  Finds the window next to another one in a direction, from frames alone: used for focus by
//  direction (any space) and for the neighbor of swap and warp (managed windows). Pure geometry.
//

import Foundation
import CoreGraphics

nonisolated enum DirectionSearch {

    /// The nearest window in `direction` from `origin`.
    ///
    /// Only windows that lie in that direction (their near edge at or beyond the origin's edge) and
    /// overlap the origin along the other axis count. The nearest edge wins; ties go to the larger
    /// overlap, then to the window earlier in `recency` (most recent first).
    ///
    /// - Returns: The window ID, or nil if nothing lies in that direction
    static func nearest(from origin: CGRect, direction: LayoutDirection, among candidates: [Int: CGRect],
                        recency: [Int] = []) -> Int? {
        // Frames touching or 1 pt apart still count as neighbors
        let tolerance: CGFloat = 1
        let scored = candidates.compactMap { id, frame -> (id: Int, distance: CGFloat, overlap: CGFloat)? in
            let distance: CGFloat
            let overlap: CGFloat
            switch direction {
            case .east: distance = frame.minX - origin.maxX
            case .west: distance = origin.minX - frame.maxX
            case .south: distance = frame.minY - origin.maxY
            case .north: distance = origin.minY - frame.maxY
            }
            if direction.axis == .horizontal {
                overlap = min(origin.maxY, frame.maxY) - max(origin.minY, frame.minY)
            } else {
                overlap = min(origin.maxX, frame.maxX) - max(origin.minX, frame.minX)
            }
            guard distance >= -tolerance, overlap > 0 else { return nil }
            return (id, distance, overlap)
        }
        func rank(_ id: Int) -> Int { recency.firstIndex(of: id) ?? Int.max }
        return scored.min { a, b in
            if abs(a.distance - b.distance) > tolerance { return a.distance < b.distance }
            if a.overlap != b.overlap { return a.overlap > b.overlap }
            return rank(a.id) < rank(b.id)
        }?.id
    }
}
