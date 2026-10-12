// SPDX-License-Identifier: GPL-3.0-or-later
//
//  EdgeGaps.swift
//  TilingBud
//
//  Points of room at each edge of an area (`[tiling] outer_gap`, `stacked_outer_gap`): one number for every edge, or four
//  for top, right, bottom and left in the order CSS uses.
//

import CoreGraphics
import Foundation

nonisolated struct EdgeGaps: Equatable, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    var top: CGFloat
    var right: CGFloat
    var bottom: CGFloat
    var left: CGFloat

    init(top: CGFloat, right: CGFloat, bottom: CGFloat, left: CGFloat) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    init(_ all: CGFloat) { self.init(top: all, right: all, bottom: all, left: all) }
    init(integerLiteral value: Int) { self.init(CGFloat(value)) }
    init(floatLiteral value: Double) { self.init(CGFloat(value)) }

    static let zero = EdgeGaps(0)

    /// Top, right, bottom, left
    var sides: [CGFloat] { [top, right, bottom, left] }

    /// The same number on every edge
    var isUniform: Bool { Set(sides).count == 1 }

    /// "8" when every edge has the same, else "8, 0, 8, 0" (top, right, bottom, left)
    var text: String { isUniform ? top.formatted() : sides.map { $0.formatted() }.joined(separator: ", ") }

    subscript(edge: ScreenEdge) -> CGFloat {
        get {
            switch edge {
            case .top: return top
            case .right: return right
            case .bottom: return bottom
            case .left: return left
            }
        }
        set {
            switch edge {
            case .top: top = newValue
            case .right: right = newValue
            case .bottom: bottom = newValue
            case .left: left = newValue
            }
        }
    }

    /// The value of every edge changed by `transform`
    func map(_ transform: (CGFloat) -> CGFloat) -> EdgeGaps {
        EdgeGaps(top: transform(top), right: transform(right), bottom: transform(bottom), left: transform(left))
    }

    /// `rect` without the room at its edges (top is the smaller y, as in Accessibility coordinates)
    func inset(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + left, y: rect.minY + top,
               width: max(0, rect.width - left - right), height: max(0, rect.height - top - bottom))
    }
}
