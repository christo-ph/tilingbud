// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RecommendedSettingsTests.swift
//  TilingBudTests
//
//  The recommended settings the setup assistant writes: what each group changes, the swipe beside
//  the fingers macOS takes, rules and keys already there left alone, stand-ins only with several displays.
//

import XCTest
@testable import TilingBud

@MainActor
final class RecommendedSettingsTests: XCTestCase {

    private func context(fingers: Set<Int> = [], displays: Int = 1, shortcuts: [ShortcutBinding] = [],
                         rules: Set<String> = []) -> RecommendedSettings.Context {
        RecommendedSettings.Context(spaceSwitchFingers: fingers, displayCount: displays, shortcuts: shortcuts, appsWithRules: rules)
    }

    func testTheControlBarChoiceWritesOnlyWhatDiffersFromTheDefault() {
        func edits(_ change: (inout RecommendedSettings.ControlBarChoice) -> Void) -> [RecommendedSettings.Edit] {
            var context = context()
            change(&context.controlBar)
            return RecommendedSettings.edits(.controlBar, in: context)
        }
        XCTAssertEqual(edits { _ in }, [], "docked on the left with its actions is the default")
        XCTAssertEqual(edits { $0.shows = false }, [.value(.string("off"), key: "show", table: "control_bar")])
        XCTAssertEqual(edits { $0.edge = .right }, [.value(.string("right"), key: "edge", table: "control_bar")])
        XCTAssertEqual(edits { $0.actions = false }, [.value(.array([]), key: "sections_end", table: "control_bar")],
                       "actions leave the bar's end")
        XCTAssertEqual(edits { $0.shows = false; $0.edge = .top }, [.value(.string("off"), key: "show", table: "control_bar")],
                       "without a bar its edge is not written")
    }

    func testKeyboardAndMouseSetTheirKeys() {
        XCTAssertEqual(RecommendedSettings.edits(.keyboard, in: context()),
                       [.value(.bool(true), key: "caps_lock_control_escape", table: "keyboard")])
        XCTAssertEqual(RecommendedSettings.edits(.mouse, in: context()),
                       [.value(.bool(true), key: "drag_windows", table: "keyboard"),
                        .value(.string("option"), key: "drag_modifier", table: "keyboard")])
    }

    func testTheRowSwipeTakesTheFingersMacOSLeavesFree() {
        XCTAssertEqual(RecommendedSettings.swipeFingers(besides: []), 3)
        XCTAssertEqual(RecommendedSettings.swipeFingers(besides: [3]), 4)
        XCTAssertNil(RecommendedSettings.swipeFingers(besides: [3, 4]))
        let edits = RecommendedSettings.edits(.layout, in: context(fingers: [3]))
        XCTAssertTrue(edits.contains(.value(.integer(4), key: "scroll_swipe_fingers", table: "tiling")))
        XCTAssertTrue(edits.contains(.value(.bool(true), key: "auto_balance", table: "tiling")))
        XCTAssertFalse(RecommendedSettings.edits(.layout, in: context(fingers: [3, 4])).contains {
            if case .value(_, "scroll_swipe_fingers", _) = $0 { return true }
            return false
        })
    }

    func testRulesLeaveAppsWithARuleAloneAndStandInsNeedSeveralDisplays() {
        let alone = RecommendedSettings.edits(.rules, in: context(rules: ["Preview"]))
        XCTAssertEqual(alone, [.floatingRule(app: "FaceTime"), .floatingRule(app: "Photo Booth"), .floatingRule(app: "VLC")])
        let two = RecommendedSettings.edits(.rules, in: context(displays: 2))
        XCTAssertTrue(two.contains(.value(.bool(true), key: "stand_in_first_spaces", table: "")))
    }

    func testShortcutsLeaveKeysInUse() throws {
        let inUse = ShortcutBinding(combo: try XCTUnwrap(KeyCombo.parse("lalt+h")), action: .command(.toggleGaps), line: 1)
        let edits = RecommendedSettings.edits(.shortcuts, in: context(shortcuts: [inUse]))
        XCTAssertEqual(edits.count, CommandCatalog.recommended.count - 1)
        XCTAssertFalse(edits.contains { if case .value(_, "lalt+h", _) = $0 { return true }; return false })
        XCTAssertTrue(edits.contains(.value(.string("space --focus 7"), key: "ctrl+f1", table: "shortcuts")))
    }

    /// F1 to F4 take over desktop 7 to 10 from the digits; a digit bound to something else stays
    func testShortcutsReplaceTheDigitsSevenToZeroWithF1ToF4() throws {
        let seven = ShortcutBinding(combo: try XCTUnwrap(KeyCombo.parse("ctrl+7")), action: .command(.focusSpace(.index(7))), line: 1)
        let zero = ShortcutBinding(combo: try XCTUnwrap(KeyCombo.parse("ctrl+0")), action: .command(.toggleGaps), line: 2)
        let edits = RecommendedSettings.edits(.shortcuts, in: context(shortcuts: [seven, zero]))
        XCTAssertTrue(edits.contains(.removal(key: "ctrl+7", table: "shortcuts")))
        XCTAssertFalse(edits.contains(.removal(key: "ctrl+0", table: "shortcuts")), "not desktop 10 any more")
    }
}
