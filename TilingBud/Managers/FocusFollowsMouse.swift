// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FocusFollowsMouse.swift
//  TilingBud
//
//  Gives the focus to the window under the pointer (`[tiling] focus_follows_mouse`), as yabai's `focus_follows_mouse`
//  does: once the pointer rests on another app's window for a moment, `autoraise` focuses it the usual way (it comes
//  to the front) and `autofocus` makes it key while it stays behind. Mouse moves arrive through a global event monitor,
//  which needs no permission beyond Accessibility.
//

import AppKit
import os

/// `[tiling] focus_follows_mouse`
nonisolated enum FocusFollowsMouseMode: String, CaseIterable, Equatable {
    case off, autoraise, autofocus
}

/// Which window the pointer gives the focus to: a pure decision on the window list, for tests
nonisolated enum FocusFollowsMouseTarget {

    /// A window of the on-screen list, front to back, in window server coordinates (origin top left)
    struct ListedWindow: Equatable {
        let id: Int
        let pid: Int
        let layer: Int
        let frame: CGRect
    }

    /// The window to focus for the pointer at `point`, or nil: the frontmost window there must be a normal window
    /// (layer 0) TilingBud knows (`known`), not the focused one. The menu bar, the Dock, menus and windows on another
    /// level lie in front of it on their own layer, so the pointer over them changes nothing. Passed over: windows of
    /// `ownPID` (borders, overlays) and windows on another layer that cover a whole display (`displays`), which macOS
    /// keeps above every app without taking the pointer.
    static func window(at point: CGPoint, listed: [ListedWindow], ownPID: Int, known: Set<Int>, focused: Int?,
                       displays: [CGRect] = []) -> Int? {
        // macos-behavior: notification-center-overlay
        let front = listed.first { window in
            window.pid != ownPID && window.frame.contains(point) && !(window.layer != 0 && displays.contains(window.frame))
        }
        guard let front, front.layer == 0, known.contains(front.id), front.id != focused else { return nil }
        return front.id
    }

    static func listed(from infos: [[String: Any]]) -> [ListedWindow] {
        infos.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Double] else { return nil }
            return ListedWindow(id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                frame: CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0))
        }
    }
}

@MainActor
final class FocusFollowsMouse {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "focus")
    /// How long the pointer rests on a window before it gets the focus
    static let restDelay = Duration.milliseconds(100)

    var mode = FocusFollowsMouseMode.off {
        didSet { if mode != oldValue { mode == .off ? stop() : start() } }
    }
    /// Mission Control is open: the windows are scaled down and the pointer means nothing for the focus
    var isPaused = false
    /// Whether `autofocus` fell back to `autoraise` this session; logged once
    private var focusOnlyFellBack = false

    /// Whether the calls for focusing without raising resolved on this Mac; Settings says so when they did not
    nonisolated static var canFocusWithoutRaise: Bool {
        let api = SkyLightAPI.system
        return api.setFrontProcessWithOptions != nil && api.getProcessForPID != nil && api.postEventRecordTo != nil
    }

    private let store: SpaceStore
    private let manager: NativeManager
    private var monitor: Any?
    private var pending: Task<Void, Never>?

    init(store: SpaceStore, manager: NativeManager) {
        self.store = store
        self.manager = manager
    }

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pending?.cancel()
        pending = nil
    }

    private func pointerMoved() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.restDelay)
            guard !Task.isCancelled else { return }
            await self?.focusUnderPointer()
        }
    }

    private func focusUnderPointer() async {
        guard mode != .off, !isPaused, NSEvent.pressedMouseButtons == 0,
              NSEvent.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty,
              !Self.ownWindowTakesPointer(), let point = CGEvent(source: nil)?.location else {
            Self.logger.debug("focus follows mouse: not now (paused \(self.isPaused, privacy: .public), buttons \(NSEvent.pressedMouseButtons, privacy: .public), modifiers \(NSEvent.modifierFlags.rawValue, privacy: .public), own window \(Self.ownWindowTakesPointer(), privacy: .public))")
            return
        }
        let listed = FocusFollowsMouseTarget.listed(
            from: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        let snapshot = store.snapshot
        guard let id = FocusFollowsMouseTarget.window(at: point, listed: listed, ownPID: Int(ProcessInfo.processInfo.processIdentifier),
                                                      known: Set(snapshot.windows.map(\.id)), focused: snapshot.focusedWindow?.id,
                                                      displays: Self.displayBounds()) else {
            Self.logger.debug("focus follows mouse: no window to focus at \(point.x, privacy: .public), \(point.y, privacy: .public)")
            return
        }
        Self.logger.debug("focus follows mouse: window \(id, privacy: .public) under the pointer")
        if mode == .autofocus {
            if manager.focusWindowWithoutRaise(id: id) { return }
            if !focusOnlyFellBack {
                focusOnlyFellBack = true
                Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")
                    .info("focus_follows_mouse autofocus: focusing without raising is not available, raising instead")
            }
        }
        do {
            try await manager.focusWindow(id: id)
        } catch {
            Self.logger.info("focus follows mouse: window \(id, privacy: .public) not focused: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The bounds of the connected displays, in window server coordinates
    private static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// A visible TilingBud window that takes mouse events under the pointer (Settings, a panel): the pointer is ours
    private static func ownWindowTakesPointer() -> Bool {
        let point = NSEvent.mouseLocation
        return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }
    }
}
