// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SignalController.swift
//  TilingBud
//
//  Runs the commands of the signals: for the differences between the store's snapshots, the app and wake
//  notifications of the workspace and Mission Control opening and closing. A signal whose command still runs when its
//  event comes again runs once more afterwards, for the newest occurrence only.
//

import AppKit
import os

@MainActor
final class SignalController {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "signals")

    var signals: [Signal] = []
    /// The subscribers of `tilingbud subscribe`; they get every occurrence
    var stream: EventStream?
    private let shell: ShellRunner
    private var previous: SpaceSnapshot?
    /// Signals whose command runs now, by line, and the occurrence each one runs for next
    private var running: Set<Int> = []
    private var waiting: [Int: SignalOccurrence] = [:]
    private var observers: [NSObjectProtocol] = []
    /// Each window's frame at its last frame event, so a move and a change of size are told apart
    private var frames: [Int: CGRect] = [:]

    init(shell: ShellRunner = ShellRunner()) {
        self.shell = shell
    }

    /// The first snapshot is the baseline: the windows and spaces that exist at the start are no events
    func handle(_ snapshot: SpaceSnapshot) {
        guard !snapshot.isPrediction else { return }
        defer { previous = snapshot }
        let present = Set(snapshot.windows.map(\.id))
        frames = frames.filter { present.contains($0.key) }
        guard let previous, !signals.isEmpty || stream?.hasSubscribers == true else { return }
        for occurrence in SignalOccurrence.between(previous, snapshot) { report(occurrence) }
    }

    /// A window moved or changed its size (an Accessibility frame event, `frame` read after it): `window_moved` when
    /// its place changed, `window_resized` when its size did. The store publishes no snapshot for a frame alone.
    /// Whether a signal or an event stream listens for moved or resized windows. Only then is a changed frame read: it
    /// is a call to the window server on the main thread for every move notification, which during a swipe took most
    /// of the main thread's time (sampled)
    var listensForFrameChanges: Bool {
        stream?.hasSubscribers == true || signals.contains { $0.event == .windowMoved || $0.event == .windowResized }
    }

    func windowFrameChanged(_ id: Int, frame: CGRect, in snapshot: SpaceSnapshot) {
        guard let window = snapshot.windows.first(where: { $0.id == id }) else { return }
        let before = frames[id] ?? window.cgFrame
        frames[id] = frame
        guard !signals.isEmpty || stream?.hasSubscribers == true else { return }
        if before.origin != frame.origin { report(.occurrence(.windowMoved, window, in: snapshot)) }
        if before.size != frame.size { report(.occurrence(.windowResized, window, in: snapshot)) }
    }

    func report(_ occurrence: SignalOccurrence) {
        stream?.publish(occurrence)
        for signal in signals where signal.matches(occurrence) { run(signal, for: occurrence) }
    }

    /// Reports the app and wake notifications of the workspace
    func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        let appEvents: [(NSNotification.Name, Signal.Event)] = [
            (NSWorkspace.didLaunchApplicationNotification, .appLaunched),
            (NSWorkspace.didTerminateApplicationNotification, .appTerminated),
            (NSWorkspace.didActivateApplicationNotification, .appActivated),
            (NSWorkspace.didHideApplicationNotification, .appHidden),
            (NSWorkspace.didUnhideApplicationNotification, .appShown)
        ]
        for (name, event) in appEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let occurrence = SignalOccurrence(event: event, pid: app.map { Int($0.processIdentifier) }, app: app?.localizedName,
                                                  bundleID: app?.bundleIdentifier)
                MainActor.assumeIsolated { self?.report(occurrence) }
            })
        }
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.report(SignalOccurrence(event: .systemWoke)) }
        })
    }

    private func run(_ signal: Signal, for occurrence: SignalOccurrence) {
        guard !running.contains(signal.line) else {
            waiting[signal.line] = occurrence
            return
        }
        running.insert(signal.line)
        Self.logger.info("signal of line \(signal.line, privacy: .public) runs for \(occurrence.event.rawValue, privacy: .public)")
        do {
            try shell.start(signal.action, environment: occurrence.environment) { [weak self] in
                let controller = self
                Task { @MainActor in controller?.finished(signal) }
            }
        } catch {
            running.remove(signal.line)
            Self.logger.error("signal of line \(signal.line, privacy: .public) could not start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func finished(_ signal: Signal) {
        running.remove(signal.line)
        if let next = waiting.removeValue(forKey: signal.line) { run(signal, for: next) }
    }
}
