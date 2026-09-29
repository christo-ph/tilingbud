// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FloatingPlacement.swift
//  TilingBud
//
//  Frames for windows the layout does not place (floating windows, windows on `off` spaces): a cell of a grid, the
//  middle of the space, moved or resized by points. Every result stays inside the usable area. Pure geometry.
//

import CoreGraphics

nonisolated enum FloatingPlacement {

    /// A block of cells of a grid over the area, as yabai's `window --grid <rows>:<cols>:<x>:<y>:<w>:<h>` counts:
    /// `x`, `y` the first cell (from 0), `width`, `height` the number of cells it covers
    struct Grid: Hashable {
        let rows, columns, x, y, width, height: Int

        /// Parses `rows:cols:x:y:w:h`; nil for anything else or cells outside the grid
        init?(_ text: String) {
            let numbers = text.split(separator: ":").compactMap { Int($0) }
            guard numbers.count == 6, numbers[0] > 0, numbers[1] > 0, numbers[2] >= 0, numbers[3] >= 0,
                  numbers[4] > 0, numbers[5] > 0, numbers[2] + numbers[4] <= numbers[1], numbers[3] + numbers[5] <= numbers[0]
            else { return nil }
            (rows, columns, x, y, width, height) = (numbers[0], numbers[1], numbers[2], numbers[3], numbers[4], numbers[5])
        }

        var text: String { "\(rows):\(columns):\(x):\(y):\(width):\(height)" }

        /// The middle two of four columns, all but a twentieth at the top and bottom (`float_position = "center"`)
        static let middleHalf = Grid("20:4:1:1:2:18")!

        func frame(in area: CGRect) -> CGRect {
            let cellWidth = area.width / CGFloat(columns), cellHeight = area.height / CGFloat(rows)
            return CGRect(x: area.minX + CGFloat(x) * cellWidth, y: area.minY + CGFloat(y) * cellHeight,
                          width: CGFloat(width) * cellWidth, height: CGFloat(height) * cellHeight)
        }
    }

    static func centered(_ frame: CGRect, in area: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }

    static func moved(_ frame: CGRect, dx: CGFloat, dy: CGFloat, in area: CGRect) -> CGRect {
        clamped(frame.offsetBy(dx: dx, dy: dy), in: area)
    }

    /// Moves one edge outwards by `delta` points (inwards when negative), at least `minimumSide` points remaining
    static func resized(_ frame: CGRect, edge: LayoutDirection, by delta: CGFloat, in area: CGRect,
                        minimumSide: CGFloat = 50) -> CGRect {
        var result = frame
        switch edge {
        case .east: result.size.width = max(minimumSide, min(frame.width + delta, area.maxX - frame.minX))
        case .south: result.size.height = max(minimumSide, min(frame.height + delta, area.maxY - frame.minY))
        case .west:
            let minX = min(max(area.minX, frame.minX - delta), frame.maxX - minimumSide)
            result = CGRect(x: minX, y: frame.minY, width: frame.maxX - minX, height: frame.height)
        case .north:
            let minY = min(max(area.minY, frame.minY - delta), frame.maxY - minimumSide)
            result = CGRect(x: frame.minX, y: minY, width: frame.width, height: frame.maxY - minY)
        }
        return result
    }

    /// The frame moved (and if needed shrunk) so it lies inside the area
    static func clamped(_ frame: CGRect, in area: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        let x = min(max(frame.minX, area.minX), area.maxX - size.width)
        let y = min(max(frame.minY, area.minY), area.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
