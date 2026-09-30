// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StatusItemCopiesTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

@MainActor
final class StatusItemCopiesTests: XCTestCase {

    private func makeCopies() -> StatusItemCopies {
        StatusItemCopies(itemView: MenuBarStatusView(frame: .zero)) { MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 200, height: 22)) }
    }

    func testTheCopiesAreUnverifiedUntilAppKitAsksForAView() {
        let copies = makeCopies()
        XCTAssertFalse(copies.isVerified)
        XCTAssertEqual(copies.views.count, 1, "only the item's view")
    }

    func testEveryCopyGetsAnOwnView() {
        let copies = makeCopies()
        let first = copies.createCopyView(of: NSObject())
        let second = copies.createCopyView(of: NSObject())
        XCTAssertTrue(copies.isVerified)
        XCTAssertFalse(first === second)
        XCTAssertEqual(copies.views.count, 3)
        XCTAssertTrue(copies.views.first === copies.itemView, "the item's view comes first")
    }

    func testAViewWithoutWindowHasNoDisplay() throws {
        let copies = makeCopies()
        let copy = try XCTUnwrap(copies.createCopyView(of: NSObject()) as? MenuBarStatusView)
        XCTAssertNil(copies.displayIdentifier(of: copy))
        XCTAssertNil(copies.displayIdentifier(of: copies.itemView))
    }

    func testAViewOnAScreenIsOnThatScreensDisplay() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let copies = makeCopies()
        let copy = try XCTUnwrap(copies.createCopyView(of: NSObject()) as? MenuBarStatusView)
        let window = NSWindow(contentRect: NSRect(x: screen.frame.midX, y: screen.frame.midY, width: 100, height: 22),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = copy
        XCTAssertEqual(copies.displayIdentifier(of: copy), DisplayFacts(screen: screen)?.uuid,
                       "a copy that took the item's place is placed by its frame, not by the lagging identifier")
    }
}
