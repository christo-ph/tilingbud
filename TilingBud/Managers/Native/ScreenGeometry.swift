// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ScreenGeometry.swift
//  TilingBud
//
//  Coordinate handling for window placement. AppKit measures from the bottom-left corner of
//  the primary display, Accessibility and the window server from its top-left corner; frames
//  of windows must be given in the latter.
//

import Foundation
import AppKit
import CoreGraphics

enum ScreenGeometry {

    /// Converts an AppKit rectangle (origin bottom-left of the primary display, y up) to the
    /// coordinates used for window frames (origin top-left of the primary display, y down).
    nonisolated static func windowRect(fromAppKit rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Area of a display that windows may use (below the menu bar, beside the Dock), in
    /// window-frame coordinates.
    ///
    /// - Parameter identifier: Display UUID string as listed by the window server
    /// - Returns: nil if no connected display has this identifier, or if it is the stand-in macOS shows while a monitor
    ///   wakes: nothing can be placed there
    @MainActor
    static func usableArea(forDisplayIdentifier identifier: String) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        let screen = NSScreen.screens.first { displayIdentifier(of: $0)?.caseInsensitiveCompare(identifier) == .orderedSame }
        guard let screen, !isStandIn(screen) else { return nil }
        return windowRect(fromAppKit: screen.visibleFrame, primaryDisplayHeight: primary.frame.height)
    }

    /// A display's frame and the Dock's bounds on it, in window-frame coordinates; nil when no display has this
    /// identifier. The Dock is nil while it is hidden or not listed.
    @MainActor
    static func screenAndDock(forDisplayIdentifier identifier: String) -> (screen: CGRect, dock: CGRect?)? {
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: { displayIdentifier(of: $0)?.caseInsensitiveCompare(identifier) == .orderedSame }),
              !isStandIn(screen) else { return nil }
        let frame = windowRect(fromAppKit: screen.frame, primaryDisplayHeight: primary.frame.height)
        return (frame, DockState.frame(onDisplay: frame))
    }

    /// A display's frame and the edges another display borders, in window-frame coordinates; the `scroll` layout parks
    /// windows out of view only at edges without a neighbour
    @MainActor
    static func edges(forDisplayIdentifier identifier: String) -> DisplayEdges? {
        guard let primary = NSScreen.screens.first else { return nil }
        let screens = NSScreen.screens.filter { !isStandIn($0) }
        let frames = screens.map {
            (identifier: displayIdentifier(of: $0), frame: windowRect(fromAppKit: $0.frame, primaryDisplayHeight: primary.frame.height),
             visible: windowRect(fromAppKit: $0.visibleFrame, primaryDisplayHeight: primary.frame.height))
        }
        guard let display = frames.first(where: { $0.identifier?.caseInsensitiveCompare(identifier) == .orderedSame }) else { return nil }
        let others = frames.map(\.frame).filter { $0 != display.frame }
        // macOS keeps a window parked at the sides only while it is at least 1 px inside the usable area (a Dock at
        // the side narrows it), and at the bottom measures from the display's edge
        let parking = CGRect(x: display.visible.minX, y: display.frame.minY, width: display.visible.width, height: display.frame.height)
        return DisplayEdges(screen: parking, neighbours: neighbours(of: display.frame, among: others))
    }

    /// The edges of `screen` that one of `others` touches along a stretch of it
    nonisolated static func neighbours(of screen: CGRect, among others: [CGRect]) -> Set<ScreenEdge> {
        var edges: Set<ScreenEdge> = []
        for other in others {
            let overlapsVertically = other.minY < screen.maxY && other.maxY > screen.minY
            let overlapsHorizontally = other.minX < screen.maxX && other.maxX > screen.minX
            if overlapsVertically && abs(other.maxX - screen.minX) < 1 { edges.insert(.left) }
            if overlapsVertically && abs(other.minX - screen.maxX) < 1 { edges.insert(.right) }
            if overlapsHorizontally && abs(other.maxY - screen.minY) < 1 { edges.insert(.top) }
            if overlapsHorizontally && abs(other.minY - screen.maxY) < 1 { edges.insert(.bottom) }
        }
        return edges
    }

    /// Vendor number of the display macOS shows for a few seconds while the only monitor wakes ("unkn")
    nonisolated static let standInVendor: UInt32 = 0x756E_6B6E

    /// When each display that looks like the stand-in was first seen
    @MainActor private static var standIns = StandInWatch()

    /// Whether a display is the stand-in macOS shows while the only monitor wakes: 1920 × 1080 without a name, its
    /// vendor "unkn"; the monitor's spaces move there and back a few seconds later, and windows cannot be placed on it.
    /// The same display shown for longer is the Mac's only display (Screen Sharing with the monitor off).
    // macos-behavior: stand-in-display-while-monitor-wakes
    @MainActor
    static func isStandIn(_ screen: NSScreen) -> Bool {
        guard let number = number(of: screen) else { return false }
        return standIns.isWaking(number, looksLikeOne: CGDisplayVendorNumber(number) == standInVendor,
                                 connected: Set(NSScreen.screens.compactMap(Self.number(of:))))
    }

    @MainActor
    private static func number(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Whether the display with this UUID string is the stand-in shown while the only monitor wakes
    @MainActor
    static func isStandIn(displayIdentifier identifier: String) -> Bool {
        NSScreen.screens.first { displayIdentifier(of: $0)?.caseInsensitiveCompare(identifier) == .orderedSame }.map(isStandIn) ?? false
    }

    /// UUID string of the display a screen shows on.
    @MainActor
    static func displayIdentifier(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// A display's frame and the edges another display borders (window-frame coordinates)
nonisolated struct DisplayEdges: Equatable {
    /// What windows are parked against: the sides of the usable area, the display's top and bottom
    var screen: CGRect
    var neighbours: Set<ScreenEdge>
}

/// Tells the stand-in macOS shows for a few seconds while the only monitor wakes from the same kind of display shown
/// for longer, which is the Mac's only display (Screen Sharing shows one while the monitor is off)
// macos-behavior: stand-in-display-while-monitor-wakes
nonisolated struct StandInWatch {
    /// How long the stand-in stays while the monitor wakes (about four seconds), with room to spare
    static let wake: Duration = .seconds(10)
    /// When each connected display that looks like the stand-in was first seen, by display number
    private var firstSeen: [UInt32: ContinuousClock.Instant] = [:]

    /// Whether a display counts as the stand-in shown while the monitor wakes
    /// - Parameters:
    ///   - display: Its display number
    ///   - looksLikeOne: Whether it looks like the stand-in
    ///   - connected: The numbers of all connected displays; one that went away starts over when it comes back
    mutating func isWaking(_ display: UInt32, looksLikeOne: Bool, connected: Set<UInt32>,
                           now: ContinuousClock.Instant = .now) -> Bool {
        firstSeen = firstSeen.filter { connected.contains($0.key) }
        guard looksLikeOne else { return false }
        let seen = firstSeen[display] ?? now
        firstSeen[display] = seen
        return now - seen < Self.wake
    }
}
