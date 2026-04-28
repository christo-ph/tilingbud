// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BorderConfig.swift
//  TilingBud
//
//  Settings of the window borders and the pure helpers around them (colors, geometry, choosing
//  which windows get a border).
//

import Foundation
import AppKit

/// A color written as "#RRGGBB" or "#RRGGBBAA" in the configuration.
nonisolated struct HexColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    static func parse(_ text: String) -> HexColor? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy({ $0.isHexDigit }), let value = UInt64(hex, radix: 16) else { return nil }
        let hasAlpha = hex.count == 8
        let components = hasAlpha
            ? [(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF]
            : [(value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF, 255]
        return HexColor(
            red: Double(components[0]) / 255, green: Double(components[1]) / 255,
            blue: Double(components[2]) / 255, alpha: Double(components[3]) / 255)
    }

    /// "#RRGGBB", or "#RRGGBBAA" if not fully opaque.
    var text: String {
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        let base = String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        return alpha < 0.999 ? base + String(format: "%02X", byte(alpha)) : base
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

/// How a border is colored: one color, or a gradient from the top left to the bottom right corner.
/// Written as "#RRGGBB" or as a list of two colors in the configuration.
enum BorderPaint: Equatable {
    case solid(HexColor)
    case gradient(topLeft: HexColor, bottomRight: HexColor)

    static func parse(_ value: TOMLValue) -> BorderPaint? {
        if let text = value.stringValue { return HexColor.parse(text).map(BorderPaint.solid) }
        guard let texts = value.stringArray, texts.count == 2,
              let first = HexColor.parse(texts[0]), let second = HexColor.parse(texts[1]) else { return nil }
        return .gradient(topLeft: first, bottomRight: second)
    }

    var tomlValue: TOMLValue {
        switch self {
        case .solid(let color): return .string(color.text)
        case .gradient(let topLeft, let bottomRight): return .array([.string(topLeft.text), .string(bottomRight.text)])
        }
    }

    /// Colors from the top left to the bottom right corner (the same color twice for a solid border)
    var colors: (topLeft: HexColor, bottomRight: HexColor) {
        switch self {
        case .solid(let color): return (color, color)
        case .gradient(let topLeft, let bottomRight): return (topLeft, bottomRight)
        }
    }
}

/// Whether a border lies behind its window (only the part outside the window shows, nothing ever
/// covers the window's content or its popovers) or in front of it.
enum BorderOrder: String, Equatable {
    case below
    case above
}

struct BorderConfig: Equatable {
    var enabled = true
    /// Width of the line outside the window, in points
    var width = 4.0
    /// Corner radius in points for every window; nil takes each window's own radius from the window server
    var radius: Double?
    /// Orange to red from the top left
    var focusedColor = BorderPaint.gradient(topLeft: HexColor(red: 0xF5 / 255, green: 0xAF / 255, blue: 0x19 / 255),
                                            bottomRight: HexColor(red: 0xF1 / 255, green: 0x27 / 255, blue: 0x11 / 255))
    /// Color for windows without focus; nil draws no border for them
    var unfocusedColor: BorderPaint?
    var order = BorderOrder.below
    /// Also ask for the windows' frames on a timer, not only on the window server's move events: for a macOS
    /// version whose events miss moves. Without move events at all the timer runs anyway.
    var followWithoutEvents = false
    /// Times per second the timer asks while a window moves; idle windows are asked 5 times per second
    static let followRate = 60

    static let widthRange = 1.0...20.0
    static let radiusRange = 0.0...40.0
    static let keys: Set<String> = ["enabled", "width", "radius", "focused_color", "unfocused_color", "order", "follow_without_events"]

    /// Reads the `[borders]` table; problems are reported with their line.
    static func parse(_ table: TOMLTable?) -> (config: BorderConfig, issues: [ConfigIssue]) {
        var config = BorderConfig()
        var issues: [ConfigIssue] = []
        guard let table else { return (config, issues) }

        for entry in table.entries {
            switch entry.key {
            case "enabled":
                if let value = entry.value.boolValue { config.enabled = value } else { issues.append(ConfigIssue(line: entry.line, message: "enabled must be true or false")) }
            case "width":
                if let value = entry.value.doubleValue, widthRange.contains(value) { config.width = value } else { issues.append(ConfigIssue(line: entry.line, message: "width must be a number from 1 to 20")) }
            case "radius":
                if let value = entry.value.doubleValue, radiusRange.contains(value) { config.radius = value } else { issues.append(ConfigIssue(line: entry.line, message: "radius must be a number from 0 to 40")) }
            case "focused_color":
                if let paint = BorderPaint.parse(entry.value) { config.focusedColor = paint } else { issues.append(ConfigIssue(line: entry.line, message: "focused_color must look like \"#4C9AFF\" or [\"#FF7E5F\", \"#96C93D\"] for a gradient")) }
            case "unfocused_color":
                if let paint = BorderPaint.parse(entry.value) { config.unfocusedColor = paint } else { issues.append(ConfigIssue(line: entry.line, message: "unfocused_color must look like \"#808080\" or a list of two colors")) }
            case "order":
                if let text = entry.value.stringValue, let order = BorderOrder(rawValue: text) { config.order = order } else { issues.append(ConfigIssue(line: entry.line, message: "order must be \"below\" or \"above\"")) }
            case "follow_without_events":
                if let value = entry.value.boolValue { config.followWithoutEvents = value } else { issues.append(ConfigIssue(line: entry.line, message: "follow_without_events must be true or false")) }
            default:
                issues.append(ConfigIssue(line: entry.line, message: "unknown key \(entry.key) in [borders]"))
            }
        }
        return (config, issues)
    }
}

enum BorderGeometry {

    /// Frame of the overlay window for a window frame, in AppKit screen coordinates (origin at the
    /// bottom left of the primary display). The overlay reaches `width` points beyond the window on
    /// every side, so the line sits outside the window's own edge.
    static func overlayFrame(forWindow frame: CGRect, width: CGFloat, primaryDisplayHeight: CGFloat) -> CGRect {
        let appKit = CGRect(x: frame.minX, y: primaryDisplayHeight - frame.maxY, width: frame.width, height: frame.height)
        return appKit.insetBy(dx: -width, dy: -width)
    }

    /// Rectangle the line is drawn along inside the overlay: the line's center lies half a line
    /// width outside the window edge.
    static func strokeRect(overlaySize: CGSize, width: CGFloat) -> CGRect {
        CGRect(origin: .zero, size: overlaySize).insetBy(dx: width / 2, dy: width / 2)
    }

    /// Corner radius of the stroke: the window's radius grown by half the line width.
    static func strokeRadius(windowRadius: CGFloat, width: CGFloat) -> CGFloat {
        windowRadius + width / 2
    }

    /// A second line one width inside the stroke along one side, between the corners, so that side looks twice as
    /// thick. In the overlay's layer coordinates: origin at the bottom left, so north is the top (`maxY`).
    static func markLine(for side: LayoutDirection, stroke: CGRect, width: CGFloat, radius: CGFloat) -> [CGPoint] {
        let inner = stroke.insetBy(dx: width, dy: width)
        switch side {
        case .west: return [CGPoint(x: inner.minX, y: stroke.minY + radius), CGPoint(x: inner.minX, y: stroke.maxY - radius)]
        case .east: return [CGPoint(x: inner.maxX, y: stroke.minY + radius), CGPoint(x: inner.maxX, y: stroke.maxY - radius)]
        case .north: return [CGPoint(x: stroke.minX + radius, y: inner.maxY), CGPoint(x: stroke.maxX - radius, y: inner.maxY)]
        case .south: return [CGPoint(x: stroke.minX + radius, y: inner.minY), CGPoint(x: stroke.maxX - radius, y: inner.minY)]
        }
    }
}

/// The space a border belongs to. The window server slides a border with its space during a
/// switch, so it stays on its window; a border on every space would stand still instead.
enum BorderSpace: Equatable {
    case one(Int)
    /// The window is on all spaces
    case all
}

/// What a window gets.
struct BorderTarget: Equatable {
    let windowID: Int
    /// App of the window (for reading its kind through Accessibility)
    let pid: Int
    let space: BorderSpace
    let focused: Bool
    let frame: CGRect
}

enum BorderTargets {

    /// Windows that get a border: the frontmost document window of the focused app, and the other
    /// windows of the shown spaces if an unfocused color is set. Minimized, tiny and hidden windows and those a rule
    /// gives no border (`border = false`) are left out. Sheets, popovers and panels are not in the snapshot: while one is
    /// in front, the snapshot marks the app's window behind it as focused, and the border stays there.
    static func select(windows: [Window], visibleSpaceIDs: Set<Int>, config: BorderConfig,
                       isWithoutBorder: (Window) -> Bool = { _ in false }) -> [BorderTarget] {
        select(windows: windows, visibleSpaceIDs: visibleSpaceIDs, config: { _ in config }, isWithoutBorder: isWithoutBorder)
    }

    /// The same with the values of each window's display (display profiles)
    static func select(windows: [Window], visibleSpaceIDs: Set<Int>, config configOf: (Window) -> BorderConfig,
                       isWithoutBorder: (Window) -> Bool = { _ in false }) -> [BorderTarget] {
        let focusIndex = windows.firstIndex(where: \.hasFocus)
        var focusGiven = false
        // Front to back: from the focused window on, the first document window of its app is the one it works in
        return windows.enumerated().compactMap { index, window -> BorderTarget? in
            let config = configOf(window)
            guard config.enabled, window.isSticky || visibleSpaceIDs.contains(window.space), window.isVisible,
                  window.frame.w >= 50, window.frame.h >= 50, !isWithoutBorder(window) else { return nil }
            let focused = !focusGiven && focusIndex.map { index >= $0 && window.pid == windows[$0].pid } == true
            if !focused && config.unfocusedColor == nil { return nil }
            if focused { focusGiven = true }
            return BorderTarget(
                windowID: window.id, pid: window.pid, space: window.isSticky ? .all : .one(window.space), focused: focused,
                frame: CGRect(x: window.frame.x, y: window.frame.y, width: window.frame.w, height: window.frame.h))
        }
    }
}
