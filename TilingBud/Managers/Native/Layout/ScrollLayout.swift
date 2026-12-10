// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ScrollLayout.swift
//  TilingBud
//
//  The `scroll` layout: the windows of a space stand in columns side by side in one row
//  that may be wider than the screen. Each column has a width as a share of the usable area and holds one or more
//  windows on top of each other. The row is scrolled by an offset; columns out of view are parked at the screen edge
//  with a narrow strip in view, never on a neighbouring display.
//

import CoreGraphics

/// How focusing a column out of view scrolls the row (`[tiling] scroll_reveal`)
nonisolated enum ScrollReveal: String, CaseIterable, Equatable {
    /// By as little as brings the column fully into view
    case nearest
    /// The column in the middle of the screen
    case center
}

nonisolated struct ScrollLayout: Equatable {

    struct Column: Equatable {
        /// Windows from top to bottom
        var windows: [Int]
        /// Share of the usable area's width, 0.1 to 1.0
        var width: Double
        /// Each window's share of the column's height, top to bottom; empty (or not one per window) is equal heights
        var heights: [Double] = []
        /// The windows are tabs: all on the column's whole frame, the focused one in front
        var tabbed = false

        /// The shares in use: the set ones, or equal ones
        var shares: [Double] {
            heights.count == windows.count ? heights : Array(repeating: 1 / Double(max(windows.count, 1)), count: windows.count)
        }
    }

    /// Smallest share of a column's height a window keeps
    static let minimumHeight = 0.1

    static let widthRange = 0.1...1.0

    /// What stays in view of a parked column: at the left and right edge 1 pt, the least macOS leaves where it is
    /// (with none in view it pulls the window back to 40 pt), and at the bottom edge 32 pt, which macOS always keeps.
    /// A parked column is placed exactly there, so macOS does not move it and the layout does not see it as a window
    /// that resized itself.
    // macos-behavior: offscreen-clamp
    static let parkedStrip = CGSize(width: 1, height: 32)

    private(set) var columns: [Column] = []
    /// Points the row is scrolled: its left edge lies this far left of the usable area's left edge
    private(set) var offset: CGFloat = 0

    init(columns: [Column] = [], offset: CGFloat = 0) {
        self.columns = columns
        self.offset = offset
    }

    /// One column per window, in the order given
    init(windows: [Int], width: Double) {
        self.init(columns: windows.map { Column(windows: [$0], width: Self.clamped(width)) })
    }

    var windowIDs: [Int] { columns.flatMap(\.windows) }

    var isEmpty: Bool { columns.isEmpty }

    /// Index of the column that holds a window
    func column(of id: Int) -> Int? { columns.firstIndex { $0.windows.contains(id) } }

    // MARK: - Changes

    /// A new column with the window right of column `after` (at the end when nil); returns its index
    @discardableResult
    mutating func insert(_ id: Int, after: Int?, width: Double) -> Int {
        let index = after.map { min($0 + 1, columns.count) } ?? columns.count
        columns.insert(Column(windows: [id], width: Self.clamped(width)), at: index)
        return index
    }

    /// Takes a window out of its column; an empty column is removed
    mutating func remove(_ id: Int) {
        guard let index = column(of: id) else { return }
        columns[index].windows.removeAll { $0 == id }
        columns[index].heights = []
        if columns[index].windows.count < 2 { columns[index].tabbed = false }
        if columns[index].windows.isEmpty { columns.remove(at: index) }
    }

    /// Puts `new` where `old` is (a tab that takes the place of another)
    mutating func replace(_ old: Int, with new: Int) {
        guard let index = column(of: old), let row = columns[index].windows.firstIndex(of: old) else { return }
        columns[index].windows[row] = new
    }

    mutating func setWidth(_ width: Double, ofColumn index: Int) {
        guard columns.indices.contains(index) else { return }
        columns[index].width = Self.clamped(width)
    }

    /// Exchanges the columns of two windows
    mutating func swapColumns(of a: Int, _ b: Int) {
        guard let first = column(of: a), let second = column(of: b), first != second else { return }
        columns.swapAt(first, second)
    }

    /// Puts a window dragged onto another where its drop zone says (as in `bsp`): the
    /// middle exchanges the two windows, left or right makes it a column of its own beside the target's column, above or
    /// below puts it into the target's column there
    mutating func drop(_ id: Int, onto target: Int, zone: DropZone) {
        guard let from = column(of: id), column(of: target) != nil, id != target else { return }
        if zone == .swap {
            guard let to = column(of: target), let i = columns[from].windows.firstIndex(of: id),
                  let j = columns[to].windows.firstIndex(of: target) else { return }
            columns[from].windows[i] = target
            columns[to].windows[j] = id
            return
        }
        guard case .side(let side) = zone else { return }
        let width = columns[from].width
        remove(id)
        guard let to = column(of: target), let row = columns[to].windows.firstIndex(of: target) else { return }
        switch side {
        case .west: columns.insert(Column(windows: [id], width: width), at: to)
        case .east: columns.insert(Column(windows: [id], width: width), at: to + 1)
        case .north, .south:
            columns[to].windows.insert(id, at: side == .north ? row : row + 1)
            columns[to].heights = []
        }
    }

    /// Puts a window at the bottom of another column (niri's "consume"); its own column goes when it is empty
    mutating func move(_ id: Int, intoColumnOf target: Int) {
        guard let from = column(of: id), let to = column(of: target), from != to else { return }
        columns[from].windows.removeAll { $0 == id }
        columns[from].heights = []
        if columns[from].windows.count < 2 { columns[from].tabbed = false }
        columns[to].windows.append(id)
        columns[to].heights = []
        if columns[from].windows.isEmpty { columns.remove(at: from) }
    }

    /// Puts a window into another column as a tab: the column's windows share its whole frame from then on
    mutating func tab(_ id: Int, intoColumnOf target: Int) {
        guard let to = column(of: target), column(of: id) != to else { return }
        columns[to].tabbed = true
        move(id, intoColumnOf: target)
    }

    /// The windows of a tabbed column, for going through them; nil when the window's column is not tabbed
    func tabs(of id: Int) -> [Int]? {
        column(of: id).flatMap { columns[$0].tabbed ? columns[$0].windows : nil }
    }

    /// Takes a window out of its column into a column of its own right of it, as wide as the one it left (niri's
    /// "expel"). False when it has its column alone.
    mutating func expel(_ id: Int) -> Bool {
        guard let index = column(of: id), columns[index].windows.count > 1 else { return false }
        columns[index].windows.removeAll { $0 == id }
        columns[index].heights = []
        if columns[index].windows.count < 2 { columns[index].tabbed = false }
        columns.insert(Column(windows: [id], width: columns[index].width), at: index + 1)
        return true
    }

    /// The window a direction leads to: the column beside (at the same position in it, or its last window) for east
    /// and west, the window above or below in the same column for north and south
    func neighbor(of id: Int, toward direction: LayoutDirection) -> Int? {
        guard let index = column(of: id), let row = columns[index].windows.firstIndex(of: id) else { return nil }
        switch direction {
        case .east, .west:
            let other = index + (direction == .east ? 1 : -1)
            guard columns.indices.contains(other) else { return nil }
            let windows = columns[other].windows
            return windows[min(row, windows.count - 1)]
        case .north, .south:
            let other = row + (direction == .south ? 1 : -1)
            return columns[index].windows.indices.contains(other) ? columns[index].windows[other] : nil
        }
    }

    /// Moves a window's edge by `delta` points outwards (negative inwards): east and west change its column's width, a
    /// west edge keeping the column's right edge where it is; north and south move height between it and the window
    /// above or below. False when there is nothing to change (no window above the top one).
    mutating func resize(_ id: Int, edge: LayoutDirection, by delta: CGFloat, in content: CGRect, gap: CGFloat) -> Bool {
        guard let index = column(of: id), let row = columns[index].windows.firstIndex(of: id) else { return false }
        switch edge {
        case .east, .west:
            let width = Self.columnWidth(columns[index].width, in: content, gap: gap)
            let before = columns[index].width
            columns[index].width = Self.clamped(Double((width + delta + gap) / (content.width + gap)))
            if edge == .west {
                let grown = Self.columnWidth(columns[index].width, in: content, gap: gap) - width
                scroll(to: offset + grown, in: content, gap: gap)
            }
            return columns[index].width != before
        case .north, .south:
            let other = row + (edge == .south ? 1 : -1)
            guard !columns[index].tabbed, columns[index].windows.indices.contains(other) else { return false }
            let count = CGFloat(columns[index].windows.count)
            let available = content.height - gap * (count - 1)
            guard available > 0 else { return false }
            var shares = columns[index].shares
            let moved = min(max(Double(delta / available), Self.minimumHeight - shares[row]), shares[other] - Self.minimumHeight)
            shares[row] += moved
            shares[other] -= moved
            columns[index].heights = shares
            return moved != 0
        }
    }

    /// A window the user dragged within its space keeps the place it was let go at, as `LayoutTree.shift` does in `bsp`:
    /// moved sideways, the column in front of it gets narrower and the one behind it wider (the last column only pushes
    /// the one in front, the first one grows into the one behind); moved up or down in a column, the window above and
    /// below make room the same way. Every share stays within its limits, so a move can come out shorter.
    ///
    /// - Returns: False if nothing changed
    @discardableResult
    mutating func shift(_ id: Int, by offset: CGVector, in content: CGRect, gap: CGFloat) -> Bool {
        guard let index = column(of: id), let row = columns[index].windows.firstIndex(of: id) else { return false }
        var changed = false
        let before = index - 1, after = index + 1
        if offset.dx != 0, content.width + gap > 0 {
            var delta = Double(offset.dx / (content.width + gap))
            let hasBefore = columns.indices.contains(before), hasAfter = columns.indices.contains(after)
            // The column that gives room on each side: the one before grows by delta, the one after shrinks by it;
            // without a column before, the moved one grows into the one after
            let grows = hasBefore ? before : index
            if hasBefore || hasAfter {
                delta = Self.fitted(delta, growing: columns[grows].width, shrinking: hasAfter ? columns[after].width : nil,
                                    within: Self.widthRange)
                columns[grows].width += delta
                if hasAfter { columns[after].width -= delta }
                changed = delta != 0
            }
        }
        let count = columns[index].windows.count
        let available = content.height - gap * CGFloat(count - 1)
        if offset.dy != 0, !columns[index].tabbed, count > 1, available > 0 {
            var shares = columns[index].shares
            let above = row - 1, below = row + 1
            let hasAbove = shares.indices.contains(above), hasBelow = shares.indices.contains(below)
            let grows = hasAbove ? above : row
            let shrinks = hasBelow ? below : row
            let delta = Self.fitted(Double(offset.dy / available), growing: shares[grows], shrinking: shares[shrinks],
                                    within: Self.minimumHeight...1)
            shares[grows] += delta
            shares[shrinks] -= delta
            columns[index].heights = shares
            changed = changed || delta != 0
        }
        return changed
    }

    /// `delta` cut so that `growing + delta` and `shrinking - delta` stay within `range`
    private static func fitted(_ delta: Double, growing: Double, shrinking: Double?, within range: ClosedRange<Double>) -> Double {
        var low = range.lowerBound - growing, high = range.upperBound - growing
        if let shrinking {
            low = max(low, shrinking - range.upperBound)
            high = min(high, shrinking - range.lowerBound)
        }
        return min(max(delta, low), high)
    }

    /// Sets a window's share of its column's height (`share` maps the current one to the new one); the other windows
    /// of the column share the rest in their proportions. Nil when the window has its column alone.
    mutating func setHeight(of id: Int, _ share: (Double) -> Double) -> Double? {
        guard let index = column(of: id), let row = columns[index].windows.firstIndex(of: id),
              columns[index].windows.count > 1, !columns[index].tabbed else { return nil }
        var shares = columns[index].shares
        let others = shares.count - 1
        let new = min(max(share(shares[row]), Self.minimumHeight), 1 - Self.minimumHeight * Double(others))
        let rest = 1 - shares[row]
        for other in shares.indices where other != row {
            shares[other] = rest > 0 ? shares[other] / rest * (1 - new) : (1 - new) / Double(others)
        }
        shares[row] = new
        columns[index].heights = shares
        return new
    }

    /// Every column as wide as the column of `id`, every window of a column as high as the others
    mutating func balance(like id: Int) {
        guard let index = column(of: id) else { return }
        let width = columns[index].width
        for column in columns.indices {
            columns[column].width = width
            columns[column].heights = []
        }
    }

    static func clamped(_ width: Double) -> Double { min(max(width, widthRange.lowerBound), widthRange.upperBound) }

    // MARK: - Geometry

    /// Width of a column in points: shares that add up to 1 fill the area together with the gaps between them
    static func columnWidth(_ share: Double, in content: CGRect, gap: CGFloat) -> CGFloat {
        max(0, CGFloat(share) * (content.width + gap) - gap)
    }

    /// Start and width of each column in the row, measured from the row's left edge
    func spans(in content: CGRect, gap: CGFloat) -> [(start: CGFloat, width: CGFloat)] {
        var start: CGFloat = 0
        return columns.map { column in
            let width = Self.columnWidth(column.width, in: content, gap: gap)
            defer { start += width + gap }
            return (start, width)
        }
    }

    func rowWidth(in content: CGRect, gap: CGFloat) -> CGFloat {
        guard let last = spans(in: content, gap: gap).last else { return 0 }
        return last.start + last.width
    }

    /// Scrolls the row so column `index` is in view, by as little as needed or to the middle
    mutating func reveal(_ index: Int, in content: CGRect, gap: CGFloat, mode: ScrollReveal) {
        let spans = spans(in: content, gap: gap)
        guard spans.indices.contains(index) else { return }
        let span = spans[index]
        switch mode {
        case .nearest:
            if span.start < offset {
                offset = span.start
            } else if span.start + span.width > offset + content.width {
                offset = span.start + span.width - content.width
            }
        case .center:
            offset = span.start + span.width / 2 - content.width / 2
        }
        offset = clampedOffset(offset, in: content, gap: gap)
    }

    /// Sets the offset, kept between the row's left end and its right end at the right edge of the area
    mutating func scroll(to offset: CGFloat, in content: CGRect, gap: CGFloat) {
        self.offset = clampedOffset(offset, in: content, gap: gap)
    }

    /// The offsets a scrolled row snaps to: a column's left edge at the area's left edge, or its right edge at the
    /// area's right edge, so no column at the edge is cut off; the row's ends included
    func snapOffsets(in content: CGRect, gap: CGFloat) -> [CGFloat] {
        let edges = spans(in: content, gap: gap).flatMap { [$0.start, $0.start + $0.width - content.width] }
        return Array(Set(edges.map { clampedOffset($0, in: content, gap: gap) })).sorted()
    }

    private func clampedOffset(_ offset: CGFloat, in content: CGRect, gap: CGFloat) -> CGFloat {
        min(max(offset, 0), max(0, rowWidth(in: content, gap: gap) - content.width))
    }

    /// Frames of every window.
    ///
    /// - Parameters:
    ///   - content: The usable area without the outer gaps
    ///   - gap: Points between columns and between the windows of a column
    ///   - screen: The display's frame; columns out of view are parked at its edges
    ///   - neighbours: Edges of the display another display borders; no window is placed past them
    func frames(in content: CGRect, gap: CGFloat, screen: CGRect, neighbours: Set<ScreenEdge>) -> [Int: CGRect] {
        var frames: [Int: CGRect] = [:]
        for (column, span) in zip(columns, spans(in: content, gap: gap)) {
            let x = Self.placedX(content.minX - offset + span.start, width: span.width, screen: screen, neighbours: neighbours)
            let count = CGFloat(column.windows.count)
            let available = max(0, content.height - gap * (count - 1))
            var y = content.minY
            for (id, share) in zip(column.windows, column.shares) {
                let height = column.tabbed ? content.height : (available * CGFloat(share)).rounded()
                switch x {
                case .side(let x):
                    frames[id] = CGRect(x: x, y: y, width: span.width, height: height)
                case .bottom(let x):
                    frames[id] = CGRect(x: x, y: screen.maxY - Self.parkedStrip.height, width: span.width, height: height)
                }
                if !column.tabbed { y += height + gap }
            }
        }
        return frames
    }

    private enum Placement {
        /// At this x, at the column's own height
        case side(CGFloat)
        /// At this x, at the bottom edge of the screen
        case bottom(CGFloat)
    }

    /// Where a column whose left edge would be at `x` is placed: where it is while it does not reach past the screen
    /// edge or keeps more than the strip in view; otherwise parked with only the strip in view, at a side without a
    /// neighbouring display, or at the bottom when both sides have one
    private static func placedX(_ x: CGFloat, width: CGFloat, screen: CGRect, neighbours: Set<ScreenEdge>) -> Placement {
        let strip = parkedStrip.width
        let parkedLeft = screen.minX + strip - width
        let parkedRight = screen.maxX - strip
        let reachesLeft = x < screen.minX
        let reachesRight = x + width > screen.maxX
        guard reachesLeft || reachesRight else { return .side(x) }
        let side: ScreenEdge = reachesLeft ? .left : .right
        if !neighbours.contains(side) {
            return side == .left ? .side(max(x, parkedLeft)) : .side(min(x, parkedRight))
        }
        let other: ScreenEdge = side == .left ? .right : .left
        if !neighbours.contains(other) {
            return .side(other == .left ? parkedLeft : parkedRight)
        }
        return .bottom(min(max(x, screen.minX), screen.maxX - width))
    }
}
