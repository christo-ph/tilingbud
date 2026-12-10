// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RowSwipe.swift
//  TilingBud
//
//  Scrolls the row of the `scroll` space under the pointer: a horizontal swipe with
//  `[tiling] scroll_swipe_fingers` fingers, or the scroll wheel with `scroll_modifier` held. With workspaces, a
//  horizontal swipe with the fingers macOS switches spaces with switches the workspace; that swipe still reaches macOS,
//  which has only the one space to show. One event tap for gesture
//  and scroll wheel events, only while one of them is switched on; it swallows only the events it scrolls with, so a
//  swipe with another finger count reaches macOS (the space switch) untouched. Public API, Accessibility only. Nothing
//  scrolls while Mission Control is open (the layout is paused then).
//

import AppKit
import os

final class RowSwipe {

    struct Options: Equatable {
        /// 3 or 4; 0 is off
        var fingers = 0
        var modifier: DragModifier?
        /// Finger counts whose horizontal swipe switches workspaces: those macOS switches spaces with, while workspaces
        /// are used; empty otherwise
        var workspaceFingers: Set<Int> = []

        var isOn: Bool { fingers > 0 || modifier != nil || !workspaceFingers.isEmpty }
    }

    /// Switches to the next (1) or the previous (-1) workspace
    var switchWorkspace: (Int) -> Void = { _ in }
    /// Where the fingers of a workspace swipe started; whether it has switched already (once per swipe)
    private var workspaceSwipe: (start: CGPoint, switched: Bool)?
    /// Movement of the fingers' middle, as a share of the trackpad's width, that switches the workspace
    static let workspaceDistance: CGFloat = 0.1

    /// The workspace a horizontal swipe from `start` to `now` goes to: the next when the fingers moved left (as macOS
    /// shows the space on the right), the previous when they moved right; nil while it is short or mostly vertical
    static func workspaceStep(from start: CGPoint, to now: CGPoint) -> Int? {
        let dx = now.x - start.x, dy = now.y - start.y
        guard abs(dx) >= workspaceDistance, abs(dx) > abs(dy) else { return nil }
        return dx < 0 ? 1 : -1
    }

    private nonisolated static let gestureType = CGEventType(rawValue: UInt32(NSEvent.EventType.gesture.rawValue))!
    /// Movement of the fingers' middle, as a share of the trackpad, before a swipe counts as horizontal or not
    private static let decisionDistance: CGFloat = 0.02
    /// Points the row moves per point of finger movement, as a share of the row's view: the whole trackpad's width
    /// moves the row by about a third of the screen (Paneru's default `swipe_sensitivity`; a whole screen was too much)
    private static let sensitivity: CGFloat = 0.35
    /// Seconds without a wheel event after which the row comes to rest
    private static let wheelRest: Duration = .milliseconds(200)
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    private let layout: LayoutManager
    /// Where the status of the tap goes (the capability `rowSwipe`)
    private let report: (CapabilityStatus) -> Void
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    var options = Options() {
        didSet { if options != oldValue { restart() } }
    }

    /// The swipe in progress
    private struct Swipe {
        let spaceID: Int
        var motion: RowScrollMotion
        let viewWidth: CGFloat
        let snapOffsets: [CGFloat]
        var lastX: CGFloat
    }
    private var swipe: Swipe?
    /// Where the fingers started, until the swipe is decided horizontal (scrolls) or not (left to macOS until lifted)
    private var start: CGPoint?
    private var declined = false
    /// Scrolling by wheel, and the task that lets it come to rest
    private var wheel: Swipe?
    private var wheelRestTask: Task<Void, Never>?

    init(layout: LayoutManager, report: @escaping (CapabilityStatus) -> Void) {
        self.layout = layout
        self.report = report
    }

    deinit {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    private func restart() {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil
        source = nil
        swipe = nil
        wheel = nil
        guard options.isOn else {
            report(.available(mechanism: .rowSwipeTap))
            return
        }
        let types: [CGEventType] = [Self.gestureType, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        // Gesture events reach a tap at the HID level only, not at the session level (as Paneru does)
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let swipe = Unmanaged<RowSwipe>.fromOpaque(info).takeUnretainedValue()
            let swallowed = MainActor.assumeIsolated { swipe.handle(type, event) }
            return swallowed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Self.logger.error("rowSwipe: the event tap was refused")
            report(.unavailable(code: .rowSwipeNoTap,
                                advice: "Allow TilingBud under Privacy & Security > Accessibility, then switch the swipe off and on"))
            return
        }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        report(.available(mechanism: .rowSwipeTap, verification: .unverified))
        Self.logger.info("rowSwipe: on, \(self.options.fingers, privacy: .public) fingers, key \(self.options.modifier?.rawValue ?? "none", privacy: .public)")
    }

    /// Runs on the main run loop; returns true to swallow the event
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard !layout.isPaused else {
            swipe = nil
            wheel = nil
            return false
        }
        // By raw value: the gesture type has no case of its own in `CGEventType`
        switch type.rawValue {
        case CGEventType.scrollWheel.rawValue: return handleWheel(event)
        case Self.gestureType.rawValue: return handleGesture(event)
        default: return false
        }
    }

    private func handleWheel(_ event: CGEvent) -> Bool {
        guard let modifier = options.modifier, modifier.isHeld(in: event.flags) else { return false }
        if wheel == nil {
            guard let row = layout.row(at: event.location) else {
                Self.logger.debug("rowSwipe: wheel with the key, but no scroll row under the pointer")
                return false
            }
            Self.logger.debug("rowSwipe: the wheel scrolls the row of space \(row.spaceID, privacy: .public)")
            layout.holdRow(ofSpace: row.spaceID)
            wheel = Swipe(spaceID: row.spaceID, motion: RowScrollMotion(offset: row.offset), viewWidth: row.viewWidth,
                          snapOffsets: row.snapOffsets, lastX: 0)
        }
        // A wheel turns vertically: down moves the row towards its right end, as a scroll right does
        let horizontal = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))
        let vertical = CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
        let delta = -(horizontal != 0 ? horizontal : vertical)
        wheel?.motion.follow(delta, at: Self.seconds(of: event))
        if let wheel { layout.slideRow(ofSpace: wheel.spaceID, to: wheel.motion.offset) }
        wheelRestTask?.cancel()
        wheelRestTask = Task { [weak self] in
            try? await Task.sleep(for: Self.wheelRest)
            guard !Task.isCancelled, let self, let wheel = self.wheel else { return }
            self.layout.endSlide(ofSpace: wheel.spaceID, into: wheel.motion.snap(snaps: wheel.snapOffsets, reach: wheel.viewWidth, releasedAt: nil))
            self.wheel = nil
        }
        return true
    }

    // macos-behavior: gesture-events-in-event-tap
    private func handleGesture(_ event: CGEvent) -> Bool {
        guard let gesture = NSEvent(cgEvent: event) else { return false }
        let touching = gesture.touches(matching: .touching, in: nil)
        if options.workspaceFingers.contains(touching.count), touching.count != options.fingers {
            followWorkspaceSwipe(touching)
            return false
        }
        workspaceSwipe = nil
        guard options.fingers > 0 else { return false }
        guard touching.count == options.fingers else {
            // Fingers lifted or another count: a swipe ends and comes to rest
            let ended = swipe
            if let ended {
                Self.logger.debug("rowSwipe: released at \(Int(ended.motion.velocity(at: Self.seconds(of: event))), privacy: .public) points a second")
            }
            if let ended { layout.endSlide(ofSpace: ended.spaceID, into: ended.motion.snap(snaps: ended.snapOffsets, reach: ended.viewWidth, releasedAt: Self.seconds(of: event))) }
            swipe = nil
            start = nil
            declined = false
            return ended != nil
        }
        let middle = CGPoint(x: touching.map(\.normalizedPosition.x).reduce(0, +) / CGFloat(touching.count),
                             y: touching.map(\.normalizedPosition.y).reduce(0, +) / CGFloat(touching.count))
        if var current = swipe {
            // Fingers moving left move the row left: towards its right end
            current.motion.follow(-(middle.x - current.lastX) * current.viewWidth * Self.sensitivity, at: Self.seconds(of: event))
            current.lastX = middle.x
            swipe = current
            layout.slideRow(ofSpace: current.spaceID, to: current.motion.offset)
            return true
        }
        guard !declined else { return false }
        guard let start else {
            self.start = middle
            return false
        }
        let moved = CGVector(dx: middle.x - start.x, dy: middle.y - start.y)
        guard hypot(moved.dx, moved.dy) >= Self.decisionDistance else { return false }
        guard abs(moved.dx) > abs(moved.dy), let row = layout.row(at: event.location) else {
            declined = true
            Self.logger.debug("rowSwipe: left to macOS (\(abs(moved.dx) > abs(moved.dy) ? "no scroll row under the pointer" : "not horizontal", privacy: .public))")
            return false
        }
        Self.logger.debug("rowSwipe: scrolls the row of space \(row.spaceID, privacy: .public)")
        layout.holdRow(ofSpace: row.spaceID)
        swipe = Swipe(spaceID: row.spaceID, motion: RowScrollMotion(offset: row.offset), viewWidth: row.viewWidth,
                      snapOffsets: row.snapOffsets, lastX: start.x)
        return handleGesture(event)
    }

    /// Switches the workspace once per swipe when the fingers went far enough sideways
    private func followWorkspaceSwipe(_ touching: Set<NSTouch>) {
        let middle = CGPoint(x: touching.map(\.normalizedPosition.x).reduce(0, +) / CGFloat(touching.count),
                             y: touching.map(\.normalizedPosition.y).reduce(0, +) / CGFloat(touching.count))
        guard let current = workspaceSwipe else {
            workspaceSwipe = (middle, false)
            return
        }
        guard !current.switched, let step = Self.workspaceStep(from: current.start, to: middle) else { return }
        workspaceSwipe = (current.start, true)
        Self.logger.debug("rowSwipe: the swipe switches to the \(step > 0 ? "next" : "previous", privacy: .public) workspace")
        switchWorkspace(step)
    }

    /// Seconds since startup (`CGEvent.timestamp` is in nanoseconds, measured against the uptime)
    private static func seconds(of event: CGEvent) -> TimeInterval { TimeInterval(event.timestamp) / 1_000_000_000 }
}
