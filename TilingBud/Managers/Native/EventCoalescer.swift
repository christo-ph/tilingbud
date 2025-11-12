// SPDX-License-Identifier: GPL-3.0-or-later
//
//  EventCoalescer.swift
//  TilingBud
//
//  Merges bursts of change events into a single callback. The first event opens a
//  short window; every event arriving inside it is absorbed and the action runs once
//  when the window closes. Latency is therefore bounded by the interval.
//

import Foundation

final class EventCoalescer {

    /// Runs `work` after the given delay. Injected so tests control time.
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void

    private let interval: TimeInterval
    private let schedule: Schedule
    private let action: () -> Void
    private var pending = false

    /// - Parameters:
    ///   - interval: Length of the coalescing window in seconds
    ///   - schedule: Delayed execution; defaults to the main queue
    ///   - action: Called once per window
    init(
        interval: TimeInterval = 0.05,
        schedule: @escaping Schedule = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        },
        action: @escaping () -> Void
    ) {
        self.interval = interval
        self.schedule = schedule
        self.action = action
    }

    /// Reports that something changed.
    func signal() {
        guard !pending else { return }
        pending = true
        schedule(interval) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.action()
        }
    }
}
