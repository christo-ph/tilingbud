// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarConfigTests.swift
//  TilingBudTests
//
//  The `[menu_bar]` options: read from the file, applied without restart, used by the status item.
//

import XCTest
import AppKit
import Combine
@testable import TilingBud

@MainActor
final class MenuBarConfigTests: XCTestCase {

    func testEveryKeyIsReadAndMistakesReported() {
        let result = AppConfig.from(TOMLLite.parse("""
            [menu_bar]
            show = "current"
            show_icons = false
            icon_grouping = "per_window"
            highlight_active_icon = false
            show_sticky_windows = true
            compact_icons = true
            show_window_title = true
            title_width = 120
            hover_panel_width = 460
            left_margin = -8
            right_margin = 4
            label = ["number", "name"]
            theme = "square"
            segmented = true
            label_block = "label"
            block_color = "#336699"
            """))
        XCTAssertEqual(result.issues, [])
        var expected = MenuBarConfig()
        expected.show = .current
        expected.showIcons = false
        expected.iconGrouping = .perWindow
        expected.highlightActiveIcon = false
        expected.showStickyWindows = true
        expected.compactIcons = true
        expected.showWindowTitle = true
        expected.titleWidth = 120
        expected.hoverPanelWidth = 460
        expected.leftMargin = -8
        expected.rightMargin = 4
        expected.label = [.number, .name]
        expected.theme = .square
        expected.segmented = true
        expected.labelBlock = .label
        expected.blockColor = .custom(HexColor(red: 0.2, green: 0.4, blue: 0.6))
        XCTAssertEqual(result.config.menuBar, expected)
        XCTAssertEqual(AppConfig.from(TOMLLite.parse("[menu_bar]\nblock_color = \"accent\"\n")).config.menuBar.blockColor, .accent)

        let wrong = AppConfig.from(TOMLLite.parse("[menu_bar]\nshow_icons = 1\nleft_margin = 20\nicon_grouping = \"stacks\"\nsize = 3\nlabel = [\"name\", \"name\"]\ntheme = \"neon\"\nblock_color = \"pink\"\nshow = \"tiny\"\n"))
        XCTAssertEqual(wrong.issues.compactMap(\.line).sorted(), [2, 3, 4, 5, 6, 7, 8, 9], "an unknown theme, color and form are reported")
        XCTAssertEqual(wrong.config.menuBar, MenuBarConfig(), "wrong values keep the defaults")
    }

    func testPartsOnAColoredBlockAreBlackOrWhiteWhicheverReadsBetter() {
        XCTAssertEqual(MenuBarConfig.BlockColor.textColor(on: CGColor(srgbRed: 1, green: 0.9, blue: 0.3, alpha: 1)), CGColor(gray: 0, alpha: 1))
        XCTAssertEqual(MenuBarConfig.BlockColor.textColor(on: CGColor(srgbRed: 0.1, green: 0.2, blue: 0.6, alpha: 1)), CGColor(gray: 1, alpha: 1))
    }

    func testEditingTheFileChangesTheOptionsWithoutRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        store.start()
        defer { store.stop() }
        XCTAssertFalse(store.config.menuBar.showWindowTitle)

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        // As an editor would save it: the key added to the file's [menu_bar] table
        let edited = ConfigWriter.setting("show_window_title", to: .bool(true), inTable: "menu_bar", of: text)
        try edited.write(to: store.fileURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertTrue(store.config.menuBar.showWindowTitle)
    }

    func testTheStatusItemFollowsItsOptions() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        view.spaces = [Space(id: 1, index: 1, label: "Dev", type: .float, display: 1, hasFocus: true, isVisible: true)]
        let plain = view.makeLayout().totalLength
        view.options.leftMargin = 8
        view.options.rightMargin = 4
        XCTAssertEqual(view.makeLayout().totalLength, plain + 12, accuracy: 0.5)
    }

    // MARK: - Label

    func testTheLabelIsComposedOfItsParts() {
        let ctrlF1 = KeyCombo.parse("ctrl+f1")
        let standard = MenuBarConfig().label
        XCTAssertEqual(SpaceLabelPart.compose(standard, name: "Work", number: 7, shortcut: ctrlF1), "7 Work", "no shortcut by default")
        XCTAssertEqual(SpaceLabelPart.compose(standard, name: nil, number: 1, shortcut: nil), "1", "first start")
        let withShortcut: [SpaceLabelPart] = [.number, .name, .shortcut]
        XCTAssertEqual(SpaceLabelPart.compose(withShortcut, name: "Work", number: 7, shortcut: ctrlF1), "7 Work ⌃F1")
        XCTAssertEqual(SpaceLabelPart.compose(withShortcut, name: nil, number: 2, shortcut: KeyCombo.parse("ctrl+2")), "2 ⌃2")
        XCTAssertEqual(SpaceLabelPart.compose(withShortcut, name: "Browse", number: 5, shortcut: nil), "5 Browse")
        XCTAssertEqual(SpaceLabelPart.compose([.name], name: nil, number: 4, shortcut: nil), "4", "no name: the number")
        XCTAssertEqual(SpaceLabelPart.compose([.name, .shortcut], name: "Work", number: 7, shortcut: ctrlF1), "Work ⌃F1")
    }

    func testTheLayoutPartIsASymbolWithoutText() {
        let segments = SpaceLabelPart.segments([.number, .layout], name: nil, number: 3, shortcut: nil, layout: .stacked)
        XCTAssertEqual(segments.map(\.kind), [.number, .layout(.stacked)])
        XCTAssertEqual(SpaceLabelPart.segments([.layout], name: nil, number: 3, shortcut: nil, layout: .bsp).map(\.kind),
                       [.number, .layout(.bsp)], "a label of the symbol alone shows the number too")
        XCTAssertEqual(SpaceLabelPart.compose([.number, .layout], name: nil, number: 3, shortcut: nil), "3")
        XCTAssertEqual(AppConfig.from(TOMLLite.parse("[menu_bar]\nlabel = [\"number\", \"layout\"]\n")).config.menuBar.label, [.number, .layout])
    }

    func testASpaceKeepingASavedLayoutShowsItsSymbolAndTheIconPartShowsTheSpacesSymbol() {
        XCTAssertEqual(SpaceLabelPart.segments([.number, .layout], name: nil, number: 2, shortcut: nil, layout: .bsp,
                                               keepsSavedLayout: true).map(\.kind), [.number, .savedLayout])
        XCTAssertEqual(SpaceLabelPart.segments([.layout], name: nil, number: 2, shortcut: nil, layout: .off,
                                               keepsSavedLayout: true).map(\.kind), [.number, .layout(.off)], "off arranges nothing")
        let euro = SpaceIcon.symbol("briefcase")
        let withSymbol = SpaceLabelPart.segments([.number, .icon, .name], name: "Work", number: 7, shortcut: nil, icon: euro)
        XCTAssertEqual(withSymbol.map(\.kind), [.number, .icon(euro), .name])
        XCTAssertTrue(withSymbol[1].isSymbol, "an SF Symbol is drawn as a symbol")
        let car = SpaceLabelPart.segments([.icon, .name], name: "Bosch", number: 3, shortcut: nil, icon: .emoji("🚗"))
        XCTAssertFalse(car[0].isSymbol, "an emoji is drawn as text")
        XCTAssertEqual(SpaceLabelPart.segments([.number, .icon], name: nil, number: 4, shortcut: nil).map(\.kind), [.number],
                       "no symbol: the part is left out")
    }

    func testAFullScreenSpaceShowsItsSymbolInPlaceOfTheLayoutOrAtTheEnd() {
        XCTAssertEqual(SpaceLabelPart.segments([.number, .layout], name: nil, number: 3, shortcut: nil, layout: .bsp, isFullScreen: true).map(\.kind),
                       [.number, .fullScreen], "a full-screen space has no layout")
        XCTAssertEqual(SpaceLabelPart.segments([.name], name: "Photos", number: 3, shortcut: nil, isFullScreen: true).map(\.kind),
                       [.name, .fullScreen], "shown also when the label has no layout part")
        XCTAssertFalse(LayoutSymbol.fullScreenPath(in: CGRect(x: 0, y: 0, width: 11, height: 11)).boundingBoxOfPath.isEmpty)
    }

    func testTheShortcutIsDrawnWithoutParentheses() {
        let segments = SpaceLabelPart.segments([.name, .shortcut], name: nil, number: 4, shortcut: KeyCombo.parse("ctrl+4"))
        XCTAssertEqual(segments, [.init(text: "4", kind: .number), .init(text: "⌃4", kind: .shortcut)], "a missing name is the number")
    }

    func testAFullScreenSpaceShowsItsPlaceOnItsDisplay() {
        let fullScreen = Space(id: 90, index: 13, label: "", type: .fullscreen, display: 2, hasFocus: true, isVisible: true,
                               displayPosition: nil, missionControlPosition: 3)
        XCTAssertEqual(fullScreen.labelNumber, 3, "the third space of its display, not its index across displays")
        XCTAssertEqual(fullScreen.number, 13, "commands keep the number they had")
        let desktop = Space(id: 20, index: 12, label: "", type: .float, display: 2, hasFocus: false, isVisible: false,
                            displayPosition: 2, missionControlPosition: 2)
        XCTAssertEqual(desktop.labelNumber, 2)
    }

    func testTheDefaultLabelShowsNumberNameAndShortcut() {
        XCTAssertEqual(MenuBarConfig().label, [.number, .name])
    }

    func testTheShortcutOfASpaceIsTheFirstBoundToSwitchToIt() {
        let config = AppConfig.from(TOMLLite.parse("[shortcuts]\n\"ctrl+f1\" = \"space --focus 7\"\n\"alt+7\" = \"space --focus 7\"\n\"ctrl+2\" = \"window --space 2\"\n")).config
        func space(_ index: Int) -> Space {
            Space(id: index, index: index, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false)
        }
        XCTAssertEqual(config.switchSpaceShortcuts.combo(for: space(7)), KeyCombo.parse("ctrl+f1"))
        XCTAssertNil(config.switchSpaceShortcuts.combo(for: space(2)), "moving a window there is no switch")
    }

    /// The writers of space references: shortcuts (`reference(to:)`) and rules (`ruleEntries(sendingTo:)`); display
    /// profiles' `space.<name>.layout` keys are only renamed, always by name (`ConfigWriter.renamingSpaceReferences`)
    func testASpaceIsWrittenByItsNameOnlyWhileNoOtherSpaceHasIt() {
        let text = "[[space]]\nid = \"CHAT\"\nname = \"Chat\"\n\n[[space]]\nid = \"M1\"\nname = \"Misc\"\n\n[[space]]\nid = \"M2\"\nname = \"misc\"\n"
        let config = AppConfig.from(TOMLLite.parse(text)).config
        func space(_ index: Int, _ id: String, display: Int = 1, position: Int? = nil) -> Space {
            var space = Space(id: index, index: index, label: "", type: .bsp, display: display, hasFocus: false, isVisible: false)
            space.stableID = id
            space.displayPosition = position
            return space
        }
        XCTAssertEqual(config.reference(to: space(8, "CHAT")), .name("Chat"))
        XCTAssertEqual(config.reference(to: space(6, "M1")), .index(6), "two spaces are called Misc")
        XCTAssertEqual(config.reference(to: space(2, "NONE")), .index(2), "no name")
        XCTAssertEqual(config.ruleEntries(sendingTo: space(8, "CHAT", display: 2, position: 2)).map(\.value), [.string("Chat")])
        XCTAssertEqual(config.ruleEntries(sendingTo: space(9, "M1", display: 2, position: 3)).map(\.value), [.integer(3), .integer(2)],
                       "two spaces are called Misc: the number on its display, as rules count")
        XCTAssertEqual(config.ruleEntries(sendingTo: space(9, "NONE", display: 2, position: 3)).map(\.key), ["space", "display"], "no name")
        XCTAssertEqual(config.references(reaching: space(8, "CHAT")), [.index(8), .name("Chat")])
        XCTAssertEqual(config.references(reaching: space(2, "NONE")), [.index(2)])
    }

    func testAShortcutByNameStaysWithItsSpaceWhenTheNumbersMove() {
        let text = "[shortcuts]\n\"ctrl+f2\" = \"space --focus Chat\"\n\"ctrl+8\" = \"space --focus 8\"\n\n[[space]]\nid = \"CHAT\"\nname = \"Chat\"\n"
        let shortcuts = AppConfig.from(TOMLLite.parse(text)).config.switchSpaceShortcuts
        var chat = Space(id: 8, index: 8, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: false)
        chat.stableID = "CHAT"
        XCTAssertEqual(shortcuts.combo(for: chat), KeyCombo.parse("ctrl+f2"), "the first binding in the file")
        // A display's space was lost, the numbers after it moved up
        var moved = Space(id: 8, index: 7, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: false)
        moved.stableID = "CHAT"
        XCTAssertEqual(shortcuts.combo(for: moved), KeyCombo.parse("ctrl+f2"))
        var other = Space(id: 9, index: 8, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: false)
        other.stableID = "OTHER"
        XCTAssertEqual(shortcuts.combo(for: other), KeyCombo.parse("ctrl+8"), "the number now reaches another space")
    }

    /// Turning the title off while its space keeps the focus left the drawn title in the pill
    func testTurningTheTitleOffRemovesIt() {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        let window = Window(id: 7, pid: 1, app: "Mail", title: "Inbox", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 400, h: 300),
                            hasFocus: true, state: .shown, isSticky: false)
        view.spaces = [Space(id: 1, index: 1, label: "Dev", type: .float, display: 1, hasFocus: true, isVisible: true)]
        view.spaceWindows = [1: [window]]
        view.focusedWindow = window
        view.icon = { _ in icon }
        let drawnTexts = { (view.layer?.sublayers ?? []).compactMap { ($0 as? CATextLayer)?.string as? String } }

        view.options.showWindowTitle = true
        view.updateSpaces()
        XCTAssertTrue(drawnTexts().contains("Inbox"))

        view.options.showWindowTitle = false
        view.updateSpaces()
        XCTAssertFalse(drawnTexts().contains("Inbox"))
    }

    /// Everything that reads the configuration waits for `didReload`: `$config` sends before the store holds the new
    /// value, so reading `store.config` or the values per display there drew the previous state (compact icons looked
    /// inverted)
    func testDidReloadComesWhenTheStoreHoldsTheNewValueAndOnlyForAChange() throws {
        let store = try makeStore("[menu_bar]\ncompact_icons = false\n")
        var seen: [Bool] = []
        let subscription = store.didReload.sink { seen.append(store.config.menuBar.compactIcons) }
        store.setValue(.bool(true), forKey: "compact_icons", inTable: "menu_bar")
        store.reload()
        subscription.cancel()
        XCTAssertEqual(seen, [true], "once, with the new value in the store; a reload without change sends nothing")
    }

    private func makeStore(_ text: String? = nil) throws -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        if let text {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try text.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        }
        let store = ConfigStore(directory: directory)
        store.start()
        addTeardownBlock { store.stop() }
        return store
    }
}
