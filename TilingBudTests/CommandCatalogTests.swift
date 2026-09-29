// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandCatalogTests.swift
//  TilingBudTests
//
//  The commands Settings offers to bind parse back to themselves, and the recommended set leaves keys in use alone.
//

import XCTest
@testable import TilingBud

@MainActor
final class CommandCatalogTests: XCTestCase {

    func testEveryChoiceIsACommandTheParserAccepts() throws {
        var count = 0
        for entry in CommandCatalog.entries {
            XCTAssertFalse(entry.choices.isEmpty, entry.title)
            for choice in entry.choices {
                XCTAssertEqual(try CommandParser.parse(choice.command.text), choice.command, "\(entry.title) \(choice.label): \(choice.command.text)")
                XCTAssertFalse(choice.command.title.isEmpty)
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 60)
    }

    func testTheRecommendedSetKeepsKeysInUseAndNamesTheirAction() throws {
        let inUse = ShortcutBinding(combo: try XCTUnwrap(KeyCombo.parse("lalt+h")), action: .balanceSpace, line: 1)
        let alreadyThere = ShortcutBinding(combo: try XCTUnwrap(KeyCombo.parse("lalt+l")), action: .focusWindow(.direction(.east)), line: 2)
        let plan = CommandCatalog.recommendedPlan(existing: [inUse, alreadyThere])
        XCTAssertEqual(plan.skipped.map(\.combo.description), ["lalt+h"])
        XCTAssertEqual(plan.skipped.first?.holder, .command(.balanceSpace))
        XCTAssertEqual(plan.add.count, CommandCatalog.recommended.count - 2, "the conflict and the one that exists already are left out")
        XCTAssertFalse(plan.add.contains { $0.combo.description == "lalt+l" })
    }

    func testTheRecommendedKeysAreValidAndDistinct() {
        let combos = CommandCatalog.recommended.compactMap { KeyCombo.parse($0.keys) }
        XCTAssertEqual(combos.count, CommandCatalog.recommended.count)
        XCTAssertEqual(Set(combos).count, combos.count)
    }
}
