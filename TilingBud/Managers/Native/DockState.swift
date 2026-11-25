// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DockState.swift
//  TilingBud
//
//  The Dock as TilingBud reads and changes it: where it lies on a display, so a docked
//  control bar runs down to the screen edge beside it, and hiding it, which TilingBud recommends.
//

import AppKit
import ApplicationServices

nonisolated enum DockState {

    /// The Dock's icon row on a display, in window coordinates: the frame of the Dock's `AXList` element. nil while the
    /// Dock is hidden (the row lies outside the screen then), without Accessibility, or when the Dock answers nothing.
    // macos-behavior: dock-ax-list-frame
    static func frame(onDisplay display: CGRect) -> CGRect? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success,
              let elements = children as? [AXUIElement] else { return nil }
        for element in elements where string(element, kAXRoleAttribute) == kAXListRole {
            guard let origin = point(element, kAXPositionAttribute), let size = size(element, kAXSizeAttribute) else { continue }
            let onDisplay = CGRect(origin: origin, size: size).intersection(display)
            return onDisplay.isNull || onDisplay.isEmpty ? nil : onDisplay
        }
        return nil
    }

    /// Switches "Automatically hide and show the Dock" on. The Dock reads its preferences only when it starts, so it is
    /// started again (it comes back at once); no permission is asked for
    // macos-behavior: dock-autohide-needs-dock-restart
    static func hide() {
        CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanTrue, "com.apple.dock" as CFString)
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.forceTerminate()
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?, point = CGPoint.zero
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }
}
