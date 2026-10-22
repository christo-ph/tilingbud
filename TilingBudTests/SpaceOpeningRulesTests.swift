// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceOpeningRulesTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class SpaceOpeningRulesTests: XCTestCase {
    private func space(_ id: Int, index: Int, display: Int, position: Int) -> Space {
        var space = Space(id: id, index: index, label: "", type: .bsp, display: display, hasFocus: false, isVisible: false)
        space.displayPosition = position
        return space
    }

    private func rules(_ text: String) -> [WindowRule] {
        AppConfig.from(TOMLLite.parse(text)).config.rules
    }

    func testTheRulesThatReachASpaceAndWhichOfThemArePlain() {
        let comm = space(8, index: 8, display: 2, position: 2)
        let all = rules("""
        [[rule]]
        app = "Mail"
        space = "Chat"

        [[rule]]
        app = "Messages"
        space = 2
        display = 2
        float = true

        [[rule]]
        app = "Music"
        space = 5

        [[rule]]
        app = "VLC"
        float = true
        """)
        // Names and numbers resolved as the rule engine would: Comm and display 2's second space are space 8
        let found = SpaceOpeningRules.rules(all, reaching: comm) { rule in
            switch rule.space {
            case .name("Chat")?: comm
            case .index(2)? where rule.display == .number(2): comm
            default: nil
            }
        }
        XCTAssertEqual(found.compactMap(\.app), ["Mail", "Messages"])
        XCTAssertEqual(found.map(SpaceOpeningRules.isPlain), [true, false], "Messages also floats: changed under Apps")
    }

    func testANewRuleAppendsTheSpacesEntriesToTheApp() {
        let byName = SpaceOpeningRules.newRule(app: "Mail", target: [("space", .string("Chat"))])
        XCTAssertEqual(byName.map(\.key), ["app", "space"])
        XCTAssertEqual(byName.map(\.value), [.string("Mail"), .string("Chat")])
    }
}

final class WindowTitlePartTests: XCTestCase {
    func testATitleSplitsAtTheSeparatorsAppsUse() {
        XCTAssertEqual(SpaceOpeningRules.titleParts("main.swift — my-app — Visual Studio Code"), ["main.swift", "my-app", "Visual Studio Code"])
        XCTAssertEqual(SpaceOpeningRules.titleParts("Inbox - work@example.com | Outlook"), ["Inbox", "work@example.com", "Outlook"])
        XCTAssertEqual(SpaceOpeningRules.titleParts("my-app"), ["my-app"], "a hyphen inside a word is no separator")
    }

    func testANewRuleCanMatchAPartOfTheTitle() {
        let comm = Space(id: 8, index: 8, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: false)
        let rule = SpaceOpeningRules.newRule(app: "Code", title: "my-app", target: [("space", .string("Dev"))])
        XCTAssertEqual(rule.map(\.key), ["app", "title", "space"])
    }
}
