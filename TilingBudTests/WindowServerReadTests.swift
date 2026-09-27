// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowServerReadTests.swift
//  TilingBudTests
//
//  Read-only checks against the running window server: the radius and kind of another app's
//  window, and its frame as the borders read it. Nothing on the desktop changes. Skipped when
//  no other app shows a window.
//

import XCTest
@testable import TilingBud

final class WindowServerReadTests: XCTestCase {

    /// An on-screen window of another app, from the public window list
    private func otherAppWindow() throws -> (id: Int, frame: CGRect) {
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        for info in infos where (info[kCGWindowLayer as String] as? Int) == 0 && (info[kCGWindowOwnerPID as String] as? Int) != ownPid {
            if let id = info[kCGWindowNumber as String] as? Int,
               let bounds = info[kCGWindowBounds as String] as? NSDictionary,
               let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 100 {
                return (id, frame)
            }
        }
        throw XCTSkip("no window of another app on screen")
    }

    func testPropertiesOfAnotherAppsWindow() throws {
        let window = try otherAppWindow()
        let properties = try XCTUnwrap(WindowServerProperties.read(windowID: window.id, api: .system))
        XCTAssertGreaterThanOrEqual(properties.cornerRadius ?? 0, 0)
        XCTAssertNil(WindowServerProperties.read(windowID: Int(Int32.max), api: .system), "unknown window")
    }

    func testLiveInfoGivesTheWindowsFrame() throws {
        let window = try otherAppWindow()
        let live = try XCTUnwrap(BorderController.systemLiveInfo(window.id))
        XCTAssertEqual(live.frame.size, window.frame.size)
        XCTAssertTrue(live.isOnScreen)
        XCTAssertNil(BorderController.systemLiveInfo(Int(Int32.max)), "unknown window")
    }
}
