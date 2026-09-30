// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveMenuBarSpaceProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_MENU_BAR_SPACE=1): writes what the menu bars offer to /tmp/tilingbud_menu_bar_space.txt.
//  Reads Accessibility only, changes nothing: per display the
//  frame of every status item `MenuBarAgent` lists (with the app it belongs to) and the frames of the frontmost app's
//  menus. Run it once with the item shown everywhere and once where a display hides it.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveMenuBarSpaceProbe: XCTestCase {

    func testWriteWhatEveryMenuBarOffers() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MENU_BAR_SPACE"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_MENU_BAR_SPACE=1")
        var lines: [String] = []
        for screen in NSScreen.screens {
            lines.append("display \(screen.localizedName): frame \(NSStringFromRect(screen.frame)), "
                         + "safe area \(screen.safeAreaInsets.top) pt, auxiliary left \(screen.auxiliaryTopLeftArea.map(NSStringFromRect) ?? "-") "
                         + "right \(screen.auxiliaryTopRightArea.map(NSStringFromRect) ?? "-")")
        }

        if let agent = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "MenuBarAgent" }) {
            for (number, menuBar) in children(of: AXUIElementCreateApplication(agent.processIdentifier)).enumerated() {
                lines.append("MenuBarAgent window \(number + 1): \(frame(of: menuBar).map(NSStringFromRect) ?? "no frame")")
                for entry in children(of: menuBar) {
                    let owners = children(of: entry).compactMap { child -> String? in
                        var pid: pid_t = 0
                        guard AXUIElementGetPid(child, &pid) == .success else { return nil }
                        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
                    }
                    lines.append("  \(frame(of: entry).map(NSStringFromRect) ?? "no frame")  \(owners.joined(separator: ", "))  "
                                 + "\(string(of: entry, kAXDescriptionAttribute) ?? "")")
                }
            }
        } else {
            lines.append("no MenuBarAgent running")
        }

        if let front = NSWorkspace.shared.frontmostApplication {
            var menuBar: CFTypeRef?
            let app = AXUIElementCreateApplication(front.processIdentifier)
            if AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &menuBar) == .success, let menuBar {
                let menus = children(of: menuBar as! AXUIElement)
                lines.append("menus of \(front.localizedName ?? "?"): "
                             + menus.map { "\(string(of: $0, kAXTitleAttribute) ?? "?") \(frame(of: $0).map(NSStringFromRect) ?? "-")" }.joined(separator: ", "))
            }
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_menu_bar_space.txt")
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func string(of element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}
