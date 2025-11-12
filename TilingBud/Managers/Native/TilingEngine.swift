// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingEngine.swift
//  TilingBud
//
//  Places windows of other apps at exact frames through Accessibility.
//
//  Every app has its own serial queue: an app that does not answer only delays its own
//  windows, and a newer layout for a window replaces an older one that has not started yet.
//  A frame is set in two writes in the order that moves the window away from its neighbors (growing:
//  position, then size; shrinking: size, then position), with the app's enhanced-UI animations
//  switched off, and read back so windows that refuse the requested size are reported instead of
//  assumed to fit.
//

import Foundation
import ApplicationServices
import CoreGraphics
import os

// MARK: - Window control

/// What the engine needs from a window. The real implementation talks to Accessibility;
/// tests supply a fake.
nonisolated protocol WindowFrameControl: AnyObject {
    var attributes: WindowAttributes { get }
    func currentFrame() -> CGRect?
    func setSize(_ size: CGSize)
    func setPosition(_ position: CGPoint)
    /// Switches the app's animations off; the returned closure restores them. Nil when they were off already.
    func suppressAnimations() -> (() -> Void)?
}

nonisolated struct FrameResult: Equatable {
    let requested: CGRect
    /// The frame after the change, nil if it could not be read
    let actual: CGRect?

    /// True if the window ended within `tolerance` points of the requested frame
    func fits(tolerance: CGFloat = 2) -> Bool {
        guard let actual else { return false }
        return abs(actual.minX - requested.minX) <= tolerance && abs(actual.minY - requested.minY) <= tolerance
            && abs(actual.width - requested.width) <= tolerance && abs(actual.height - requested.height) <= tolerance
    }
}

nonisolated enum FrameOutcome: Equatable {
    case placed(FrameResult)
    /// A newer request for the same window replaced this one before it started
    case superseded
    /// The window could not be reached through Accessibility
    case unreachable
    /// The app did not answer in time
    case timedOut
    /// macOS shows the app as not responding: it was not asked at all
    case appNotResponding
}

/// The order of operations for one frame change.
nonisolated enum FrameSetter {
    /// Two writes in the order that never lets the window cross the neighbor it moves away from:
    /// a window that grows is moved first, then sized; one that shrinks is sized first,
    /// then moved. One that grows along one axis and shrinks along the other, or whose frame is unknown, gets size,
    /// position, size (the new place may have limited the first size). A window that keeps its size only moves: some
    /// apps lay out their content again on every size change, even to the same size (Font Book's font browser took
    /// about 500 ms per swap).
    static func apply(_ target: CGRect, to control: WindowFrameControl) -> FrameResult {
        let restore = control.suppressAnimations()
        defer { restore?() }
        let current = control.currentFrame()
        let dw = current.map { target.width - $0.width } ?? .nan
        let dh = current.map { target.height - $0.height } ?? .nan
        if abs(dw) < 1, abs(dh) < 1 {
            control.setPosition(target.origin)
        } else if dw >= 0, dh >= 0 {
            control.setPosition(target.origin)
            control.setSize(target.size)
        } else if dw <= 0, dh <= 0 {
            control.setSize(target.size)
            control.setPosition(target.origin)
        } else {
            control.setSize(target.size)
            control.setPosition(target.origin)
            control.setSize(target.size)
        }
        return FrameResult(requested: target, actual: control.currentFrame())
    }
}

// MARK: - Engine

nonisolated final class TilingEngine: @unchecked Sendable {

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")
    /// A window job slower than this is logged with its wait for the app's queue and its own duration
    private static let slowJob: Duration = .milliseconds(100)

    private let lock = NSLock()
    private var queues: [Int: DispatchQueue] = [:]
    private var generations: [Int: Int] = [:]
    /// Apps found without `AXEnhancedUserInterface` while windows only move, with when; asked again after `plainFor`
    private var plainApps: [Int: ContinuousClock.Instant] = [:]
    private var notResponding: [Int: (value: Bool, at: ContinuousClock.Instant)] = [:]
    private static let plainFor: Duration = .seconds(1)
    /// Whether macOS shows an app as not responding; its windows are skipped without an Accessibility call
    private let isAppNotResponding: @Sendable (Int) -> Bool

    init(isAppNotResponding: @escaping @Sendable (Int) -> Bool = { _ in false }) {
        self.isAppNotResponding = isAppNotResponding
    }

    /// Whether an app does not respond, asked at most once a second while a row slides (a sliding row moves every
    /// window up to 60 times a second, and the question took as long as the move, sampled)
    private func isKnownNotResponding(_ pid: Int) -> Bool {
        lock.lock()
        if let known = notResponding[pid], ContinuousClock.now - known.at < Self.plainFor {
            lock.unlock()
            return known.value
        }
        lock.unlock()
        let value = isAppNotResponding(pid)
        lock.lock(); notResponding[pid] = (value, .now); lock.unlock()
        return value
    }

    private func isKnownPlain(_ pid: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return plainApps[pid].map { ContinuousClock.now - $0 < Self.plainFor } ?? false
    }

    private func markPlain(_ pid: Int) {
        lock.lock(); defer { lock.unlock() }
        if plainApps[pid].map({ ContinuousClock.now - $0 >= Self.plainFor }) ?? true { plainApps[pid] = .now }
    }

    private func queue(forPid pid: Int) -> DispatchQueue {
        lock.lock(); defer { lock.unlock() }
        if let existing = queues[pid] { return existing }
        let created = DispatchQueue(label: "TilingBud.ax.\(pid)")
        queues[pid] = created
        return created
    }

    private func nextGeneration(forWindow id: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let next = (generations[id] ?? 0) + 1
        generations[id] = next
        return next
    }

    private func isCurrent(_ generation: Int, forWindow id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generations[id] == generation
    }

    /// Opens the windows for placement: resolves their accessibility elements and reads their
    /// attributes on each app's own queue.
    ///
    /// - Returns: Controls of the windows that could be reached within `timeout`
    func open(
        _ windows: [(id: Int, pid: Int)],
        timeout: TimeInterval = 3,
        make: @escaping @Sendable (_ id: Int, _ pid: Int) -> WindowFrameControl?
    ) async -> [Int: WindowFrameControl] {
        await run(jobs: windows.map { (id: $0.id, pid: $0.pid) }, timeout: timeout, name: "opening") { id, pid -> WindowFrameControl? in
            make(id, pid)
        }.compactMapValues { $0 }
    }

    /// Places windows at the given frames.
    func place(
        _ placements: [(id: Int, pid: Int, control: WindowFrameControl, frame: CGRect)],
        timeout: TimeInterval = 3
    ) async -> [Int: FrameOutcome] {
        let generationByWindow = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, nextGeneration(forWindow: $0.id)) })
        let byID = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0) })

        // A hung app would hold its queue until the Accessibility timeout: asked once per app, before any job
        let hung = Set(placements.map(\.pid).filter(isAppNotResponding))
        let raw = await run(jobs: placements.filter { !hung.contains($0.pid) }.map { (id: $0.id, pid: $0.pid) },
                            timeout: timeout, name: "placing") { [self] id, _ -> FrameOutcome? in
            guard let placement = byID[id], let generation = generationByWindow[id] else { return .unreachable }
            guard isCurrent(generation, forWindow: id) else { return .superseded }
            return .placed(FrameSetter.apply(placement.frame, to: placement.control))
        }

        var outcomes: [Int: FrameOutcome] = [:]
        for placement in placements {
            outcomes[placement.id] = hung.contains(placement.pid) ? .appNotResponding : raw[placement.id].flatMap { $0 } ?? .timedOut
        }
        return outcomes
    }

    /// Moves windows to new origins with one write each and reads nothing back (a `scroll` row following the fingers,
    /// as Paneru does): the pass after the swipe checks where they ended. Windows of one app move one after another.
    func move(_ moves: [(id: Int, pid: Int, control: WindowFrameControl, origin: CGPoint)], timeout: TimeInterval = 1) async {
        let byID = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0) })
        let hung = Set(moves.map(\.pid).filter(isKnownNotResponding))
        _ = await run(jobs: moves.filter { !hung.contains($0.pid) }.map { (id: $0.id, pid: $0.pid) },
                      timeout: timeout, name: "moving") { id, _ -> Bool? in
            guard let move = byID[id] else { return nil }
            // An app found without enhanced user interface is not asked again for a second: the question is a round
            // trip to the app's main thread, which took more than half of a slow app's time per move
            let restore = self.isKnownPlain(move.pid) ? nil : move.control.suppressAnimations()
            if restore == nil { self.markPlain(move.pid) }
            move.control.setPosition(move.origin)
            restore?()
            return true
        }
    }

    /// Runs one job per window on the queue of its app and collects the results; jobs that are
    /// not finished after `timeout` are missing from the result.
    private func run<T>(
        jobs: [(id: Int, pid: Int)],
        timeout: TimeInterval,
        name: String,
        work: @escaping @Sendable (_ id: Int, _ pid: Int) -> T?
    ) async -> [Int: T?] {
        await withCheckedContinuation { continuation in
            let group = DispatchGroup()
            let resultLock = NSLock()
            var results: [Int: T?] = [:]

            for job in jobs {
                group.enter()
                let enqueued = ContinuousClock.now
                queue(forPid: job.pid).async {
                    let started = ContinuousClock.now
                    let value = work(job.id, job.pid)
                    let waited = started - enqueued, took = ContinuousClock.now - started
                    Responsiveness.shared.recordAnswer(pid: job.pid, took: took)
                    if waited + took > Self.slowJob {
                        Self.logger.info("\(name, privacy: .public) window \(job.id, privacy: .public) (pid \(job.pid, privacy: .public)): waited \(waited.formatted(.units(allowed: [.milliseconds])), privacy: .public), took \(took.formatted(.units(allowed: [.milliseconds])), privacy: .public)")
                    }
                    resultLock.lock(); results[job.id] = .some(value); resultLock.unlock()
                    group.leave()
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                _ = group.wait(timeout: .now() + timeout)
                resultLock.lock(); let snapshot = results; resultLock.unlock()
                continuation.resume(returning: snapshot)
            }
        }
    }
}

// MARK: - Accessibility implementation

nonisolated final class AXFrameControl: WindowFrameControl {
    private let window: AXUIElement
    private let app: AXUIElement

    let attributes: WindowAttributes

    /// - Parameter timeout: Longest wait for an answer of the app per call, in seconds
    init?(windowID: Int, pid: Int, api: SkyLightAPI, timeout: Float = 1) {
        guard let element = AXWindowAccess.element(forWindowID: windowID, pid: pid, api: api) else { return nil }
        window = element
        app = AXUIElementCreateApplication(pid_t(pid))
        AXUIElementSetMessagingTimeout(element, timeout)
        AXUIElementSetMessagingTimeout(app, timeout)
        attributes = AXWindowAccess.attributes(of: element, pid: pid_t(pid))
    }

    func currentFrame() -> CGRect? {
        guard let position = AXWindowAccess.point(kAXPositionAttribute, of: window),
              let size = AXWindowAccess.size(kAXSizeAttribute, of: window) else { return nil }
        return CGRect(origin: position, size: size)
    }

    func setSize(_ size: CGSize) {
        var value = size
        if let axValue = AXValueCreate(.cgSize, &value) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axValue)
        }
    }

    func setPosition(_ position: CGPoint) {
        var value = position
        if let axValue = AXValueCreate(.cgPoint, &value) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue)
        }
    }

    // macos-behavior: ax-enhanced-user-interface
    func suppressAnimations() -> (() -> Void)? {
        let key = "AXEnhancedUserInterface" as CFString
        var value: CFTypeRef?
        let wasEnabled = AXUIElementCopyAttributeValue(app, key, &value) == .success && (value as? Bool) == true
        guard wasEnabled else { return nil }
        AXUIElementSetAttributeValue(app, key, kCFBooleanFalse)
        return { [app] in AXUIElementSetAttributeValue(app, key, kCFBooleanTrue) }
    }
}
