// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveKeyTapProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_KEY_TAP=1). Creates a key event tap
//  (`.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`) on key down, key up and system-defined events (media
//  keys), posts a letter and a volume up and down at the HID level while TextEdit is in front, and records whether the
//  tap saw them and could swallow them, with what `CGPreflightListenEventAccess` says. If the tap does not swallow, the
//  volume goes one step up and down again.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LiveKeyTapProbe: XCTestCase {

    private final class Seen {
        var keys = 0
        var media = 0
        var tap: CFMachPort?
    }

    private static let systemDefined = CGEventType(rawValue: 14)!
    private static let letterQ: CGKeyCode = 12

    func testATapSeesAndSwallowsKeysAndMediaKeys() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_KEY_TAP"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_KEY_TAP=1")
        try XCTSkipIf(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first != nil, "TextEdit runs; quit it first")
        let preflight = CGPreflightListenEventAccess()
        let seen = Seen()
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << Self.systemDefined.rawValue)
        let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                    eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
            let seen = Unmanaged<Seen>.fromOpaque(info!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = seen.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown || type == .keyUp, event.getIntegerValueField(.keyboardEventKeycode) == Int64(LiveKeyTapProbe.letterQ) {
                if type == .keyDown { seen.keys += 1 }
                return nil
            }
            if type == LiveKeyTapProbe.systemDefined, NSEvent(cgEvent: event)?.subtype.rawValue == 8 {
                seen.media += 1
                return nil
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(seen).toOpaque())
        seen.tap = tap
        var report = "Input Monitoring preflight: \(preflight); Accessibility: \(AXIsProcessTrusted()); tap created: \(tap != nil)"
        guard let tap else {
            try LiveReport.write(report, to: "/tmp/tilingbud_key_tap_probe.txt")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        defer { CGEvent.tapEnable(tap: tap, enable: false); CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tb-tap-\(UUID().uuidString.prefix(6)).txt")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let textEdit = try await NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                                         configuration: configuration)
        defer { textEdit.forceTerminate() }
        try await Task.sleep(for: .seconds(2))

        let hid = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            CGEvent(keyboardEventSource: hid, virtualKey: Self.letterQ, keyDown: isDown)?.post(tap: .cghidEventTap)
        }
        for key in [0, 1] {   // NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_SOUND_DOWN
            for state in [0xA, 0xB] {
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                   timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                   data1: (key << 16) | (state << 8), data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
            }
        }
        try await Task.sleep(for: .milliseconds(800))

        let app = AXUIElementCreateApplication(textEdit.processIdentifier)
        var focused: CFTypeRef?
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let element = focused {
            AXUIElementCopyAttributeValue(element as! AXUIElement, kAXValueAttribute as CFString, &value)
        }
        report += "; letter presses seen: \(seen.keys); TextEdit text: \"\((value as? String) ?? "<unreadable>")\"; media key events seen: \(seen.media)"
        try LiveReport.write(report, to: "/tmp/tilingbud_key_tap_probe.txt")
    }
}
