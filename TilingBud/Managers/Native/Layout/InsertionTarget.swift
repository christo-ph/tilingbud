// SPDX-License-Identifier: GPL-3.0-or-later
//
//  InsertionTarget.swift
//  TilingBud
//
//  Which window a new window of a `bsp` space splits: not the window the user works in,
//  which would shrink, but the neighbor of it that was focused longest ago; the new window then takes the half of that
//  neighbor next to the focused window. Pure geometry over the frames of the arrangement.
//

import CoreGraphics

nonisolated enum InsertionTarget {

    /// The window to split: among the windows next to `focused` in the four directions, the one focused longest ago
    /// (never focused counts as longest ago; ties go to the larger window). Without a neighbor the focused window
    /// itself; without a focused window nil (the tree then takes its largest window).
    ///
    /// - Parameters:
    ///   - frames: Frames of the arranged windows of the space
    ///   - recency: Window IDs by their last focus, most recent first
    static func window(toSplitBeside focused: Int?, frames: [Int: CGRect], recency: [Int]) -> Int? {
        guard let focused, let origin = frames[focused] else { return nil }
        let others = frames.filter { $0.key != focused }
        let neighbors = Set(LayoutDirection.allCases.compactMap {
            DirectionSearch.nearest(from: origin, direction: $0, among: others, recency: recency)
        })
        func age(_ id: Int) -> Int { recency.firstIndex(of: id) ?? Int.max }
        func area(_ id: Int) -> CGFloat { frames[id].map { $0.width * $0.height } ?? 0 }
        return neighbors.max { a, b in
            age(a) != age(b) ? age(a) < age(b) : area(a) < area(b)
        } ?? focused
    }
}
