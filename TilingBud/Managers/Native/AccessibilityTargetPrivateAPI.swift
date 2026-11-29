// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AccessibilityTargetPrivateAPI.swift
//  TilingBud
//
//  The target-app option of `AXIsProcessTrustedWithOptions`. Since 27.3 control of
//  other apps can be given for some apps only, and plain `AXIsProcessTrusted()` is true as soon as one app is chosen; the
//  option set to "all apps" tells a full grant from a limited one. The two constants are not in the 27.2 SDK, so they are
//  looked up at runtime. Nothing else in the app looks them up.
//

import ApplicationServices
import Foundation

// macos-behavior: accessibility-target-all-apps
nonisolated enum AccessibilityTargetPrivateAPI {
    /// The option key: the bundle identifier of the app to be controlled
    private static let optionSymbol = "kAXTrustedCheckOptionTargetBundleIdentifier"
    /// Its value for every app (`*`)
    private static let allAppsSymbol = "kAXTrustedCheckTargetAllApplications"

    /// Whether this process may control every app; nil when the option is missing (then macOS has no limited grant)
    static func isTrustedForAllApps() -> Bool? {
        guard let option = string(optionSymbol), let allApps = string(allAppsSymbol) else { return nil }
        return AXIsProcessTrustedWithOptions([option: allApps] as CFDictionary)
    }

    /// A `CFStringRef` constant exported by ApplicationServices; nil when missing or not a string
    private static func string(_ symbol: String) -> CFString? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol),
              let pointer = address.load(as: UnsafeRawPointer?.self) else { return nil }
        let object = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
        guard CFGetTypeID(object) == CFStringGetTypeID() else { return nil }
        return unsafeBitCast(object, to: CFString.self)
    }
}
