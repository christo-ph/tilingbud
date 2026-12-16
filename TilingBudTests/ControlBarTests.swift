// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarTests.swift
//  TilingBudTests
//
//  Tests for the control bar: which sections the model has for each `show` mode and layout, where the bar goes, that
//  the controller creates, keeps and closes its windows and reads the on-screen list only when needed, that clicks
//  and menu items run their commands, that docking asks first, and the hover trigger.
//

import XCTest
@testable import TilingBud

private func space(_ id: Int, visible: Bool = true, display: String = "D1") -> Space {
    var space = Space(id: id, index: id, label: "", type: .bsp, display: 1, hasFocus: visible, isVisible: visible)
    space.displayIdentifier = display
    return space
}

private func window(_ id: Int, space: Int = 1, focus: Bool = false, app: String = "App", sticky: Bool = false) -> Window {
    Window(id: id, pid: id * 10, app: app, title: "Doc \(id)", space: space, frame: Window.WindowFrame(x: 0, y: 25, w: 300, h: 300),
           hasFocus: focus, state: .shown, isSticky: sticky)
}

// MARK: - Model

final class ControlBarModelTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 600)

    private func input(mode: LayoutMode = .bsp, windows: [Int] = [1, 2], floating: [Int] = [], covered: Set<Int> = [],
                       config: ControlBarConfig = ControlBarConfig(show: .auto), toggled: Bool? = nil, hovered: Bool = false) -> ControlBarModel.Input {
        let all = (windows + floating).map { window($0, focus: $0 == windows.first) }
        return ControlBarModel.Input(space: space(1), windows: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }),
                                     state: SpaceBarState(mode: mode), arranged: mode == .off ? [] : windows,
                                     floating: floating, covered: covered, config: config, area: area, toggled: toggled,
                                     hovered: hovered)
    }

    private func kinds(_ model: ControlBarModel?) -> [ControlBarConfig.Section] { model?.sections.map(\.kind) ?? [] }

    func testAutoOnASplitSpaceWithNothingCoveredHasNoBar() {
        XCTAssertNil(ControlBarModel.make(input(floating: [5])))
    }

    func testAutoOnASplitSpaceWithAStackListsItsWindows() {
        var stacked = input(windows: [1, 2, 3])
        stacked.state.hasStacks = true
        XCTAssertEqual(kinds(ControlBarModel.make(stacked)), [.windows], "the windows behind others are listed")
    }

    func testAutoOnAStackedSpaceShowsOnlyItsWindowsWithTheFocusedMarked() {
        let model = ControlBarModel.make(input(mode: .stacked, windows: [1, 2, 3]))
        XCTAssertEqual(kinds(model), [.windows])
        guard case .windows(let items, let front)? = model?.sections.first else { return XCTFail("no windows section") }
        XCTAssertEqual(items.map(\.windowID), [1, 2, 3], "stack order")
        XCTAssertEqual(front, 1)
    }

    func testAutoWithACoveredFloatingWindowShowsOnlyTheFloatingSectionWithItMarked() {
        let model = ControlBarModel.make(input(floating: [5, 6], covered: [5]))
        XCTAssertEqual(kinds(model), [.floating])
        XCTAssertEqual(model?.sections.first, .floating([ControlBarItem(windowID: 5, pid: 50, title: "App: Doc 5"),
                                                         ControlBarItem(windowID: 6, pid: 60, title: "App: Doc 6")], covered: [5]))
    }

    /// Cmd-H: the hidden app's window keeps its icon in the bar, faint, as in the menu bar
    func testAWindowOfAHiddenAppKeepsAFaintIcon() {
        var hidden = input(floating: [5, 6])
        hidden.windows[6] = Window(id: 6, pid: 60, app: "App", title: "Doc 6", space: 1, frame: Window.WindowFrame(x: 0, y: 25, w: 300, h: 300),
                                   hasFocus: false, state: .appHidden, isSticky: false)
        hidden.config.show = .always
        guard case .floating(let items, _)? = ControlBarModel.make(hidden)?.sections.first(where: { $0.kind == .floating }) else {
            return XCTFail("no floating section")
        }
        XCTAssertEqual(items.map(\.windowID), [5, 6])
        XCTAssertEqual(items.map(\.isPutAway), [false, true])
    }

    func testTheWindowsOfAnAppShareOneIconWhereTheAppFirstAppears() {
        // Windows 1 and 3 belong to one app, 2 to another; 3 has the focus
        let pids = [1: 10, 2: 20, 3: 10]
        var input = input(windows: [1, 2, 3])
        input.windows = Dictionary(uniqueKeysWithValues: pids.map { id, pid in
            (id, Window(id: id, pid: pid, app: "App \(pid)", title: "Doc \(id)", space: 1, frame: Window.WindowFrame(x: 0, y: 25, w: 300, h: 300),
                        hasFocus: id == 3, state: .shown, isSticky: false))
        })
        input.config.show = .always
        guard case .windows(let items, _)? = ControlBarModel.make(input)?.sections.first(where: { $0.kind == .windows }) else {
            return XCTFail("no windows section")
        }
        XCTAssertEqual(items.map(\.pid), [10, 20])
        XCTAssertEqual(items[0].windowIDs, [1, 3])
        XCTAssertEqual(items[0].title, "App 10")
        XCTAssertEqual(items[0].windowID, 3, "a click focuses the focused window first")
        XCTAssertEqual(ControlBarView.windowToFocus(items[0]), 1, "a click on the icon of the focused app goes on to its next window")
        XCTAssertEqual(items[1].windowIDs, [2])

        // A floating window of the app joins its icon; the Floating section keeps the other apps' windows
        input.floating = [3, 5]
        input.arranged = [1, 2]
        input.windows[5] = Window(id: 5, pid: 50, app: "Other", title: "", space: 1, frame: Window.WindowFrame(x: 0, y: 25, w: 300, h: 300),
                                  hasFocus: false, state: .shown, isSticky: false)
        let joined = ControlBarModel.make(input)
        guard case .windows(let withFloating, _)? = joined?.sections.first(where: { $0.kind == .windows }),
              case .floating(let others, _)? = joined?.sections.first(where: { $0.kind == .floating }) else {
            return XCTFail("no windows or floating section")
        }
        XCTAssertEqual(withFloating[0].windowIDs, [1, 3])
        XCTAssertEqual(withFloating[0].group.map(\.isFloating), [false, true])
        XCTAssertEqual(others.map(\.windowID), [5])
        input.arranged = [1, 2, 3]
        input.floating = []

        input.config.iconGrouping = .perWindow
        guard case .windows(let single, _)? = ControlBarModel.make(input)?.sections.first(where: { $0.kind == .windows }) else {
            return XCTFail("no windows section")
        }
        XCTAssertEqual(single.map(\.windowID), [1, 2, 3])
    }

    func testAWindowOfAnAppThatRefusesAccessibilityCarriesAWarning() {
        var refusing = input(floating: [5, 6], covered: [5])
        refusing.refusing = [50: .refuses]
        guard case .floating(let items, _)? = ControlBarModel.make(refusing)?.sections.first else { return XCTFail("no floating section") }
        XCTAssertTrue(items[0].warning?.contains("App does not answer Accessibility") ?? false, items[0].warning ?? "")
        XCTAssertEqual(items[0].refusal, .refuses)
        XCTAssertNil(items[1].warning)
        XCTAssertNil(items[1].refusal)
    }

    func testAWindowOfAnAppTilingBudMayNotControlPointsToTheFullGrant() {
        var limited = input(floating: [5, 6], covered: [5])
        limited.refusing = [50: .notAllowed]
        guard case .floating(let items, _)? = ControlBarModel.make(limited)?.sections.first else { return XCTFail("no floating section") }
        let warning = items[0].warning ?? ""
        XCTAssertTrue(warning.contains("TilingBud may not control App"), warning)
        XCTAssertTrue(warning.contains("Override System Protections"), warning)
        XCTAssertFalse(warning.contains("Restarting"), "a restart does not help an app that was not chosen")
        XCTAssertEqual(items[0].refusal, .notAllowed)
    }

    func testAutoWithoutCoveredFloatingWindowsShowsNoBarForThem() {
        var config = ControlBarConfig(show: .auto)
        config.coveredFloating = false
        XCTAssertNil(ControlBarModel.make(input(floating: [5], covered: [5], config: config)))
        config.show = .always
        XCTAssertEqual(ControlBarModel.make(input(floating: [5], covered: [5], config: config))?.sections.contains { $0.kind == .floating }, true,
                       "a bar shown anyway still lists the floating window")
    }

    func testAutoWithoutReplacingTheStackBarLeavesAStackedSpaceWithoutBar() {
        var config = ControlBarConfig(show: .auto)
        config.replacesStackBar = false
        XCTAssertNil(ControlBarModel.make(input(mode: .stacked, config: config)))
    }

    func testAlwaysShowsEveryConfiguredSectionInItsOrder() {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.actions, .floating, .windows, .layout]
        config.centerSections = [.mode]
        config.endSections = []
        let model = ControlBarModel.make(input(floating: [5], config: config))
        XCTAssertEqual(kinds(model), [.actions, .floating, .windows, .layout])
    }

    func testTheModeStandsInTheMiddleOfABarAsLongAsItsEdgeWhileOneIsOn() throws {
        var config = ControlBarConfig()
        config.show = .always
        config.edge = .bottom
        config.sections = [.layout]
        config.centerSections = [.mode]
        config.endSections = []
        var on = input(config: config)
        on.mode = "resize"
        let model = try XCTUnwrap(ControlBarModel.make(on))
        XCTAssertEqual(kinds(model), [.layout, .mode])
        XCTAssertEqual(model.placements[.mode], .center)
        XCTAssertEqual(model.frame, ControlBarModel.stripFrame(edge: .bottom, thickness: config.size, in: on.outerGap.inset(area)),
                       "a section in the middle needs the whole edge")
        let off = try XCTUnwrap(ControlBarModel.make(input(config: config)))
        XCTAssertEqual(kinds(off), [.layout], "no mode, no section")
        XCTAssertLessThan(off.frame.width, model.frame.width, "only as long as its buttons again")
    }

    func testAlwaysOnASpaceWithTheLayoutOffHasTheLayoutAndFloatingSections() {
        var config = ControlBarConfig()
        config.show = .always
        let model = ControlBarModel.make(input(mode: .off, floating: [5], config: config))
        XCTAssertEqual(kinds(model), [.space, .layout, .floating, .actions])
        XCTAssertEqual(model?.sections[1], .layout(.off))
    }

    func testPresetsNameTheActiveLayoutBelowTheSpace() throws {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.space, .presets, .layout]
        config.centerSections = [.mode]
        config.endSections = []
        var withLayouts = input(config: config)
        withLayouts.activeLayout = "Work"
        XCTAssertEqual(kinds(ControlBarModel.make(withLayouts)), [.space, .presets, .layout])
        XCTAssertEqual(ControlBarModel.make(withLayouts)?.sections[1], .presets(active: "Work"))
        withLayouts.activeLayout = nil
        XCTAssertEqual(kinds(ControlBarModel.make(withLayouts)), [.space, .layout], "no name while none arranges the space")
    }

    func testThePlacesALayoutWaitsForFollowTheWindows() {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.windows]
        config.endSections = []
        var waiting = input(config: config)
        let places = ControlBarWaiting(layout: "Work", places: [PlaceMatch(app: "Ledger Pro")])
        waiting.waiting = places
        XCTAssertEqual(ControlBarModel.make(waiting)?.sections.last, .waiting(places))
        XCTAssertFalse(ControlBarModel.make(input(config: config))?.sections.contains(.waiting(places)) ?? false)
    }

    func testActionsThatDoNotApplyAreDisabledWithTheReason() {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.actions]
        let model = ControlBarModel.make(input(mode: .stacked, config: config))
        guard case .actions(let actions)? = model?.sections.first else { return XCTFail("no actions section") }
        XCTAssertEqual(actions.map(\.entry), [.balance, .gaps, .arrange, .raiseFloating, .overview])
        XCTAssertNotNil(actions[0].disabledReason, "balance needs a bsp space")
        XCTAssertNil(actions[1].disabledReason, "gaps apply to every arranged space")
        XCTAssertNotNil(actions[2].disabledReason, "rotating and mirroring need a bsp space")
        XCTAssertNotNil(actions[3].disabledReason, "no floating windows to bring forward")
    }

    func testBalanceAutomaticallyShowsWhetherItIsOn() {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.actions]
        config.actions = [.autoBalance]
        var on = input(mode: .bsp, config: config)
        on.autoBalances = true
        guard case .actions(let actions)? = ControlBarModel.make(on)?.sections.first else { return XCTFail("no actions section") }
        XCTAssertEqual(actions[0].isOn, true)
        XCTAssertEqual(actions[0].help, "\(actions[0].title): On")
        let off = ControlBarModel.action(.autoBalance, mode: .bsp, floating: [], autoBalances: false)
        XCTAssertEqual(off.help, "\(off.title): Off")
        XCTAssertNil(ControlBarModel.action(.balance, mode: .bsp, floating: []).isOn, "a command that does not turn anything on has no state")
    }

    func testASavedLayoutTurnsAutomaticBalancingOffAndSaysWhy() throws {
        var config = ControlBarConfig()
        config.show = .always
        config.sections = [.actions]
        config.actions = [.autoBalance]
        var kept = input(mode: .bsp, config: config)
        kept.autoBalances = true
        kept.activeLayout = "Coding"
        guard case .actions(let actions)? = ControlBarModel.make(kept)?.sections.first else { return XCTFail("no actions section") }
        XCTAssertEqual(actions[0].isOn, false, "the saved layout keeps its sizes")
        XCTAssertEqual(actions[0].disabledReason, "“Coding” keeps its sizes while windows come and go")
    }

    func testTheGapsChoiceMarksTheSpacesGaps() {
        let gaps = ControlBarModel.action(.gaps, mode: .bsp, floating: [], gaps: ControlBarGaps(inner: 8, outer: 16, off: false))
        XCTAssertNil(gaps.command, "opens a choice")
        XCTAssertEqual(gaps.choices.map(\.title), ["Inner", "Outer", nil])
        XCTAssertEqual(gaps.choices[0].choices.map(\.title), ["0 pt", "4 pt", "8 pt", "12 pt", "16 pt"])
        XCTAssertEqual(gaps.choices[0].choices.filter(\.isSelected).map(\.command), [.setSpaceGaps(inner: .points(8), outer: nil)])
        XCTAssertEqual(gaps.choices[1].choices.filter(\.isSelected).map(\.command), [.setSpaceGaps(inner: nil, outer: .points(16))])
        XCTAssertEqual(gaps.choices[2].choices.map(\.command), [.toggleGaps, .setSpaceGaps(inner: .reset, outer: .reset)])

        let off = ControlBarModel.action(.gaps, mode: .bsp, floating: [], gaps: ControlBarGaps(inner: 8, outer: 8, off: true))
        XCTAssertEqual(off.choices.flatMap(\.choices).filter(\.isSelected).map(\.command), [.toggleGaps], "only off is marked while off")
        let perSide = ControlBarModel.action(.gaps, mode: .bsp, floating: [],
                                             gaps: ControlBarGaps(inner: 8, outer: EdgeGaps(top: 8, right: 0, bottom: 8, left: 0)))
        XCTAssertFalse(perSide.choices[1].choices.contains(where: \.isSelected), "no single value stands for gaps per side")
    }

    func testTheArrangeChoice() {
        let arrange = ControlBarModel.action(.arrange, mode: .bsp, floating: [])
        XCTAssertEqual(arrange.choices.flatMap(\.choices).map(\.command),
                       [.rotateSpace(90), .rotateSpace(180), .rotateSpace(270), .mirrorSpace(.horizontal), .mirrorSpace(.vertical), .toggleSplit])
        XCTAssertNotNil(ControlBarModel.action(.arrange, mode: .main, floating: []).disabledReason)
    }

    func testTheLayoutSectionCarriesTheSavedModeWhileAnotherIsChosen() {
        var config = ControlBarConfig()
        config.show = .always
        var chosen = input(mode: .main, config: config)
        chosen.state.saved = .bsp
        XCTAssertTrue(ControlBarModel.make(chosen)?.sections.contains(.layout(.main, saved: .bsp)) == true)
    }

    func testOffShowsNothingUnlessToggledAndAToggleHidesABar() {
        var config = ControlBarConfig()
        config.show = .off
        XCTAssertNil(ControlBarModel.make(input(mode: .stacked, config: config)))
        XCTAssertEqual(kinds(ControlBarModel.make(input(config: config, toggled: true))), [.space, .layout, .windows, .actions],
                       "a bar the user asked for has every section")
        XCTAssertNil(ControlBarModel.make(input(mode: .stacked, toggled: false)))
    }

    func testHoverShowsTheBarOnlyWhileThePointerRestsAtTheEdge() {
        var config = ControlBarConfig()
        config.show = .hover
        XCTAssertNil(ControlBarModel.make(input(config: config)))
        XCTAssertNotNil(ControlBarModel.make(input(config: config, hovered: true)))
    }

    func testADockedBarIsOnEverySpaceAsAStripAlongTheEdgeWithAllSections() {
        var config = ControlBarConfig()
        config.show = .docked
        config.edge = .left
        let model = ControlBarModel.make(input(config: config))
        XCTAssertEqual(kinds(model), [.space, .layout, .windows, .actions], "auto does not narrow a docked bar")
        XCTAssertEqual(model?.frame, CGRect(x: 8, y: 33, width: 32, height: 584), "the whole edge, the outer gap from it, small by default")
        config.show = .off
        XCTAssertNil(ControlBarModel.make(input(config: config)))
    }

    /// The docked bar on the left stopped above the Dock, which sat in the middle of the bottom
    func testADockedStripRunsDownToTheScreenEdgeWhereTheDockDoesNotReach() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let usable = CGRect(x: 0, y: 30, width: 1000, height: 600)
        func area(dock: CGRect?, edge: ScreenEdge) -> CGRect {
            ControlBarModel.stripArea(screen: screen, usable: usable, dock: dock, edge: edge, thickness: 32, outerGap: EdgeGaps(8))
        }
        let middle = CGRect(x: 300, y: 630, width: 400, height: 70)
        XCTAssertEqual(area(dock: middle, edge: .left), CGRect(x: 0, y: 30, width: 1000, height: 670), "down to the bottom beside the Dock")
        XCTAssertEqual(area(dock: CGRect(x: 0, y: 630, width: 1000, height: 70), edge: .left), usable, "a Dock as wide as the screen")
        XCTAssertEqual(area(dock: middle, edge: .bottom), usable, "the Dock on the bar's edge")
        XCTAssertEqual(area(dock: nil, edge: .left), usable, "hidden, the usable area is the whole screen below the menu bar")
    }

    func testOnlyADockedBarTakesRoomFromTheLayout() {
        var config = ControlBarConfig(show: .always, edge: .right)
        XCTAssertNil(ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: 8))
        config.show = .docked
        XCTAssertEqual(ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: 8), 40)
        config.size = 48
        XCTAssertEqual(ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: 8), 56)
        XCTAssertEqual(ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: EdgeGaps(top: 0, right: 30, bottom: 0, left: 0)),
                       78, "the padding of the bar's edge")
        XCTAssertNil(ControlBarModel.reservedThickness(config: config, toggled: false, outerGap: 8), "hidden by the toggle")
        config.show = .off
        XCTAssertNil(ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: 8))
    }

    func testTheBarKeepsTheSpacePaddingToItsEdge() throws {
        var docked = input(config: ControlBarConfig(show: .docked, edge: .right))
        docked.outerGap = EdgeGaps(top: 10, right: 30, bottom: 20, left: 0)
        let strip = try XCTUnwrap(ControlBarModel.make(docked)).frame
        XCTAssertEqual(strip, CGRect(x: area.maxX - 30 - 32, y: area.minY + 10, width: 32, height: area.height - 30))
        var floating = input(config: ControlBarConfig(show: .always, edge: .right))
        floating.outerGap = 40
        let bar = try XCTUnwrap(ControlBarModel.make(floating)).frame
        XCTAssertEqual(bar.maxX, area.maxX - 40)
    }

    func testTheSpaceSectionShowsTheConfiguredPartsAndExplainsThem() throws {
        var config = ControlBarConfig()
        config.show = .always
        config.label = [.number, .name, .shortcut]
        config.labelBlock = .label
        var withShortcut = input(config: config)
        withShortcut.space.label = "Dev"
        withShortcut.shortcut = KeyCombo(keyCode: 122, modifiers: [.control])
        let model = try XCTUnwrap(ControlBarModel.make(withShortcut))
        guard case .space(let label) = model.sections.first else { return XCTFail("the space section comes first") }
        XCTAssertEqual(label.segments.map(\.kind), [.number, .name, .shortcut])
        XCTAssertEqual(label.segments.prefix(2).map(\.text), ["1", "Dev"])
        XCTAssertEqual(label.block, .label)
        XCTAssertTrue(label.help.hasPrefix("Space 1: Dev, "), label.help)
    }

    /// Number, symbol and name keep the bar's grid: the number and the symbol take a cell as long as a button, and
    /// every piece is as far from the next as two buttons are
    func testTheNumberAndTheSymbolTakeAButtonsCellAndThePiecesKeepTheButtonsSpacing() {
        let label = ControlBarSpaceLabel(segments: SpaceLabelPart.segments([.number, .icon, .name], name: "Work", number: 7, shortcut: nil,
                                                                           icon: .emoji("💶")), block: .none, help: "")
        for vertical in [true, false] {
            let pieces = SpaceLabelLayout(label, buttonLength: 24, vertical: vertical, atBarStart: false).pieces
            XCTAssertEqual(pieces[0].length, 24, "the number, vertical \(vertical)")
            XCTAssertEqual(pieces[1].length, 24, "the emoji, vertical \(vertical)")
            XCTAssertFalse(pieces[0].isTurned || pieces[1].isTurned, "a cell is never turned")
            for (before, after) in zip(pieces, pieces.dropFirst()) {
                XCTAssertEqual(after.offset - (before.offset + before.length), ControlBarModel.spacing, "the room between two buttons")
            }
        }
    }

    func testTextTooWideForAVerticalBarIsTurnedAndRunsAlongIt() {
        let label = ControlBarSpaceLabel(segments: [.init(text: "7", kind: .number), .init(text: "Work and Projects", kind: .name)],
                                         block: .first, help: "")
        let layout = SpaceLabelLayout(label, buttonLength: 24, vertical: true, atBarStart: false)
        let (number, name) = (layout.pieces[0], layout.pieces[1])
        XCTAssertFalse(number.isTurned)
        XCTAssertTrue(number.onBlock)
        XCTAssertEqual(number.length, number.textLength + 2 * SpaceLabelLayout.cellBlockPadding, "the block's padding at both ends")
        XCTAssertEqual(number.textStart, SpaceLabelLayout.cellBlockPadding)
        XCTAssertEqual(number.textLength, 24, "a cell as long as a button")
        XCTAssertTrue(name.isTurned)
        XCTAssertFalse(name.onBlock)
        XCTAssertEqual(name.offset, number.length + SpaceLabelLayout.gap)
        XCTAssertEqual(name.length, name.textWidth)
        XCTAssertEqual(layout.length, name.offset + name.length)
        XCTAssertFalse(SpaceLabelLayout(label, buttonLength: 24, vertical: false, atBarStart: false).pieces[1].isTurned, "a top or bottom bar keeps text upright")
        let sections: [ControlBarSection] = [.space(label), .layout(.bsp)]
        XCTAssertEqual(ControlBarModel.frame(for: sections, edge: .left, thickness: 32, in: area).height,
                       SpaceLabelLayout(label, buttonLength: 24, vertical: true, atBarStart: true).length + 24 + 10 + 2 + 10 + 12,
                       "the label's length counts for the floating bar")
    }

    func testTheBarSitsCenteredAtItsEdge() {
        let sections: [ControlBarSection] = [.layout(.bsp), .windows([ControlBarItem(windowID: 1, pid: 1, title: "A")], front: 1)]
        // large: two buttons of 40, a line of 2 with 10 on either side and 6 of inset at both ends
        let length: CGFloat = 40 * 2 + 10 + 2 + 10 + 12
        XCTAssertEqual(ControlBarModel.frame(for: sections, edge: .right, thickness: 48, in: area),
                       CGRect(x: 1000 - 48, y: area.midY - length / 2, width: 48, height: length))
        XCTAssertEqual(ControlBarModel.frame(for: sections, edge: .bottom, thickness: 48, in: area),
                       CGRect(x: area.midX - length / 2, y: area.maxY - 48, width: length, height: 48))
        // small: buttons of 24 on a bar of 32
        let small: CGFloat = 24 * 2 + 10 + 2 + 10 + 12
        XCTAssertEqual(ControlBarModel.frame(for: sections, edge: .right, thickness: 32, in: area),
                       CGRect(x: 1000 - 32, y: area.midY - small / 2, width: 32, height: small))
    }
}

// MARK: - Controller

@MainActor
private final class FakeBar: ControlBarOverlay {
    let windowNumber: Int
    let request: (ControlBarRequest) -> Void
    private(set) var shown: [ControlBarModel] = []
    private(set) var isClosed = false
    init(windowNumber: Int, request: @escaping (ControlBarRequest) -> Void) {
        self.windowNumber = windowNumber
        self.request = request
    }
    func show(_ model: ControlBarModel, spaceIndex: Int, frame: CGRect) { shown.append(model) }
    func close() { isClosed = true }
}

@MainActor
private final class FakeTrigger: ControlBarTrigger {
    let windowNumber: Int
    let onHover: (Bool) -> Void
    private(set) var isClosed = false
    init(windowNumber: Int, onHover: @escaping (Bool) -> Void) {
        self.windowNumber = windowNumber
        self.onHover = onHover
    }
    func show(frame: CGRect, edge: ScreenEdge) {}
    func close() { isClosed = true }
}

@MainActor
final class ControlBarControllerTests: XCTestCase {

    private let area = CGRect(x: 0, y: 25, width: 1000, height: 600)
    private var bars: [FakeBar] = []
    private var triggers: [FakeTrigger] = []
    private var requests: [ControlBarRequest] = []
    private var listCalls = 0
    private var moved: [(window: Int, space: Int)] = []
    private var config = ControlBarConfig(show: .auto)
    /// Front to back: the tiled window 1 covers the floating window 5
    private let onScreen: [CoveredWindows.Listed] = [
        .init(id: 1, frame: CGRect(x: 0, y: 25, width: 1000, height: 600)),
        .init(id: 5, frame: CGRect(x: 100, y: 100, width: 300, height: 300))
    ]

    /// The window list of space 1: these windows arranged, then the floating ones
    private func arranged(_ ids: [Int], floating: [Int] = []) -> [Int: SpaceWindowList] {
        [1: SpaceWindowList(entries: ids.map { .init(id: $0, role: .arranged) } + floating.map { .init(id: $0, role: .floating) })]
    }

    private func makeController() -> ControlBarController {
        let controller = ControlBarController(
            request: { [unowned self] in requests.append($0) },
            area: { [unowned self] _ in area },
            onScreen: { [unowned self] in listCalls += 1; return onScreen },
            makeOverlay: { [unowned self] request in
                let bar = FakeBar(windowNumber: 700 + bars.count, request: request)
                bars.append(bar)
                return bar
            },
            makeTrigger: { [unowned self] onHover in
                let trigger = FakeTrigger(windowNumber: 900 + triggers.count, onHover: onHover)
                triggers.append(trigger)
                return trigger
            },
            moveToSpace: { [unowned self] in moved.append(($0, $1)) },
            spaceOfWindow: { _ in nil },
            primaryDisplayHeight: { 1000 })
        controller.config = { [unowned self] _ in config }
        return controller
    }

    private func snapshot(_ spaces: [Space], windows: [Window] = [window(1, focus: true), window(5)]) -> SpaceSnapshot {
        SpaceSnapshot(spaces: spaces, windows: windows)
    }

    func testACoveredFloatingWindowGetsABarOnItsSpace() {
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1], floating: [5]))
        XCTAssertEqual(controller.barCount, 1)
        XCTAssertEqual(bars.first?.shown.last?.sections.map(\.kind), [.floating])
        XCTAssertEqual(moved.first?.space, 1, "the bar is put on its space")
    }

    /// The bar asks for the saved layout with the mode it draws: at launch it gets the modes before `LayoutManager`
    /// stores them, and the name was missing until the pointer came by
    func testTheSavedLayoutIsAskedForWithTheModeTheBarDraws() {
        config.show = .always
        config.setSections([.presets], at: .start)
        config.setSections([], at: .center)
        config.setSections([], at: .end)
        let controller = makeController()
        var asked: [LayoutMode] = []
        controller.activeLayout = { _, state in
            asked.append(state.mode)
            return state.mode == .bsp ? "Coding" : nil
        }
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        XCTAssertEqual(asked, [.bsp])
        XCTAssertEqual(bars.first?.shown.last?.sections, [.presets(active: "Coding")])
    }

    /// On a first start the bar with all its actions stood beside the wizard before it asked anything
    func testWhileTheSetupAssistantIsOpenNoBarIsShownAndNoneTakesRoom() {
        config.show = .docked
        let controller = makeController()
        var reservationsChanged = 0
        controller.reservationChanged = { reservationsChanged += 1 }
        controller.isHeld = true
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        XCTAssertEqual(controller.barCount, 0)
        XCTAssertNil(controller.reservation(for: space(1)), "the layout keeps the whole area")

        controller.isHeld = false
        XCTAssertEqual(controller.barCount, 1, "closed, the configured bar comes")
        XCTAssertNotNil(controller.reservation(for: space(1)))
        XCTAssertEqual(reservationsChanged, 2, "the layout arranges again on both changes")
    }

    func testAWindowOnAllSpacesCountsOnlyWhileTheSettingSaysSo() {
        let shown = snapshot([space(1)], windows: [window(1, focus: true), window(5, sticky: true)])
        config.allSpacesWindows = false
        let controller = makeController()
        controller.update(snapshot: shown, states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1], floating: [5]))
        XCTAssertEqual(controller.barCount, 0, "left out of the floating windows")
        config.allSpacesWindows = true
        controller.update(snapshot: shown, states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1], floating: [5]))
        XCTAssertEqual(controller.barCount, 1, "covered, it brings the bar")
    }

    func testNoFloatingWindowsReadsNoOnScreenListAndCreatesNoBar() {
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        XCTAssertEqual(controller.barCount, 0)
        XCTAssertEqual(listCalls, 0)
    }

    func testABarIsUpdatedInPlaceKeptWhileItsSpaceIsHiddenAndClosedWhenNotNeeded() {
        let controller = makeController()
        let states = [1: SpaceBarState(mode: .stacked)]
        let lists = arranged([1, 2])
        let windows = [window(1, focus: true), window(2)]
        controller.update(snapshot: snapshot([space(1)], windows: windows), states: states, lists: lists)
        controller.update(snapshot: snapshot([space(1)], windows: windows), states: states, lists: lists)
        XCTAssertEqual(bars.count, 1, "the same window is updated")
        controller.update(snapshot: snapshot([space(1, visible: false), space(2)], windows: windows), states: states, lists: lists)
        XCTAssertFalse(bars[0].isClosed, "kept on its hidden space to slide in with it")
        controller.update(snapshot: snapshot([space(1)], windows: windows), states: [1: SpaceBarState(mode: .bsp)],
                          lists: arranged([1, 2]))
        XCTAssertTrue(bars[0].isClosed)
        XCTAssertEqual(controller.barCount, 0)
    }

    /// With workspaces every bar is on the one space a display shows: the bar of a hidden workspace lay over the shown
    /// one's, which seemed to list no windows
    func testWorkspacesKeepOnlyTheBarOfTheShownOneAndPutNoBarOnASpace() {
        let controller = makeController()
        controller.spacesSlide = false
        let states = [1: SpaceBarState(mode: .stacked)]
        let lists = arranged([1, 2])
        let windows = [window(1, focus: true), window(2)]
        controller.update(snapshot: snapshot([space(1)], windows: windows), states: states, lists: lists)
        XCTAssertEqual(bars.count, 1)
        XCTAssertTrue(moved.isEmpty, "a workspace is no Mission Control space to put the bar on")
        controller.update(snapshot: snapshot([space(1, visible: false), space(2)], windows: windows), states: states, lists: lists)
        XCTAssertTrue(bars[0].isClosed, "the hidden workspace's bar goes")
    }

    func testAToggleShowsTheBarUntilShowChanges() {
        let controller = makeController()
        let states = [1: SpaceBarState(mode: .bsp)]
        let lists = arranged([1])
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        XCTAssertEqual(controller.barCount, 0)
        controller.toggle(spaceID: 1)
        XCTAssertEqual(controller.barCount, 1)
        controller.toggle(spaceID: 1)
        XCTAssertEqual(controller.barCount, 0)
        controller.toggle(spaceID: 1)
        config.show = .always
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        config.show = .auto
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        XCTAssertEqual(controller.barCount, 0, "a change of show ends the toggle")
    }

    func testHoverShowsATriggerAndTheBarAtOnceUntilThePointerLeaves() {
        config.show = .hover
        let controller = makeController()
        let states = [1: SpaceBarState(mode: .bsp)]
        let lists = arranged([1])
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        XCTAssertEqual(controller.triggerCount, 1)
        XCTAssertEqual(controller.barCount, 0)
        triggers[0].onHover(true)
        XCTAssertEqual(controller.barCount, 1)
        XCTAssertEqual(controller.triggerCount, 0, "the bar takes the trigger's place")
        bars[0].request(.pointer(inside: false))
        XCTAssertEqual(controller.barCount, 0)
        XCTAssertEqual(controller.triggerCount, 1)
    }

    func testThePointerLeavingTheTriggerHidesTheBar() {
        config.show = .hover
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        triggers[0].onHover(true)
        triggers[0].onHover(false)
        XCTAssertEqual(controller.barCount, 0)
    }

    func testAChangedSettingIsDrawnWithoutWaitingForAWindowEvent() {
        config.show = .always
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        XCTAssertEqual(bars[0].shown.last?.border, false)
        config.border = true
        controller.refresh()
        XCTAssertEqual(bars[0].shown.last?.border, true)
    }

    func testClicksArePassedOnAndPointerEventsStayInside() {
        config.show = .always
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        bars[0].request(.focus(windowID: 1))
        bars[0].request(.pointer(inside: true))
        XCTAssertEqual(requests, [.focus(windowID: 1)])
    }

    func testADockedBarShowsNoHoverTrigger() {
        config.show = .docked
        let controller = makeController()
        controller.update(snapshot: snapshot([space(1)]), states: [1: SpaceBarState(mode: .bsp)], lists: arranged([1]))
        XCTAssertEqual(controller.triggerCount, 0)
        XCTAssertEqual(controller.barCount, 1)
    }

    func testTheWindowsOfASpaceWithoutLayoutAreListedOnlyByABarShownAnyway() {
        let controller = makeController()
        let lists = [1: SpaceWindowList(entries: [.init(id: 5, role: .floating)])]
        let states = [1: SpaceBarState(mode: .off)]
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        XCTAssertEqual(controller.barCount, 0, "auto gives a space without layout no bar for covered windows")
        config.show = .always
        controller.update(snapshot: snapshot([space(1)]), states: states, lists: lists)
        XCTAssertEqual(controller.barCount, 1)
    }
}

// MARK: - View

@MainActor
final class ControlBarViewTests: XCTestCase {

    private var requests: [ControlBarRequest] = []

    private func view(_ sections: [ControlBarSection]) -> ControlBarView {
        let view = ControlBarView(request: { [unowned self] in requests.append($0) }, iconForPid: { _ in nil })
        view.update(ControlBarModel(spaceID: 1, edge: .right, frame: .zero, sections: sections), spaceIndex: 4)
        return view
    }

    private let items = [ControlBarItem(windowID: 1, pid: 10, title: "A"), ControlBarItem(windowID: 2, pid: 20, title: "B")]

    func testAnEntryThatIsOnIsMarked() {
        let on = ControlBarModel.action(.autoBalance, mode: .bsp, floating: [], autoBalances: true)
        let off = ControlBarModel.action(.autoBalance, mode: .bsp, floating: [], autoBalances: false)
        let bar = view([.actions([on, off])])
        XCTAssertEqual(bar.buttons.map(\.isOn), [true, false])
        XCTAssertNotEqual(bar.buttons[0].layer?.backgroundColor, bar.buttons[1].layer?.backgroundColor, "filled while on")
    }

    /// A click opens that one place as applying the layout does (its project, a new window on the space), not only the
    /// app and not the whole layout again
    func testAMissingPlaceOpensOnlyItsPlaceInsteadOfApplyingTheLayoutAgain() {
        let waiting = ControlBarWaiting(layout: "MB", places: [PlaceMatch(app: "Contacts", bundle: "com.apple.AddressBook"),
                                                               PlaceMatch(app: "Reminders")])
        let bar = view([.waiting(waiting)])
        bar.buttons[0].performClick(nil)
        XCTAssertEqual(requests, [.run(.openLayoutPlace(app: "com.apple.AddressBook", space: 4))])
    }

    func testEverySectionClickRunsItsCommandOrOpensItsChoice() {
        let actions = [ControlBarModel.action(.balance, mode: .bsp, floating: []), ControlBarModel.action(.gaps, mode: .bsp, floating: [])]
        let bar = view([.layout(.bsp), .windows(items, front: 1), .floating([ControlBarItem(windowID: 5, pid: 50, title: "F")], covered: [5]),
                        .actions(actions)])
        XCTAssertEqual(bar.buttons.count, 6)
        bar.buttons[5].performClick(nil)
        XCTAssertEqual(bar.shownChoices, actions[1].choices)
        bar.buttons[0...4].forEach { $0.performClick(nil) }
        XCTAssertEqual(requests, [.layoutMenu(space: 4, beside: nil, barEdge: .right), .focus(windowID: 1), .focus(windowID: 2),
                                  .focus(windowID: 5), .run(.balanceSpace)], "the layout opens the layout menu")
    }

    func testTheLayoutNameOpensTheLayoutMenu() throws {
        let bar = view([.presets(active: "Coding")])
        func names(in view: NSView) -> [ControlBarLayoutNameView] {
            ((view as? ControlBarLayoutNameView).map { [$0] } ?? []) + view.subviews.flatMap(names(in:))
        }
        let name = try XCTUnwrap(names(in: bar).first)
        _ = name.accessibilityPerformPress()
        XCTAssertEqual(requests, [.layoutMenu(space: 4, beside: nil, barEdge: .right)])
    }

    func testAChoiceIsAMenuThatRunsTheEntryClicked() throws {
        var chosen: [Command] = []
        let groups = [ControlBarChoiceGroup(choices: [ControlBarChoice(command: .rotateSpace(90), title: "90°", isSelected: true),
                                                      ControlBarChoice(command: .rotateSpace(180), title: "180°")]),
                      ControlBarChoiceGroup(choices: [ControlBarChoice(command: .balanceSpace, title: "Balance")])]
        let menu = ControlBarChoicesMenu.make(groups, symbolSize: 20) { chosen.append($0) }
        let entries = menu.items.compactMap { $0 as? ControlBarChoiceItem }
        XCTAssertEqual(entries.map(\.choice), groups.flatMap(\.choices))
        XCTAssertEqual(entries.filter { $0.state == .on }.map(\.choice.command), [.rotateSpace(90)])
        XCTAssertEqual(menu.items.filter(\.isSeparatorItem).count, 1, "a line between the groups")
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: menu.items.count - 1)
        XCTAssertEqual(chosen, [.rotateSpace(180), .balanceSpace])
    }

    func testTheValuesOfASettingStandUnderTheirHeading() {
        let gaps = ControlBarModel.action(.gaps, mode: .bsp, floating: [], gaps: ControlBarGaps(inner: 8, outer: 16, off: false))
        let menu = ControlBarChoicesMenu.make(gaps.choices, symbolSize: 20) { _ in }
        XCTAssertTrue(menu.items[0].isSectionHeader)
        XCTAssertEqual(menu.items[1...5].compactMap { ($0 as? ControlBarChoiceItem)?.choice }, gaps.choices[0].choices)
        XCTAssertEqual(menu.items[1...5].filter { $0.state == .on }.map(\.title), ["8 pt"])
    }

    func testAChoiceOpensTowardsTheMiddleOfTheScreen() {
        let button = CGRect(x: 100, y: 200, width: 30, height: 30)
        let menu = CGSize(width: 180, height: 120)
        XCTAssertEqual(ControlBarView.choicesOrigin(beside: button, menuSize: menu, barEdge: .right), CGPoint(x: -80, y: 230))
        XCTAssertEqual(ControlBarView.choicesOrigin(beside: button, menuSize: menu, barEdge: .left), CGPoint(x: 130, y: 230))
        XCTAssertEqual(ControlBarView.choicesOrigin(beside: button, menuSize: menu, barEdge: .top), CGPoint(x: 100, y: 200))
        XCTAssertEqual(ControlBarView.choicesOrigin(beside: button, menuSize: menu, barEdge: .bottom), CGPoint(x: 100, y: 350))
    }

    func testTheFrontWindowHasARingLikeItsBorderAndTheCoveredOnesAFill() {
        let bar = view([.windows(items, front: 2), .floating([ControlBarItem(windowID: 5, pid: 50, title: "F")], covered: [5])])
        XCTAssertEqual(bar.buttons.filter(\.hasRing).compactMap(\.windowID), [2])
        let filled = bar.buttons.filter { $0.layer?.backgroundColor != NSColor.clear.cgColor }.compactMap(\.windowID)
        XCTAssertEqual(filled, [5])
    }

    func testTheFocusMarkTakesHalfTheBorderWidthWithinLimits() {
        let color = CGColor(gray: 1, alpha: 1)
        XCTAssertEqual(ControlBarFocusMark(color: color, borderWidth: 4).width, 2)
        XCTAssertEqual(ControlBarFocusMark(color: color, borderWidth: 1).width, 1.5)
        XCTAssertEqual(ControlBarFocusMark(color: color, borderWidth: 12).width, 3)
    }

    func testTheThemeSetsTheCorners() {
        var model = ControlBarModel(spaceID: 1, edge: .left, thickness: 32, frame: .zero, sections: [])
        XCTAssertEqual(model.cornerRadius, 8, "a quarter of the thickness, as a soft pill")
        XCTAssertEqual(model.innerCornerRadius, 4, "concentric: less the room around a button")
        model.theme = .rounded
        XCTAssertEqual(model.cornerRadius, 16)
        XCTAssertEqual(model.innerCornerRadius, 12, "round marks in a capsule")
        model.theme = .square
        XCTAssertEqual(model.cornerRadius, 2)
        XCTAssertEqual(model.innerCornerRadius, 1.5)
    }

    func testButtonsAreKeptWhileTheirWindowsStayTheSame() {
        let bar = view([.windows(items, front: 1)])
        let before = bar.buttons.map(ObjectIdentifier.init)
        bar.update(ControlBarModel(spaceID: 1, edge: .right, frame: .zero, sections: [.windows(items, front: 2)]),
                   spaceIndex: 4)
        XCTAssertEqual(bar.buttons.map(ObjectIdentifier.init), before, "a button replaced while clicked loses the click")
    }

    func testSizeBackgroundAndBorderFollowTheSettings() {
        let bar = view([.layout(.bsp)])
        func width(_ button: ControlBarButton) -> CGFloat? { button.constraints.first { $0.firstAttribute == .width }?.constant }
        XCTAssertEqual(width(bar.buttons[0]), 24, "small by default")
        XCTAssertTrue(bar.showsBackground)
        XCTAssertFalse(bar.showsBorder)
        bar.update(ControlBarModel(spaceID: 1, edge: .right, thickness: 48, backgroundOpacity: 0, border: true, frame: .zero,
                                   sections: [.layout(.bsp)]), spaceIndex: 4)
        XCTAssertEqual(width(bar.buttons[0]), 40, "built again for the new size")
        XCTAssertFalse(bar.showsBackground, "only the buttons at an opacity of 0")
        XCTAssertTrue(bar.showsBorder, "drawn above the glass")
    }

    func testTheSpaceSectionExplainsItselfAndARightClickOpensTheAppMenuOrTheLayoutMenu() {
        let appMenu = NSMenu(title: "TilingBud")
        let layoutMenu = NSMenu(title: "Layout")
        var menuSpaces: [Int] = []
        let bar = ControlBarView(request: { [unowned self] in requests.append($0) }, appMenu: { appMenu },
                                 layoutMenu: { menuSpaces.append($0); return layoutMenu }, iconForPid: { _ in nil })
        let label = ControlBarSpaceLabel(segments: [.init(text: "7", kind: .number)], block: .first, help: "Space 7: Work")
        let balance = ControlBarModel.action(.balance, mode: .bsp, floating: [])
        bar.update(ControlBarModel(spaceID: 1, edge: .right, frame: .zero, sections: [.space(label), .layout(.bsp), .actions([balance])]),
                   spaceIndex: 4)
        XCTAssertEqual(bar.spaceLabel?.helpText, "Space 7: Work")
        XCTAssertEqual(bar.buttons.count, 2, "the label is no button")
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertTrue(bar.menu(for: event) === appMenu)
        XCTAssertTrue(bar.buttons[1].menu(for: event) === appMenu, "an action has no menu of its own")
        XCTAssertTrue(bar.buttons[0].menu(for: event) === layoutMenu, "the layout button: the space's layout menu")
        XCTAssertEqual(menuSpaces, [4])
    }

    func testTheBlockFollowsTheLabelWhenTheEdgeTurnsVertical() {
        let bar = ControlBarView(request: { _ in }, iconForPid: { _ in nil })
        bar.frame = CGRect(x: 0, y: 0, width: 300, height: 32)
        let label = ControlBarSpaceLabel(segments: [.init(text: "7", kind: .number)], block: .label, help: "")
        bar.update(ControlBarModel(spaceID: 1, edge: .bottom, frame: .zero, sections: [.space(label), .layout(.bsp)]), spaceIndex: 7)
        bar.layoutSubtreeIfNeeded()
        bar.frame = CGRect(x: 0, y: 0, width: 32, height: 300)
        bar.update(ControlBarModel(spaceID: 1, edge: .left, frame: .zero, sections: [.space(label), .layout(.bsp)]), spaceIndex: 7)
        bar.layoutSubtreeIfNeeded()
        let block = bar.blockFrame
        let labelFrame = bar.spaceLabel.map { bar.convert($0.frame, from: $0.superview) }
        XCTAssertEqual(block?.width, 32, "across the vertical bar")
        XCTAssertEqual(block?.maxY, 300, "from the bar's top")
        XCTAssertEqual(block?.minY, labelFrame?.minY, "down to the label's end")
    }

    func testTheModeIsCenteredAndTheEndSectionsSitAtTheBarsEnd() throws {
        let bar = ControlBarView(request: { _ in }, iconForPid: { _ in nil })
        bar.frame = CGRect(x: 0, y: 0, width: 600, height: 32)
        bar.update(ControlBarModel(spaceID: 1, edge: .bottom, frame: .zero, sections: [.layout(.bsp), .mode("resize"), .actions([])],
                                   placements: [.mode: .center, .actions: .end]), spaceIndex: 1)
        bar.layoutSubtreeIfNeeded()
        let mode = try XCTUnwrap(bar.modeLabel)
        let frame = bar.convert(mode.frame, from: mode.superview)
        XCTAssertEqual(frame.midX, 300, accuracy: 0.5, "in the middle of the bar")
        XCTAssertEqual(mode.helpText, "Shortcut mode resize: Escape leaves it")
        XCTAssertEqual(bar.buttons.count, 1, "the mode is a label, no button")
    }

    /// The Settings preview: a bar as long as its sections, more of them at the start than at the end
    func testTheModeKeepsASectionsDistanceWhenTheMiddleIsTaken() throws {
        let items = (1...4).map { ControlBarItem(windowID: $0, pid: $0, title: "") }
        let sections: [ControlBarSection] = [.layout(.bsp), .windows(items, front: nil), .mode("resize"), .actions([])]
        let model = ControlBarModel(spaceID: 1, edge: .bottom, frame: .zero, sections: sections,
                                    placements: [.mode: .center, .actions: .end])
        let length = ControlBarModel.frame(for: sections, edge: .bottom, thickness: 32, in: CGRect(x: 0, y: 0, width: 2000, height: 800)).width
        let bar = ControlBarView(request: { _ in }, iconForPid: { _ in nil })
        bar.frame = CGRect(x: 0, y: 0, width: length, height: 32)
        bar.update(model, spaceIndex: 1)
        bar.layoutSubtreeIfNeeded()
        let mode = try XCTUnwrap(bar.modeLabel)
        let frame = bar.convert(mode.frame, from: mode.superview)
        let lastWindow = try XCTUnwrap(bar.buttons.last { $0.windowID != nil })
        let windowEnd = bar.convert(lastWindow.frame, from: lastWindow.superview).maxX
        XCTAssertGreaterThanOrEqual(frame.minX - windowEnd, ControlBarModel.separatorLength + ControlBarModel.spacing - 0.5,
                                    "apart from the windows, not against them")
    }

    func testTheBlockFillsTheBarFromItsStartLikeAPillsBlock() {
        let bar = ControlBarView(request: { _ in }, iconForPid: { _ in nil })
        bar.frame = CGRect(x: 0, y: 0, width: 300, height: 32)
        let label = ControlBarSpaceLabel(segments: [.init(text: "7", kind: .number), .init(text: "Dev", kind: .name)], block: .first, help: "")
        bar.update(ControlBarModel(spaceID: 1, edge: .bottom, frame: .zero, sections: [.space(label), .layout(.bsp)]), spaceIndex: 7)
        bar.layoutSubtreeIfNeeded()
        let block = bar.blockFrame
        XCTAssertEqual(block?.minX, 0, "from the bar's start")
        XCTAssertEqual(block?.height, 32, "across the whole bar")
        let number = SpaceLabelLayout(label, buttonLength: 24, vertical: false, atBarStart: true).pieces[0]
        XCTAssertEqual(number.textStart + ControlBarModel.contentInset, SpaceLabelLayout.cellBlockPadding,
                       "with the bar's inset, the same room before the cell as after it")
        XCTAssertEqual(number.length, number.textStart + number.textLength + SpaceLabelLayout.cellBlockPadding)
        let labelStart = bar.spaceLabel.map { bar.convert($0.frame, from: $0.superview).minX } ?? 0
        XCTAssertEqual(block?.maxX, labelStart + number.length, "up to the end of the number")
        bar.update(ControlBarModel(spaceID: 1, edge: .bottom, frame: .zero,
                                   sections: [.space(ControlBarSpaceLabel(segments: label.segments, block: .none, help: ""))]), spaceIndex: 7)
        bar.layoutSubtreeIfNeeded()
        XCTAssertNil(bar.blockFrame)
    }

    func testADisabledActionSaysWhy() {
        let bar = view([.actions([ControlBarAction(entry: .balance, title: "Balance", symbol: .balance, command: .balanceSpace,
                                                   disabledReason: "Needs Split")])])
        XCTAssertFalse(bar.buttons[0].isEnabled)
        XCTAssertEqual(bar.buttons[0].helpText, "Balance: Needs Split")
    }

    func testAnAppIconShowsItsCountListsItsWindowsAndIsMarkedForAnyOfThem() throws {
        let group = ControlBarItem(windowID: 1, pid: 10, title: "Safari",
                                   group: [ControlBarWindow(windowID: 1, title: "One"), ControlBarWindow(windowID: 2, title: "Two")],
                                   focusedWindowID: nil)
        let bar = view([.windows([group], front: 2)])
        let button = bar.buttons[0]
        XCTAssertTrue(button.subviews.contains { ($0 as? ControlBarCountBadge)?.text == "2" }, "the number of windows")
        XCTAssertTrue(button.hasRing, "marked while one of its windows is in front")
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        host.contentView = bar
        bar.presentHelp(for: button)
        XCTAssertTrue(bar.showsWindowList, "resting on it lists the windows")
        let menu = try XCTUnwrap(button.menu)
        XCTAssertEqual(menu.items.map(\.title), ["One", "Two"], "each window with its window menu")
    }

    func testAWindowWithAWarningExplainsItAndOffersARestart() throws {
        let warning = "F does not answer Accessibility"
        let bar = view([.floating([ControlBarItem(windowID: 5, pid: 50, title: "F", warning: warning)], covered: [])])
        XCTAssertEqual(bar.buttons[0].helpText, warning)
        XCTAssertFalse(bar.buttons[0].subviews.isEmpty, "the warning sign")
        let menu = try XCTUnwrap(bar.buttons[0].menu)
        XCTAssertEqual(menu.items.count, 1, "nothing else works without Accessibility")
        _ = menu.items[0].target?.perform(menu.items[0].action)
        XCTAssertEqual(requests, [.restartApp(pid: 50)])
    }

    func testAWindowOfAnAppTilingBudMayNotControlOffersSystemSettings() throws {
        let item = ControlBarItem(windowID: 5, pid: 50, title: "F", warning: "TilingBud may not control F", refusal: .notAllowed)
        let bar = view([.floating([item], covered: [])])
        let menu = try XCTUnwrap(bar.buttons[0].menu)
        XCTAssertEqual(menu.items.map(\.title), ["Open System Settings"])
        _ = menu.items[0].target?.perform(menu.items[0].action)
        XCTAssertEqual(requests, [.openAccessibilitySettings])
    }

    func testAnIconsMenuIsTheWindowMenuOfItsWindow() throws {
        let windowMenu = NSMenu(title: "window 5")
        let bar = ControlBarView(request: { _ in }, windowMenu: { $0 == 5 ? windowMenu : nil }, iconForPid: { _ in nil })
        bar.update(ControlBarModel(spaceID: 1, edge: .right, frame: .zero,
                                   sections: [.floating([ControlBarItem(windowID: 5, pid: 50, title: "F")], covered: [])]), spaceIndex: 4)
        XCTAssertIdentical(bar.buttons[0].menu, windowMenu, "the same menu as in the menu bar")
    }
}

// MARK: - Docking

final class ControlBarDockingTests: XCTestCase {

    func testDockingWritesTheAppsRuleOnlyAfterTheUserAgreed() {
        var text = "[tiling]\n"
        var asked: [String] = []
        XCTAssertFalse(ControlBarDocking.dock(app: "Notes", edge: .left, confirm: { message, _ in asked.append(message); return false },
                                              edit: { text = $0(text) }))
        XCTAssertEqual(text, "[tiling]\n", "nothing written without confirmation")
        XCTAssertEqual(asked.count, 1)

        XCTAssertTrue(ControlBarDocking.dock(app: "Notes", edge: .left, confirm: { _, explanation in
            XCTAssertTrue(explanation.contains("every window of the app"))
            return true
        }, edit: { text = $0(text) }))
        let rule = WindowRuleParser.parse(TOMLLite.parse(text)).rules.first
        XCTAssertEqual(rule?.dock, .left)
    }
}

final class ActionSymbolTests: XCTestCase {

    func testCommandsGetTheirOwnSymbolAndVariantsTellApart() {
        XCTAssertEqual(ActionSymbol(.balanceSpace), .balance)
        XCTAssertEqual(ActionSymbol(.toggleZoom(fullscreen: false)), .zoomParent)
        XCTAssertEqual(ActionSymbol(.toggleZoom(fullscreen: true)), .zoomFullScreen)
        XCTAssertEqual(ActionSymbol(.setSpaceGaps(inner: .by(2), outer: nil)), .innerGap)
        XCTAssertEqual(ActionSymbol(.setSpaceGaps(inner: nil, outer: .by(2))), .outerGap)
        XCTAssertEqual(ActionSymbol(.setSpaceGaps(inner: .reset, outer: .reset)), .toggleGaps)
        XCTAssertEqual(ActionSymbol(.mirrorSpace(.horizontal)), .mirrorLeftRight, "space --mirror y swaps left and right")
        XCTAssertEqual(ActionSymbol(.focusWindow(.direction(.west))), .focusWest, "a direction shows where the focus goes")
        XCTAssertEqual(ActionSymbol(.focusWindow(.next)), .focusWindow)
        XCTAssertNil(ActionSymbol(.reloadConfig), "keeps a system symbol")
    }

    func testEverySymbolHasItsImageInTheAssetCatalog() {
        for symbol in ActionSymbol.allCases {
            let image = symbol.image(size: 20)
            XCTAssertNotNil(image, "\(symbol) has no image set \(symbol.assetName)")
            XCTAssertEqual(image?.size, NSSize(width: 20, height: 20))
            XCTAssertEqual(image?.isTemplate, true)
        }
    }
}

final class ControlBarFocusMarkTests: XCTestCase {
    func testTheRingRunsAroundTheIconsShapeAtTheSameDistance() {
        let mark = ControlBarFocusMark(color: CGColor(gray: 1, alpha: 1), borderWidth: 4)
        let ring = mark.ringPath(around: CGRect(x: 0, y: 0, width: 1024, height: 1024)).boundingBox
        let distance = ControlBarFocusMark.gap + mark.width / 2
        XCTAssertEqual(ring.minX, 100 - distance, accuracy: 0.01, "outside the shape's left edge by the gap and half the line")
        XCTAssertEqual(ring.width, 824 + 2 * distance, accuracy: 0.01)
    }
}
