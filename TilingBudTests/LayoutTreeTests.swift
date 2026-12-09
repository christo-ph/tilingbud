// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutTreeTests.swift
//  TilingBudTests
//
//  Tests for the layout tree of managed spaces (insert, remove, arrangement operations, frames
//  with gaps and minimum sizes) and for the direction search.
//

import XCTest
@testable import TilingBud

final class LayoutTreeTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 600)

    private func tree(_ ids: [Int], in area: CGRect? = nil) -> LayoutTree {
        var tree = LayoutTree()
        for id in ids { tree.insert(id, near: tree.windowIDs.last, in: area ?? self.area) }
        return tree
    }

    private func frames(_ tree: LayoutTree, innerGap: CGFloat = 0, outerGap: EdgeGaps = 0) -> [Int: CGRect] {
        tree.solve(in: area, innerGap: innerGap, outerGap: outerGap).frames
    }

    // MARK: Taking a window out and back

    func testAWindowGoesBackToItsSplitWithTheSameNeighbors() {
        var tree = tree([1, 2, 3])
        let before = frames(tree)
        let slot = tree.slot(of: 2)
        XCTAssertNotNil(slot)
        tree.remove(2)
        XCTAssertTrue(tree.restore(2, to: slot!, in: area))
        XCTAssertEqual(frames(tree), before, "the same place, side and share")
    }

    func testAWindowGoesBesideANeighborWhenTheNeighborsNoLongerStandTogether() {
        var tree = tree([1, 2, 3])
        let slot = tree.slot(of: 1)!
        tree.remove(1)
        tree.remove(3)
        tree.insert(4, near: 2, in: area)
        XCTAssertTrue(tree.restore(1, to: slot, in: area))
        XCTAssertEqual(Set(tree.windowIDs), [1, 2, 4])

        var other = LayoutTree()
        other.insert(9, near: nil, in: area)
        XCTAssertFalse(other.restore(1, to: slot, in: area), "none of its neighbors is left")
    }

    // MARK: 2.1 insert, remove, frames

    func testOneToTenWindowsFillTheAreaWithoutOverlapAndWithExactGaps() {
        for count in 1...10 {
            let ids = Array(1...count)
            let placed = frames(tree(ids), innerGap: 8, outerGap: 10)
            XCTAssertEqual(Set(placed.keys), Set(ids), "\(count) windows")
            let content = area.insetBy(dx: 10, dy: 10)
            for (id, frame) in placed {
                XCTAssertTrue(content.contains(frame), "\(count): window \(id) leaves the area")
                for (other, otherFrame) in placed where other > id {
                    XCTAssertFalse(frame.intersects(otherFrame), "\(count): \(id) overlaps \(other)")
                }
            }
            // Areas plus gaps add up: every point of the content is covered by a window or a gap
            let covered = placed.values.reduce(0) { $0 + $1.width * $1.height }
            XCTAssertLessThanOrEqual(covered, content.width * content.height)
            if count == 2 {
                let (left, right) = (placed[1]!, placed[2]!)
                XCTAssertEqual(right.minX - left.maxX, 8, "inner gap between neighbors")
                XCTAssertEqual(left.minX, content.minX)
                XCTAssertEqual(right.maxX, content.maxX)
            }
        }
    }

    func testInsertSplitsTheLongerSideOfTheTarget() {
        var tree = LayoutTree()
        tree.insert(1, near: nil, in: area)
        tree.insert(2, near: 1, in: area)            // 1000 x 600: side by side
        XCTAssertEqual(frames(tree)[2]?.minX, 500)
        tree.insert(3, near: 2, in: area)            // 500 x 600: stacked
        let placed = frames(tree)
        XCTAssertEqual(placed[3]?.minX, 500)
        XCTAssertEqual(placed[3]?.minY, 325)
        XCTAssertEqual(placed[2]?.height, 300)
    }

    func testInsertPlacesTheNewWindowFirstOrSecondWithTheRatio() {
        var tree = LayoutTree()
        tree.insert(1, near: nil, in: area)
        tree.insert(2, near: 1, placement: .first, ratio: 0.3, in: area)
        let placed = frames(tree)
        XCTAssertEqual(placed[2]?.minX, 0, "first: left of the window it splits")
        XCTAssertEqual(placed[2]?.width, 300)
        XCTAssertEqual(tree.windowIDs, [2, 1])
    }

    func testRemovalGivesTheAreaToTheSibling() {
        var tree = tree([1, 2, 3])
        tree.remove(3)
        XCTAssertEqual(frames(tree)[2], CGRect(x: 500, y: 25, width: 500, height: 600))
        tree.remove(1)
        XCTAssertEqual(frames(tree)[2], area)
        tree.remove(2)
        XCTAssertTrue(tree.isEmpty)
        tree.remove(9)                               // unknown: nothing happens
        XCTAssertTrue(tree.isEmpty)
    }

    func testTheNewWindowItselfIsNoSplitTarget() {
        var tree = tree([1, 2])
        tree.insert(3, near: 3, in: area)
        XCTAssertEqual(Set(tree.windowIDs), [1, 2, 3], "inserted although it was named as its own target")
    }

    func testInsertNearAnUnknownWindowSplitsTheLargest() {
        var tree = tree([1, 2, 3])                   // 1 is the left half, the largest
        tree.insert(4, near: 99, in: area)
        XCTAssertEqual(frames(tree)[4]?.minX, 0)
        tree.insert(4, near: 1, in: area)            // already there: no change
        XCTAssertEqual(tree.windowIDs.filter { $0 == 4 }.count, 1)
    }

    func testBalancedTreeKeepsReadingOrder() {
        let tree = LayoutTree(balanced: [1, 2, 3], in: area)
        let placed = frames(tree)
        XCTAssertLessThan(placed[1]!.minX, placed[3]!.minX)
        XCTAssertEqual(placed[1]?.minX, placed[2]?.minX, "a column of 500 is narrower than high: 1 and 2 share it")
        XCTAssertLessThan(placed[1]!.minY, placed[2]!.minY, "1 above 2")
        XCTAssertEqual(placed[3]?.width, 500)
    }

    // MARK: 2.2 operations

    func testSwapExchangesPlacesAndIgnoresInvalidTargets() {
        var tree = tree([1, 2])
        let before = frames(tree)
        tree.swap(1, 2)
        XCTAssertEqual(frames(tree)[1], before[2])
        XCTAssertEqual(frames(tree)[2], before[1])
        let swapped = tree
        tree.swap(1, 1)
        tree.swap(1, 9)
        XCTAssertEqual(tree, swapped)
    }

    func testWarpMovesAWindowIntoItsNeighborsArea() {
        var tree = tree([1, 2, 3])                   // 1 left, 2 top right, 3 bottom right
        tree.warp(1, onto: 2, placement: .first, in: area)
        let placed = frames(tree)
        XCTAssertEqual(placed[3]?.minY, 325, "3 keeps the bottom")
        XCTAssertEqual(placed[1]?.maxY, placed[2]?.maxY, "1 shares the top with 2")
        XCTAssertLessThan(placed[1]!.minX, placed[2]!.minX)
        let warped = tree
        tree.warp(1, onto: 1, placement: .first, in: area)
        XCTAssertEqual(tree, warped)
    }

    /// Three rows: 1 | 2 on top, 3 | 4 in the middle, 5 at the bottom
    private let rows = LayoutTree(root: .split(axis: .vertical, ratio: 1.0 / 3, first: .split(axis: .horizontal, ratio: 0.5, first: .window(1), second: .window(2)),
                                               second: .split(axis: .vertical, ratio: 0.5, first: .split(axis: .horizontal, ratio: 0.5, first: .window(3), second: .window(4)),
                                                              second: .window(5))))

    func testTheOutermostGroupClimbsWhileTheWindowStaysAtThatEdge() {
        XCTAssertEqual(rows.outermostGroup(of: 1, toward: .west), [1, 2, 3, 4, 5], "the left edge of every row")
        XCTAssertEqual(rows.outermostGroup(of: 2, toward: .west), [2], "2 has 1 on its left")
        XCTAssertEqual(rows.outermostGroup(of: 3, toward: .south), [3, 4], "the middle row")
        XCTAssertEqual(rows.outermostGroup(of: 5, toward: .south), [1, 2, 3, 4, 5], "the bottom edge of the area")
        XCTAssertEqual(rows.outermostGroup(of: 2, toward: .north), [1, 2, 3, 4, 5], "the top edge of the area")
        XCTAssertEqual(rows.outermostGroup(of: 9, toward: .west), [], "not in the tree")
    }

    func testAWindowBesideAGroupGetsItsWholeHeightAndTheBalancedShare() {
        var tree = rows
        tree.warp(1, beside: [2, 3, 4, 5], side: .west)
        let placed = frames(tree)
        XCTAssertEqual(placed[1]?.origin, CGPoint(x: 0, y: 25))
        XCTAssertEqual(placed[1]?.height, 600, "the whole height")
        XCTAssertEqual(placed[1]?.width ?? 0, 1000.0 / 3, accuracy: 1, "one column against the two of the rows")
        XCTAssertEqual(placed[2]?.minX ?? 0, 1000.0 / 3, accuracy: 1, "2 has the top row to itself")
        XCTAssertEqual(placed[3]?.maxY, placed[4]?.maxY, "the middle row keeps its arrangement")
        XCTAssertTrue(tree.contains(1))
    }

    func testAWindowBelowARowGetsItsWholeWidth() {
        var tree = rows
        tree.warp(2, beside: [3, 4], side: .south)
        let placed = frames(tree)
        XCTAssertEqual(placed[2]?.width, 1000)
        XCTAssertEqual(placed[2]?.minY, placed[3]?.maxY, "right below the middle row")
        XCTAssertEqual(placed[1]?.width, 1000, "1 has the top row to itself")
    }

    func testAWindowWhereItAlreadyIsOrBesideAnUnknownGroupChangesNothing() {
        XCTAssertFalse(rows.warpChanges(5, beside: [3, 4], side: .south), "5 is below the middle row already")
        XCTAssertTrue(rows.warpChanges(1, beside: [2, 3, 4, 5], side: .west))
        var tree = rows
        tree.warp(1, beside: [2, 3], side: .west)
        XCTAssertEqual(tree, rows, "no part holds exactly 2 and 3")
        tree.warp(1, beside: [1, 2], side: .west)
        XCTAssertEqual(tree, rows, "a group with the window itself")
    }

    func testRotateBy90StacksWithTheFormerLeftOnTop() {
        var tree = tree([1, 2])
        tree.rotate(degrees: 90)
        let placed = frames(tree)
        XCTAssertEqual(placed[1]?.minY, 25)
        XCTAssertEqual(placed[2]?.minY, 325)
        tree.rotate(degrees: 90)                     // 180 in total: 2 left of 1
        XCTAssertLessThan(frames(tree)[2]!.minX, frames(tree)[1]!.minX)
        tree.rotate(degrees: 180)
        XCTAssertEqual(tree.windowIDs, [1, 2], "360 degrees: back to the start")
        let start = tree
        tree.rotate(degrees: 45)
        XCTAssertEqual(tree, start)
        tree.rotate(degrees: 270)
        XCTAssertEqual(frames(tree)[2]?.minY, 25, "270: the former right window on top")
    }

    func testMirrorSwapsSidesOfOneAxisOnly() {
        var tree = tree([1, 2, 3])
        tree.mirror(.horizontal)
        var placed = frames(tree)
        XCTAssertEqual(placed[1]?.minX, 500)
        XCTAssertEqual(placed[2]?.minY, 25, "top and bottom unchanged")
        tree.mirror(.vertical)
        placed = frames(tree)
        XCTAssertEqual(placed[3]?.minY, 25)
    }

    func testResizeMovesTheEdgeAndBalanceUndoesIt() {
        var tree = tree([1, 2])
        XCTAssertTrue(tree.resize(1, edge: .east, by: 100, in: area, innerGap: 0, outerGap: 0))
        XCTAssertEqual(frames(tree)[1]?.width, 600)
        XCTAssertEqual(frames(tree)[2]?.width, 400)
        XCTAssertTrue(tree.resize(2, edge: .west, by: 50, in: area, innerGap: 0, outerGap: 0))
        XCTAssertEqual(frames(tree)[2]?.width, 450, "growing the right window to the west")
        XCTAssertFalse(tree.resize(1, edge: .west, by: 50, in: area, innerGap: 0, outerGap: 0), "no neighbor to the west")
        XCTAssertFalse(tree.resize(1, edge: .north, by: 50, in: area, innerGap: 0, outerGap: 0))
        tree.balance()
        XCTAssertEqual(frames(tree)[1]?.width, 500)
    }

    /// A window inserted below another one must not widen their column (Chrome under iTerm took
    /// 40 % of the width instead of 25 %)
    func testBalanceGivesEveryColumnTheSameWidthWhateverItHolds() {
        var tree = LayoutTree(balanced: [1, 2, 3, 4], in: CGRect(x: 0, y: 0, width: 4000, height: 2000))
        tree.insert(5, near: 1, in: CGRect(x: 0, y: 0, width: 4000, height: 2000))   // 1 is tall: 5 goes below it
        tree.balance()
        let frames = tree.solve(in: CGRect(x: 0, y: 0, width: 4000, height: 2000), innerGap: 0, outerGap: 0).frames
        for id in [1, 5, 2, 3, 4] {
            XCTAssertEqual(frames[id]?.width ?? 0, 1000, accuracy: 0.5, "window \(id)")
        }
        XCTAssertEqual(frames[1]?.height ?? 0, 1000, accuracy: 0.5, "1 and 5 share their column")
        XCTAssertEqual(frames[5]?.minY ?? 0, 1000, accuracy: 0.5)
    }

    /// Moving an edge changes only the two windows at it, wherever the split sits in the tree (in
    /// [[1 | 2] | 3], shrinking 3 to the west moved the edge between 1 and 2 as well)
    func testMovingAnEdgeKeepsEveryOtherEdgeInPlace() {
        let nested = LayoutNode.split(axis: .horizontal, ratio: 2.0 / 3,
                                      first: .split(axis: .horizontal, ratio: 0.5, first: .window(1), second: .window(2)),
                                      second: .split(axis: .vertical, ratio: 0.5, first: .window(3), second: .window(4)))
        for gap: CGFloat in [0, 10] {
            var tree = LayoutTree(root: nested)
            let before = frames(tree, innerGap: gap)
            XCTAssertTrue(tree.resize(3, edge: .west, by: 100, in: area, innerGap: gap, outerGap: 0))
            let after = frames(tree, innerGap: gap)
            XCTAssertEqual(after[1], before[1], "the window away from the moved edge keeps its frame (gap \(gap))")
            XCTAssertEqual(after[2]?.width ?? 0, (before[2]?.width ?? 0) - 100, accuracy: 1, "the window at the edge gives the room")
            XCTAssertEqual(after[3]?.width ?? 0, (before[3]?.width ?? 0) + 100, accuracy: 1)
            XCTAssertEqual(after[4]?.width, after[3]?.width, "both windows of the column at the edge follow it")

            tree.resize(2, edge: .west, by: 50, in: area, innerGap: gap, outerGap: 0)
            XCTAssertEqual(frames(tree, innerGap: gap)[3], after[3], "moving the inner edge leaves the outer one in place")
        }
    }

    func testShiftMovesAWindowAndKeepsItsSize() {
        var tree = LayoutTree(root: .split(axis: .horizontal, ratio: 2.0 / 3,
                                           first: .split(axis: .horizontal, ratio: 0.5, first: .window(1), second: .window(2)),
                                           second: .window(3)))
        let before = frames(tree, innerGap: 10)
        XCTAssertTrue(tree.shift(2, by: CGVector(dx: -80, dy: 30), in: area, innerGap: 10, outerGap: 0))
        let after = frames(tree, innerGap: 10)
        XCTAssertEqual(after[2]?.minX ?? 0, (before[2]?.minX ?? 0) - 80, accuracy: 1)
        XCTAssertEqual(after[2]?.width ?? 0, before[2]?.width ?? 0, accuracy: 1, "its size stays")
        XCTAssertEqual(after[1]?.width ?? 0, (before[1]?.width ?? 0) - 80, accuracy: 1)
        XCTAssertEqual(after[3]?.width ?? 0, (before[3]?.width ?? 0) + 80, accuracy: 1)
        XCTAssertEqual(after[2]?.minY, before[2]?.minY, "no neighbor above or below: it stays on that axis")
    }

    func testShiftAtTheBorderMovesOnlyTheEdgeToTheNeighbor() {
        var tree = LayoutTree(root: .split(axis: .vertical, ratio: 0.5, first: .window(1), second: .window(2)))
        let before = frames(tree, innerGap: 10)
        XCTAssertTrue(tree.shift(2, by: CGVector(dx: 0, dy: -60), in: area, innerGap: 10, outerGap: 0))
        var after = frames(tree, innerGap: 10)
        XCTAssertEqual(after[2]?.maxY, before[2]?.maxY, "the edge at the border stays")
        XCTAssertEqual(after[2]?.height ?? 0, (before[2]?.height ?? 0) + 60, accuracy: 1, "the lower window grows upwards")
        XCTAssertEqual(after[1]?.height ?? 0, (before[1]?.height ?? 0) - 60, accuracy: 1, "the upper window gets shorter")

        XCTAssertTrue(tree.shift(2, by: CGVector(dx: 0, dy: 100), in: area, innerGap: 10, outerGap: 0))
        after = frames(tree, innerGap: 10)
        XCTAssertEqual(after[2]?.height ?? 0, (before[2]?.height ?? 0) - 40, accuracy: 1, "moved down, it shrinks away from its neighbor")
        XCTAssertEqual(after[1]?.height ?? 0, (before[1]?.height ?? 0) + 40, accuracy: 1)

        XCTAssertFalse(tree.shift(2, by: CGVector(dx: 50, dy: 0), in: area, innerGap: 10, outerGap: 0), "no neighbor beside it")
        var alone = LayoutTree(root: .window(1))
        XCTAssertFalse(alone.shift(1, by: CGVector(dx: 50, dy: 50), in: area, innerGap: 10, outerGap: 0), "a window alone has no edge to move")
    }

    func testPuttingAWindowWhereItIsChangesNothing() {
        let tree = LayoutTree(root: .split(axis: .horizontal, ratio: 0.5, first: .window(1),
                                           second: .split(axis: .vertical, ratio: 0.3, first: .window(2), second: .window(3))))
        XCTAssertFalse(tree.warpChanges(3, onto: 2, side: .south, in: area), "3 is below 2 already")
        XCTAssertTrue(tree.warpChanges(3, onto: 2, side: .north, in: area), "above 2 is another place")
        XCTAssertTrue(tree.warpChanges(3, onto: 1, side: .south, in: area))
    }

    func testRatiosStayWithinBounds() {
        var tree = tree([1, 2])
        tree.resize(1, edge: .east, by: 5000, in: area, innerGap: 0, outerGap: 0)
        XCTAssertEqual(frames(tree)[1]?.width, 950)
        tree.resize(1, edge: .east, by: -5000, in: area, innerGap: 0, outerGap: 0)
        XCTAssertEqual(frames(tree)[1]?.width, 50)
    }

    // MARK: 2.3 minimum sizes

    func testAMinimumWidthIsKeptAndTheNeighborTakesTheRest() {
        let tree = tree([1, 2])
        let solution = tree.solve(in: area, innerGap: 0, outerGap: 0, minimums: [2: CGSize(width: 700, height: 0)])
        XCTAssertEqual(solution.frames[2]?.width, 700)
        XCTAssertEqual(solution.frames[1]?.width, 300)
        XCTAssertTrue(solution.overflow.isEmpty)
    }

    func testNestedMinimumsAddUpAlongTheSplit() {
        let tree = tree([1, 2, 3])                   // 1 left, 2 and 3 stacked on the right
        let solution = tree.solve(in: area, innerGap: 10, outerGap: 0,
                                  minimums: [2: CGSize(width: 600, height: 0), 3: CGSize(width: 0, height: 400)])
        XCTAssertEqual(solution.frames[2]?.width, 600, "the right column is as wide as its widest window")
        XCTAssertEqual(solution.frames[3]?.height, 400)
        XCTAssertEqual(solution.frames[1]?.width, 1000 - 10 - 600)
        XCTAssertTrue(solution.overflow.isEmpty)
    }

    func testWindowsThatDoNotFitAreLeftOutLatestFirst() {
        let tree = tree(Array(1...5))
        let minimums = Dictionary(uniqueKeysWithValues: (1...5).map { ($0, CGSize(width: 400, height: 0)) })
        let solution = tree.solve(in: area, innerGap: 0, outerGap: 0, minimums: minimums)
        // 1 on the left, 2 and 3 stacked on the right: two columns of 400 pt fit into 1000 pt, a third does not
        XCTAssertEqual(solution.overflow, [5, 4])
        XCTAssertEqual(Set(solution.frames.keys), [1, 2, 3])
        for frame in solution.frames.values { XCTAssertGreaterThanOrEqual(frame.width, 400) }
    }

    func testNoRoomAtAllGivesNoFrames() {
        let solution = tree([1]).solve(in: CGRect(x: 0, y: 0, width: 10, height: 10), innerGap: 0, outerGap: 20)
        XCTAssertTrue(solution.frames.isEmpty)
    }
}

final class DirectionSearchTests: XCTestCase {

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 100, _ h: CGFloat = 100) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    func testGridNeighbors() {
        // 1 2
        // 3 4
        let frames = [1: rect(0, 0), 2: rect(100, 0), 3: rect(0, 100), 4: rect(100, 100)]
        let origin = frames[1]!
        let others = frames.filter { $0.key != 1 }
        XCTAssertEqual(DirectionSearch.nearest(from: origin, direction: .east, among: others), 2)
        XCTAssertEqual(DirectionSearch.nearest(from: origin, direction: .south, among: others), 3)
        XCTAssertNil(DirectionSearch.nearest(from: origin, direction: .west, among: others))
        XCTAssertNil(DirectionSearch.nearest(from: origin, direction: .north, among: others))
    }

    func testStaggeredWindowsNeedOverlapAndTheNearestWins() {
        let origin = rect(0, 0)
        let candidates = [7: rect(300, 0), 8: rect(150, 50), 9: rect(120, 300)]
        XCTAssertEqual(DirectionSearch.nearest(from: origin, direction: .east, among: candidates), 8,
                       "9 is nearer on x but does not overlap vertically")
    }

    func testTiesGoToLargerOverlapThenRecency() {
        let origin = rect(0, 0)
        XCTAssertEqual(DirectionSearch.nearest(from: origin, direction: .east,
                                               among: [1: rect(100, 60), 2: rect(100, 10)]), 2)
        XCTAssertEqual(DirectionSearch.nearest(from: origin, direction: .east,
                                               among: [1: rect(100, 0), 2: rect(100, 0)], recency: [2, 1]), 2)
    }
}

/// The one rule for side by side or on top of each other (`LayoutTree.splitAxis`), the same in every arrangement
final class SplitRuleTests: XCTestCase {

    /// The usable area of a 57" display with a docked iPhone strip
    private let wide = CGRect(x: 0, y: 0, width: 7337, height: 2115)

    private func columns(_ tree: LayoutTree, in area: CGRect) -> [[Int]] {
        let frames = tree.solve(in: area, innerGap: 0, outerGap: 0).frames
        let byX = Dictionary(grouping: frames.keys) { Int(frames[$0]!.minX.rounded()) }
        return byX.keys.sorted().map { x in byX[x]!.sorted { frames[$0]!.minY < frames[$1]!.minY } }
    }

    func testSevenWindowsMakeFourEqualColumnsFilledFromTheLeft() {
        let tree = LayoutTree(balanced: [1, 2, 3, 4, 5, 6, 7], in: wide)
        let frames = tree.solve(in: wide, innerGap: 0, outerGap: 0).frames
        XCTAssertEqual(columns(tree, in: wide).count, 4, "a column of 1834 is narrower than high: no fifth column")
        for frame in frames.values { XCTAssertEqual(frame.width, 1834, accuracy: 1, "every column equally wide") }
        XCTAssertEqual(columns(tree, in: wide).map(\.count), [2, 2, 2, 1], "the columns fill from the left")
    }

    func testTheStripOfADockedWindowDoesNotChangeThePicture() {
        let withoutStrip = CGRect(x: 0, y: 0, width: 7666, height: 2115)
        for count in 2...9 {
            let ids = Array(1...count)
            XCTAssertEqual(columns(LayoutTree(balanced: ids, in: wide), in: wide).map(\.count),
                           columns(LayoutTree(balanced: ids, in: withoutStrip), in: withoutStrip).map(\.count), "\(count) windows")
        }
    }

    func testTheFirstArrangementLooksLikeOpeningTheWindowsOneByOne() {
        var opened = LayoutTree()
        for id in 1...5 { opened.insert(id, near: nil, in: wide) }
        XCTAssertEqual(columns(opened, in: wide).map(\.count), columns(LayoutTree(balanced: [1, 2, 3, 4, 5], in: wide), in: wide).map(\.count))
    }

    func testTheMultiplierKeepsWindowsSideBySideLongerOrStacksThemSooner() {
        XCTAssertEqual(columns(LayoutTree(balanced: Array(1...7), in: wide, splitWidthMultiplier: 0.5), in: wide).count, 7)
        XCTAssertEqual(columns(LayoutTree(balanced: [1, 2, 3], in: wide), in: wide).count, 3, "1834 wide is at least as wide as high times 1")
        XCTAssertEqual(columns(LayoutTree(balanced: [1, 2, 3], in: wide, splitWidthMultiplier: 2), in: wide).count, 2, "3668 is not twice 2115: the third window goes below")
        XCTAssertEqual(LayoutTree.splitAxis(for: CGRect(x: 0, y: 0, width: 1000, height: 1000), multiplier: 1), .horizontal, "square: side by side, as yabai")
        XCTAssertEqual(LayoutTree.splitAxis(for: CGRect(x: 0, y: 0, width: 999, height: 1000), multiplier: 1), .vertical)
    }

    func testWindowsTakeThePlacesInReadingOrder() {
        let tree = LayoutTree(balanced: [10, 20, 30, 40], in: wide)
        XCTAssertEqual(columns(tree, in: wide), [[10], [20], [30], [40]])
    }
}
