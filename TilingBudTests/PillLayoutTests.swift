// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PillLayoutTests.swift
//  TilingBudTests
//
//  Pill widths follow labels, icon slots and options only: focus and titles never move the menu bar.
//

import XCTest
@testable import TilingBud

@MainActor
final class PillLayoutTests: XCTestCase {

    private let measure: (String, SpaceLabelPart.Segment) -> CGSize = { text, _ in CGSize(width: CGFloat(text.count) * 7, height: 16) }

    private func layout(_ inputs: [PillLayout.Input], _ configure: (inout MenuBarConfig) -> Void = { _ in }) -> PillLayout {
        var options = MenuBarConfig()
        configure(&options)
        return PillLayout(inputs, options: options, measure: measure)
    }

    private func pill(_ index: Int, icons: Int, focused: Bool = false, label: String? = nil) -> PillLayout.Input {
        PillLayout.Input(spaceIndex: index, label: [SpaceLabelPart.Segment(text: label ?? "\(index)", kind: label == nil ? .number : .name)],
                         icons: icons, showsTitle: focused)
    }

    func testAModeStandsOnABlockBeforeThePills() throws {
        let without = layout([pill(1, icons: 1)])
        let with = PillLayout([pill(1, icons: 1)], options: MenuBarConfig(), mode: "resize", measure: measure)
        let block = try XCTUnwrap(with.modeBlock)
        XCTAssertNil(without.modeBlock)
        XCTAssertEqual(block.width, 6 * 7 + 2 * MenuBarLayout.labelBlockPadding)
        XCTAssertEqual(with.pills[0].frame.minX, block.maxX + PillLayout.modeGap, accuracy: 0.001)
        XCTAssertEqual(with.totalLength - without.totalLength, block.width + PillLayout.modeGap, accuracy: 0.001)
    }

    /// The mark of an available update comes first, then the pills
    func testTheUpdateMarkComesBeforeThePills() throws {
        let without = layout([pill(1, icons: 1)])
        let with = PillLayout([pill(1, icons: 1)], options: MenuBarConfig(), update: true, measure: measure)
        let mark = try XCTUnwrap(with.updateFrame)
        XCTAssertNil(without.updateFrame)
        XCTAssertEqual(mark.minX, without.pills[0].frame.minX, accuracy: 0.001)
        XCTAssertEqual(with.pills[0].frame.minX, mark.maxX + PillLayout.modeGap, accuracy: 0.001)
    }

    func testTheItemDrawsTheModeName() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        view.modeName = "resize"
        view.updateSpaces(totalWidth: view.makeLayout().totalLength)
        let texts = view.layer?.sublayers?.compactMap { ($0 as? CATextLayer)?.string as? String } ?? []
        XCTAssertTrue(texts.contains("resize"), "\(texts)")
        view.modeName = nil
        view.updateSpaces(totalWidth: view.makeLayout().totalLength)
        XCTAssertFalse((view.layer?.sublayers?.compactMap { ($0 as? CATextLayer)?.string as? String } ?? []).contains("resize"))
    }

    func testMovingTheFocusMovesTheTitleAreaButKeepsTheLength() {
        let before = layout([pill(1, icons: 2, focused: true), pill(2, icons: 1)]) { $0.showWindowTitle = true }
        let after = layout([pill(1, icons: 2), pill(2, icons: 1, focused: true)]) { $0.showWindowTitle = true }

        XCTAssertEqual(before.totalLength, after.totalLength, accuracy: 0.001)
        XCTAssertNotNil(before.pills[0].titleFrame)
        XCTAssertNil(after.pills[0].titleFrame)
        XCTAssertEqual(after.pills[1].titleFrame?.width, 160, "the configured title width, whatever the title")
    }

    func testTheTitleFollowsTheActiveIconAndPrecedesTheOthers() {
        let pill = layout([pill(1, icons: 3, focused: true)]) { $0.showWindowTitle = true }.pills[0]
        let title = pill.titleFrame ?? .zero
        XCTAssertGreaterThanOrEqual(title.minX, pill.slotX[0] + MenuBarLayout.iconSizeMax, "after the active icon")
        XCTAssertLessThanOrEqual(title.maxX, pill.slotX[1], "before the other icons")
    }

    func testWithCompactIconsTheTitleFollowsAllIcons() {
        let pill = layout([pill(1, icons: 3, focused: true)]) { $0.showWindowTitle = true; $0.compactIcons = true }.pills[0]
        XCTAssertGreaterThanOrEqual(pill.titleFrame?.minX ?? 0, pill.slotX[2] + MenuBarLayout.iconSizeMax, "no icon under the title")
        XCTAssertLessThanOrEqual(pill.titleFrame?.maxX ?? .infinity, pill.frame.maxX)
    }

    func testMovingTheFocusBetweenSpacesWithDifferentIconCountsKeepsTheLength() {
        for compact in [false, true] {
            let onFew = layout([pill(1, icons: 1, focused: true), pill(2, icons: 4)]) { $0.showWindowTitle = true; $0.compactIcons = compact }
            let onMany = layout([pill(1, icons: 1), pill(2, icons: 4, focused: true)]) { $0.showWindowTitle = true; $0.compactIcons = compact }
            XCTAssertEqual(onFew.totalLength, onMany.totalLength, accuracy: 0.001, compact ? "compact" : "normal")
        }
    }

    func testFocusOnASpaceWithoutIconsKeepsTheLength() {
        for compact in [false, true] {
            let onIcons = layout([pill(1, icons: 2, focused: true), pill(2, icons: 0)]) { $0.showWindowTitle = true; $0.compactIcons = compact }
            let onEmpty = layout([pill(1, icons: 2), pill(2, icons: 0, focused: true)]) { $0.showWindowTitle = true; $0.compactIcons = compact }
            XCTAssertEqual(onIcons.totalLength, onEmpty.totalLength, accuracy: 0.001)
        }
    }

    func testWithoutTheTitleNoPillReservesRoom() {
        let focused = layout([pill(1, icons: 2, focused: true)])
        let other = layout([pill(1, icons: 2)])
        XCTAssertNil(focused.pills[0].titleFrame)
        XCTAssertEqual(focused.totalLength, other.totalLength, accuracy: 0.001)
    }

    func testTheLayoutSymbolHasOneWidthInEveryModeAndIsEmptyForOff() {
        let widths = LayoutMode.allCases.map { mode in
            layout([PillLayout.Input(spaceIndex: 1, label: SpaceLabelPart.segments([.number, .layout], name: nil, number: 1, shortcut: nil, layout: mode),
                                     icons: 2, showsTitle: false)])
        }
        for other in widths.dropFirst() {
            XCTAssertEqual(other.totalLength, widths[0].totalLength, accuracy: 0.001, "a mode change keeps the width")
        }
        XCTAssertEqual(widths[0].pills[0].labelFrames[1].width, LayoutSymbol.size)
        XCTAssertNil(LayoutSymbol.path(for: .off, in: CGRect(x: 0, y: 0, width: 11, height: 11)))
        for mode in LayoutMode.allCases where mode != .off {
            let path = LayoutSymbol.path(for: mode, in: CGRect(x: 2, y: 3, width: 11, height: 11))
            XCTAssertEqual(path.map { CGRect(x: 2, y: 3, width: 11, height: 11).insetBy(dx: -0.01, dy: -0.01).contains($0.boundingBox) }, true, "\(mode) inside its frame")
        }
    }

    func testWithoutTheLayoutPartNoPillReservesTheSymbol() {
        let plain = layout([pill(1, icons: 1)])
        let withSymbol = layout([PillLayout.Input(spaceIndex: 1, label: SpaceLabelPart.segments([.number, .layout], name: nil, number: 1, shortcut: nil),
                                                  icons: 1, showsTitle: false)])
        XCTAssertEqual(withSymbol.totalLength - plain.totalLength, 7 + LayoutSymbol.size, accuracy: 0.001, "one space and the symbol")
    }

    // MARK: - Themes

    func testThemesDifferInTheirCorners() {
        XCTAssertEqual(PillTheme(MenuBarConfig()).cornerRadius, 6, "soft is the default")
        var square = MenuBarConfig()
        square.theme = .square
        XCTAssertEqual(PillTheme(square).cornerRadius, 1.5)
        square.theme = .rounded
        XCTAssertEqual(PillTheme(square).cornerRadius, MenuBarLayout.menuBarHeight / 2, "round ends")
        XCTAssertEqual(layout([pill(1, icons: 2), pill(2, icons: 1)]).totalLength,
                       layout([pill(1, icons: 2), pill(2, icons: 1)]) { $0.theme = .square }.totalLength, accuracy: 0.001,
                       "a theme changes no width")
    }

    func testASegmentedBarStandsTogetherAndIsRoundedAtItsEnds() {
        let apart = layout([pill(1, icons: 1), pill(2, icons: 1), pill(3, icons: 1)])
        let bar = layout([pill(1, icons: 1), pill(2, icons: 1), pill(3, icons: 1)]) { $0.segmented = true }
        XCTAssertEqual(bar.pills[1].frame.minX - bar.pills[0].frame.maxX, 1, accuracy: 0.001, "room for the divider")
        XCTAssertEqual(bar.dividers, [bar.pills[0].frame.maxX + 0.5, bar.pills[1].frame.maxX + 0.5], "a divider between two segments")
        XCTAssertTrue(apart.dividers.isEmpty)
        XCTAssertEqual(apart.totalLength - bar.totalLength, 2 * (apart.theme.pillGap - 1), accuracy: 0.001)
        XCTAssertEqual(MenuBarStatusView.roundedCorners(of: bar.pills[0], theme: bar.theme), [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        XCTAssertEqual(MenuBarStatusView.roundedCorners(of: bar.pills[1], theme: bar.theme), [])
        XCTAssertEqual(MenuBarStatusView.roundedCorners(of: bar.pills[2], theme: bar.theme), [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
        XCTAssertEqual(MenuBarStatusView.roundedCorners(of: apart.pills[1], theme: apart.theme),
                       [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner], "separate pills: every corner")
    }

    func testEveryDisplayGroupIsABarOfItsOwn() {
        var second = pill(3, icons: 1)
        second.startsGroup = true
        let bar = layout([pill(1, icons: 1), pill(2, icons: 1), second]) { $0.segmented = true }
        XCTAssertTrue(bar.pills[1].isGroupEnd)
        XCTAssertTrue(bar.pills[2].isGroupStart)
        XCTAssertEqual(bar.pills[2].frame.minX - bar.pills[1].frame.maxX, PillLayout.groupGap, accuracy: 0.001)
        XCTAssertEqual(bar.dividers.count, 1, "no divider across the group gap")
    }

    func testTheFirstPartStandsOnABlockAtTheLeftEdge() {
        let bar = layout([pill(1, icons: 1, focused: true), pill(2, icons: 1)])
        let moved = layout([pill(1, icons: 1), pill(2, icons: 1, focused: true)])
        let block = bar.pills[0].labelBlock
        XCTAssertEqual(block?.minX, bar.pills[0].frame.minX, "from the pill's left edge")
        XCTAssertEqual(block?.height, bar.pills[0].frame.height, "full height")
        XCTAssertEqual(bar.pills[0].partsOnBlock, 1)
        XCTAssertEqual(bar.pills[0].labelTexts, ["1"], "the part on its block has no space before it")
        XCTAssertEqual(bar.pills[0].labelFrames[0].midX, block?.midX ?? 0, accuracy: 0.001, "centered in its block")
        XCTAssertEqual(bar.totalLength, moved.totalLength, accuracy: 0.001, "moving the focus keeps the length")
        XCTAssertEqual(layout([pill(1, icons: 1, label: "Mail")]).pills[0].labelTexts, ["Mail"], "any first part, also a name")
        XCTAssertNil(layout([pill(1, icons: 1)]) { $0.labelBlock = .none }.pills[0].labelBlock, "the option turns it off")
    }

    func testABlockWithNothingAfterItReachesThePillsEnd() {
        let empty = layout([pill(1, icons: 0, focused: true)]).pills[0]
        XCTAssertEqual(empty.labelBlock, empty.frame, "no icons after the label: no strip of the pill's fill at its end")
        XCTAssertEqual(empty.labelFrames[0].minX - empty.frame.minX, empty.frame.maxX - empty.labelFrames[0].maxX, accuracy: 0.001,
                       "the same padding on both sides")
        let withIcons = layout([pill(1, icons: 1, focused: true)]).pills[0]
        XCTAssertLessThan(withIcons.labelBlock?.maxX ?? .infinity, withIcons.frame.maxX, "with icons it ends after the label")
    }

    func testTheWholePillCanBeTheBlock() {
        let focused = layout([pill(1, icons: 2, focused: true), pill(2, icons: 1)]) { $0.labelBlock = .pill }
        let wholeLabel = layout([pill(1, icons: 2, focused: true), pill(2, icons: 1)]) { $0.labelBlock = .label }
        XCTAssertEqual(focused.pills[0].labelBlock, focused.pills[0].frame)
        XCTAssertEqual(focused.pills[0].partsOnBlock, 1, "every part of the label is drawn on it")
        XCTAssertEqual(focused.totalLength, wholeLabel.totalLength, accuracy: 0.001, "the same room as a block over the whole label")
        XCTAssertEqual(focused.pills[0].labelFrames, wholeLabel.pills[0].labelFrames, "the label in the same place")
        XCTAssertEqual(focused.theme.blockAlpha(.normal), 0, "only the focused pill shows it")
        XCTAssertEqual(focused.theme.blockAlpha(.focused), 1)
        XCTAssertEqual(focused.theme.blockAlpha(.shown), 0.65, "a display without the focus marks its space a little weaker")
    }

    func testTheNameAndTheLargerNumberStandOnOneBaseline() {
        let label = SpaceLabelPart.segments([.name, .number], name: "Mail", number: 1, shortcut: nil)
        let pill = PillLayout([PillLayout.Input(spaceIndex: 1, label: label, icons: 0, showsTitle: false)], options: MenuBarConfig()).pills[0]
        let baselines = zip(label, pill.labelFrames).map { segment, frame in frame.maxY - PillLayout.font(of: segment).ascender }
        XCTAssertEqual(baselines[0], baselines[1], accuracy: 0.001, "the name does not stand higher than the number")
        let number = PillLayout.font(of: label[1])
        XCTAssertEqual(baselines[1] + number.capHeight / 2, pill.frame.height / 2, accuracy: 0.001, "the larger capitals are centered")
    }

    func testTheWholeLabelCanStandOnTheBlock() {
        let label = SpaceLabelPart.segments([.number, .name, .shortcut], name: "Mail", number: 1, shortcut: KeyCombo.parse("ctrl+1"))
        let pill = layout([PillLayout.Input(spaceIndex: 1, label: label, icons: 1, showsTitle: true)]) { $0.labelBlock = .label }.pills[0]
        XCTAssertEqual(pill.partsOnBlock, 3)
        XCTAssertEqual(pill.labelTexts, ["1", " Mail", " ⌃1"])
        XCTAssertEqual(pill.labelBlock?.maxX ?? 0, (pill.labelFrames.last?.maxX ?? 0) + MenuBarLayout.labelBlockPadding, accuracy: 0.001)
        XCTAssertLessThan(pill.labelBlock?.maxX ?? .infinity, pill.slotX[0], "the icons follow the block")
    }

    func testAnotherAppAddsOneSlot() {
        let one = layout([pill(1, icons: 1)])
        let two = layout([pill(1, icons: 2)])
        XCTAssertEqual(two.totalLength - one.totalLength, MenuBarLayout.iconTotalWidth, accuracy: 0.001)
    }

    func testCompactSlotsHaveOneWidthAndTheLastIconIsShownInFull() {
        let three = layout([pill(1, icons: 3)]) { $0.compactIcons = true }
        let four = layout([pill(1, icons: 4)]) { $0.compactIcons = true }
        XCTAssertEqual(four.totalLength - three.totalLength, MenuBarLayout.iconTotalWidthCompact, accuracy: 0.001)
        let lastIconEnd = four.pills[0].slotX[3] + MenuBarLayout.iconSizeMax
        XCTAssertLessThanOrEqual(lastIconEnd, four.pills[0].frame.maxX)
    }

    func testAtMostTheMaximumOfSlots() {
        let many = layout([pill(1, icons: 9)])
        XCTAssertEqual(many.pills[0].slotX.count, MenuBarLayout.maxIconsPerSpace)
        XCTAssertTrue(layout([pill(1, icons: 3)]) { $0.showIcons = false }.pills[0].slotX.isEmpty)
    }

    func testPillsFollowEachOtherWithAGapAndTheMargins() {
        let result = layout([pill(1, icons: 0), pill(2, icons: 1)]) { $0.leftMargin = 3; $0.rightMargin = 2 }
        XCTAssertEqual(result.pills[0].frame.minX, 3)
        XCTAssertEqual(result.pills[1].frame.minX, result.pills[0].frame.maxX + result.theme.pillGap, accuracy: 0.001)
        XCTAssertEqual(result.totalLength, result.pills[1].frame.maxX + 2, accuracy: 0.001)
    }

    /// The status item as drawn: a new title and a focus change keep its length (the menu bar does not move)
    func testTheStatusItemKeepsItsLengthForTitlesAndFocus() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        let mail = Window(id: 7, pid: 1, app: "Mail", title: "a", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300),
                          hasFocus: true, state: .shown, isSticky: false)
        view.options.showWindowTitle = true
        view.spaces = [
            Space(id: 1, index: 1, label: "", type: .float, display: 1, hasFocus: true, isVisible: true),
            Space(id: 2, index: 2, label: "", type: .float, display: 1, hasFocus: false, isVisible: false),
        ]
        view.spaceWindows = [1: [mail]]
        view.focusedWindow = mail
        view.icon = { _ in icon }
        let length = view.makeLayout().totalLength

        view.focusedWindow = mail.withTitle(String(repeating: "long title ", count: 30))
        XCTAssertEqual(view.makeLayout().totalLength, length, "a new title")

        view.spaces = view.spaces.map {
            Space(id: $0.id, index: $0.index, label: $0.label, type: $0.type, display: $0.display,
                  hasFocus: $0.id == 2, isVisible: $0.id == 2)
        }
        view.focusedWindow = nil
        XCTAssertEqual(view.makeLayout().totalLength, length, "the focus on another space")
    }

    func testADisplayWithoutTheFocusShowsTheTitleOfItsShownSpace() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 600, height: 22))
        view.options.showWindowTitle = true
        view.spaces = [Space(id: 1, index: 1, label: "", type: .float, display: 2, hasFocus: false, isVisible: true),
                       Space(id: 2, index: 2, label: "", type: .float, display: 2, hasFocus: false, isVisible: false)]
        view.shownWindowTitles = [1: "Inbox"]
        let layout = view.makeLayout()
        XCTAssertNotNil(layout.pills[0].titleFrame, "the shown space holds the title")
        XCTAssertNil(layout.pills[1].titleFrame)
        view.updateSpaces()
        let texts = (view.layer?.sublayers ?? []).compactMap { ($0 as? CATextLayer)?.string as? String }
        XCTAssertTrue(texts.contains("Inbox"))
    }

    func testCompactIconsLieAboveAnOpaquePill() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        view.options.compactIcons = true
        view.options.labelBlock = .pill
        let windows = (1...3).map { Window(id: $0, pid: $0, app: "App\($0)", title: "", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300),
                                          hasFocus: $0 == 1, state: .shown, isSticky: false) }
        view.spaces = [Space(id: 1, index: 1, label: "", type: .float, display: 1, hasFocus: true, isVisible: true)]
        view.spaceWindows = [1: windows]
        view.icon = { _ in NSImage(size: NSSize(width: 16, height: 16)) }
        view.updateSpaces()
        let sublayers = view.layer?.sublayers ?? []
        let background = sublayers.first { $0.zPosition == MenuBarStatusView.backgroundZPosition }
        XCTAssertNotNil(background)
        XCTAssertTrue(sublayers.filter { $0 !== background }.allSatisfy { $0.zPosition > MenuBarStatusView.backgroundZPosition },
                      "every icon, also the ones behind the first, lies above the pill's fill")
    }

    func testTheLabelShowsTheSwitchShortcutSmallerAndWeaker() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        view.spaces = [Space(id: 1, index: 7, label: "Work", type: .float, display: 1, hasFocus: true, isVisible: true)]
        view.switchShortcuts = SpaceSwitchShortcuts(entries: [.init(target: .index(7), combo: KeyCombo.parse("ctrl+f1")!)])
        view.options.label = [.number, .name, .shortcut]
        view.updateSpaces()
        let texts = (view.layer?.sublayers ?? []).compactMap { $0 as? CATextLayer }
        let shortcut = texts.first { ($0.string as? String) == " ⌃F1" }
        let name = texts.first { ($0.string as? String) == " Work" }
        XCTAssertNotNil(texts.first { ($0.string as? String) == "7" })
        XCTAssertLessThan(shortcut?.fontSize ?? .infinity, name?.fontSize ?? 0)
        XCTAssertLessThan(shortcut?.foregroundColor?.alpha ?? 1, name?.foregroundColor?.alpha ?? 0)
    }
}

/// Pills with several displays: grouped with a separator, or only the active display's spaces
@MainActor
final class PillDisplayGroupTests: XCTestCase {

    private func space(_ id: Int, index: Int, display: Int, position: Int, focus: Bool = false) -> Space {
        Space(id: id, index: index, label: "", type: .float, display: display, hasFocus: focus, isVisible: focus,
              stableID: nil, displayPosition: position, displayIdentifier: display == 1 ? "MAIN" : "IPAD")
    }

    private func view(_ mode: MenuBarConfig.DisplaysMode, focusOnIpad: Bool = false) -> MenuBarStatusView {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        view.options.displays = mode
        view.spaces = [space(1, index: 1, display: 1, position: 1, focus: !focusOnIpad), space(2, index: 2, display: 1, position: 2),
                       space(3, index: 3, display: 2, position: 1, focus: focusOnIpad)]
        return view
    }

    func testAllDisplaysAreGroupedWithASeparatorAndNumberedPerDisplay() {
        let all = view(.all)
        XCTAssertEqual(all.shownSpaces.map(\.id), [1, 2, 3])
        let layout = all.makeLayout()
        XCTAssertEqual(layout.separators.count, 1)
        XCTAssertGreaterThan(layout.separators[0], layout.pills[1].frame.maxX)
        XCTAssertLessThan(layout.separators[0], layout.pills[2].frame.minX)
        all.updateSpaces()
        let texts = (all.layer?.sublayers ?? []).compactMap { ($0 as? CATextLayer)?.string as? String }
        XCTAssertEqual(texts.filter { $0 == "1" }.count, 2, "both displays have a space 1 (on its number block)")
    }

    func testActiveShowsTheSpacesOfTheDisplayWithTheFocus() {
        XCTAssertEqual(view(.active).shownSpaces.map(\.id), [1, 2])
        XCTAssertEqual(view(.active, focusOnIpad: true).shownSpaces.map(\.id), [3])
        XCTAssertTrue(view(.active).makeLayout().separators.isEmpty)
    }

    func testOwnShowsTheSpacesOfTheViewsDisplay() {
        let onIpad = view(.own)
        onIpad.displayIdentifier = "IPAD"
        XCTAssertEqual(onIpad.shownSpaces.map(\.id), [3], "the iPad's menu bar shows its space while the focus is on the main display")
        let onMain = view(.own, focusOnIpad: true)
        onMain.displayIdentifier = "MAIN"
        XCTAssertEqual(onMain.shownSpaces.map(\.id), [1, 2])
    }

    func testOwnShowsTheActiveDisplayWhileTheViewsDisplayIsNotKnown() {
        XCTAssertEqual(view(.own, focusOnIpad: true).shownSpaces.map(\.id), [3],
                       "without an own view per copy every menu bar shows the item: the display with the focus")
    }

    func testTheShownSpaceOfADisplayWithoutFocusStandsOut() {
        var shownOnIpad = space(3, index: 3, display: 2, position: 1)
        shownOnIpad.isVisible = true
        XCTAssertEqual(PillEmphasis(space: shownOnIpad, isHovered: false), .shown)
        XCTAssertEqual(PillEmphasis(space: shownOnIpad, isHovered: true), .shown, "the pointer does not weaken a shown space")
        XCTAssertEqual(PillEmphasis(space: space(1, index: 1, display: 1, position: 1, focus: true), isHovered: true), .focused)
        XCTAssertEqual(PillEmphasis(space: space(2, index: 2, display: 1, position: 2), isHovered: true), .hovered)
        XCTAssertEqual(PillEmphasis(space: space(2, index: 2, display: 1, position: 2), isHovered: false), .normal)
    }

    func testEmphasisIsOrderedFromFocusedToNormal() {
        let theme = PillTheme(MenuBarConfig())
        let fills = PillEmphasis.allCases.map(theme.fillAlpha)
        XCTAssertEqual(fills, fills.sorted(by: >))
        XCTAssertEqual(Set(fills).count, 4, "each level looks different")
        XCTAssertGreaterThan(theme.blockAlpha(.focused), theme.blockAlpha(.normal))
    }

    func testTheDisplaysOptionIsRead() {
        XCTAssertEqual(MenuBarConfig.parse(TOMLLite.parse("[menu_bar]\ndisplays = \"all\"\n").table("menu_bar")).config.displays, .all)
        XCTAssertEqual(MenuBarConfig().displays, .own)
        XCTAssertEqual(MenuBarConfig.parse(TOMLLite.parse("[menu_bar]\ndisplays = \"left\"\n").table("menu_bar")).issues.count, 1)
    }
}
