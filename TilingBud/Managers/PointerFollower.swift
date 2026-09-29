// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PointerFollower.swift
//  TilingBud
//
//  Moves the pointer along when the focus moves to another display (`[tiling] mouse_follows_focus`), as yabai's
//  `mouse_follows_focus` does: to the middle of the focused window, or of the display when it has none. With one
//  display the pointer never had to change screens; with several, a switch to another display's space would
//  otherwise leave it behind. Within one display it stays where it is.
//

import Foundation
import CoreGraphics
import os

@MainActor
final class PointerFollower {

    var isEnabled = true

    private let pointerLocation: () -> CGPoint?
    private let movePointer: (CGPoint) -> Void
    private let displayBounds: (String) -> CGRect?
    private let isStandIn: @MainActor (String) -> Bool
    /// The display that had the focus in the previous snapshot
    private var focusedDisplay: String?
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "pointer")

    /// - Parameters:
    ///   - pointerLocation: The pointer in global coordinates (origin top left)
    ///   - displayBounds: Bounds of the display with this UUID in global coordinates
    ///   - isStandIn: Whether the display with this UUID is the stand-in shown while the only monitor wakes
    init(pointerLocation: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
         movePointer: @escaping (CGPoint) -> Void = PointerWarp.move,
         displayBounds: @escaping (String) -> CGRect? = { SystemSpaceSwitchDriver.bounds(ofDisplay: $0) },
         isStandIn: @escaping @MainActor (String) -> Bool = { @MainActor in ScreenGeometry.isStandIn(displayIdentifier: $0) }) {
        self.pointerLocation = pointerLocation
        self.movePointer = movePointer
        self.displayBounds = displayBounds
        self.isStandIn = isStandIn
    }

    func handle(_ snapshot: SpaceSnapshot) {
        // The monitor's spaces are on the stand-in for a few seconds while it wakes: no focus change of the user's
        guard let display = snapshot.focusedSpace?.displayIdentifier, !isStandIn(display) else { return }
        let previous = focusedDisplay
        focusedDisplay = display
        guard isEnabled, let previous, previous.caseInsensitiveCompare(display) != .orderedSame else { return }
        guard let bounds = displayBounds(display), let pointer = pointerLocation() else {
            Self.logger.error("focus moved to display \(display, privacy: .public), but its bounds or the pointer are unknown")
            return
        }
        guard !bounds.contains(pointer) else {
            Self.logger.info("focus moved to display \(display, privacy: .public): the pointer is there already")
            return
        }
        let target = Self.target(in: bounds, focusedWindow: snapshot.focusedWindow)
        Self.logger.info("focus moved to display \(display, privacy: .public): pointer to \(target.x, privacy: .public), \(target.y, privacy: .public)")
        movePointer(target)
    }

    /// The middle of the focused window if it is on the display, else the middle of the display
    static func target(in bounds: CGRect, focusedWindow: Window?) -> CGPoint {
        if let frame = focusedWindow?.frame {
            let center = CGPoint(x: frame.x + frame.w / 2, y: frame.y + frame.h / 2)
            if bounds.contains(center) { return center }
        }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// Moves the pointer without the pause macOS adds after a warp: `CGWarpMouseCursorPosition` holds local mouse events
/// back for about 250 ms by default, so the pointer seemed stuck right after it jumped (as yabai, Paneru and OmniWM do).
nonisolated enum PointerWarp {
    // macos-behavior: warp-suppresses-local-events
    static func move(to point: CGPoint) {
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
