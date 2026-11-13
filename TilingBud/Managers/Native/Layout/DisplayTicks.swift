// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayTicks.swift
//  TilingBud
//
//  Calls back once per refresh of a display, as OmniWM paces its animations, until the callback returns false.
//

import AppKit
import QuartzCore

@MainActor
final class DisplayTicks: NSObject {
    private var link: CADisplayLink?
    private let tick: (TimeInterval) -> Bool

    /// - Parameter tick: Gets the time of the frame being drawn (seconds, as `CACurrentMediaTime`); false stops it
    init(screen: NSScreen?, tick: @escaping (TimeInterval) -> Bool) {
        self.tick = tick
        super.init()
        link = (screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(fire(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func fire(_ link: CADisplayLink) {
        guard tick(link.targetTimestamp) else {
            link.invalidate()
            self.link = nil
            return
        }
    }

    /// Ticks at the refresh rate of the screen under the pointer until `tick` returns false; the link keeps itself
    @discardableResult
    static func run(_ tick: @escaping (TimeInterval) -> Bool) -> DisplayTicks {
        DisplayTicks(screen: NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }, tick: tick)
    }
}
