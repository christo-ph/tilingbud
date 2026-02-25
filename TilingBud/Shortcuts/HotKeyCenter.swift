// SPDX-License-Identifier: GPL-3.0-or-later
//
//  HotKeyCenter.swift
//  TilingBud
//
//  Registers global keyboard shortcuts with the system's hot key facility (Carbon
//  `RegisterEventHotKey`). It needs no permission of its own, works while another app is in
//  front, and the system swallows the bound key press. A combination that the system or
//  another app has already claimed cannot be registered; that is reported, not ignored.
//
//  Why not an event tap: a tap needs the Input Monitoring permission to receive key presses
//  (without it the tap is created but receives none), which would be a second permission
//  prompt just for shortcuts.
//
//  A registered combination can be taken away from the system for a while (`setActive`): the key press
//  then reaches the app in front. ShortcutController uses this for one-sided modifiers.
//

import Foundation
import Carbon.HIToolbox

@MainActor
final class HotKeyCenter {

    struct Registration {
        let combo: KeyCombo
        let handler: () -> Void
    }

    static let shared = HotKeyCenter()

    private static let signature: OSType = 0x54_42_48_4B   // "TBHK"

    /// One system event handler serves every center of the process (the system refuses a second
    /// identical handler), so handlers and IDs live here.
    private static var handlerRef: EventHandlerRef?
    private static var handlerInstallResult: OSStatus?
    private static var registry: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1

    private var references: [KeyCombo: EventHotKeyRef] = [:]
    private var idsByCombo: [KeyCombo: UInt32] = [:]

    /// Result of installing the event handler (noErr when hot key events can be received)
    var handlerInstallStatus: OSStatus { Self.handlerInstallResult ?? noErr }

    /// Number of combinations currently registered by this center.
    var registeredCount: Int { references.count }

    /// Replaces all registrations of this center.
    ///
    /// - Returns: The combinations that could not be registered, with the system's error code
    @discardableResult
    func setRegistrations(_ registrations: [Registration]) -> [(combo: KeyCombo, status: Int32)] {
        unregisterAll()
        guard !registrations.isEmpty else { return [] }
        Self.installHandlerIfNeeded()

        var failures: [(KeyCombo, Int32)] = []
        for registration in registrations {
            let id = Self.nextID
            Self.nextID += 1
            let status = register(registration.combo, id: id)
            if status == noErr {
                Self.registry[id] = registration.handler
                idsByCombo[registration.combo] = id
            } else {
                failures.append((registration.combo, status))
            }
        }
        return failures
    }

    /// Hands a registered combination back to the system (false: its key presses reach the app in front) or takes it
    /// again (true). Does nothing for a combination that is not registered or already in that state.
    func setActive(_ combo: KeyCombo, _ active: Bool) {
        guard let id = idsByCombo[combo] else { return }
        if active, references[combo] == nil {
            _ = register(combo, id: id)
        } else if !active, let reference = references.removeValue(forKey: combo) {
            UnregisterEventHotKey(reference)
        }
    }

    /// Whether the system currently delivers the combination's key presses to this center
    func isActive(_ combo: KeyCombo) -> Bool { references[combo] != nil }

    func unregisterAll() {
        references.values.forEach { UnregisterEventHotKey($0) }
        idsByCombo.values.forEach { Self.registry[$0] = nil }
        references.removeAll()
        idsByCombo.removeAll()
    }

    private func register(_ combo: KeyCombo, id: UInt32) -> OSStatus {
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(combo.keyCode), combo.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return status == noErr ? OSStatus(eventInternalErr) : status }
        references[combo] = reference
        return noErr
    }

    /// Runs the handler of a registered combination as the system would when it is pressed
    /// (used by tests, which cannot press a physical key).
    func trigger(_ combo: KeyCombo) {
        guard let id = idsByCombo[combo] else { return }
        Self.registry[id]?()
    }

    // MARK: - System events

    private static func installHandlerIfNeeded() {
        guard handlerInstallResult == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        handlerInstallResult = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr else { return status }
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKeyCenter.registry[hotKeyID.id]?() } }
                return noErr
            },
            1, &eventType, nil, &handlerRef)
    }
}
