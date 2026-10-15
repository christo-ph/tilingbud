// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutHelpTests.swift
//  TilingBudTests
//
//  Tests for the shortcut tester's lookup and the record of shortcuts that ran.
//

import XCTest
@testable import TilingBud

@MainActor
final class ShortcutHelpTests: XCTestCase {

    private func binding(_ key: String, _ action: Command, line: Int = 1) -> ShortcutBinding {
        ShortcutBinding(combo: KeyCombo.parse(key)!, action: action, line: line, key: key)
    }

    private let left = HeldModifiers(left: .control)
    private let right = HeldModifiers(right: .control)

    func testAPressFindsTheBindingItRuns() {
        let space3 = binding("lctrl+3", .focusSpace(.index(3)))
        let result = ShortcutLookup.result(of: KeyCombo.parse("ctrl+3")!, held: left, bindings: [space3], system: [:])
        XCTAssertEqual(result, .runs(space3))
    }

    func testTheWrongSideFindsNothingAndNamesTheBindingOnTheOtherSide() {
        let space3 = binding("lctrl+3", .focusSpace(.index(3)))
        let other = binding("ctrl+alt+3", .moveWindow(to: .index(3), follow: nil, wholeApp: false, windowID: nil))
        let result = ShortcutLookup.result(of: KeyCombo.parse("ctrl+3")!, held: right, bindings: [other, space3], system: [:])
        XCTAssertEqual(result, .free(closest: [space3, other]), "the same keys on the other side first")
    }

    func testAMacOSShortcutIsNamed() {
        let combo = KeyCombo.parse("ctrl+right")!
        let result = ShortcutLookup.result(of: combo, held: left, bindings: [], system: [combo: "Move right a space"])
        XCTAssertEqual(result, .system("Move right a space"))
    }

    func testShortcutsThatRanAreKeptTheLatestFirst() {
        let center = HotKeyCenter()
        let controller = ShortcutController(center: center, heldModifiers: { HeldModifiers() })
        defer { center.unregisterAll() }
        var reported: [Command] = []
        controller.onRun = { reported.append($0.command!) }
        controller.apply([binding("f14", .balanceSpace), binding("f15", .refresh)])
        center.trigger(KeyCombo.parse("f14")!)
        center.trigger(KeyCombo.parse("f15")!)
        XCTAssertEqual(controller.recentRuns.map(\.binding.command), [.refresh, .balanceSpace])
        XCTAssertEqual(reported, [.balanceSpace, .refresh])
    }

    func testTheSearchFindsUnboundCommandsByTheirWords() {
        let candidates = CommandSearch.candidates(spaceNumbers: [1, 2, 3], bindings: [])
        let found = CommandSearch.matches("swap window", in: candidates, bindings: [])
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(found.allSatisfy { $0.command.text.hasPrefix("window --swap") })
    }

    func testTheSearchFindsCommandsByTheirTextAndTheirKeys() {
        let bindings = [binding("lctrl+3", .focusSpace(.index(3)))]
        let candidates = CommandSearch.candidates(spaceNumbers: [1, 2, 3], bindings: bindings)
        XCTAssertEqual(CommandSearch.matches("space --focus 3", in: candidates, bindings: bindings).map(\.command), [.focusSpace(.index(3))])
        XCTAssertEqual(CommandSearch.matches("lctrl+3", in: candidates, bindings: bindings).map(\.command), [.focusSpace(.index(3))])
    }

    func testEveryCommandIsACandidateOnce() {
        let bindings = [binding("f16", .focusSpace(.index(1))), binding("f17", .doctor)]
        let texts = CommandSearch.candidates(spaceNumbers: [1], bindings: bindings).map(\.command.text)
        XCTAssertEqual(texts.count, Set(texts).count)
        XCTAssertTrue(texts.contains("doctor"), "a command bound in the file is found too")
    }
}
