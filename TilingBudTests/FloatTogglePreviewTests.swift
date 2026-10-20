// SPDX-License-Identifier: GPL-3.0-or-later
//
//  FloatTogglePreviewTests.swift
//  TilingBudTests
//

import XCTest
@testable import TilingBud

final class FloatTogglePreviewTests: XCTestCase {

    private let taken = FloatTogglePreview.takenOut

    func testThePreviousPlaceGivesBackTheArrangement() {
        for mode in [LayoutMode.bsp, .main, .stacked] {
            var settings = LayoutSettings()
            settings.tilePosition = .previous
            let steps = FloatTogglePreview.steps(mode, settings: settings, floatPosition: .center)
            XCTAssertEqual(steps[3].frames, steps[0].frames, "\(mode)")
        }
    }

    func testBesideTheFocusedWindowChangesTheArrangement() {
        var settings = LayoutSettings()
        settings.tilePosition = .focused
        let steps = FloatTogglePreview.steps(.bsp, settings: settings, floatPosition: .center)
        XCTAssertNotEqual(steps[3].frames, steps[0].frames)
    }

    func testTheFloatPositionDecidesWhereItLies() {
        let settings = LayoutSettings()
        let centered = FloatingPlacement.Grid.middleHalf.frame(in: LayoutPreview.screen)

        let center = FloatTogglePreview.steps(.bsp, settings: settings, floatPosition: .center)
        XCTAssertEqual(center[1].frames[taken], centered)
        XCTAssertEqual(center[4].frames[taken], centered)

        let stay = FloatTogglePreview.steps(.bsp, settings: settings, floatPosition: .stay)
        XCTAssertEqual(stay[1].frames[taken], stay[0].frames[taken])
        XCTAssertEqual(stay[4].frames[taken], stay[3].frames[taken])

        let last = FloatTogglePreview.steps(.bsp, settings: settings, floatPosition: .last)
        XCTAssertEqual(last[1].frames[taken], centered)
        XCTAssertEqual(last[4].frames[taken], FloatTogglePreview.movedByHand)
    }
}
