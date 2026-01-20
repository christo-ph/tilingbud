// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TOMLLiteTests.swift
//  TilingBudTests
//
//  Tests for the TOML subset parser, including malformed input.
//

import XCTest
@testable import TilingBud

final class TOMLLiteTests: XCTestCase {

    func testParsesValuesOfEveryType() {
        let document = TOMLLite.parse("""
        name = "TilingBud"
        count = 12
        ratio = 0.5
        big = 1_000
        enabled = true
        off = false
        apps = ["Safari", 'Mail']
        """)
        XCTAssertTrue(document.issues.isEmpty, "\(document.issues)")
        let root = document.table("")
        XCTAssertEqual(root?.value("name"), .string("TilingBud"))
        XCTAssertEqual(root?.value("count"), .integer(12))
        XCTAssertEqual(root?.value("ratio"), .double(0.5))
        XCTAssertEqual(root?.value("big"), .integer(1000))
        XCTAssertEqual(root?.value("enabled"), .bool(true))
        XCTAssertEqual(root?.value("off"), .bool(false))
        XCTAssertEqual(root?.value("apps")?.stringArray, ["Safari", "Mail"])
    }

    func testCommentsAreIgnoredButNotInsideStrings() {
        let document = TOMLLite.parse("""
        # a full line comment
        key = "value # not a comment"   # a trailing comment
        other = 3 # another
        """)
        XCTAssertTrue(document.issues.isEmpty)
        XCTAssertEqual(document.table("")?.value("key"), .string("value # not a comment"))
        XCTAssertEqual(document.table("")?.value("other"), .integer(3))
    }

    func testTablesAndArrayTables() {
        let document = TOMLLite.parse("""
        name = "desk"
        [tiling]
        inner_gap = 8
        [[rule]]
        app = "Slack"
        space = 3
        [[rule]]
        app = "Mail"
        """)
        XCTAssertEqual(document.table("")?.value("name"), .string("desk"))
        XCTAssertEqual(document.table("tiling")?.value("inner_gap"), .integer(8))
        let rules = document.arrayTables("rule")
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0].value("app"), .string("Slack"))
        XCTAssertEqual(rules[1].value("app"), .string("Mail"))
        XCTAssertNil(rules[1].value("space"))
    }

    func testQuotedAndNumericKeys() {
        let document = TOMLLite.parse("""
        [shortcuts]
        "ctrl+alt+1" = "space --focus 1"
        [labels]
        1 = "Dev"
        """)
        XCTAssertEqual(document.table("shortcuts")?.value("ctrl+alt+1"), .string("space --focus 1"))
        XCTAssertEqual(document.table("labels")?.value("1"), .string("Dev"))
    }

    func testMultiLineArray() {
        let document = TOMLLite.parse("""
        apps = [
          "One",   # first
          "Two",
        ]
        after = 1
        """)
        XCTAssertTrue(document.issues.isEmpty, "\(document.issues)")
        XCTAssertEqual(document.table("")?.value("apps")?.stringArray, ["One", "Two"])
        XCTAssertEqual(document.table("")?.value("after"), .integer(1))
    }

    func testStringEscapes() {
        let document = TOMLLite.parse(#"text = "a\"b\\c\td""#)
        XCTAssertEqual(document.table("")?.value("text"), .string("a\"b\\c\td"))
    }

    func testEmptyInputAndBlankLines() {
        XCTAssertTrue(TOMLLite.parse("").issues.isEmpty)
        XCTAssertTrue(TOMLLite.parse("\n\n   \n").issues.isEmpty)
    }

    // MARK: - Errors keep the valid lines

    func testMalformedLinesAreReportedWithTheirLineNumberAndOthersSurvive() {
        let document = TOMLLite.parse("""
        good = 1
        this is not valid
        also_good = "yes"
        broken = "unterminated
        last = 2
        """)
        XCTAssertEqual(document.issues.map(\.line), [2, 4])
        XCTAssertEqual(document.table("")?.value("good"), .integer(1))
        XCTAssertEqual(document.table("")?.value("also_good"), .string("yes"))
        XCTAssertEqual(document.table("")?.value("last"), .integer(2))
    }

    func testUnsupportedConstructsAreReportedNotMisread() {
        let document = TOMLLite.parse("""
        stamp = 2026-09-24
        broken = { a = 1
        """)
        XCTAssertEqual(document.issues.map(\.line), [1, 2])
        XCTAssertTrue(document.issues[1].message.contains("unterminated inline table"), document.issues[1].message)
        XCTAssertNil(document.table("")?.value("broken"))
    }

    func testInlineTablesAlsoInsideArrays() {
        let document = TOMLLite.parse("""
        a = { run = "x, y", pass = true, apps = ["A", "B"] }
        b = ["one", { run = "two" },
             "three"]
        c = { a = 1, a = 2 }
        """)
        XCTAssertEqual(document.table("")?.value("a"), .table(["run": .string("x, y"), "pass": .bool(true), "apps": .array([.string("A"), .string("B")])]))
        XCTAssertEqual(document.table("")?.value("b"), .array([.string("one"), .table(["run": .string("two")]), .string("three")]))
        XCTAssertEqual(document.issues.map(\.line), [4])
    }

    func testDuplicateKeyAndDuplicateTable() {
        let document = TOMLLite.parse("""
        a = 1
        a = 2
        [t]
        x = 1
        [t]
        y = 2
        """)
        XCTAssertEqual(document.issues.map(\.line), [2, 5])
        XCTAssertEqual(document.table("")?.value("a"), .integer(1), "the first value stays")
        XCTAssertEqual(document.table("t")?.value("x"), .integer(1))
        XCTAssertNil(document.table("t")?.value("y"), "content of a duplicate table is skipped")
    }

    func testMalformedHeaders() {
        let document = TOMLLite.parse("""
        [unclosed
        [[also unclosed]
        [bad name!]
        """)
        XCTAssertEqual(document.issues.count, 3)
    }

    func testIssueDescriptionContainsTheLine() {
        XCTAssertEqual(ConfigIssue(line: 7, message: "oops").description, "line 7: oops")
        XCTAssertEqual(ConfigIssue(line: nil, message: "oops").description, "oops")
    }
}
