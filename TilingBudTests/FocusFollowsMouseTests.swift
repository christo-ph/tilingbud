// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FocusFollowsMouseTests.swift
//  TilingBudTests
//
//  Tests for which window the pointer gives the focus to, and for `[tiling] focus_follows_mouse`.
//

import XCTest
@testable import TilingBud

final class FocusFollowsMouseTests: XCTestCase {

    private typealias Listed = FocusFollowsMouseTarget.ListedWindow
    private let ownPID = 1

    private func target(_ point: CGPoint, _ listed: [Listed], known: Set<Int> = [10, 20], focused: Int? = 10) -> Int? {
        FocusFollowsMouseTarget.window(at: point, listed: listed, ownPID: ownPID, known: known, focused: focused)
    }

    private let mail = Listed(id: 10, pid: 100, layer: 0, frame: CGRect(x: 0, y: 25, width: 600, height: 600))
    private let safari = Listed(id: 20, pid: 200, layer: 0, frame: CGRect(x: 400, y: 25, width: 600, height: 600))

    func testTheFrontmostWindowUnderThePointerGetsTheFocus() {
        XCTAssertEqual(target(CGPoint(x: 800, y: 300), [mail, safari]), 20)
        XCTAssertEqual(target(CGPoint(x: 500, y: 300), [safari, mail]), 20, "front to back: Safari covers Mail there")
        XCTAssertNil(target(CGPoint(x: 500, y: 300), [mail, safari]), "Mail is in front there and has the focus already")
    }

    func testTheMenuBarTheDockAndMenusTakeThePointer() {
        let menuBar = Listed(id: 1, pid: 50, layer: 24, frame: CGRect(x: 0, y: 0, width: 1000, height: 25))
        let menu = Listed(id: 2, pid: 200, layer: 101, frame: CGRect(x: 700, y: 100, width: 200, height: 300))
        XCTAssertNil(target(CGPoint(x: 800, y: 10), [menuBar, mail, safari]))
        XCTAssertNil(target(CGPoint(x: 800, y: 200), [menu, mail, safari]), "an open menu over Safari")
    }

    func testAWholeDisplayOverlayOnAnotherLayerIsPassedOver() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let notificationCenter = Listed(id: 69, pid: 300, layer: 21, frame: display)
        XCTAssertEqual(FocusFollowsMouseTarget.window(at: CGPoint(x: 800, y: 300), listed: [notificationCenter, safari, mail], ownPID: ownPID,
                                                      known: [10, 20], focused: 10, displays: [display]), 20)
        let panel = Listed(id: 70, pid: 300, layer: 3, frame: CGRect(x: 700, y: 200, width: 200, height: 200))
        XCTAssertNil(FocusFollowsMouseTarget.window(at: CGPoint(x: 800, y: 300), listed: [panel, safari], ownPID: ownPID,
                                                    known: [10, 20], focused: 10, displays: [display]), "a floating panel takes the pointer")
    }

    func testOwnOverlaysArePassedOverAndUnknownWindowsChangeNothing() {
        let border = Listed(id: 3, pid: ownPID, layer: 0, frame: CGRect(x: 395, y: 20, width: 610, height: 610))
        XCTAssertEqual(target(CGPoint(x: 800, y: 300), [border, safari, mail]), 20)
        XCTAssertNil(target(CGPoint(x: 800, y: 300), [safari], known: [10]), "a window TilingBud does not list")
    }

    func testTheModeIsReadFromTheTilingTable() {
        XCTAssertEqual(AppConfig.from(TOMLLite.parse("[tiling]\nfocus_follows_mouse = \"autofocus\"\n")).config.focusFollowsMouse, .autofocus)
        let bad = AppConfig.from(TOMLLite.parse("[tiling]\nfocus_follows_mouse = \"yes\"\n"))
        XCTAssertEqual(bad.config.focusFollowsMouse, .off)
        XCTAssertEqual(bad.issues.map(\.line), [2])
    }
}
