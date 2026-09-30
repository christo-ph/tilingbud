// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MissionControlState.swift
//  TilingBud
//
//  Whether Mission Control is open, read from the public window list. While it is open the window borders hide (they
//  are `.stationary` and would stay where the windows were); when it closed without a choice, macOS can leave no window
//  with the focus, and the space's last active window gets it back.
//

import CoreGraphics
import Foundation
import os

nonisolated enum MissionControlState {

    /// The process that draws Mission Control on macOS 27
    static let ownerName = "WindowManager"
    /// Window layer of Mission Control's full-display windows. The Dock's full-display window at layer 20 is no sign:
    /// an automatically hidden Dock shows it whenever it slides in.
    static let layer = 19

    /// True while a window of Mission Control covers a whole display. The Accessibility notifications yabai observes
    /// (`AXExposeShowAllWindows`, `AXExposeExit`) are accepted by the Dock on 27.0.1 but never posted.
    // macos-behavior: mission-control-display-windows
    static func isOpen(windows: [[String: Any]], displayFrames: [CGRect]) -> Bool {
        windows.contains { window in
            guard window[kCGWindowOwnerName as String] as? String == ownerName,
                  window[kCGWindowLayer as String] as? Int == layer,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return displayFrames.contains(frame)
        }
    }

    /// Reads the shown windows and displays now
    static func isOpenNow() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        return isOpen(windows: windows, displayFrames: displays.prefix(Int(count)).map(CGDisplayBounds))
    }
}

/// Asks `MissionControlState` after every change event and once more shortly after the last one, and five times a second
/// only while Mission Control is open. No notification names Mission Control on 27.0.1, but opening and closing it
/// bring change events 0.1 to 0.2 s before its windows show or go (seen with the gesture and the key, 2026-11-17).
// macos-behavior: mission-control-comes-with-events
@MainActor
final class MissionControlMonitor {
    /// Runs `work` after the delay; tests run it at once
    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private static let openInterval: TimeInterval = 0.2
    /// The check after the last event: its windows show by then
    static let settleDelay: TimeInterval = 0.3
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "events")

    private let isOpenNow: () -> Bool
    private let onChange: (Bool) -> Void
    private let schedule: Schedule
    private var openTimer: Timer?
    private var isRunning = false
    /// Counts events, so only the check after the last one runs
    private var eventCount = 0
    private(set) var isOpen = false

    /// - Parameter onChange: Called with true when Mission Control opened, false when it closed
    init(isOpenNow: @escaping () -> Bool = MissionControlState.isOpenNow,
         schedule: @escaping Schedule = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
         },
         onChange: @escaping (Bool) -> Void) {
        self.isOpenNow = isOpenNow
        self.schedule = schedule
        self.onChange = onChange
    }

    func start() {
        isRunning = true
        check()
    }

    /// No checks while the Mac is away (displays asleep, session locked)
    func stop() {
        isRunning = false
        openTimer?.invalidate()
        openTimer = nil
    }

    /// Something changed on the desktop: checked now and once more after the last of a burst
    func changeEvent() {
        guard isRunning else { return }
        check()
        eventCount += 1
        let event = eventCount
        schedule(Self.settleDelay) { [weak self] in
            guard let self, self.isRunning, self.eventCount == event else { return }
            self.check()
        }
    }

    func check() {
        let open = isOpenNow()
        guard open != isOpen else { return }
        isOpen = open
        Self.logger.info("Mission Control \(open ? "opened" : "closed", privacy: .public)")
        updateOpenTimer()
        onChange(open)
    }

    /// While open, it is asked five times a second, so a close without an event is seen too
    private func updateOpenTimer() {
        openTimer?.invalidate()
        openTimer = nil
        guard isOpen, isRunning else { return }
        let timer = Timer(timeInterval: Self.openInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = Self.openInterval / 10
        RunLoop.main.add(timer, forMode: .common)
        openTimer = timer
    }

    /// Whether the five-times-a-second check runs (for tests)
    var checksWhileOpen: Bool { openTimer != nil }
}
