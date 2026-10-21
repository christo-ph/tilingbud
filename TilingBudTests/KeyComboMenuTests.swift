// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyComboMenuTests.swift
//  TilingBudTests
//

import XCTest
import AppKit
@testable import TilingBud

final class KeyComboMenuTests: XCTestCase {

    func testAMenuShowsTheBoundKeys() throws {
        let combo = try XCTUnwrap(KeyCombo.parse("ctrl+alt+s"))
        XCTAssertEqual(combo.menuKey, "s")
        XCTAssertEqual(combo.menuModifiers, [.control, .option])
    }

    func testNamedKeysBecomeTheirMenuCharacters() throws {
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("alt+f5")).menuKey, String(Character(UnicodeScalar(NSF5FunctionKey)!)))
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("alt+left")).menuKey, String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)))
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("alt+space")).menuKey, " ")
    }
}
