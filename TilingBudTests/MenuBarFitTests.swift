// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarFitTests.swift
//  TilingBudTests
//
//  Pills shrink step by step on a narrow menu bar and grow back only with room to spare.
//

import XCTest
@testable import TilingBud

@MainActor
final class MenuBarFitTests: XCTestCase {

    private let lengths: [ShrinkStep: CGFloat] = [.full: 900, .noTitle: 700, .shortLabel: 500, .compactIcons: 350, .numbersOnly: 120]

    func testEveryStepLeavesOutMoreInTheAgreedOrder() {
        var options = MenuBarConfig()
        options.showWindowTitle = true
        options.label = [.number, .name, .shortcut, .layout]
        XCTAssertEqual(options.shrunk(to: .full), options)
        XCTAssertFalse(options.shrunk(to: .noTitle).showWindowTitle)
        XCTAssertEqual(options.shrunk(to: .noTitle).label, options.label, "the title goes first")
        XCTAssertEqual(options.shrunk(to: .shortLabel).label, [.number, .layout], "then name and shortcut")
        XCTAssertFalse(options.shrunk(to: .shortLabel).compactIcons)
        XCTAssertTrue(options.shrunk(to: .compactIcons).compactIcons, "then compact icons")
        XCTAssertTrue(options.shrunk(to: .compactIcons).showIcons)
        XCTAssertFalse(options.shrunk(to: .numbersOnly).showIcons, "at last the numbers alone")
        XCTAssertEqual(options.shrunk(to: .numbersOnly).label, [.number])
        options.label = [.name]
        XCTAssertEqual(options.shrunk(to: .shortLabel).label, [.number], "a label without number gets it")
    }

    func testEveryStepIsNarrowerThanTheOneBefore() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 800, height: 22))
        view.options.showWindowTitle = true
        view.options.label = [.number, .name, .shortcut, .layout]
        let windows = (1...3).map { Window(id: $0, pid: $0, app: "App\($0)", title: "", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300),
                                          hasFocus: $0 == 1, state: .shown, isSticky: false) }
        view.spaces = [Space(id: 1, index: 1, label: "Work", type: .float, display: 1, hasFocus: true, isVisible: true)]
        view.spaceWindows = [1: windows]
        view.icon = { _ in NSImage(size: NSSize(width: 16, height: 16)) }
        view.switchShortcuts = SpaceSwitchShortcuts(entries: [.init(target: .index(1), combo: KeyCombo.parse("ctrl+1")!)])
        let lengths = ShrinkStep.allCases.map { view.makeLayout(options: view.options.shrunk(to: $0)).totalLength }
        for (larger, smaller) in zip(lengths, lengths.dropFirst()) {
            XCTAssertLessThan(smaller, larger)
        }
    }

    func testTooLongPillsShrinkToTheFirstStepThatFits() {
        XCTAssertEqual(MenuBarFit.step(from: .full, lengths: lengths, room: 600), .shortLabel)
        XCTAssertEqual(MenuBarFit.step(from: .full, lengths: lengths, room: 50), .numbersOnly, "the last step even if it does not fit")
        XCTAssertEqual(MenuBarFit.step(from: .full, lengths: lengths, room: 1000), .full)
    }

    func testGrowingBackNeedsRoomToSpare() {
        XCTAssertEqual(MenuBarFit.step(from: .shortLabel, lengths: lengths, room: 720), .shortLabel,
                       "700 would fit, but without the margin a shorter app menu would switch back and forth")
        XCTAssertEqual(MenuBarFit.step(from: .shortLabel, lengths: lengths, room: 740), .noTitle)
        XCTAssertEqual(MenuBarFit.step(from: .numbersOnly, lengths: lengths, room: 2000), .full, "all the way back when there is room")
    }

    func testAnUnknownRoomKeepsTheStep() {
        XCTAssertEqual(MenuBarFit.step(from: .compactIcons, lengths: lengths, room: nil), .compactIcons)
    }

    func testADisplayWithoutRoomEvenForTheNumbersIsReported() {
        let fit = MenuBarFit()
        _ = fit.step(forDisplay: "IPAD", name: "Sidecar Display", lengths: lengths, room: 60)
        XCTAssertEqual(fit.hiddenDisplays, ["Sidecar Display"])
        _ = fit.step(forDisplay: "IPAD", name: "Sidecar Display", lengths: lengths, room: 200)
        XCTAssertTrue(fit.hiddenDisplays.isEmpty, "with room for the numbers the hint goes away")
    }

    func testTheOptionIsOnByDefaultAndRead() {
        XCTAssertTrue(MenuBarConfig().autoShrink)
        XCTAssertFalse(MenuBarConfig.parse(TOMLLite.parse("[menu_bar]\nauto_shrink = false\n").table("menu_bar")).config.autoShrink)
    }
}
