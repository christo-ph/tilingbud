// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyPressListener.swift
//  TilingBud
//
//  Sees each key press before any other program's keyboard tap can drop it, so ShortcutController can tell a shortcut
//  whose hot key never fired (`SwallowedShortcuts`). A listen-only tap at the HID location, on key downs only: it
//  changes no event and keeps none; the handler gets the key code and the modifiers, nothing typed. It needs Input
//  Monitoring and is not created without it.
//

import AppKit

final class KeyPressListener {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: @MainActor (KeyCombo) -> Void

    /// Nil when the tap cannot be created (Input Monitoring not granted)
    init?(handler: @escaping @MainActor (KeyCombo) -> Void) {
        self.handler = handler
        guard KeyEventTap.isAllowed else { return nil }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        // macos-behavior: hid-tap-sees-swallowed-press
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let listener = Unmanaged<KeyPressListener>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { listener.handle(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    /// Runs on the main run loop, where the tap's source is
    private func handle(_ type: CGEventType, _ event: CGEvent) {
        // macos-behavior: key-tap-timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0, !KeySender.isOwn(event) else { return }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        handler(KeyCombo(keyCode: code, eventFlagBits: event.flags.rawValue))
    }
}
