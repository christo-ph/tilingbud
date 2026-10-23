// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveKeySendTests.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_KEY_SEND=1): opens a temporary text file in TextEdit (only while TextEdit does not
//  run), types into it and sends keys through `ShortcutController` (the path of `key --type` and `key --send`), reads
//  the text back through Accessibility and checks that a sent combination bound as a shortcut did not run it. Also
//  posts the bound combination directly, to record whether a posted press runs a hot key. Quits TextEdit afterwards.
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_PASSTHROUGH=1): a `pass = true` binding in TextEdit, see the test below.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveKeySendTests: XCTestCase {

    func testSentKeysReachTheAppInFrontAndRunNoShortcut() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_KEY_SEND"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_KEY_SEND=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let (textEdit, file) = try await Self.openTextEdit()
        defer { textEdit.forceTerminate(); try? FileManager.default.removeItem(at: file) }
        let inFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == textEdit.processIdentifier

        let center = HotKeyCenter()
        defer { center.unregisterAll() }
        let bound = try XCTUnwrap(KeyCombo.parse("ctrl+alt+shift+cmd+j"))
        let controller = ShortcutController(center: center)
        var ran: [String] = []
        controller.onRun = { _ in ran.append("controller") }
        controller.apply([ShortcutBinding(combo: bound, action: .refresh, line: 1)])
        let registered = center.isActive(bound)

        controller.type("Grüße 1")
        try await Task.sleep(for: .milliseconds(300))
        let afterTyping = Self.focusedText(of: textEdit.processIdentifier) ?? "<unreadable>"
        controller.send(bound)
        try await Task.sleep(for: .milliseconds(300))
        let afterBound = Self.focusedText(of: textEdit.processIdentifier) ?? "<unreadable>"
        controller.send(try XCTUnwrap(KeyCombo.parse("x")))
        try await Task.sleep(for: .milliseconds(300))
        let throughController = ran.count

        KeySender.send(bound)
        try await Task.sleep(for: .milliseconds(500))
        let postedDirectly = ran.count > throughController

        let text = Self.focusedText(of: textEdit.processIdentifier) ?? "<unreadable>"
        let report = "TextEdit in front: \(inFront); hot key registered: \(registered); after typing: \"\(afterTyping)\", after the bound keys: \"\(afterBound)\"; typed: \"\(text)\"; shortcut ran through ShortcutController: \(throughController > 0); "
            + "a press posted directly ran the hot key: \(postedDirectly)"
        try LiveReport.write(report, to: "/tmp/tilingbud_key_send_live.txt")
        XCTAssertTrue(inFront, report)
        XCTAssertEqual(text, "Grüße 1x", report)
        XCTAssertEqual(throughController, 0, report)
    }

    /// Opt in (TEST_RUNNER_TILINGBUD_LIVE_PASSTHROUGH=1): ⌘A is bound with `pass = true`; a posted ⌘A runs the binding
    /// and still selects all in TextEdit, so a typed letter replaces the text.
    func testAPassedPressRunsTheBindingAndReachesTheApp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_PASSTHROUGH"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_PASSTHROUGH=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let (textEdit, file) = try await Self.openTextEdit()
        defer { textEdit.forceTerminate(); try? FileManager.default.removeItem(at: file) }

        let center = HotKeyCenter()
        defer { center.unregisterAll() }
        let selectAll = try XCTUnwrap(KeyCombo.parse("cmd+a"))
        let controller = ShortcutController(center: center)
        var ran = 0
        controller.onRun = { _ in ran += 1 }
        var binding = ShortcutBinding(combo: selectAll, action: .refresh, line: 1)
        binding.passesKey = true
        controller.apply([binding])
        let registered = center.isActive(selectAll)

        KeySender.type("one two")
        try await Task.sleep(for: .milliseconds(300))
        KeySender.send(selectAll)   // a posted press runs the hot key like a typed one (posted-keys-trigger-hot-keys)
        try await Task.sleep(for: .milliseconds(500))
        let takenBack = center.isActive(selectAll)
        KeySender.type("Z")
        try await Task.sleep(for: .milliseconds(300))
        KeySender.send(selectAll)
        try await Task.sleep(for: .milliseconds(500))

        let text = Self.focusedText(of: textEdit.processIdentifier) ?? "<unreadable>"
        let report = "hot key registered: \(registered); binding ran: \(ran) time(s); registered again afterwards: \(takenBack); text: \"\(text)\""
        try LiveReport.write(report, to: "/tmp/tilingbud_passthrough_live.txt")
        XCTAssertEqual(ran, 2, report)
        XCTAssertTrue(takenBack, report)
        XCTAssertEqual(text, "Z", "⌘A reached TextEdit and selected all, the Z replaced it; " + report)
    }

    /// Opens an empty temporary text file in TextEdit and waits until its text view has the focus; skips while TextEdit
    /// runs already (the test quits it afterwards)
    private static func openTextEdit() async throws -> (NSRunningApplication, URL) {
        try XCTSkipIf(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first != nil,
                      "TextEdit runs; quit it first")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tb-live-\(UUID().uuidString.prefix(6)).txt")
        try Data().write(to: file)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let textEdit = try await NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                                         configuration: configuration)
        for _ in 0..<50 where focusedText(of: textEdit.processIdentifier) == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(500))
        return (textEdit, file)
    }

    private static func focusedText(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
