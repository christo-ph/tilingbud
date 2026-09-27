// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FloatingPolicy.swift
//  TilingBud
//
//  The one place that decides whether a window floats (is never arranged by tiling). Asked by the
//  one-shot tiling and by the layout of managed spaces.
//

import Foundation

@MainActor
final class FloatingPolicy {

    /// What the window rules say: true floats, false tiles, nil when no rule decides. The attributes are what is
    /// known of the window (nil before they are read), for rules that name the app's main window.
    var ruleOutcome: (Window, WindowAttributes?) -> Bool? = { _, _ in nil }

    /// Windows floated or tiled one by one (`window --toggle float`), until they close
    private(set) var windowToggles: [Int: Bool] = [:]

    /// Where each window floated the last time before it was arranged again (`float_position = "last"`), until it closes
    var lastFloatingFrames: [Int: CGRect] = [:]

    /// Windows whose app was just put on all spaces, until the snapshots show them there or the time runs out: the
    /// layout must not arrange them again in the meantime
    // macos-behavior: all-spaces-shows-late
    var goingOnAllSpaces: [Int: Date] = [:]
    var now: () -> Date = { Date() }

    /// Why a window floats or is tiled, in the order the reasons are weighed
    enum Decision: Equatable {
        /// Not a standard window: role, subrole, minimized or full screen (dialogs, sheets and panels float)
        case notTileable(WindowAttributes)
        case toggled(floats: Bool)
        case goingOnAllSpaces
        case rule(floats: Bool)
        case tiled

        var floats: Bool {
            switch self {
            case .notTileable, .goingOnAllSpaces: return true
            case .toggled(let floats), .rule(let floats): return floats
            case .tiled: return false
            }
        }

        var explanation: String {
            switch self {
            case .notTileable(let attributes):
                if attributes.isMinimized { return "floats: minimized" }
                if attributes.isFullScreen { return "floats: full screen" }
                if !attributes.isResizable, attributes.role == TilingEligibility.windowRole,
                   attributes.subrole == TilingEligibility.standardWindowSubrole {
                    return "floats: its size cannot be set"
                }
                return "floats: role \(attributes.role ?? "none"), subrole \(attributes.subrole ?? "none"); only \(TilingEligibility.windowRole)/\(TilingEligibility.standardWindowSubrole) windows are tiled"
            case .toggled(let floats): return floats ? "floats: window --toggle float" : "tiled: window --toggle float"
            case .goingOnAllSpaces: return "floats: its app is going onto all spaces"
            case .rule(let floats): return floats ? "floats: a window rule says float = true" : "tiled: a window rule says float = false"
            case .tiled: return "tiled"
            }
        }
    }

    /// Whether the window floats. A window that cannot be tiled (dialog, sheet, panel, minimized,
    /// full screen) always floats; otherwise the per-window toggle wins over the rules.
    ///
    /// - Parameter attributes: The window's Accessibility attributes; nil when they are not known yet
    func isFloating(_ window: Window, attributes: WindowAttributes?) -> Bool {
        decision(for: window, attributes: attributes).floats
    }

    /// The reason behind `isFloating`
    func decision(for window: Window, attributes: WindowAttributes?) -> Decision {
        if let attributes, !TilingEligibility.isTileable(attributes) { return .notTileable(attributes) }
        if let until = goingOnAllSpaces[window.id], until > now(), !window.isSticky { return .goingOnAllSpaces }
        if let toggled = windowToggles[window.id] { return .toggled(floats: toggled) }
        if let rule = ruleOutcome(window, attributes) { return .rule(floats: rule) }
        return .tiled
    }

    /// Floats the window or arranges it from now on, for this window only, whatever a rule says, until it closes
    func setFloats(_ floats: Bool, for window: Window) {
        windowToggles[window.id] = floats
    }

    /// The app and frame of each toggled window as last listed, and since when a toggled window is no longer listed
    private var toggledPlaces: [Int: (pid: Int, frame: CGRect, goneSince: Date?)] = [:]
    /// The windows listed by the last call of `carryTogglesToTabs`
    private var listed: Set<Int> = []
    /// How long a toggled window that left the list still passes its toggle to a tab appearing in its place
    var tabGrace: TimeInterval = 2

    /// macOS tabs are windows of their own sharing one frame, and only the selected one is listed: a window that
    /// appears where a toggled window of its app stands, or just stood, is one of its tabs and takes its toggle. A new
    /// tab of a floated window floats, and so does a floated tab selected again.
    // macos-behavior: new-tab-listed-over-its-window
    // macos-behavior: next-tab-appears-after-closed-tab-left
    func carryTogglesToTabs(_ windows: [Window]) {
        let ids = Set(windows.map(\.id))
        let now = now()
        toggledPlaces = toggledPlaces.filter { id, place in
            !ids.contains(id) && windowToggles[id] != nil && now.timeIntervalSince(place.goneSince ?? now) < tabGrace
        }.mapValues { (pid: $0.pid, frame: $0.frame, goneSince: $0.goneSince ?? now) }
        for window in windows where windowToggles[window.id] != nil {
            toggledPlaces[window.id] = (pid: window.pid, frame: window.cgFrame, goneSince: nil)
        }
        for window in windows where !listed.contains(window.id) && windowToggles[window.id] == nil {
            let tabOf = toggledPlaces.first { id, place in
                id != window.id && place.pid == window.pid && LayoutManager.isClose(place.frame, window.cgFrame)
            }
            guard let tabOf, let toggle = windowToggles[tabOf.key] else { continue }
            windowToggles[window.id] = toggle
            toggledPlaces[window.id] = (pid: window.pid, frame: window.cgFrame, goneSince: nil)
        }
        listed = ids
    }

    /// Drops the toggles of windows that no longer exist; a toggled window that left the list keeps its toggle while
    /// a tab may still take it (`carryTogglesToTabs`)
    func forgetWindows(except existing: Set<Int>) {
        let passing = Set(toggledPlaces.keys)
        windowToggles = windowToggles.filter { existing.contains($0.key) || passing.contains($0.key) }
        lastFloatingFrames = lastFloatingFrames.filter { existing.contains($0.key) }
        goingOnAllSpaces = goingOnAllSpaces.filter { existing.contains($0.key) && $0.value > now() }
    }
}
