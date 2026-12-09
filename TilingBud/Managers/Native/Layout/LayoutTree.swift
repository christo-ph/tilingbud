// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutTree.swift
//  TilingBud
//
//  The arrangement of a managed space: a binary tree whose leaves are window IDs and whose
//  inner nodes split their area along one axis at a ratio. Pure value type without window
//  access; `LayoutManager` keeps one per managed space and places the frames it computes.
//

import Foundation
import CoreGraphics

/// A direction on screen. Screen coordinates grow to the right (east) and down (south).
nonisolated enum LayoutDirection: String, CaseIterable, Equatable {
    case west, east, north, south

    /// The axis a split along this direction divides
    var axis: SplitAxis { self == .west || self == .east ? .horizontal : .vertical }

    /// Whether the direction points towards the second child of a split (east or south)
    var towardsSecond: Bool { self == .east || self == .south }

    /// The direction's name in the app's language, for titles (the command text keeps `rawValue`)
    var localizedName: String {
        switch self {
        case .west: return String(localized: "left", comment: "direction")
        case .east: return String(localized: "right", comment: "direction")
        case .north: return String(localized: "up", comment: "direction")
        case .south: return String(localized: "down", comment: "direction")
        }
    }
}

nonisolated enum SplitAxis: Equatable {
    /// Children side by side (first left)
    case horizontal
    /// Children stacked (first on top)
    case vertical
}

/// Which child a new window becomes when it splits a window's area.
nonisolated enum LayoutPlacement: String, Equatable {
    /// Left of or above the window it splits
    case first
    /// Right of or below the window it splits
    case second
}

/// Where a window taken out of the layout lies (`[tiling] float_position`)
nonisolated enum FloatPosition: String, CaseIterable, Equatable {
    /// The middle half of the usable area, nearly full height
    case center
    /// Where the layout had it
    case stay
    /// Where it floated the last time; the middle half the first time
    case last
}

/// Where a window put back into the layout goes (`[tiling] tile_position`)
nonisolated enum TilePosition: String, CaseIterable, Equatable {
    /// The place it had before it floated, with the split it had; beside the focused window when that place is gone
    case previous
    /// Beside the focused window, as a new window
    case focused
}

/// Where a window sat in the tree: the split it shared with `sibling` (the windows on the other side), to put it back
nonisolated struct TreeSlot: Equatable {
    let sibling: Set<Int>
    let axis: SplitAxis
    /// Share of the first child of the split
    let ratio: Double
    let isFirst: Bool
}

/// Where the main area of the `main` layout lies.
nonisolated enum MainPosition: String, CaseIterable, Equatable {
    /// Left on a display wider than tall, on top otherwise
    case auto, left, right, top, bottom

    /// The concrete side for an area
    func resolved(for area: CGRect) -> MainPosition {
        guard self == .auto else { return self }
        return area.width >= area.height ? .left : .top
    }

    /// Whether the main area is the second child of the root split (right or bottom)
    var isSecond: Bool { self == .right || self == .bottom }
}

nonisolated indirect enum LayoutNode: Equatable {
    case window(Int)
    /// `ratio` is the share of the first child (0.05 to 0.95)
    case split(axis: SplitAxis, ratio: Double, first: LayoutNode, second: LayoutNode)

    /// Whether both trees hold the same windows in the same splits, whatever their ratios
    func hasSameArrangement(as other: LayoutNode) -> Bool {
        switch (self, other) {
        case (.window(let a), .window(let b)):
            return a == b
        case (.split(let axis, _, let first, let second), .split(let otherAxis, _, let otherFirst, let otherSecond)):
            return axis == otherAxis && first.hasSameArrangement(as: otherFirst) && second.hasSameArrangement(as: otherSecond)
        default:
            return false
        }
    }

    /// Window IDs from the first to the last leaf
    var windowIDs: [Int] {
        switch self {
        case .window(let id): return [id]
        case .split(_, _, let first, let second): return first.windowIDs + second.windowIDs
        }
    }
}

/// Frames computed for a tree, with the windows that did not fit.
nonisolated struct LayoutSolution: Equatable {
    var frames: [Int: CGRect]
    /// Windows left out because the minimum sizes did not fit, most recently inserted first
    var overflow: [Int]
}

nonisolated struct LayoutTree: Equatable {

    static let ratioRange = 0.05...0.95

    private(set) var root: LayoutNode?

    /// Windows in insertion order; the last one is the most recently inserted
    private(set) var insertionOrder: [Int] = []

    /// `[tiling] split_width_multiplier`: a tile is split side by side while it is at least this many times as wide
    /// as it is high (yabai's rule at 1, Hyprland's `split_width_multiplier`)
    var splitWidthMultiplier = 1.0

    /// The one rule for where a window goes when a tile is split, used by every arrangement (first arrangement,
    /// `space --tile`, new windows, warp): side by side while the tile is at least `multiplier` times as wide as high,
    /// on top of each other otherwise. yabai decides the same way (`view.c`, `area.w >= area.h`).
    static func splitAxis(for tile: CGRect, multiplier: Double) -> SplitAxis {
        tile.width >= tile.height * multiplier ? .horizontal : .vertical
    }

    init(root: LayoutNode? = nil) {
        self.root = root
        insertionOrder = root?.windowIDs ?? []
    }

    /// The arrangement of windows as if they had opened one after another, each splitting the largest tile (the first
    /// in reading order on a tie) by `splitAxis`; the windows then take the places in reading order (left to right,
    /// top to bottom), and every column (row) gets the same share. Wide displays get columns until a column would be
    /// narrower than high, then the columns fill from the top, as yabai arranges windows opened one by one.
    init(balanced windowIDs: [Int], in area: CGRect, splitWidthMultiplier: Double = 1) {
        var shape = LayoutTree()
        shape.splitWidthMultiplier = splitWidthMultiplier
        for index in windowIDs.indices { shape.insert(index, near: nil, in: area) }
        // The places from the first to the last leaf (left to right, top to bottom) get the windows in that order
        let place = Dictionary(uniqueKeysWithValues: zip(shape.windowIDs, windowIDs))
        self.init(root: shape.root?.mapLeaves { place[$0] ?? $0 }.balanced())
        self.splitWidthMultiplier = splitWidthMultiplier
    }

    /// The `main` layout as a tree (Amethyst tall/wide, dwm): the first `count` windows share the main
    /// area evenly, the others share the secondary area evenly (Amethyst's secondary pane), in `order`. Built again on every change, so
    /// minimum sizes, overflow and divider drags work as for `bsp`.
    ///
    /// - Parameters:
    ///   - order: Windows, main first; the last one is the most recently inserted
    ///   - ratio: Share of the main area
    init(main order: [Int], count: Int, ratio: Double, position: MainPosition, in area: CGRect) {
        let side = position.resolved(for: area)
        let across: SplitAxis = side == .left || side == .right ? .vertical : .horizontal
        let mainCount = max(1, count)
        let mainPane = Self.evenNode(order.prefix(mainCount), axis: across)
        let secondaryPane = Self.evenNode(order.dropFirst(mainCount), axis: across)
        if let mainPane, let secondaryPane {
            let axis: SplitAxis = across == .vertical ? .horizontal : .vertical
            let share = Self.clamp(ratio)
            root = side.isSecond
                ? .split(axis: axis, ratio: 1 - share, first: secondaryPane, second: mainPane)
                : .split(axis: axis, ratio: share, first: mainPane, second: secondaryPane)
        } else {
            root = mainPane
        }
        insertionOrder = order
    }

    /// Share of the main area in a tree built by `init(main:)` that has a secondary area; nil without one.
    func mainShare(position: MainPosition, in area: CGRect, count: Int) -> Double? {
        guard insertionOrder.count > max(1, count), case .split(_, let ratio, _, _)? = root else { return nil }
        return position.resolved(for: area).isSecond ? 1 - ratio : ratio
    }

    var windowIDs: [Int] { root?.windowIDs ?? [] }
    var isEmpty: Bool { root == nil }

    func contains(_ windowID: Int) -> Bool { insertionOrder.contains(windowID) }

    // MARK: - Insert and remove

    /// Inserts a window by splitting the area of `target` along its longer side.
    ///
    /// - Parameters:
    ///   - target: Window whose area is split; nil or unknown takes the largest window
    ///   - placement: Which side of the split the new window takes
    ///   - ratio: Share of the first child of the new split
    ///   - area: Area of the space, used to find the longer side of the target
    /// - Parameter side: The side of the target the window goes to, whatever the target's shape says (a preselection)
    /// - Parameter toward: A window whose side of the target the new window takes (the focused window beside the
    ///   target), instead of `placement`
    mutating func insert(_ windowID: Int, near target: Int?, placement: LayoutPlacement = .second,
                         ratio: Double = 0.5, side: LayoutDirection? = nil, toward: Int? = nil, in area: CGRect) {
        guard !contains(windowID) else { return }
        guard let root else {
            insertionOrder.append(windowID)
            self.root = .window(windowID)
            return
        }
        let frames = solve(in: area, innerGap: 0, outerGap: 0).frames
        insertionOrder.append(windowID)
        // The new window itself is no target (it usually has focus already)
        let splitTarget = target.flatMap { $0 != windowID && frames[$0] != nil ? $0 : nil } ?? largestWindow(in: frames)
        let targetFrame = frames[splitTarget] ?? area
        let axis: SplitAxis = side?.axis ?? Self.splitAxis(for: targetFrame, multiplier: splitWidthMultiplier)
        var placement = side.map { $0.towardsSecond ? LayoutPlacement.second : .first } ?? placement
        if side == nil, let toward, toward != splitTarget, let towardFrame = frames[toward] {
            let before = axis == .horizontal ? towardFrame.midX < targetFrame.midX : towardFrame.midY < targetFrame.midY
            placement = before ? .first : .second
        }
        let clamped = Self.clamp(ratio)
        self.root = root.replacingLeaf(splitTarget) { existing in
            placement == .second
                ? .split(axis: axis, ratio: clamped, first: existing, second: .window(windowID))
                : .split(axis: axis, ratio: clamped, first: .window(windowID), second: existing)
        }
    }

    /// The window with the largest area; on a tie the first in reading order (leaf order), so arrangements are the
    /// same every time
    private func largestWindow(in frames: [Int: CGRect]) -> Int {
        var best = windowIDs[0]
        var bestArea: CGFloat = -1
        for id in windowIDs {
            guard let frame = frames[id] else { continue }
            let area = frame.width * frame.height
            // Frames are rounded to whole points: areas within 1 % count as equal
            if area > bestArea * 1.01 {
                best = id
                bestArea = area
            }
        }
        return best
    }

    /// The split a window shares with its neighbors; nil for the only window
    func slot(of windowID: Int) -> TreeSlot? {
        guard let root, let path = root.path(to: windowID), let last = path.last,
              case .split(let axis, let ratio, let first, let second)? = root.node(at: Array(path.dropLast())) else { return nil }
        let sibling = last == 0 ? second : first
        return TreeSlot(sibling: Set(sibling.windowIDs), axis: axis, ratio: ratio, isFirst: last == 0)
    }

    /// Puts a window back into the split it had: around the same neighbors when they still stand together, else beside
    /// one of them on the same side. False when none of them is left.
    @discardableResult
    mutating func restore(_ windowID: Int, to slot: TreeSlot, in area: CGRect) -> Bool {
        guard !contains(windowID), let root else { return false }
        let leaf = LayoutNode.window(windowID)
        func split(_ other: LayoutNode) -> LayoutNode {
            slot.isFirst ? .split(axis: slot.axis, ratio: slot.ratio, first: leaf, second: other)
                         : .split(axis: slot.axis, ratio: slot.ratio, first: other, second: leaf)
        }
        if let restored = root.replacingNode(withLeaves: slot.sibling, by: split) {
            insertionOrder.append(windowID)
            self.root = restored
            return true
        }
        guard let neighbor = windowIDs.first(where: slot.sibling.contains) else { return false }
        let side: LayoutDirection = slot.axis == .horizontal ? (slot.isFirst ? .west : .east) : (slot.isFirst ? .north : .south)
        insert(windowID, near: neighbor, ratio: slot.ratio, side: side, in: area)
        return true
    }

    /// Removes a window; its sibling takes the area of their parent.
    mutating func remove(_ windowID: Int) {
        guard contains(windowID) else { return }
        insertionOrder.removeAll { $0 == windowID }
        root = root?.removingLeaf(windowID)
    }

    /// Puts another window into a window's place, keeping the splits and ratios (a tab that replaces another).
    mutating func replace(_ windowID: Int, with newID: Int) {
        guard windowID != newID, contains(windowID), !contains(newID) else { return }
        insertionOrder = insertionOrder.map { $0 == windowID ? newID : $0 }
        root = root?.mapLeaves { $0 == windowID ? newID : $0 }
    }

    // MARK: - Arrangement operations

    /// Exchanges the places of two windows.
    mutating func swap(_ a: Int, _ b: Int) {
        guard a != b, contains(a), contains(b) else { return }
        root = root?.mapLeaves { $0 == a ? b : ($0 == b ? a : $0) }
    }

    /// Takes a window out of its place and splits the area of `target` with it; `placement` says
    /// on which side of the target it lands.
    mutating func warp(_ windowID: Int, onto target: Int, placement: LayoutPlacement, in area: CGRect) {
        guard windowID != target, contains(windowID), contains(target) else { return }
        remove(windowID)
        insert(windowID, near: target, placement: placement, in: area)
    }

    /// Takes a window out of its place and splits the area of `target` on `side`, whatever the target's shape says
    /// (a window dropped onto that side of another one).
    /// Whether moving the window to that side of the target changes the arrangement: a window already below the
    /// target, in a split of its own with it, stays where it is when it is put below the target again
    func warpChanges(_ windowID: Int, onto target: Int, side: LayoutDirection, in area: CGRect) -> Bool {
        var warped = self
        warped.warp(windowID, onto: target, side: side, in: area)
        guard let root, let moved = warped.root else { return true }
        return !moved.hasSameArrangement(as: root)
    }

    mutating func warp(_ windowID: Int, onto target: Int, side: LayoutDirection, in area: CGRect) {
        guard windowID != target, contains(windowID), contains(target) else { return }
        remove(windowID)
        insert(windowID, near: target, side: side, in: area)
    }

    /// The windows of the largest part of the arrangement that has `windowID` at its edge on `side`: the window and every
    /// split above it that has it on that side (its row, its column, or all windows)
    func outermostGroup(of windowID: Int, toward side: LayoutDirection) -> Set<Int> {
        guard let root, var path = root.path(to: windowID) else { return [] }
        // A split along the other axis has all its children at that edge; one along the side's axis only the child on that side
        while let last = path.last, case .split(let axis, _, _, _)? = root.node(at: Array(path.dropLast())),
              axis != side.axis || (last == 1) == side.towardsSecond {
            path.removeLast()
        }
        return Set(root.node(at: path)?.windowIDs ?? [windowID])
    }

    /// Takes a window out of its place and puts it on `side` of the part of the arrangement that holds exactly `group`,
    /// over that part's whole height or width. The part keeps its arrangement; the window gets the share balancing gives
    /// it, one column (or row) against the part's.
    mutating func warp(_ windowID: Int, beside group: Set<Int>, side: LayoutDirection) {
        guard contains(windowID), !group.contains(windowID), !group.isEmpty else { return }
        var moved = self
        moved.remove(windowID)
        guard let root = moved.root, let replaced = root.replacingNode(withLeaves: group, by: { part in
            let share = 1 / Double(1 + part.count(along: side.axis))
            return side.towardsSecond
                ? .split(axis: side.axis, ratio: Self.clamp(1 - share), first: part, second: .window(windowID))
                : .split(axis: side.axis, ratio: Self.clamp(share), first: .window(windowID), second: part)
        }) else { return }
        moved.insertionOrder.append(windowID)
        moved.root = replaced
        self = moved
    }

    /// Whether putting the window beside the group changes the arrangement
    func warpChanges(_ windowID: Int, beside group: Set<Int>, side: LayoutDirection) -> Bool {
        var warped = self
        warped.warp(windowID, beside: group, side: side)
        guard let root, let moved = warped.root else { return true }
        return !moved.hasSameArrangement(as: root)
    }

    /// Rotates the arrangement clockwise by 90, 180 or 270 degrees; other angles change nothing.
    mutating func rotate(degrees: Int) {
        root = root?.rotated(degrees: degrees)
    }

    /// Mirrors the arrangement: `.horizontal` swaps left and right, `.vertical` top and bottom.
    mutating func mirror(_ axis: SplitAxis) {
        root = root?.mirrored(axis)
    }

    /// Turns the split of a window's parent between side by side and on top of each other, keeping its ratio.
    /// - Returns: False for a window without a parent split (the only window)
    @discardableResult
    mutating func toggleSplit(of windowID: Int) -> Bool {
        guard let root, let path = root.path(to: windowID), !path.isEmpty else { return false }
        self.root = root.togglingAxis(at: Array(path.dropLast()))
        return true
    }

    /// The area the split around a window covers (the whole content area for the only window), without minimums
    func parentArea(of windowID: Int, in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps) -> CGRect? {
        guard let root, let path = root.path(to: windowID) else { return nil }
        return root.area(at: Array(path.dropLast()), in: outerGap.inset(area), innerGap: innerGap)
    }

    /// Sets the window's share of the split around it, within 0.1 to 0.9; `share` maps the current share to the new one.
    /// - Returns: The share afterwards; nil for a window without a parent split (the only window)
    mutating func setShare(of windowID: Int, _ share: (Double) -> Double) -> Double? {
        guard let root, let path = root.path(to: windowID), let side = path.last else { return nil }
        let parent = Array(path.dropLast())
        guard case .split(let axis, let ratio, let first, let second)? = root.node(at: parent) else { return nil }
        let new = min(0.9, max(0.1, share(side == 0 ? ratio : 1 - ratio)))
        self.root = root.replacingNode(at: parent) { _ in
            .split(axis: axis, ratio: side == 0 ? new : 1 - new, first: first, second: second)
        }
        return new
    }

    /// Gives every window the same share of the area.
    mutating func balance() {
        root = root?.balanced()
    }

    /// Moves the edge of a window in a direction by `delta` points (negative shrinks) by changing the
    /// ratio of the nearest split on that side. Every other edge keeps its place: only the windows at the moved edge
    /// change size, as in macOS and AeroSpace, not the whole part of the tree on either side of it.
    ///
    /// - Returns: False if the window has no neighbor in that direction
    @discardableResult
    mutating func resize(_ windowID: Int, edge: LayoutDirection, by delta: CGFloat,
                         in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps) -> Bool {
        guard let root, let prefix = edgeSplit(of: windowID, edge: edge),
              case .split(let axis, let ratio, _, _)? = root.node(at: prefix) else { return false }
        let splitArea = root.area(at: prefix, in: outerGap.inset(area), innerGap: innerGap)
        let available = (axis == .horizontal ? splitArea.width : splitArea.height) - innerGap
        guard available > 0 else { return false }
        // Growing east or south moves the split towards the second child
        let signed = edge.towardsSecond ? delta : -delta
        let newRatio = Self.clamp(ratio + Double(signed / available))
        self.root = root.replacingNode(at: prefix) { $0.movingEdge(to: newRatio, available: available, gap: innerGap) }
        return true
    }

    /// Moves a window by `offset` (x and y as in the window server: y grows downwards): each of its edges between it and
    /// a neighbor follows, each edge at the area's border stays. With a neighbor on both sides along an axis it keeps
    /// its size, the neighbor in front of it gets narrower and the one behind it wider; with a neighbor on one side only
    /// that edge moves, so it grows towards that neighbor or shrinks away from it. Without a neighbor along an axis it
    /// stays where it is on that axis.
    ///
    /// - Returns: False if it changed along neither axis
    @discardableResult
    mutating func shift(_ windowID: Int, by offset: CGVector, in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps) -> Bool {
        let before = solve(in: area, innerGap: innerGap, outerGap: outerGap).frames[windowID]
        let axes: [(amount: CGFloat, back: LayoutDirection, front: LayoutDirection)] = [
            (offset.dx, .west, .east), (offset.dy, .north, .south)
        ]
        for (amount, back, front) in axes where amount != 0 {
            let (ahead, behind) = amount > 0 ? (front, back) : (back, front)
            // How far the edge behind follows: as far as the edge ahead moved, which the ratio's limits may have kept
            // below the amount
            var moved = abs(amount)
            if edgeSplit(of: windowID, edge: ahead) != nil {
                let start = length(of: windowID, along: ahead.axis, in: area, innerGap: innerGap, outerGap: outerGap)
                resize(windowID, edge: ahead, by: moved, in: area, innerGap: innerGap, outerGap: outerGap)
                moved = length(of: windowID, along: ahead.axis, in: area, innerGap: innerGap, outerGap: outerGap) - start
            }
            if edgeSplit(of: windowID, edge: behind) != nil {
                resize(windowID, edge: behind, by: -moved, in: area, innerGap: innerGap, outerGap: outerGap)
            }
        }
        return solve(in: area, innerGap: innerGap, outerGap: outerGap).frames[windowID] != before
    }

    /// The path of the split whose ratio is the window's edge in that direction: its nearest ancestor that splits along
    /// the edge's axis with the window on the side of the edge; nil when the window has no neighbor there
    private func edgeSplit(of windowID: Int, edge: LayoutDirection) -> [Int]? {
        guard let root, let path = root.path(to: windowID) else { return nil }
        for depth in stride(from: path.count - 1, through: 0, by: -1) {
            let prefix = Array(path[..<depth])
            if case .split(let axis, _, _, _)? = root.node(at: prefix), axis == edge.axis,
               path[depth] == (edge.towardsSecond ? 0 : 1) {
                return prefix
            }
        }
        return nil
    }

    /// The window's width (horizontal) or height (vertical) as placed in the area, without minimum sizes
    private func length(of windowID: Int, along axis: SplitAxis, in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps) -> CGFloat {
        guard let frame = solve(in: area, innerGap: innerGap, outerGap: outerGap).frames[windowID] else { return 0 }
        return axis == .horizontal ? frame.width : frame.height
    }

    // MARK: - Frames

    /// Frames of all windows, honoring minimum sizes. When minimums cannot fit, the most recently
    /// inserted window of the failing part is left out (listed in `overflow`) until they fit.
    func solve(in area: CGRect, innerGap: CGFloat, outerGap: EdgeGaps,
               minimums: [Int: CGSize] = [:]) -> LayoutSolution {
        var tree = self
        var overflow: [Int] = []
        let content = outerGap.inset(area)
        guard content.width > 0, content.height > 0 else { return LayoutSolution(frames: [:], overflow: []) }
        while let root = tree.root {
            var frames: [Int: CGRect] = [:]
            if let failing = root.place(in: content, gap: max(0, innerGap), minimums: minimums, into: &frames) {
                let leaves = Set(failing.windowIDs)
                guard let latest = tree.insertionOrder.last(where: { leaves.contains($0) }) else { break }
                overflow.append(latest)
                tree.remove(latest)
                continue
            }
            return LayoutSolution(frames: frames, overflow: overflow)
        }
        return LayoutSolution(frames: [:], overflow: overflow)
    }

    // MARK: - Helpers

    static func clamp(_ ratio: Double) -> Double {
        min(max(ratio, ratioRange.lowerBound), ratioRange.upperBound)
    }

    /// Windows one after another along an axis, each with the same share.
    private static func evenNode(_ ids: ArraySlice<Int>, axis: SplitAxis) -> LayoutNode? {
        guard let first = ids.first else { return nil }
        guard let rest = evenNode(ids.dropFirst(), axis: axis) else { return .window(first) }
        return .split(axis: axis, ratio: 1 / Double(ids.count), first: .window(first), second: rest)
    }
}

// MARK: - Node operations

nonisolated extension LayoutNode {

    /// Windows lined up along an axis: a split along that axis adds its children, a split across it counts its
    /// longer line once. Two windows on top of each other are one column for a split side by side.
    func count(along axis: SplitAxis) -> Int {
        switch self {
        case .window: return 1
        case .split(let splitAxis, _, let first, let second):
            return splitAxis == axis
                ? first.count(along: axis) + second.count(along: axis)
                : max(first.count(along: axis), second.count(along: axis))
        }
    }

    func replacingLeaf(_ windowID: Int, with make: (LayoutNode) -> LayoutNode) -> LayoutNode {
        switch self {
        case .window(let id): return id == windowID ? make(self) : self
        case .split(let axis, let ratio, let first, let second):
            return .split(axis: axis, ratio: ratio, first: first.replacingLeaf(windowID, with: make),
                          second: second.replacingLeaf(windowID, with: make))
        }
    }

    /// The tree with the node that holds exactly these windows replaced; nil when no node holds exactly them
    func replacingNode(withLeaves leaves: Set<Int>, by make: (LayoutNode) -> LayoutNode) -> LayoutNode? {
        if Set(windowIDs) == leaves { return make(self) }
        guard case .split(let axis, let ratio, let first, let second) = self else { return nil }
        if let newFirst = first.replacingNode(withLeaves: leaves, by: make) {
            return .split(axis: axis, ratio: ratio, first: newFirst, second: second)
        }
        if let newSecond = second.replacingNode(withLeaves: leaves, by: make) {
            return .split(axis: axis, ratio: ratio, first: first, second: newSecond)
        }
        return nil
    }

    /// The tree without the window; nil if it was the only one
    func removingLeaf(_ windowID: Int) -> LayoutNode? {
        switch self {
        case .window(let id): return id == windowID ? nil : self
        case .split(let axis, let ratio, let first, let second):
            let newFirst = first.removingLeaf(windowID)
            let newSecond = second.removingLeaf(windowID)
            guard let newFirst else { return newSecond }
            guard let newSecond else { return newFirst }
            return .split(axis: axis, ratio: ratio, first: newFirst, second: newSecond)
        }
    }

    func mapLeaves(_ transform: (Int) -> Int) -> LayoutNode {
        switch self {
        case .window(let id): return .window(transform(id))
        case .split(let axis, let ratio, let first, let second):
            return .split(axis: axis, ratio: ratio, first: first.mapLeaves(transform), second: second.mapLeaves(transform))
        }
    }

    /// Clockwise: side by side becomes stacked with the left child on top; stacked becomes side by
    /// side with the top child on the right.
    func rotated(degrees: Int) -> LayoutNode {
        guard case .split(let axis, let ratio, let first, let second) = self else { return self }
        let a = first.rotated(degrees: degrees), b = second.rotated(degrees: degrees)
        switch ((degrees % 360) + 360) % 360 {
        case 90:
            return axis == .horizontal
                ? .split(axis: .vertical, ratio: ratio, first: a, second: b)
                : .split(axis: .horizontal, ratio: 1 - ratio, first: b, second: a)
        case 180:
            return .split(axis: axis, ratio: 1 - ratio, first: b, second: a)
        case 270:
            return axis == .horizontal
                ? .split(axis: .vertical, ratio: 1 - ratio, first: b, second: a)
                : .split(axis: .horizontal, ratio: ratio, first: a, second: b)
        default:
            return self
        }
    }

    func mirrored(_ mirrorAxis: SplitAxis) -> LayoutNode {
        guard case .split(let axis, let ratio, let first, let second) = self else { return self }
        let a = first.mirrored(mirrorAxis), b = second.mirrored(mirrorAxis)
        return axis == mirrorAxis
            ? .split(axis: axis, ratio: 1 - ratio, first: b, second: a)
            : .split(axis: axis, ratio: ratio, first: a, second: b)
    }

    func balanced() -> LayoutNode {
        guard case .split(let axis, _, let first, let second) = self else { return self }
        // Every column (or row) gets the same share, however many windows it holds (as yabai balances)
        let ratio = Double(first.count(along: axis)) / Double(first.count(along: axis) + second.count(along: axis))
        return .split(axis: axis, ratio: LayoutTree.clamp(ratio), first: first.balanced(), second: second.balanced())
    }

    /// Child indexes (0 first, 1 second) from the root to the window
    func path(to windowID: Int) -> [Int]? {
        switch self {
        case .window(let id): return id == windowID ? [] : nil
        case .split(_, _, let first, let second):
            if let path = first.path(to: windowID) { return [0] + path }
            if let path = second.path(to: windowID) { return [1] + path }
            return nil
        }
    }

    func node(at path: [Int]) -> LayoutNode? {
        guard let step = path.first else { return self }
        guard case .split(_, _, let first, let second) = self else { return nil }
        return (step == 0 ? first : second).node(at: Array(path.dropFirst()))
    }

    /// Area of the node at `path` without minimum sizes
    func area(at path: [Int], in area: CGRect, innerGap: CGFloat) -> CGRect {
        guard let step = path.first, case .split(let axis, let ratio, let first, let second) = self else { return area }
        let (firstArea, secondArea) = Self.divide(area, axis: axis, ratio: ratio, gap: innerGap, firstSize: nil)
        return (step == 0 ? first : second).area(at: Array(path.dropFirst()), in: step == 0 ? firstArea : secondArea,
                                                 innerGap: innerGap)
    }

    func togglingAxis(at path: [Int]) -> LayoutNode {
        guard case .split(let axis, let ratio, let first, let second) = self else { return self }
        guard let step = path.first else {
            return .split(axis: axis == .horizontal ? .vertical : .horizontal, ratio: ratio, first: first, second: second)
        }
        let rest = Array(path.dropFirst())
        return step == 0
            ? .split(axis: axis, ratio: ratio, first: first.togglingAxis(at: rest), second: second)
            : .split(axis: axis, ratio: ratio, first: first, second: second.togglingAxis(at: rest))
    }

    func replacingNode(at path: [Int], by make: (LayoutNode) -> LayoutNode) -> LayoutNode {
        guard let step = path.first else { return make(self) }
        guard case .split(let axis, let ratio, let first, let second) = self else { return self }
        let rest = Array(path.dropFirst())
        return step == 0
            ? .split(axis: axis, ratio: ratio, first: first.replacingNode(at: rest, by: make), second: second)
            : .split(axis: axis, ratio: ratio, first: first, second: second.replacingNode(at: rest, by: make))
    }

    /// This split with a new ratio, its edge moved; `available` is the split's length less the gap. The splits inside
    /// both parts are set again so that their own edges stay where they are on the screen.
    func movingEdge(to newRatio: Double, available: CGFloat, gap: CGFloat) -> LayoutNode {
        guard case .split(let axis, let ratio, let first, let second) = self else { return self }
        let firstLength = available * ratio, movedFirstLength = available * newRatio
        return .split(axis: axis, ratio: newRatio,
                      first: first.keepingEdges(along: axis, length: firstLength, newLength: movedFirstLength, movedAtEnd: true, gap: gap),
                      second: second.keepingEdges(along: axis, length: available - firstLength, newLength: available - movedFirstLength,
                                                  movedAtEnd: false, gap: gap))
    }

    /// This part with its length along `axis` changed at one end (its end, or its start): the splits along the axis
    /// keep the windows away from that end at their size, so only the window at the moved end grows or shrinks. A
    /// split across the axis passes the change to both its parts, which both reach the moved end.
    func keepingEdges(along axis: SplitAxis, length: CGFloat, newLength: CGFloat, movedAtEnd: Bool, gap: CGFloat) -> LayoutNode {
        guard case .split(let splitAxis, let ratio, let first, let second) = self else { return self }
        guard splitAxis == axis else {
            return .split(axis: splitAxis, ratio: ratio,
                          first: first.keepingEdges(along: axis, length: length, newLength: newLength, movedAtEnd: movedAtEnd, gap: gap),
                          second: second.keepingEdges(along: axis, length: length, newLength: newLength, movedAtEnd: movedAtEnd, gap: gap))
        }
        let available = length - gap, newAvailable = newLength - gap
        guard available > 0, newAvailable > 0 else { return self }
        let firstLength = available * ratio
        // The part away from the moved end keeps its length, as far as the ratio's limits allow
        let newRatio = LayoutTree.clamp(movedAtEnd ? Double(firstLength / newAvailable) : 1 - Double((available - firstLength) / newAvailable))
        let newFirstLength = newAvailable * newRatio
        return .split(axis: axis, ratio: newRatio,
                      first: first.keepingEdges(along: axis, length: firstLength, newLength: newFirstLength, movedAtEnd: movedAtEnd, gap: gap),
                      second: second.keepingEdges(along: axis, length: available - firstLength, newLength: newAvailable - newFirstLength,
                                                  movedAtEnd: movedAtEnd, gap: gap))
    }

    // MARK: Geometry

    /// Smallest size the subtree needs: the sum along a split's axis (plus the gap), the largest across it.
    func minimumSize(minimums: [Int: CGSize], gap: CGFloat) -> CGSize {
        switch self {
        case .window(let id): return minimums[id] ?? .zero
        case .split(let axis, _, let first, let second):
            let a = first.minimumSize(minimums: minimums, gap: gap)
            let b = second.minimumSize(minimums: minimums, gap: gap)
            return axis == .horizontal
                ? CGSize(width: a.width + gap + b.width, height: max(a.height, b.height))
                : CGSize(width: max(a.width, b.width), height: a.height + gap + b.height)
        }
    }

    /// Places the subtree; returns the node whose minimums do not fit, nil if all fit.
    func place(in rect: CGRect, gap: CGFloat, minimums: [Int: CGSize], into frames: inout [Int: CGRect]) -> LayoutNode? {
        let needed = minimumSize(minimums: minimums, gap: gap)
        guard needed.width <= rect.width + 0.5, needed.height <= rect.height + 0.5 else { return self }
        switch self {
        case .window(let id):
            frames[id] = rect
            return nil
        case .split(let axis, let ratio, let first, let second):
            let available = max(0, (axis == .horizontal ? rect.width : rect.height) - gap)
            let firstMinimum = first.minimumSize(minimums: minimums, gap: gap)
            let secondMinimum = second.minimumSize(minimums: minimums, gap: gap)
            let lower = axis == .horizontal ? firstMinimum.width : firstMinimum.height
            let upper = available - (axis == .horizontal ? secondMinimum.width : secondMinimum.height)
            let firstSize = min(max((available * ratio).rounded(), lower), upper)
            let (firstArea, secondArea) = Self.divide(rect, axis: axis, ratio: ratio, gap: gap, firstSize: firstSize)
            return first.place(in: firstArea, gap: gap, minimums: minimums, into: &frames)
                ?? second.place(in: secondArea, gap: gap, minimums: minimums, into: &frames)
        }
    }

    /// Splits a rectangle; `firstSize` overrides the ratio (used when minimums clamp it).
    static func divide(_ rect: CGRect, axis: SplitAxis, ratio: Double, gap: CGFloat,
                       firstSize: CGFloat?) -> (CGRect, CGRect) {
        switch axis {
        case .horizontal:
            let available = max(0, rect.width - gap)
            let width = firstSize ?? (available * ratio).rounded()
            return (CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height),
                    CGRect(x: rect.minX + width + gap, y: rect.minY, width: available - width, height: rect.height))
        case .vertical:
            let available = max(0, rect.height - gap)
            let height = firstSize ?? (available * ratio).rounded()
            return (CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height),
                    CGRect(x: rect.minX, y: rect.minY + height + gap, width: rect.width, height: available - height))
        }
    }
}
