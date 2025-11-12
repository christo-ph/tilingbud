// SPDX-License-Identifier: GPL-3.0-or-later
//
//  Capabilities.swift
//  TilingBud
//
//  Describes which features TilingBud can provide on the running
//  system, and which permissions they depend on. Private system interfaces can
//  disappear between macOS releases, so every feature reports its own status
//  instead of TilingBud as a whole being "available" or not.
//

import Foundation

/// A feature TilingBud may or may not provide on the running system.
internal enum Capability: String, CaseIterable, Codable {
    /// Listing real Mission Control spaces per display
    case spaceListing

    /// Mapping windows to the space they live on
    case windowSpaceMapping

    /// Focusing a window (including on other spaces)
    case focus

    /// Placing windows at exact frames and applying layouts
    case tiling

    /// Moving a window to another space
    case windowMove

    /// Switching to a space by index
    case spaceSwitching

    /// Creating, destroying and reordering spaces
    case spaceManagement

    /// Window properties for rules: always on top, on all spaces
    case windowProperties

    /// Drawing borders around windows
    case borders

    /// Receiving global keyboard shortcuts
    case shortcuts

    /// Scrolling the row of a `scroll` space by a trackpad swipe or the scroll wheel with a key held
    case rowSwipe

    /// Human-readable name for UI and logs
    var displayName: String { String(localized: displayNameText) }

    var displayNameText: LocalizedStringResource {
        switch self {
        case .spaceListing: return "Show spaces"
        case .windowSpaceMapping: return "Show the windows of each space"
        case .focus: return "Focus windows"
        case .tiling: return "Tile windows"
        case .windowMove: return "Move windows to other spaces"
        case .spaceSwitching: return "Switch spaces"
        case .spaceManagement: return "Add and remove spaces"
        case .windowProperties: return "Always on top and assigned to all spaces"
        case .borders: return "Window borders"
        case .shortcuts: return "Keyboard shortcuts"
        case .rowSwipe: return "Scroll rows by swipe"
        }
    }

    /// What the user can do with macOS itself while the feature is not available
    var workaround: LocalizedStringResource {
        switch self {
        case .spaceListing: return "Mission Control still shows your spaces"
        case .windowSpaceMapping: return "Mission Control shows which windows are on which space"
        case .focus: return "Click a window or use Command-Tab to bring it forward"
        case .tiling: return "Arrange windows by hand or with Window > Move & Resize"
        case .windowMove: return "Drag a window to another space in Mission Control"
        case .spaceSwitching: return "Switch spaces with Control and the arrow keys or in Mission Control"
        case .spaceManagement: return "Use Mission Control to add, remove and order your spaces"
        case .windowProperties: return "Put an app on all desktops from its Dock icon: Options > All Desktops"
        case .borders: return "Windows are shown without a border"
        case .shortcuts: return "Use the menu bar menu or the tilingbud command instead"
        case .rowSwipe: return "Move through a scroll row with the column commands or their shortcuts"
        }
    }
}

/// Whether the mechanism behind an available capability was seen working on the running system.
nonisolated internal enum CapabilityVerification: String, Equatable {
    /// The capability uses only public, documented behavior; nothing to verify
    case notRequired

    /// Depends on private or undocumented behavior and has not been exercised since launch
    case unverified

    /// An operation using the current mechanism was observed to have the intended effect
    case verified
}

/// Availability of a single capability on the running system. The interface shows only whether it works and, where
/// the user can change it, the `advice`; how it works or why not is a `DiagnosticCode` for the log and
/// `tilingbud doctor`.
nonisolated internal enum CapabilityStatus: Equatable {
    /// Works, or is expected to work. `mechanism` says how, when there are alternatives; `verification` says whether
    /// that mechanism was seen working since launch.
    case available(mechanism: DiagnosticCode? = nil, verification: CapabilityVerification = .notRequired)

    /// Does not work. `detail` adds what was observed (English, for support); `advice` says what the user can do,
    /// in the user's terms, and is nil when nothing can be done (a macOS change).
    case unavailable(code: DiagnosticCode, detail: String? = nil, advice: LocalizedStringResource? = nil)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    /// The code: how it works, or why not
    var code: DiagnosticCode? {
        switch self {
        case .available(let mechanism, _): return mechanism
        case .unavailable(let code, _, _): return code
        }
    }

    /// What the user can do about a missing feature; nil when it is available or nothing can be done
    var advice: LocalizedStringResource? {
        if case .unavailable(_, _, let advice) = self { return advice }
        return nil
    }

    /// Why it does not work, for the log and support: code and detail; nil when available
    var reason: String? {
        guard case .unavailable(let code, let detail, _) = self else { return nil }
        return detail.map { "\(code.rawValue): \($0)" } ?? code.rawValue
    }

    /// Verification state when available, nil otherwise.
    var verification: CapabilityVerification? {
        if case .available(_, let verification) = self { return verification }
        return nil
    }

    /// One line for the log and `tilingbud doctor`: the mechanism with its verification state, or the reason
    var summary: String {
        switch self {
        case .available(let mechanism, let verification):
            let name = mechanism?.rawValue ?? "available"
            switch verification {
            case .notRequired: return name
            case .unverified: return "\(name) (not yet verified)"
            case .verified: return "\(name) (verified)"
            }
        case .unavailable:
            return reason ?? ""
        }
    }

    static func == (lhs: CapabilityStatus, rhs: CapabilityStatus) -> Bool {
        switch (lhs, rhs) {
        case let (.available(a, va), .available(b, vb)): return a == b && va == vb
        case let (.unavailable(a, da, aa), .unavailable(b, db, ab)): return a == b && da == db && aa?.english == ab?.english
        default: return false
        }
    }
}

/// System permissions the backend may need.
internal enum Permission: String, CaseIterable, Codable {
    /// Accessibility: window control, focus, posting input events
    case accessibility

    /// Screen Recording: titles of other apps' windows from the window server (optional; Accessibility is the slower fallback)
    case screenRecording

    /// Input Monitoring: receiving global shortcuts (to be confirmed for the chosen mechanism)
    case inputMonitoring

    var displayName: String {
        switch self {
        case .accessibility, .screenRecording, .inputMonitoring: return String(localized: displayNameText)
        }
    }

    var displayNameText: LocalizedStringResource {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .inputMonitoring: return "Input Monitoring"
        }
    }
}

