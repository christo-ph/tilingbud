// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyEventTap.swift
//  TilingBud
//
//  One key event tap, only while a mode captures the keyboard or a media key is bound: it sees the key presses that
//  are no registered hot key and the media keys (system-defined events, subtype 8), and the handler decides per press
//  whether it is swallowed. It needs Input Monitoring; with Accessibility granted macOS reports that as granted.
//  Events TilingBud posted itself (`KeySender`) pass untouched.
//

import AppKit

/// A press the tap saw
nonisolated enum TappedKey: Equatable {
    case key(KeyCombo, isDown: Bool)
    case media(KeyCombo, isDown: Bool)
}

final class KeyEventTap {
    private nonisolated static let systemDefined = CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!
    /// Subtype of a system-defined event that carries a media key
    private nonisolated static let mediaKeySubtype: Int16 = 8

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    /// Returns true to swallow the press
    private let handler: @MainActor (TappedKey) -> Bool

    /// Whether macOS lets TilingBud listen to key presses
    static var isAllowed: Bool { CGPreflightListenEventAccess() }

    /// Shows macOS's request for Input Monitoring (only from a button in Settings)
    @discardableResult
    static func requestAccess() -> Bool { CGRequestListenEventAccess() }

    /// Nil when the tap cannot be created (Input Monitoring not granted)
    init?(handler: @escaping @MainActor (TappedKey) -> Bool) {
        self.handler = handler
        guard Self.isAllowed else { return nil }
        let types: [CGEventType] = [.keyDown, .keyUp, Self.systemDefined]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<KeyEventTap>.fromOpaque(info).takeUnretainedValue()
            let swallowed = MainActor.assumeIsolated { tap.handle(type, event) }
            return swallowed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    /// Runs on the main run loop, where the tap's source is; returns true to swallow the event
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        // macos-behavior: key-tap-timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard !KeySender.isOwn(event), let key = Self.tappedKey(type, event) else { return false }
        return handler(key)
    }

    // macos-behavior: media-key-event-data
    private nonisolated static func tappedKey(_ type: CGEventType, _ event: CGEvent) -> TappedKey? {
        let flags = event.flags.rawValue
        switch type {
        case .keyDown, .keyUp:
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            return .key(KeyCombo(keyCode: code, eventFlagBits: flags), isDown: type == .keyDown)
        case systemDefined:
            guard let system = NSEvent(cgEvent: event), system.subtype.rawValue == mediaKeySubtype else { return nil }
            let data = system.data1
            let state = (data & 0xFF00) >> 8
            guard state == 0xA || state == 0xB else { return nil }
            return .media(KeyCombo(mediaKeyType: (data & 0xFFFF0000) >> 16, eventFlagBits: flags), isDown: state == 0xA)
        default:
            return nil
        }
    }
}
