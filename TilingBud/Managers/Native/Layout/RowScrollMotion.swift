// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RowScrollMotion.swift
//  TilingBud
//
//  How a swipe or the scroll wheel moves a `scroll` row: the row follows the fingers;
//  on release its speed over the last tenth of a second decides where it would run out (at most a screen width, about
//  two columns), and a spring carries it on with that speed into the column edge nearest to that point, as niri and
//  OmniWM do; a flick goes on to at least the next edge. Computed, not animated.
//

import CoreGraphics
import Foundation

nonisolated struct RowScrollMotion: Equatable {
    /// How fast the speed would fade after release, per second: a row let go at `v` points per second runs out after
    /// `v / deceleration` points
    static let deceleration: CGFloat = 4
    /// Points per second from which a release counts as a flick: the row goes on to at least the next column edge in
    /// that direction, so one column needs only a short flick
    static let flickSpeed: CGFloat = 300
    /// Points per second from which a release throws the row to its end in that direction. Measured on
    /// a Magic Trackpad: ordinary swipes released at 1200 to 3300, hard ones at 3600 to 4750 points a second
    static let throwSpeed: CGFloat = 4000
    /// Seconds of movement the release speed is measured over. Gesture events come in bursts with almost the same
    /// time; a speed from two of them alone came out many times too high (a light swipe ran to the row's end)
    static let speedWindow: TimeInterval = 0.1

    private(set) var offset: CGFloat
    /// Offsets with their times (seconds) within the last `speedWindow`
    private var samples: [Sample] = []

    private struct Sample: Equatable {
        let time: TimeInterval
        let offset: CGFloat
    }

    init(offset: CGFloat) { self.offset = offset }

    /// Moves the row by `delta` points at `time` (seconds)
    mutating func follow(_ delta: CGFloat, at time: TimeInterval) {
        offset += delta
        samples.append(Sample(time: time, offset: offset))
        samples.removeAll { time - $0.time > Self.speedWindow }
    }

    /// Points per second over the last `speedWindow` before `time` (the last movement when nil), positive towards the
    /// row's right end; 0 when the fingers rested that long
    func velocity(at time: TimeInterval? = nil) -> CGFloat {
        let end = time ?? samples.last?.time ?? 0
        let recent = samples.filter { end - $0.time <= Self.speedWindow }
        guard let first = recent.first, let last = recent.last, last.time - first.time >= 0.01 else { return 0 }
        return (last.offset - first.offset) / CGFloat(last.time - first.time)
    }

    /// Where the row comes to rest: the snap offset nearest to where its speed would run out, at most `reach` points
    /// away; a flick goes on to at least the next snap offset in its direction, a throw to the row's end
    func restingOffset(snaps: [CGFloat], reach: CGFloat, releasedAt time: TimeInterval? = nil) -> CGFloat {
        let speed = velocity(at: time)
        if speed >= Self.throwSpeed, let end = snaps.max() { return end }
        if speed <= -Self.throwSpeed, let start = snaps.min() { return start }
        let runsOut = offset + min(max(speed / Self.deceleration, -reach), reach)
        let nearest = snaps.min { abs($0 - runsOut) < abs($1 - runsOut) } ?? offset
        guard abs(speed) >= Self.flickSpeed else { return nearest }
        if speed > 0, let next = snaps.filter({ $0 > offset + 0.5 }).min() { return max(nearest, next) }
        if speed < 0, let next = snaps.filter({ $0 < offset - 0.5 }).max() { return min(nearest, next) }
        return nearest
    }

    /// The snap after release: a critically damped spring from here into `restingOffset`, starting with the
    /// fingers' speed so the row does not jerk at the release (OmniWM snaps with a spring as well)
    func snap(snaps: [CGFloat], reach: CGFloat, releasedAt time: TimeInterval? = nil) -> Snap {
        let rest = restingOffset(snaps: snaps, reach: reach, releasedAt: time)
        let distance = rest - offset
        // At most the speed that reaches the target without passing it, and none away from it
        let limit = Snap.stiffness * abs(distance)
        let speed = distance == 0 ? 0 : min(max(velocity(at: time) * (distance > 0 ? 1 : -1), 0), limit) * (distance > 0 ? 1 : -1)
        return Snap(from: offset, to: rest, velocity: speed)
    }

    /// Where the row is `t` seconds after release, on its way into `to`
    struct Snap: Equatable {
        /// The spring's rate per second: about half a second to settle within half a point of the target
        static let stiffness: CGFloat = 12
        let from: CGFloat
        let to: CGFloat
        /// Points per second at the release
        let velocity: CGFloat

        func offset(at t: TimeInterval) -> CGFloat {
            let start = from - to
            let rate = Self.stiffness
            return to + (start + (velocity + rate * start) * CGFloat(t)) * exp(-rate * CGFloat(t))
        }

        /// Close enough to stop: the last step puts the row exactly on the target
        func isDone(at t: TimeInterval) -> Bool { abs(offset(at: t) - to) < 0.5 || t > 1.5 }
    }
}
