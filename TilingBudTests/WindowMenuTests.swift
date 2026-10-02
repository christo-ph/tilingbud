// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMenuTests.swift
//  TilingBudTests
//

import AppKit
import XCTest
@testable import TilingBud

@MainActor
final class WindowMenuTests: XCTestCase {

    private let spaces = [
        Space(id: 11, index: 1, label: "Dev", type: .bsp, display: 1, hasFocus: true, isVisible: true),
        Space(id: 12, index: 2, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false)
    ]
    private let window = makeWindow(sticky: false)

    private static func makeWindow(sticky: Bool) -> Window {
        Window(id: 5, pid: 10, app: "Mail", title: "Inbox", space: 11, frame: Window.WindowFrame(x: 0, y: 0, w: 800, h: 600),
               hasFocus: true, state: .shown, isSticky: sticky)
    }

    private func makeMenu(arranged: Bool?, mode: LayoutMode? = .bsp, canMove: Bool = true) -> WindowMenu {
        let menu = WindowMenu()
        menu.spaces = { [spaces] in spaces }
        menu.canMove = { canMove }
        menu.isArranged = { _ in arranged }
        menu.layoutMenu = { _ in
            mode.map { mode in
                LayoutMenu.make(.make(state: SpaceBarState(mode: mode), layouts: [:], kept: nil, variant: { _ in nil }, target: nil),
                                shortcut: { _ in nil }, choose: { _ in })
            }
        }
        return menu
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    func testItemsForATiledWindowOnAManagedSpace() throws {
        let windowMenu = makeMenu(arranged: true)
        let menu = windowMenu.menu(for: window)
        XCTAssertEqual(titles(menu), ["Move Window to", "Move Window and Follow to", "Move All Mail Windows to", "-",
                                      "Float Window", "Layout of Space 1", "-", "Minimize", "Close", "-", "Rule for Mail…"])
        let targets = try XCTUnwrap(menu.items[0].submenu)
        XCTAssertEqual(targets.items.map(\.title), ["1  Dev", "Space 2"])
        XCTAssertFalse(targets.items[0].isEnabled, "the window's own space")
        let layouts = try XCTUnwrap(menu.items[5].submenu, "the layout menu of the window's space")
        XCTAssertNotNil(layouts.items.first?.view, "the modes with their previews")
        XCTAssertTrue(layouts.items.contains { $0.title == "Layout Settings…" })
        XCTAssertFalse(titles(menu).contains { $0.lowercased().contains("on top") }, "no always on top")
    }

    func testFloatingWindowAndSpaceWithoutLayout() {
        let floating = makeMenu(arranged: false)
        XCTAssertTrue(titles(floating.menu(for: window)).contains("Tile Window"))
        XCTAssertTrue(titles(floating.menu(for: window)).contains("Dock on the Right…"), "a floating window can be docked")

        let unmanaged = makeMenu(arranged: nil, mode: nil, canMove: false)
        XCTAssertEqual(titles(unmanaged.menu(for: window)), ["Minimize", "Close", "-", "Rule for Mail…"],
                       "no move without the capability, no float or layout without a layout")
    }

    func testDockMinimizeAndCloseActOnTheWindow() async throws {
        let windowMenu = makeMenu(arranged: false)
        var docked: [ScreenEdge] = []
        windowMenu.dock = { _, edge in docked.append(edge) }
        var ran: [Command] = []
        let expectation = expectation(description: "commands")
        expectation.expectedFulfillmentCount = 2
        windowMenu.perform = { ran.append($0); expectation.fulfill() }
        let menu = windowMenu.menu(for: window)
        for title in ["Dock on the Left…", "Minimize", "Close"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
            _ = item.target?.perform(item.action)
        }
        await fulfillment(of: [expectation], timeout: 1)
        XCTAssertEqual(docked, [.left])
        XCTAssertEqual(ran, [.minimizeWindow(5, minimized: true), .closeWindow(5)])
    }

    func testChoosingRunsTheCommandForThatWindow() async throws {
        let windowMenu = makeMenu(arranged: true)
        var ran: [Command] = []
        let expectation = expectation(description: "command")
        windowMenu.perform = { ran.append($0); expectation.fulfill() }
        let menu = windowMenu.menu(for: window)
        let float = try XCTUnwrap(menu.items.first { $0.title == "Float Window" })
        _ = float.target?.perform(float.action)
        await fulfillment(of: [expectation], timeout: 1)
        XCTAssertEqual(ran, [.toggleFloat(windowID: 5)])
    }

    /// The control bar builds a menu for every icon at once; an earlier one must still work
    func testAMenuStillWorksAfterTheMenuOfAnotherWindowWasBuilt() async throws {
        let windowMenu = makeMenu(arranged: true)
        var ran: [Command] = []
        let expectation = expectation(description: "command")
        windowMenu.perform = { ran.append($0); expectation.fulfill() }
        let first = windowMenu.menu(for: window)
        let other = Window(id: 6, pid: 11, app: "Notes", title: "", space: 11, frame: window.frame, hasFocus: false, state: .shown, isSticky: false)
        _ = windowMenu.menu(for: other)
        let float = try XCTUnwrap(first.items.first { $0.title == "Float Window" })
        XCTAssertNotNil(float.target)
        _ = float.target?.perform(float.action)
        await fulfillment(of: [expectation], timeout: 1)
        XCTAssertEqual(ran, [.toggleFloat(windowID: 5)])
    }

    func testRuleDraftFollowsTheWindow() {
        let draft = RuleDraft(window: Self.makeWindow(sticky: true), floating: true)
        XCTAssertEqual(draft.app, "Mail")
        XCTAssertEqual(draft.floatChoice, .floating)
        XCTAssertTrue(draft.allSpaces)
        XCTAssertEqual(RuleDraft(window: window, floating: false).floatChoice, .unchanged)
    }
}
