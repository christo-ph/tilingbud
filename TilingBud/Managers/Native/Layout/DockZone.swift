// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DockZone.swift
//  TilingBud
//
//  The docked zone of a managed space: a floating window that a rule docks to an
//  edge keeps a strip of the usable area for itself, and the tiled windows are arranged in what is left, so no tiled
//  window covers it. macOS gives no way to keep another app's window above the tiled ones with SIP on; avoiding the
//  overlap is what TilingBud can do instead.
//

import CoreGraphics

/// An edge of a display: where a docked window sits, or where the bar of covered floating windows goes.
nonisolated enum ScreenEdge: String, CaseIterable, Equatable {
    case left, right, top, bottom

    var isVertical: Bool { self == .left || self == .right }
}

/// When the strip of the docked zone exists (`[tiling] dock_zone`).
nonisolated enum DockZoneMode: String, CaseIterable, Equatable {
    /// Only while a docked window is on the space
    case auto
    /// Always, `dock_size` points wide on every edge a rule docks to, so the tiled windows do not move
    case always
}

nonisolated enum DockZone {

    /// A docked window on the space, with its frame now.
    struct Docked: Equatable {
        let id: Int
        let edge: ScreenEdge
        let frame: CGRect
    }

    /// The area the tiled windows are arranged in: the usable area without a strip per edge that has a docked window
    /// (`auto`) or that a rule docks to (`always`). A strip is as thick as its largest docked window along that axis
    /// plus the outer gap, and at least `size` with `always`.
    static func remainingArea(of area: CGRect, docked: [Docked], mode: DockZoneMode, reservedEdges: Set<ScreenEdge>,
                              size: CGFloat, outerGap: EdgeGaps) -> CGRect {
        var thickness: [ScreenEdge: CGFloat] = [:]
        if mode == .always {
            for edge in reservedEdges { thickness[edge] = size }
        }
        for window in docked {
            let along = window.edge.isVertical ? window.frame.width : window.frame.height
            thickness[window.edge] = max(thickness[window.edge] ?? 0, along + outerGap[window.edge])
        }
        var remaining = area
        for (edge, strip) in thickness {
            switch edge {
            case .left:
                remaining.origin.x += strip
                remaining.size.width -= strip
            case .right:
                remaining.size.width -= strip
            case .top:
                remaining.origin.y += strip
                remaining.size.height -= strip
            case .bottom:
                remaining.size.height -= strip
            }
        }
        remaining.size.width = max(0, remaining.width)
        remaining.size.height = max(0, remaining.height)
        return remaining
    }

    /// Where a docked window goes: flush to its edge inside the outer gap, at its own size, and along the edge where it
    /// was, moved inside the area if it stuck out.
    static func frame(of window: Docked, in area: CGRect, outerGap: EdgeGaps) -> CGRect {
        let inner = outerGap.inset(area)
        var frame = window.frame
        switch window.edge {
        case .left: frame.origin.x = inner.minX
        case .right: frame.origin.x = inner.maxX - frame.width
        case .top: frame.origin.y = inner.minY
        case .bottom: frame.origin.y = inner.maxY - frame.height
        }
        if window.edge.isVertical {
            frame.origin.y = min(max(frame.minY, inner.minY), max(inner.minY, inner.maxY - frame.height))
        } else {
            frame.origin.x = min(max(frame.minX, inner.minX), max(inner.minX, inner.maxX - frame.width))
        }
        return frame
    }

    /// Whether a window the user dragged still lies at least half in its strip along the edge: it snaps back to the edge
    /// at its new position instead of leaving the docked zone (moving it up or down along the edge never lands exactly)
    static func isInStrip(_ frame: CGRect, edge: ScreenEdge, in area: CGRect, outerGap: EdgeGaps) -> Bool {
        let inner = outerGap.inset(area)
        switch edge {
        case .left: return frame.minX - inner.minX <= frame.width / 2
        case .right: return inner.maxX - frame.maxX <= frame.width / 2
        case .top: return frame.minY - inner.minY <= frame.height / 2
        case .bottom: return inner.maxY - frame.maxY <= frame.height / 2
        }
    }

    /// Whether a docked window still touches its edge (within `tolerance`)
    static func isAtEdge(_ frame: CGRect, edge: ScreenEdge, in area: CGRect, outerGap: EdgeGaps, tolerance: CGFloat) -> Bool {
        let inner = outerGap.inset(area)
        switch edge {
        case .left: return abs(frame.minX - inner.minX) <= tolerance
        case .right: return abs(frame.maxX - inner.maxX) <= tolerance
        case .top: return abs(frame.minY - inner.minY) <= tolerance
        case .bottom: return abs(frame.maxY - inner.maxY) <= tolerance
        }
    }
}
