// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CoveredWindows.swift
//  TilingBud
//
//  Which floating windows are covered by other windows: computed from the frames
//  and the order of the on-screen window list only, so it needs neither Accessibility content nor screen capture.
//

import CoreGraphics
import Foundation

nonisolated enum CoveredWindows {

    /// A window of the on-screen list.
    struct Listed: Equatable {
        let id: Int
        let frame: CGRect
    }

    /// The on-screen window list as `covered` takes it: windows of the normal layer, front to back, without
    /// TilingBud's own windows (borders and bars never cover anything).
    ///
    /// - Parameter infos: Entries of `CGWindowListCopyWindowInfo` with `.optionOnScreenOnly`
    static func listed(from infos: [[String: Any]], ownPID: Int) -> [Listed] {
        // Windows earlier in the list are taken as above the later ones
        // macos-behavior: on-screen-list-front-to-back
        infos.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int) != ownPID,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Listed(id: id, frame: frame)
        }
    }

    /// Share of a window's area that must be hidden for it to count as covered
    static let coveredShare: CGFloat = 0.5

    /// The floating windows that windows above them hide by more than half of their area.
    ///
    /// - Parameters:
    ///   - floating: The floating windows to check
    ///   - onScreen: The windows on screen, front to back (TilingBud's own windows already left out)
    static func covered(_ floating: Set<Int>, onScreen: [Listed]) -> Set<Int> {
        var result: Set<Int> = []
        for (index, window) in onScreen.enumerated() where floating.contains(window.id) {
            let area = window.frame.width * window.frame.height
            guard area > 0 else { continue }
            let hiding = onScreen[..<index].map { $0.frame.intersection(window.frame) }.filter { !$0.isNull && !$0.isEmpty }
            if unionArea(of: hiding) > area * coveredShare { result.insert(window.id) }
        }
        return result
    }

    /// The area the rectangles cover together, overlaps counted once: the plane is cut at every rectangle edge and
    /// each cell that lies in a rectangle is added.
    static func unionArea(of rects: [CGRect]) -> CGFloat {
        guard !rects.isEmpty else { return 0 }
        let xs = Array(Set(rects.flatMap { [$0.minX, $0.maxX] })).sorted()
        let ys = Array(Set(rects.flatMap { [$0.minY, $0.maxY] })).sorted()
        var total: CGFloat = 0
        for (x0, x1) in zip(xs, xs.dropFirst()) {
            for (y0, y1) in zip(ys, ys.dropFirst()) {
                let center = CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)
                if rects.contains(where: { $0.contains(center) }) { total += (x1 - x0) * (y1 - y0) }
            }
        }
        return total
    }
}
