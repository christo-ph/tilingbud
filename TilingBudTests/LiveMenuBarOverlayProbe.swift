// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveMenuBarOverlayProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_MENU_BAR_OVERLAY=1): puts an own small window into the menu bar strip of every
//  display for 30 s (SketchyBar's "topmost" way, public API), each with its own text, to see whether a bar per display
//  stays above the menu bar across space switches and app menus. The user looks at both menu bars.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveMenuBarOverlayProbe: XCTestCase {

    func testOwnBarInTheMenuBarOfEachDisplay() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MENU_BAR_OVERLAY"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_MENU_BAR_OVERLAY=1: shows a label in every menu bar for 30 s")
        let colors: [NSColor] = [.systemOrange, .systemTeal, .systemPink]
        var panels: [NSPanel] = []
        var lines: [String] = []
        for (number, screen) in NSScreen.screens.enumerated() {
            let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
            let height = max(menuBarHeight, NSStatusBar.system.thickness)
            let frame = NSRect(x: screen.frame.midX - 110, y: screen.frame.maxY - height, width: 220, height: height)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.backgroundColor = colors[number % colors.count]
            let label = NSTextField(labelWithString: "Monitor \(number + 1) · \(screen.localizedName)")
            label.frame = NSRect(x: 8, y: (height - 16) / 2, width: 204, height: 16)
            label.textColor = .black
            panel.contentView?.addSubview(label)
            panel.orderFrontRegardless()
            panels.append(panel)
            lines.append("Monitor \(number + 1) \(screen.localizedName): menu bar height \(menuBarHeight), panel \(frame), window \(panel.windowNumber)")
        }
        try await Task.sleep(for: .seconds(1))
        let onScreen = Set((CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? Int })
        lines.append("on screen: " + panels.map { "\($0.windowNumber): \(onScreen.contains($0.windowNumber))" }.joined(separator: ", "))
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_menu_bar_overlay.txt")
        try await Task.sleep(for: .seconds(29))
        panels.forEach { $0.orderOut(nil) }
    }
}
