// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarRendererTests.swift
//  TilingBudTests
//
//  What the menu bar item shows for a snapshot.
//

import XCTest
@testable import TilingBud

@MainActor
final class MenuBarRendererTests: XCTestCase {

    private func window(_ id: Int, space: Int = 1, title: String = "", focus: Bool = false) -> Window {
        Window(id: id, pid: id, app: "App\(id)", title: title, space: space, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
               hasFocus: focus, state: .shown, isSticky: false)
    }

    private func content(_ snapshot: SpaceSnapshot, lists: [Int: SpaceWindowList]) -> MenuBarContent {
        MenuBarRenderer.content(.init(snapshot: snapshot, lists: lists, switchShortcuts: SpaceSwitchShortcuts(),
                                      layoutMode: { _ in .bsp }, options: { _ in MenuBarConfig() }, mode: nil))
    }

    private func list(_ arranged: [Int], _ others: [Int] = []) -> SpaceWindowList {
        SpaceWindowList(entries: arranged.map { .init(id: $0, role: .arranged) } + others.map { .init(id: $0, role: .floating) })
    }

    func testASpaceShowsItsWindowsInTheListsOrderNotFrontToBack() {
        let spaces = [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)]
        // Front to back: 3, 1, 2
        let snapshot = SpaceSnapshot(spaces: spaces, windows: [window(3, focus: true), window(1), window(2)])
        let shown = content(snapshot, lists: [1: list([1, 2], [3])])
        XCTAssertEqual(shown.windows[1]?.map(\.id), [1, 2, 3])
        XCTAssertEqual(shown.focusedWindow?.id, 3)
    }

    func testOwnWindowsComeAfterTheSpacesWindows() {
        let spaces = [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true)]
        var snapshot = SpaceSnapshot(spaces: spaces, windows: [window(1)])
        snapshot.ownWindows = [window(90)]
        XCTAssertEqual(content(snapshot, lists: [1: list([1])]).windows[1]?.map(\.id), [1, 90])
    }

    func testAnotherDisplaysShownSpaceNamesItsFrontWindow() {
        let spaces = [Space(id: 1, index: 1, label: "", type: .bsp, display: 1, hasFocus: true, isVisible: true),
                      Space(id: 2, index: 2, label: "", type: .bsp, display: 2, hasFocus: false, isVisible: true)]
        let snapshot = SpaceSnapshot(spaces: spaces, windows: [window(1, focus: true), window(6, space: 2, title: "Front"), window(5, space: 2)])
        XCTAssertEqual(content(snapshot, lists: [1: list([1]), 2: list([5, 6])]).shownWindowTitles[2], "Front")
    }

    func testWorkspacesAreShownAsSpacesWithTheirParkedWindows() {
        var workspaces = WorkspaceStore()
        for _ in 1...4 { workspaces.create(on: "MAIN") }
        let display = WorkspaceDisplay(identifier: "MAIN", number: 1, hasFocus: true)
        workspaces.settle(displays: [display])
        let spaces = workspaces.spaces(on: [display])
        let second = WorkspaceStore.spaceID(of: 2)
        let snapshot = SpaceSnapshot(spaces: spaces, windows: [window(1, space: WorkspaceStore.spaceID(of: 1), focus: true),
                                                               window(2, space: second).withState(.otherSpace)])
        let shown = content(snapshot, lists: [WorkspaceStore.spaceID(of: 1): list([1]), second: list([2])])
        XCTAssertEqual(shown.windows[second]?.map(\.id), [2], "a parked window shows on its workspace's pill")
        XCTAssertEqual(shown.focusedWindow?.id, 1)

        let config = AppConfig.from(TOMLLite.parse("spaces = \"virtual\"\n[[space]]\nid = \"workspace:2\"\nname = \"Mail\"\n")).config
        XCTAssertEqual(spaces.map { config.name(of: $0) }, [nil, "Mail", nil, nil])
    }
}

