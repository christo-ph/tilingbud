// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DragWithinPreviewTests.swift
//  TilingBudTests
//

import XCTest
import SwiftUI
@testable import TilingBud

final class DragWithinPreviewTests: XCTestCase {
    func testKeepingThePlaceMarksTheWindowsThatMakeRoom() {
        let steps = DragWithinPreview.steps(settings: LayoutSettings(), keepsPlace: true)
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[1].marked, [DragWithinPreview.upperMiddle], "the window above gets shorter")
        XCTAssertEqual(Set(steps[2].marked), [DragWithinPreview.left, DragWithinPreview.lowerMiddle, DragWithinPreview.right],
                       "left narrower, right wider, the window below moves along")
        XCTAssertNotEqual(steps[2].frames, steps[0].frames)
    }

    func testWithoutKeepingThePlaceEveryDragGoesBack() {
        let steps = DragWithinPreview.steps(settings: LayoutSettings(), keepsPlace: false)
        XCTAssertEqual(steps.count, 5)
        XCTAssertNotEqual(steps[1].frames, steps[0].frames, "held where it is dragged")
        XCTAssertEqual(steps[2].frames, steps[0].frames)
        XCTAssertEqual(steps[4].frames, steps[0].frames)
        XCTAssertTrue(steps.allSatisfy(\.marked.isEmpty))
    }

    func testTurningTheSwitchWhilePlayingDrawsALastStepThatExists() {
        // Off has five steps, on three: the fifth step was playing when the switch turned on
        XCTAssertEqual(PlaysAFewTimes<Bool, EmptyView>.shown(4, of: 3), 2)
        XCTAssertEqual(PlaysAFewTimes<Bool, EmptyView>.shown(nil, of: 3), 2)
        XCTAssertEqual(PlaysAFewTimes<Bool, EmptyView>.shown(1, of: 3), 1)
    }
}
