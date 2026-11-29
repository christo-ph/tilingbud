// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionDialogWatchTests.swift
//  TilingBudTests
//
//  Tests how a system permission dialog is recognized in fake window lists.
//

import XCTest
@testable import TilingBud

final class PermissionDialogWatchTests: XCTestCase {

    private typealias ListedWindow = PermissionDialogWatch.ListedWindow

    private static let paths: [pid_t: String] = [
        10: "/Applications/TextEdit.app/Contents/MacOS/TextEdit",
        20: "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter",
        30: "/System/Applications/System Settings.app/Contents/MacOS/System Settings"
    ]

    /// A watch whose window list returns `lists` one after another, the last one from then on
    private func watch(_ lists: [[ListedWindow]]) -> PermissionDialogWatch {
        let source = Lists(lists)
        return PermissionDialogWatch(windows: { source.next() }, programPath: { Self.paths[$0] },
                                     interval: .milliseconds(1), timeout: .milliseconds(30))
    }

    private final class Lists: @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [[ListedWindow]]
        init(_ lists: [[ListedWindow]]) { self.lists = lists }
        func next() -> [ListedWindow] {
            lock.withLock { lists.count > 1 ? lists.removeFirst() : lists[0] }
        }
    }

    private let editor = ListedWindow(id: 1, pid: 10)

    func testADialogOfASystemProgramThatAppearsCounts() async {
        let watch = watch([[editor], [editor], [editor, ListedWindow(id: 2, pid: 20)]])
        let shown = watch.shownWindows()
        let appeared = await watch.dialogAppears(after: shown)
        XCTAssertTrue(appeared)
    }

    func testNothingAppearing() async {
        let watch = watch([[editor]])
        let appeared = await watch.dialogAppears(after: watch.shownWindows())
        XCTAssertFalse(appeared)
    }

    func testOnlySystemSettingsAppearingIsNoDialog() async {
        let watch = watch([[editor], [editor, ListedWindow(id: 3, pid: 30)]])
        let appeared = await watch.dialogAppears(after: watch.shownWindows())
        XCTAssertFalse(appeared, "a request may open System Settings; that is not the dialog")
    }

    func testAWindowThatWasThereBeforeIsNoDialog() async {
        let notification = ListedWindow(id: 2, pid: 20)
        let watch = watch([[editor, notification]])
        let appeared = await watch.dialogAppears(after: watch.shownWindows())
        XCTAssertFalse(appeared)
    }

    func testANewWindowOfAnotherAppIsNoDialog() async {
        let watch = watch([[editor], [editor, ListedWindow(id: 4, pid: 10)]])
        let appeared = await watch.dialogAppears(after: watch.shownWindows())
        XCTAssertFalse(appeared)
    }

    func testSystemProgramsAreTheOnesUnderSystem() {
        XCTAssertTrue(PermissionDialogWatch.isSystemDialogProgram(Self.paths[20]!))
        XCTAssertFalse(PermissionDialogWatch.isSystemDialogProgram(Self.paths[30]!))
        XCTAssertFalse(PermissionDialogWatch.isSystemDialogProgram(Self.paths[10]!))
    }
}
