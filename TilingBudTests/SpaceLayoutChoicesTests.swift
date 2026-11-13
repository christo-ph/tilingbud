// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceLayoutChoicesTests.swift
//  TilingBudTests
//
//  What every surface offers for a space's layout, and the one menu the menu bar item, the window menu, the control bar
//  and `space --layout-choose` show of it: the modes with their previews, the saved layouts with their variant for the
//  space's display, and the actions with the same texts and commands everywhere.
//

import AppKit
import XCTest
@testable import TilingBud

@MainActor
final class SpaceLayoutChoicesTests: XCTestCase {

    private let layouts = [
        "Mail": SavedLayout(variants: [.init(plan: LayoutPlan(mode: .stacked, places: [PlaceMatch(app: "Mail")]))]),
        "Coding": SavedLayout(variants: [.init(plan: LayoutPlan(mode: .bsp, places: [PlaceMatch(app: "Code")]))])
    ]

    private func choices(mode: LayoutMode = .bsp, saved: LayoutMode? = nil, kept: String? = nil, target: Int? = nil,
                         now: LayoutPlan? = nil, windows: [PlaceMatch] = []) -> SpaceLayoutChoices {
        .make(state: SpaceBarState(mode: mode, saved: saved), layouts: layouts, kept: kept,
              // Mail has no variant for the space's display
              variant: { $0.variants.first?.plan.mode == .stacked ? nil : 0 },
              now: now, windows: windows, target: target)
    }

    func testEveryModeTheLayoutsByNameAndWhatCanBeDoneWithThem() {
        let space = choices(kept: "Coding")
        XCTAssertEqual(space.modes.map(\.mode), LayoutMode.allCases)
        XCTAssertEqual(space.modes.filter(\.isCurrent).map(\.mode), [.bsp])
        XCTAssertEqual(space.modeActions, [], "no saving or going back while the mode is the saved one")
        XCTAssertEqual(space.saved.map(\.name), ["Coding", "Mail"])
        XCTAssertNil(space.saved[1].plan, "Mail cannot be applied here")
        XCTAssertEqual(space.active, "Coding")
        XCTAssertEqual(space.actions, [.overview, .save, .editActive("Coding"), .stop("Coding"), .edit, .settings],
                       "only a space a saved layout arranges offers to edit it")
    }

    func testASavedLayoutWithSeveralVariantsSaysWhichOneTheDisplayUses() {
        let both = SavedLayout(variants: [.init(when: ["shape": .string("ultrawide")], plan: LayoutPlan(mode: .bsp)),
                                          .init(plan: LayoutPlan(mode: .stacked))])
        let space = SpaceLayoutChoices.make(state: SpaceBarState(mode: .bsp), layouts: ["Mail": both, "Coding": layouts["Coding"]!],
                                            kept: nil, variant: { $0 == both ? 1 : 0 }, target: nil)
        XCTAssertEqual(space.saved.map(\.variant), [nil, "every display · 2 of 2"], "one variant needs no word")
        XCTAssertEqual(space.saved[1].plan?.mode, .stacked)
    }

    func testThePreviewOfTheModeIsTheArrangementNowAndTheOthersArrangeTheSameWindows() {
        let now = LayoutPlan(mode: .main, places: [PlaceMatch(app: "Code"), PlaceMatch(app: "Safari")])
        let space = choices(mode: .main, now: now, windows: [PlaceMatch(app: "Ignored")])
        XCTAssertEqual(space.modes.first { $0.mode == .main }?.preview, now)
        XCTAssertEqual(space.modes.first { $0.mode == .stacked }?.preview?.orderedPlaces.map(\.app), ["Code", "Safari"])
        let unarranged = choices(mode: .off, windows: [PlaceMatch(app: "Notes")])
        XCTAssertEqual(unarranged.modes.first { $0.mode == .bsp }?.preview?.orderedPlaces.map(\.app), ["Notes"],
                       "without an arrangement the shown windows")
    }

    func testCommandsMatchTheShortcutsOnTheFocusedSpaceAndNameAnotherOne() {
        let focused = choices(kept: "Coding")
        XCTAssertEqual(focused.command(for: focused.saved[0]), .applyLayoutPreset("Coding", space: nil))
        XCTAssertEqual(focused.command(for: LayoutMode.main), .setLayout(.mode(.main), space: nil))
        let other = choices(kept: "Coding", target: 4)
        XCTAssertEqual(other.choice(for: .stop("Coding")), .run(.clearLayoutPreset(space: 4)))
        XCTAssertEqual(other.choice(for: .save), .open(.save), "the save window opens for that space, not the focused one")
        XCTAssertEqual(other.choice(for: .edit), .open(.savedLayouts))
        XCTAssertEqual(other.choice(for: .editActive("Coding")), .open(.editor("Coding")), "the editor of the active layout")
    }

    func testAModeChosenByCommandCanBeKeptOrUndone() {
        let chosen = choices(mode: .main, saved: .bsp)
        XCTAssertEqual(chosen.modeActions, [.keepMode, .backToSaved(.bsp)])
        XCTAssertEqual(chosen.choice(for: .keepMode), .run(.setLayout(.save, space: nil)))
        XCTAssertEqual(chosen.choice(for: .backToSaved(.bsp)), .run(.setLayout(.reset, space: nil)))
        XCTAssertFalse(chosen.actions.contains(.stop("Coding")), "nothing to stop without a kept layout")
    }

    func testTheMenuShowsTheModelWithPreviewsSketchesAndTheUsersKeys() throws {
        var chosen: [SpaceLayoutChoices.Choice] = []
        let save = Command.setLayout(.save, space: nil)
        let menu = LayoutMenu.make(choices(mode: .main, saved: .bsp, kept: "Coding", windows: [PlaceMatch(app: "Code")]),
                                   shortcut: { $0 == save ? KeyCombo(keyCode: 1, modifiers: [.control, .option]) : nil }) {
            chosen.append($0)
        }
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(titles, ["", "Save for This Space", "Back to Saved (\(LayoutMode.bsp.shortName))", "-", "Saved Layouts",
                                "Coding", "Mail", "-", "Overview of This Space", "Save Layout…", "Edit “Coding”…", "Stop Using “Coding”", "Edit Saved Layouts…",
                                "Layout Settings…"])
        let tiles = try XCTUnwrap(menu.items[0].view, "the modes side by side with their previews")
        XCTAssertGreaterThan(tiles.frame.width, tiles.frame.height)
        let coding = try XCTUnwrap(menu.items.first { $0.title == "Coding" })
        XCTAssertGreaterThan(try XCTUnwrap(coding.view).frame.height, 40, "a sketch below the name")
        let mail = try XCTUnwrap(menu.items.first { $0.title == "Mail" })
        XCTAssertNil(mail.action, "no variant for the display: it cannot be chosen")
        XCTAssertEqual(mail.toolTip, "No variant for this display")
        XCTAssertFalse(try XCTUnwrap(menu.items.first { $0.title == "Save for This Space" }).keyEquivalent.isEmpty, "the user's keys")
        for title in ["Coding", "Edit Saved Layouts…"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title })
            _ = (item.target as? NSObject)?.perform(item.action)
        }
        XCTAssertEqual(chosen, [.run(.applyLayoutPreset("Coding", space: nil)), .open(.savedLayouts)])
    }
}
