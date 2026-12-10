// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MacOSVersionProfile.swift
//  TilingBud
//
//  What is known about particular macOS versions, in one place. A profile may only set
//  the order in which mechanisms are tried (to skip a verification timeout where one is
//  known not to work) and version-specific parameters (event payloads, timings). It never
//  decides that a mechanism works: every one is still verified on the running system. A
//  version outside every known range, such as a future release, gets the default profile.
//
//  Findings behind each range: docs/macos-compatibility.md in this repository.
//

import Foundation

/// Version and build of the running macOS.
nonisolated struct MacOSVersion: Equatable, Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    /// Build string such as "25G83" (from `kern.osversion`), nil if unreadable
    let build: String?

    init(major: Int, minor: Int, patch: Int = 0, build: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.build = build
    }

    /// "26.6.2 (25G83)"
    var description: String {
        let number = "\(major).\(minor).\(patch)"
        return build.map { "\(number) (\($0))" } ?? number
    }

    static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    static func == (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) == (rhs.major, rhs.minor, rhs.patch)
    }

    /// The running system.
    static let current: MacOSVersion = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return MacOSVersion(
            major: version.majorVersion, minor: version.minorVersion, patch: version.patchVersion,
            build: readBuild())
    }()

    private static func readBuild() -> String? {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

/// Ways of moving a window to another space.
nonisolated enum WindowMoveStrategyKind: String, CaseIterable {
    /// The window server's bridged move operation: instant and invisible
    case bridgedOperation

    /// Hold the window at its title bar while "Move left/right a space" switches: visible, about 1 s
    case dragDuringSwitch

    /// Assign the app to the space and release the assignment: instant and invisible, but moves every window of the
    /// app, so it is tried only when all of them go (never part of a profile's order)
    case processAssignment

    /// The kinds that move single windows: the ones a profile orders
    static let singleWindowKinds: [WindowMoveStrategyKind] = allCases.filter { $0 != .processAssignment }

    var code: DiagnosticCode {
        switch self {
        case .bridgedOperation: return .moveBridged
        case .dragDuringSwitch: return .moveDrag
        case .processAssignment: return .moveProcessAssignment
        }
    }
}

/// Ways of asking for a permission, in the order of preference of the default profile.
nonisolated enum PermissionRequestMechanism: String, CaseIterable {
    /// The system's own dialog (`AXIsProcessTrustedWithOptions` with the prompt key, `CGRequestScreenCaptureAccess`),
    /// verified by a dialog window that appears (`PermissionDialogWatch`)
    case systemDialog

    /// TilingBud opens the list in System Settings and its guide panel shows how to add TilingBud with "+"
    case guidedGrant
}

/// The list of Privacy & Security that holds the grant to control other apps, as System Settings names it
nonisolated enum AccessibilityList: Equatable {
    /// "Accessibility": TilingBud is switched on in the list (26)
    case accessibility
    /// "Device Control and Data Access": TilingBud is switched on in the list (27.0 to 27.2)
    case deviceControlAndDataAccess
    /// "System & App Protection Override": TilingBud is added with "+" and "Override System Protections" (from 27.3)
    case systemAndAppProtectionOverride
}

/// Hints for one range of macOS versions.
nonisolated struct MacOSVersionProfile: Equatable {
    /// Human-readable name of the range, for the log
    let name: String

    /// Versions the profile applies to: `lowerBound` inclusive, `upperBound` exclusive
    let versions: Range<MacOSVersion>?

    /// Order in which the move strategies for single windows are tried
    let moveStrategyOrder: [WindowMoveStrategyKind]

    /// Whether the synthetic Dock swipe needs the extra IOHID payload to be accepted
    let swipeCarriesIOHIDPayload: Bool

    /// Pauses and timeouts of the drag building blocks
    var dragTiming: DragTiming = .standard

    /// Ways of switching spaces while a window is held, in the order they are tried
    var heldSwitchOrder: [HeldSpaceSwitch] = [.desktopShortcut, .stepShortcuts]

    /// Ways of switching spaces, in the order they are tried. Focusing a window of the target
    /// jumps there directly (verified on 26.6.2); the swipe passes every space in between there.
    var spaceSwitchOrder: [SpaceSwitchMechanism] = [.windowFocus, .helperWindow, .dockSwipe, .desktopShortcut]

    /// Ways of asking for a permission, in the order they are tried. Each is still verified: the dialog counts only when
    /// its window appears.
    var permissionRequestOrder: [PermissionRequestMechanism] = [.systemDialog, .guidedGrant]

    /// Where System Settings lists the grant to control other apps
    var accessibilityList: AccessibilityList = .accessibility

    /// Whether switches start with the Dock swipe: then a window on another space is focused after its space is shown
    var switchesBySwipeFirst: Bool { spaceSwitchOrder.first == .dockSwipe }

    /// Whether a window goes to another Mission Control space by a visible drag first, as macOS refuses the direct move
    var movesWindowsByDragFirst: Bool { moveStrategyOrder.first == .dragDuringSwitch }

    /// Used for every version no range covers, including future ones. Follows the newest known
    /// version (27.3), which needs the swipe payload. The swipe switches in a short moment on 27.0.1 (26A434, SIP on),
    /// focusing a window slides the full 0.45 s, so it comes first. From 27.3 an app cannot show the permission dialog
    /// (26C5047e: no window, the app is not listed), so the guided grant comes first, and WindowManager rejects the
    /// bridged move from other apps (26C5047e, 26C5056a), so the drag comes first; the bridged move stays verified per
    /// session and is used again where it works.
    // macos-behavior: dock-swipe-iohid-payload
    static let standard = MacOSVersionProfile(
        name: "default", versions: nil, moveStrategyOrder: [.dragDuringSwitch, .bridgedOperation],
        swipeCarriesIOHIDPayload: true, spaceSwitchOrder: [.dockSwipe, .windowFocus, .helperWindow, .desktopShortcut],
        permissionRequestOrder: [.guidedGrant, .systemDialog], accessibilityList: .systemAndAppProtectionOverride)

    /// Ranges with findings. The Dock takes the plain swipe on 26. The bridged operation moves windows on
    /// 26.6.2 (25G83) with SIP on (2026-09-29), so both versions try it first.
    static let known: [MacOSVersionProfile] = [
        MacOSVersionProfile(
            name: "macOS 26",
            versions: MacOSVersion(major: 26, minor: 0)..<MacOSVersion(major: 27, minor: 0),
            moveStrategyOrder: [.bridgedOperation, .dragDuringSwitch],
            swipeCarriesIOHIDPayload: false),
        // As the default, but these versions still show the permission dialog and take the bridged move
        MacOSVersionProfile(
            name: "macOS 27.0 to 27.2",
            versions: MacOSVersion(major: 27, minor: 0)..<MacOSVersion(major: 27, minor: 3),
            moveStrategyOrder: [.bridgedOperation, .dragDuringSwitch],
            swipeCarriesIOHIDPayload: standard.swipeCarriesIOHIDPayload,
            dragTiming: standard.dragTiming,
            heldSwitchOrder: standard.heldSwitchOrder,
            spaceSwitchOrder: standard.spaceSwitchOrder,
            permissionRequestOrder: [.systemDialog, .guidedGrant], accessibilityList: .deviceControlAndDataAccess)
    ]

    /// The profile of the running system.
    static let current = profile(for: .current)

    /// The profile for a version: the first known range that contains it, else the default.
    static func profile(for version: MacOSVersion, known: [MacOSVersionProfile] = known) -> MacOSVersionProfile {
        known.first { $0.versions?.contains(version) == true } ?? standard
    }
}
