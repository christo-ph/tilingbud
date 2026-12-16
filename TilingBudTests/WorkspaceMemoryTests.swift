// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WorkspaceMemoryTests.swift
//  TilingBudTests
//
//  The workspaces kept across restarts: the file and finding the windows again.
//

import XCTest
@testable import TilingBud

final class WorkspaceMemoryTests: XCTestCase {
    private func window(_ id: Int, _ app: String, _ title: String, x: CGFloat = 0) -> WorkspaceWindow {
        WorkspaceWindow(id: id, app: app, title: title, frame: CGRect(x: x, y: 0, width: 400, height: 300))
    }

    @MainActor
    func testTheStateIsWrittenAndReadBack() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("workspaces.json")
        var state = WorkspaceState()
        state.store.create(on: "MAIN")
        state.store.create(on: "MAIN")
        state.store.assign(10, to: 2)
        state.store.keptFrames[10] = CGRect(x: 5, y: 6, width: 7, height: 8)
        state.windows = [window(10, "Notes", "Groceries")]
        WorkspaceMemory(file: file).rememberNow(state)
        XCTAssertEqual(WorkspaceMemory(file: file).state, state)
    }

    func testAWindowIsFoundByItsIDWhileItsAppKeptRunning() {
        let matched = WorkspaceState.match(stored: [window(10, "Notes", "Groceries")],
                                           current: [window(10, "Notes", "Renamed note")])
        XCTAssertEqual(matched, [10: 10], "the title may have changed")
    }

    func testAfterARestartWindowsAreFoundByAppAndTitleTheNearestFirst() {
        let stored = [window(10, "Terminal", "zsh", x: 0), window(11, "Terminal", "zsh", x: 1500), window(12, "Safari", "Start")]
        let current = [window(20, "Terminal", "zsh", x: 1490), window(21, "Terminal", "zsh", x: 10),
                       window(22, "Safari", "Other page"), window(23, "Mail", "Inbox")]
        XCTAssertEqual(WorkspaceState.match(stored: stored, current: current), [10: 21, 11: 20],
                       "same titles go by position; a changed title and a new window are not matched")
    }

    func testTheRestoredStoreKeepsWorkspacesUnderTheNewIDs() {
        var state = WorkspaceState()
        state.store.create(on: "MAIN")
        state.store.create(on: "MAIN")
        state.store.assign(10, to: 2)
        state.store.assign(11, to: 1)
        state.store.keptFrames[10] = CGRect(x: 5, y: 6, width: 7, height: 8)
        state.windows = [window(10, "Notes", "Groceries"), window(11, "Mail", "Inbox")]
        let store = state.restored(for: [window(30, "Notes", "Groceries")])
        XCTAssertEqual(store.workspace(ofWindow: 30), 2)
        XCTAssertEqual(store.keptFrames[30], CGRect(x: 5, y: 6, width: 7, height: 8))
        XCTAssertNil(store.workspace(ofWindow: 10))
        XCTAssertNil(store.workspace(ofWindow: 11), "a window not found again joins no workspace")
        XCTAssertEqual(store.workspaces.map(\.id), [1, 2])
    }
}
