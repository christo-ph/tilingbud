// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StackedLayout.swift
//  TilingBud
//
//  The `stacked` layout: every window of the space gets the same frame, the usable area inset by a
//  margin and by the icon bar, and the focused window is the one seen (yabai's stack, bspwm's
//  monocle). The bar lists the windows so the others stay reachable.
//

import CoreGraphics

/// Side of the icon bar of the `stacked` layout.
/// Where a `stacked` space keeps room for the control bar that lists its windows
nonisolated enum StackBarSide: String, CaseIterable, Equatable {
    case left, right, top, bottom, off

    init(_ edge: ScreenEdge) {
        switch edge {
        case .left: self = .left
        case .right: self = .right
        case .top: self = .top
        case .bottom: self = .bottom
        }
    }
}

nonisolated enum StackedLayout {

    /// Thickness of the icon bar
    static let barThickness: CGFloat = 48

    /// The frame every window gets.
    ///
    /// - Parameters:
    ///   - margin: Distance to the edges of the area
    ///   - gap: Space between the bar and the windows
    static func windowFrame(in area: CGRect, margin: EdgeGaps, bar: StackBarSide, gap: CGFloat) -> CGRect {
        var frame = margin.inset(area)
        let taken = barThickness + gap
        switch bar {
        case .left:
            frame.origin.x += taken
            frame.size.width -= taken
        case .right:
            frame.size.width -= taken
        case .top:
            frame.origin.y += taken
            frame.size.height -= taken
        case .bottom:
            frame.size.height -= taken
        case .off:
            break
        }
        return frame
    }

    /// The frame of the icon bar, nil when it is off.
    static func barFrame(in area: CGRect, margin: EdgeGaps, bar: StackBarSide) -> CGRect? {
        let content = margin.inset(area)
        switch bar {
        case .left: return CGRect(x: content.minX, y: content.minY, width: barThickness, height: content.height)
        case .right: return CGRect(x: content.maxX - barThickness, y: content.minY, width: barThickness, height: content.height)
        case .top: return CGRect(x: content.minX, y: content.minY, width: content.width, height: barThickness)
        case .bottom: return CGRect(x: content.minX, y: content.maxY - barThickness, width: content.width, height: barThickness)
        case .off: return nil
        }
    }

    /// Frames of the windows in `order`; a window whose minimum size is larger than the frame is left
    /// out (most recently inserted first).
    static func solve(_ order: [Int], in area: CGRect, margin: EdgeGaps, bar: StackBarSide, gap: CGFloat,
                      minimums: [Int: CGSize]) -> LayoutSolution {
        let frame = windowFrame(in: area, margin: margin, bar: bar, gap: gap)
        guard frame.width > 0, frame.height > 0 else { return LayoutSolution(frames: [:], overflow: []) }
        var frames: [Int: CGRect] = [:]
        var overflow: [Int] = []
        for id in order {
            let minimum = minimums[id] ?? .zero
            if minimum.width > frame.width + 0.5 || minimum.height > frame.height + 0.5 {
                overflow.insert(id, at: 0)
            } else {
                frames[id] = frame
            }
        }
        return LayoutSolution(frames: frames, overflow: overflow)
    }
}
