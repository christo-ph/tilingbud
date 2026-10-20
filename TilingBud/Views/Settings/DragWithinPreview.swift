// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DragWithinPreview.swift
//  TilingBud
//
//  The top of "Moving a Window by Hand" on the Layout page: four windows in `bsp`, two of them on top of each other in
//  the middle. The lower middle window is dragged up, then the upper one to the left. With `drag_keeps_place` each
//  keeps its new place and the windows that make room are marked as the overlay marks them (`LayoutTree.shift`,
//  `DropPreview.changes`); without it each goes back. The steps play a few times when the page shows and after every
//  change; with Reduce Motion only the last one shows.
//

import SwiftUI

struct DragWithinPreview: View {
    let settings: LayoutSettings
    let keepsPlace: Bool

    private struct Key: Equatable {
        let settings: LayoutSettings
        let keepsPlace: Bool
    }

    var body: some View {
        let steps = Self.steps(settings: settings, keepsPlace: keepsPlace)
        PlaysAFewTimes(steps: steps.count, interval: 1, animation: .spring(response: 0.5, dampingFraction: 0.85),
                       key: Key(settings: settings, keepsPlace: keepsPlace)) { index in
            screen(steps[index])
        }
    }

    private func screen(_ step: Step) -> some View {
        // The dragged window last, so it lies on top
        MiniScreen(frames: step.frames, order: step.frames.keys.sorted { $1 == step.dragged ? true : $0 == step.dragged ? false : $0 < $1 },
                   caption: step.caption) { id in
            let isMarked = step.marked.contains(id)
            MiniWindow(isFront: id == step.dragged)
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.accentColor.opacity(isMarked ? 0.3 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: id == step.dragged || isMarked ? 1.5 : 0))
        }
    }

    // MARK: - Steps

    struct Step {
        let caption: LocalizedStringKey
        let frames: [Int: CGRect]
        /// The window the hand moves, outlined
        let dragged: Int?
        /// The windows that make room for it, marked as the overlay marks them
        let marked: Set<Int>
    }

    /// The windows: left, upper middle, lower middle, right
    static let left = 0, upperMiddle = 1, lowerMiddle = 2, right = 3

    /// Arranged; the lower middle window dragged up; the upper middle one dragged to the left. Without
    /// `drag_keeps_place` each drag ends with the window back in its place.
    static func steps(settings: LayoutSettings, keepsPlace: Bool) -> [Step] {
        let screen = LayoutPreview.screen
        let gaps = settings.withGaps(of: .bsp)
        var tree = LayoutTree(root: .split(axis: .horizontal, ratio: 1.0 / 3, first: .window(left),
                                           second: .split(axis: .horizontal, ratio: 0.5,
                                                          first: .split(axis: .vertical, ratio: 0.5,
                                                                        first: .window(upperMiddle), second: .window(lowerMiddle)),
                                                          second: .window(right))))
        func frames() -> [Int: CGRect] { tree.solve(in: screen, innerGap: gaps.innerGap, outerGap: gaps.outerGap).frames }

        let arranged = frames()
        var steps = [Step(caption: "Arranged", frames: arranged, dragged: nil, marked: [])]
        let drags: [(window: Int, offset: CGVector, caption: LocalizedStringKey)] = [
            (lowerMiddle, CGVector(dx: 0, dy: -screen.height * 0.15), "Lower window dragged up"),
            (upperMiddle, CGVector(dx: -screen.width * 0.08, dy: 0), "Upper window dragged left"),
        ]
        for drag in drags {
            let before = frames()
            guard keepsPlace else {
                let held = before[drag.window].map { $0.offsetBy(dx: drag.offset.dx, dy: drag.offset.dy) }
                steps.append(Step(caption: drag.caption, frames: before.merging([drag.window: held ?? .zero]) { $1 },
                                  dragged: drag.window, marked: []))
                steps.append(Step(caption: "Goes back", frames: before, dragged: drag.window, marked: []))
                continue
            }
            tree.shift(drag.window, by: drag.offset, in: screen, innerGap: gaps.innerGap, outerGap: gaps.outerGap)
            let after = frames()
            let marked = DropPreview.changes(from: before, to: after, moved: drag.window, apps: [:])?.areas
                .compactMap { area in after.first { $0.value == area.frame }?.key } ?? []
            steps.append(Step(caption: drag.caption, frames: after, dragged: drag.window, marked: Set(marked)))
        }
        return steps
    }
}
