// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveStatusItemDisplayProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_STATUS_ITEM_DISPLAY=1): shows two extra status items for 20 s, each bound to one
//  display with AppKit's private `_setDisplayIdentifier:`, to see whether a status item can show different content per
//  display instead of the copy ("replicant") macOS shows on the other menu bars. The user looks at both menu bars.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveStatusItemDisplayProbe: XCTestCase {

    private typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?

    private func privateValue(_ object: AnyObject, _ name: String) -> String {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(object_getClass(object), selector) else { return "no \(name)" }
        let getter = unsafeBitCast(method_getImplementation(method), to: ObjectGetter.self)
        return getter(object, selector).map { "\($0.takeUnretainedValue())" } ?? "nil"
    }

    func testStatusItemsBoundToOneDisplayEach() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_STATUS_ITEM_DISPLAY"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_STATUS_ITEM_DISPLAY=1: shows two status items for 20 s")
        let snapshot = try await NativeManager().querySnapshot()
        let displays = [1, 2].compactMap { number in snapshot.spaces.first { $0.display == number }?.displayIdentifier }
        try XCTSkipUnless(displays.count == 2, "needs two displays")

        var items: [NSStatusItem] = []
        var lines: [String] = []
        for (number, identifier) in displays.enumerated() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.title = "TB-\(number + 1)"
            item.perform(NSSelectorFromString("_setDisplayIdentifier:"), with: identifier as NSString)
            items.append(item)
        }
        try await Task.sleep(for: .seconds(2))
        for (number, item) in items.enumerated() {
            lines.append("TB-\(number + 1): display \(privateValue(item, "_displayIdentifier")), window screen "
                         + "\(item.button?.window?.screen?.localizedName ?? "-"), replicants \(privateValue(item, "_replicants").replacingOccurrences(of: "\n", with: " "))")
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_status_item_display.txt")
        try await Task.sleep(for: .seconds(18))
        items.forEach { NSStatusBar.system.removeStatusItem($0) }
    }
}
