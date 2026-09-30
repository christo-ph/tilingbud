// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutSymbol.swift
//  TilingBud
//
//  The symbol of a space's layout mode in its pill (label part `layout`), in the Settings preview and in Settings'
//  layout choices, so a mode looks the same everywhere.
//

import AppKit

/// One symbol per layout mode, drawn as a filled path: `bsp` a frame split into four by a cross,
/// `main` a main area beside a split secondary area, `stacked` two sheets on top of each other, `scroll` a strip of
/// columns running past both edges. `off` has none.
nonisolated enum LayoutSymbol {

    /// Width and height of the symbol in points
    static let size: CGFloat = 11

    /// The symbol drawn into `rect`, in coordinates that grow upwards (Core Animation in AppKit). Nil for `off`.
    static func path(for mode: LayoutMode, in rect: CGRect) -> CGPath? {
        guard let symbol = symbol(for: mode) else { return nil }
        // Drawn in a 12 x 12 box with y growing downwards
        let scale = min(rect.width, rect.height) / 12
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: rect.minX, ty: rect.maxY)
        return symbol.copy(using: &transform)
    }

    /// The symbol of a full-screen space, two arrows pointing apart (as `arrow.up.left.and.arrow.down.right`), drawn
    /// like the layout symbols
    static func fullScreenPath(in rect: CGRect) -> CGPath {
        let arrows = CGMutablePath()
        arrows.move(to: CGPoint(x: 2, y: 10)); arrows.addLine(to: CGPoint(x: 10, y: 2))
        arrows.move(to: CGPoint(x: 6, y: 2)); arrows.addLine(to: CGPoint(x: 10, y: 2)); arrows.addLine(to: CGPoint(x: 10, y: 6))
        arrows.move(to: CGPoint(x: 2, y: 6)); arrows.addLine(to: CGPoint(x: 2, y: 10)); arrows.addLine(to: CGPoint(x: 6, y: 10))
        let symbol = arrows.copy(strokingWithWidth: 1.4, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let scale = min(rect.width, rect.height) / 12
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: rect.minX, ty: rect.maxY)
        return symbol.copy(using: &transform) ?? symbol
    }

    /// The symbol of a space that keeps a saved layout: three outlined places, a tall one beside two stacked, as the
    /// sketch of a saved layout reads
    static func savedLayoutPath(in rect: CGRect) -> CGPath {
        let places = CGMutablePath()
        places.addPath(CGPath(roundedRect: CGRect(x: 0.9, y: 0.9, width: 5.2, height: 10.2), cornerWidth: 1.6, cornerHeight: 1.6, transform: nil))
        places.addPath(CGPath(roundedRect: CGRect(x: 7.3, y: 0.9, width: 3.8, height: 4.5), cornerWidth: 1.4, cornerHeight: 1.4, transform: nil))
        places.addPath(CGPath(roundedRect: CGRect(x: 7.3, y: 6.6, width: 3.8, height: 4.5), cornerWidth: 1.4, cornerHeight: 1.4, transform: nil))
        let symbol = places.copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
        let scale = min(rect.width, rect.height) / 12
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: rect.minX, ty: rect.maxY)
        return symbol.copy(using: &transform) ?? symbol
    }

    /// The symbol as a template image for Settings (pickers and space tiles take images); `off`, which has no symbol in
    /// the pill, is the frame drawn dashed
    static func image(for mode: LayoutMode, size: CGFloat = 14) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(path(for: mode, in: rect) ?? offPath(in: rect))
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// A saved layout's places as a template image: one filled box per place, as `PlanSketch` lays them out, in a
    /// 16:10 screen
    @MainActor
    static func image(for plan: LayoutPlan, size: CGFloat = 14) -> NSImage {
        let screen = CGRect(x: 0, y: size * 0.15, width: size, height: size * 0.7)
        let cells = PlanSketch.cells(of: plan, in: screen).map(\.frame)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            for cell in cells {
                context.addPath(CGPath(roundedRect: cell.insetBy(dx: 0.6, dy: 0.6), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
            }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func offPath(in rect: CGRect) -> CGPath {
        let frame = CGPath(roundedRect: CGRect(x: 0.9, y: 0.9, width: 10.2, height: 10.2), cornerWidth: 2, cornerHeight: 2, transform: nil)
            .copy(dashingWithPhase: 0, lengths: [2.2, 1.6])
            .copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
        let scale = min(rect.width, rect.height) / 12
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: rect.minX, ty: rect.maxY)
        return frame.copy(using: &transform) ?? frame
    }

    private static func symbol(for mode: LayoutMode) -> CGPath? {
        let frame = CGPath(roundedRect: CGRect(x: 0.9, y: 0.9, width: 10.2, height: 10.2),
                           cornerWidth: 2, cornerHeight: 2, transform: nil)
            .copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
        switch mode {
        case .off:
            return nil
        case .bsp:
            // A cross: the frame split in both directions, unlike `main` with its one wide area
            let dividers = CGMutablePath()
            dividers.addRect(CGRect(x: 5.3, y: 1, width: 1.4, height: 10))
            dividers.addRect(CGRect(x: 1, y: 5.3, width: 10, height: 1.4))
            return frame.union(dividers)
        case .main:
            // The main area beside a secondary area split for the other windows
            let dividers = CGMutablePath()
            dividers.addRect(CGRect(x: 5.3, y: 1, width: 1.4, height: 10))
            dividers.addRect(CGRect(x: 6, y: 5.3, width: 5, height: 1.4))
            return frame.union(dividers)
        case .stacked:
            // Two outlined sheets, the back one hidden behind the front one, as outlined as the other modes
            let front = CGRect(x: 0.9, y: 3.6, width: 7.5, height: 7.5)
            let back = CGPath(roundedRect: CGRect(x: 3.6, y: 0.9, width: 7.5, height: 7.5), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
                .copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
            // A gap around the front sheet keeps the two sheets apart
            let gap = CGPath(roundedRect: front.insetBy(dx: -1.2, dy: -1.2), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil)
            let frontOutline = CGPath(roundedRect: front, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
                .copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
            return back.subtracting(gap).union(frontOutline)
        case .scroll:
            // A strip of three columns: the middle one whole, its neighbours cut off by the symbol's edges, so the row
            // goes on past the screen on both sides
            let columns = CGMutablePath()
            columns.addPath(CGPath(roundedRect: CGRect(x: 3.4, y: 0.9, width: 5.2, height: 10.2), cornerWidth: 1.6, cornerHeight: 1.6, transform: nil))
            // The neighbours a little shorter, so the whole middle column reads as the one in view
            for x in [-5.0, 11.0] {
                columns.addPath(CGPath(roundedRect: CGRect(x: x, y: 2.4, width: 6, height: 7.2), cornerWidth: 0.9, cornerHeight: 0.9, transform: nil))
            }
            return columns.copy(strokingWithWidth: 1.4, lineCap: .butt, lineJoin: .round, miterLimit: 1)
                .intersection(CGPath(rect: CGRect(x: 0, y: 0, width: 12, height: 12), transform: nil))
        }
    }
}
