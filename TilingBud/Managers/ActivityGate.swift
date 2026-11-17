// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ActivityGate.swift
//  TilingBud
//
//  Whether periodic work may run, and how often: nothing runs while all
//  displays sleep, the session is switched away or the screen is locked, and the rates drop while macOS runs in Low
//  Power Mode. One gate the timers consult, instead of each observing on its own.
//

import AppKit

@MainActor
final class ActivityGate {

    /// Why periodic work pauses; it resumes when none is left
    nonisolated enum Away: Hashable {
        case displaysAsleep, sessionInactive, screenLocked
    }

    private(set) var away: Set<Away> = []
    private(set) var isLowPower: Bool
    var isAway: Bool { !away.isEmpty }

    /// Called after the state changed: away or back, Low Power Mode on or off
    private var listeners: [() -> Void] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let lowPower: () -> Bool

    /// - Parameters:
    ///   - workspace: Display sleep and session notifications; tests pass their own center
    ///   - distributed: The screen lock notifications
    ///   - local: Low Power Mode changes
    ///   - awayNow: Why the Mac is away at launch; the notifications only report changes, and a launch while the screen
    ///     is locked would otherwise count as present until the next change
    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         local: NotificationCenter = .default,
         lowPower: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
         awayNow: @MainActor () -> Set<Away> = ActivityGate.awayNow) {
        self.lowPower = lowPower
        isLowPower = lowPower()
        away = awayNow()
        let changes: [(NotificationCenter, String, Away, Bool)] = [
            (workspace, NSWorkspace.screensDidSleepNotification.rawValue, .displaysAsleep, true),
            (workspace, NSWorkspace.screensDidWakeNotification.rawValue, .displaysAsleep, false),
            (workspace, NSWorkspace.sessionDidResignActiveNotification.rawValue, .sessionInactive, true),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, .sessionInactive, false),
            (distributed, "com.apple.screenIsLocked", .screenLocked, true),
            (distributed, "com.apple.screenIsUnlocked", .screenLocked, false)
        ]
        for (center, name, reason, isAway) in changes {
            let observer = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(reason, away: isAway) }
            }
            observers.append((center, observer))
        }
        let power = local.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowPowerChanged() }
        }
        observers.append((local, power))
    }

    /// Why the Mac is away now: the session's lock flag and whether every active display sleeps
    // macos-behavior: session-screen-locked-key
    static func awayNow() -> Set<Away> {
        var reasons: Set<Away> = []
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { reasons.insert(.screenLocked) }
        if session?[kCGSessionOnConsoleKey as String] as? Bool == false { reasons.insert(.sessionInactive) }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        if !displays.isEmpty, displays.allSatisfy({ CGDisplayIsAsleep($0) != 0 }) { reasons.insert(.displaysAsleep) }
        return reasons
    }

    /// Calls `listener` after every change of the state
    func observe(_ listener: @escaping () -> Void) { listeners.append(listener) }

    /// The interval a periodic check uses: twice as long in Low Power Mode
    func interval(_ interval: TimeInterval) -> TimeInterval { isLowPower ? interval * 2 : interval }

    private func set(_ reason: Away, away isAway: Bool) {
        let before = away
        if isAway { away.insert(reason) } else { away.remove(reason) }
        if away != before { listeners.forEach { $0() } }
    }

    private func lowPowerChanged() {
        let now = lowPower()
        guard now != isLowPower else { return }
        isLowPower = now
        listeners.forEach { $0() }
    }
}

/// When the safety-net re-read of the window state comes next: every interval
/// while nothing happens; while change events keep the state current, stretched to four intervals after the last read.
nonisolated struct SafetyNetSchedule {
    static let stretch = 4.0

    /// - Parameters:
    ///   - interval: The interval in effect (`performance.poll_interval`, doubled in Low Power Mode)
    ///   - lastRead: When the safety net last read the window state
    ///   - lastEvent: When the last change event arrived
    ///   - now: The time now
    /// - Returns: The time of the next re-read
    static func nextRead(interval: TimeInterval, lastRead: TimeInterval, lastEvent: TimeInterval?, now: TimeInterval) -> TimeInterval {
        let eventsArrive = lastEvent.map { now - $0 <= interval } ?? false
        return lastRead + (eventsArrive ? interval * stretch : interval)
    }
}
