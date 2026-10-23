// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeySender.swift
//  TilingBud
//
//  Posts key presses to the app in front: `key --send`, `key --type` and the press a passthrough shortcut lets
//  through. Posting needs Accessibility. Every posted event carries a marker, so TilingBud's own key tap ignores it.
//  A posted press still runs a registered hot key; `ShortcutController.send` and `type` hand the keys back meanwhile.
//

import CoreGraphics

nonisolated enum KeySender {
    /// `eventSourceUserData` of every event TilingBud posts ("TBKS")
    static let marker: Int64 = 0x5442_4B53
    /// Characters per event of `type(_:)`; the system takes at most 20 per event
    private static let typedChunk = 20

    /// A key down and up with the combination's modifiers
    static func send(_ combo: KeyCombo) {
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source(), virtualKey: CGKeyCode(combo.keyCode), keyDown: isDown) else { continue }
            event.flags = CGEventFlags(rawValue: combo.eventFlagBits)
            post(event)
        }
    }

    /// Types the text as it is, whatever the keyboard layout
    static func type(_ text: String) {
        let eventSource = source()
        let units = Array(text.utf16)
        for start in stride(from: 0, to: units.count, by: typedChunk) {
            let chunk = Array(units[start..<min(start + typedChunk, units.count)])
            for isDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: isDown) else { continue }
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(event)
            }
        }
    }

    /// Events from the HID system state: with the default source (nil) an app that just came to the front dropped
    /// typed text in about half of the tries
    // macos-behavior: typed-text-needs-hid-source
    private static func source() -> CGEventSource? {
        CGEventSource(stateID: .hidSystemState)
    }

    /// Whether TilingBud posted the event
    static func isOwn(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
    }

    private static func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.post(tap: .cgSessionEventTap)
    }
}
