// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FloatTogglePreview.swift
//  TilingBud
//
//  The top of "Taking a Window Out" on the Layout page: four windows in the default layout; one is taken out, moved by
//  hand, put back and taken out again, as `float_position` and `tile_position` say. The steps come from the code that
//  arranges the spaces (`LayoutTree.slot`, `restore` and `insert`, `InsertionTarget`, the order of `main` and
//  `stacked`, `FloatingPlacement.Grid.middleHalf`), with the gaps and auto balance as set. The steps play a few times when the page
//  shows and after every change; with Reduce Motion only the last one shows.
//

import SwiftUI

struct FloatTogglePreview: View {
    let mode: LayoutMode
    let settings: LayoutSettings
    let floatPosition: FloatPosition

    /// What the steps depend on; a change plays them again
    private struct Key: Equatable {
        let mode: LayoutMode
        let settings: LayoutSettings
        let floatPosition: FloatPosition
    }

    var body: some View {
        let steps = Self.steps(mode, settings: settings, floatPosition: floatPosition)
        PlaysAFewTimes(steps: steps.count, interval: 1, animation: .spring(response: 0.5, dampingFraction: 0.85),
                  key: Key(mode: mode, settings: settings, floatPosition: floatPosition)) { index in
            screen(steps[index])
        }
    }

    private func screen(_ step: Step) -> some View {
        // The window taken out last, so it lies on top
        MiniScreen(frames: step.frames, order: step.frames.keys.sorted { $0 == Self.takenOut ? false : $1 == Self.takenOut ? true : $0 < $1 },
                   caption: step.caption) { id in
            MiniWindow(isFront: id == Self.takenOut)
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: id == Self.takenOut ? 1.5 : 0))
                .shadow(color: .black.opacity(id == Self.takenOut && step.floats ? 0.3 : 0), radius: 4, y: 2)
        }
    }

    // MARK: - Steps

    struct Step {
        let caption: LocalizedStringKey
        let frames: [Int: CGRect]
        /// Whether the window taken out floats in this step
        let floats: Bool
    }

    /// The window taken out, and the window that has focus while it floats
    static let takenOut = 1
    static let focused = 3
    /// Where the hand moves and resizes the floating window, on the example screen
    static let movedByHand = CGRect(x: 560, y: 300, width: 340, height: 250)

    /// Arranged, taken out, moved by hand, back in the layout, taken out again
    static func steps(_ mode: LayoutMode, settings: LayoutSettings, floatPosition: FloatPosition) -> [Step] {
        let screen = LayoutPreview.screen
        let ids = [0, 1, 2, 3]
        let centered = FloatingPlacement.Grid.middleHalf.frame(in: screen)

        var arrangement = Arrangement(mode: mode, settings: settings, order: ids)
        let arranged = arrangement.frames()
        let slot = arrangement.takeOut(takenOut)
        let without = arrangement.frames()
        arrangement.putBack(takenOut, slot: slot)
        let back = arrangement.frames()

        func floatingFrame(tiled: CGRect, lastFloating: CGRect?) -> CGRect {
            switch floatPosition {
            case .center: centered
            case .stay: tiled
            case .last: lastFloating ?? centered
            }
        }
        func with(_ frames: [Int: CGRect], floating frame: CGRect) -> [Int: CGRect] {
            frames.merging([takenOut: frame]) { $1 }
        }
        let firstOut = floatingFrame(tiled: arranged[takenOut] ?? centered, lastFloating: nil)
        let secondOut = floatingFrame(tiled: back[takenOut] ?? centered, lastFloating: movedByHand)
        return [
            Step(caption: "Arranged", frames: arranged, floats: false),
            Step(caption: "Taken out", frames: with(without, floating: firstOut), floats: true),
            Step(caption: "Moved and resized", frames: with(without, floating: movedByHand), floats: true),
            Step(caption: "Back in the layout", frames: back, floats: false),
            Step(caption: "Taken out again", frames: with(without, floating: secondOut), floats: true),
        ]
    }

    /// The windows of the example space in one layout mode, changed the way `LayoutManager` changes a space when a
    /// window leaves and comes back
    private struct Arrangement {
        let mode: LayoutMode
        let settings: LayoutSettings
        var order: [Int]
        var tree: LayoutTree

        init(mode: LayoutMode, settings: LayoutSettings, order: [Int]) {
            self.mode = mode
            self.settings = settings
            self.order = order
            tree = LayoutTree(balanced: order, in: LayoutPreview.screen, splitWidthMultiplier: settings.splitWidthMultiplier)
        }

        /// Where a window sat: its split in `bsp`, its index in the order otherwise
        typealias Place = (tree: TreeSlot?, index: Int?)

        /// Takes the window out and returns its place
        mutating func takeOut(_ id: Int) -> Place {
            defer {
                order.removeAll { $0 == id }
                tree.remove(id)
                if mode == .bsp && settings.autoBalance { tree.balance() }
            }
            return (tree.slot(of: id), order.firstIndex(of: id))
        }

        mutating func putBack(_ id: Int, slot: Place) {
            let screen = LayoutPreview.screen
            if mode == .bsp {
                let restored = settings.tilePosition == .previous && slot.tree.map { tree.restore(id, to: $0, in: screen) } == true
                if !restored {
                    let frames = tree.solve(in: screen, innerGap: 0, outerGap: 0).frames
                    let recency = [focused] + order.filter { $0 != focused }
                    let target = InsertionTarget.window(toSplitBeside: focused, frames: frames, recency: recency)
                    tree.insert(id, near: target, placement: settings.newWindowPlacement, ratio: settings.splitRatio,
                                toward: focused, in: screen)
                }
                if settings.autoBalance { tree.balance() }
            } else if settings.tilePosition == .previous, let index = slot.index {
                order.insert(id, at: min(index, order.count))
            } else {
                order.append(id)
            }
        }

        func frames() -> [Int: CGRect] {
            let screen = LayoutPreview.screen
            let settings = settings.withGaps(of: mode)
            switch mode {
            case .bsp, .off:
                return tree.solve(in: screen, innerGap: settings.innerGap, outerGap: settings.outerGap).frames
            case .main:
                return LayoutTree(main: order, count: settings.mainCount, ratio: settings.mainRatio, position: settings.mainPosition, in: screen)
                    .solve(in: screen, innerGap: settings.innerGap, outerGap: settings.outerGap).frames
            case .stacked:
                // Every window on one frame; each moved a little by its place in the order, so the order shows
                let frame = StackedLayout.windowFrame(in: screen, margin: settings.outerGap, bar: .off, gap: settings.innerGap)
                let step: CGFloat = 14
                let room = step * 3
                let shown = CGRect(x: frame.minX, y: frame.minY, width: frame.width - room, height: frame.height - room)
                return Dictionary(uniqueKeysWithValues: order.enumerated().map {
                    ($0.element, shown.offsetBy(dx: CGFloat($0.offset) * step, dy: CGFloat($0.offset) * step))
                })
            case .scroll:
                let content = settings.outerGap.inset(screen)
                return ScrollLayout(windows: order, width: settings.scrollWidth)
                    .frames(in: content, gap: settings.innerGap, screen: screen, neighbours: [])
            }
        }
    }
}
