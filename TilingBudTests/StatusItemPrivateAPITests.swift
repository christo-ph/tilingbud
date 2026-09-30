// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StatusItemPrivateAPITests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

@MainActor
final class StatusItemPrivateAPITests: XCTestCase {

    private func makeWindow() -> FakeStatusBarWindow {
        FakeStatusBarWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 22), styleMask: .borderless,
                            backing: .buffered, defer: true)
    }

    func testACopyKeepsItsOwnLengthWhenTheItemsLengthIsCopiedIn() {
        let window = makeWindow()
        XCTAssertEqual(StatusItemPrivateAPI.setOwnLength(80, ofCopyWindow: window), .grew, "a first own length counts as grown")
        window.setDefaultItemLength(400)
        XCTAssertEqual(window.lengths.last, 80, "AppKit's copy of the item's length is replaced by the copy's own")
        XCTAssertEqual(StatusItemPrivateAPI.setOwnLength(80, ofCopyWindow: window), .unchanged)
        XCTAssertEqual(StatusItemPrivateAPI.setOwnLength(60, ofCopyWindow: window), .shrank)
        XCTAssertEqual(StatusItemPrivateAPI.setOwnLength(120, ofCopyWindow: window), .grew)
        XCTAssertEqual(window.lengths.last, 120)
    }

    func testAWindowWithoutOwnLengthGetsTheLengthItIsGiven() {
        let copy = makeWindow()
        _ = StatusItemPrivateAPI.setOwnLength(80, ofCopyWindow: copy)
        let other = makeWindow()
        other.setDefaultItemLength(400)
        XCTAssertEqual(other.lengths, [400])
    }

    func testAnOrdinaryWindowIsNotSupported() {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        XCTAssertEqual(StatusItemPrivateAPI.setOwnLength(80, ofCopyWindow: window), .unsupported)
    }

    func testAWindowWithoutACopyHasNoAssignedDisplay() {
        XCTAssertNil(StatusItemPrivateAPI.displayIdentifier(ofCopyWindow: makeWindow()))
    }
}

/// Stands in for AppKit's status item window, which the copies' lengths go through
private final class FakeStatusBarWindow: NSWindow {
    private(set) var lengths: [CGFloat] = []

    @objc(setDefaultItemLength:)
    dynamic func setDefaultItemLength(_ length: CGFloat) {
        lengths.append(length)
    }
}
