// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveSettingsRenderProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_RENDER_SETTINGS=1): draws every Settings page into /tmp/tilingbud_settings_<page>.png,
//  to look at the window without a screen capture. Touches no file and no window on screen.
//

import XCTest
import SwiftUI
@testable import TilingBud

@MainActor
final class LiveSettingsRenderProbe: XCTestCase {

    func testRenderEveryPage() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_RENDER_SETTINGS"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_RENDER_SETTINGS=1")
        let requirements = RequirementsModel(permissions: PermissionMonitor(), needs: { SystemRequirements.fixedNeeds },
                                             isShortcutEnabled: { _ in true }, isSettingSet: { _ in true })
        // The standard icon style, in the argument domain only (nothing is written)
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(arguments.merging(["AppleIconAppearanceTheme": "Regular"]) { $1 }, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        for scheme in [ColorScheme.light, .dark] {
            let sheet = HStack(spacing: 12) {
                ForEach(SettingsPage.allCases) { page in
                    VStack { SettingsIcon(page: page, size: 20); SettingsIcon(page: page, size: 64) }
                }
            }
            .padding(20)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.96))
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/tmp/tilingbud_settings_icons_\(scheme == .dark ? "dark" : "light").png"))
        }
        for page in SettingsPage.allCases {
            let navigation = SettingsNavigation()
            navigation.page = page
            let view = SettingsView(requirements: requirements, navigation: navigation)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/tmp/tilingbud_settings_\(page.rawValue).png"))
        }
    }
}
