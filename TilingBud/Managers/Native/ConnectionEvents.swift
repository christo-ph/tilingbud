// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConnectionEvents.swift
//  TilingBud
//
//  Receives window server events (window created/destroyed/ordered, spaces created or
//  destroyed) through the private connection notification callback. The callback can
//  only be registered, not removed, so registration happens once per process and
//  swappable handlers decide what happens with the events. Events of single windows
//  (moved, resized, shown, hidden) arrive only for the windows asked for with
//  `watchWindows`; the window borders follow them.
//

import Foundation
import os

nonisolated final class ConnectionEventHub: @unchecked Sendable {

    static let shared = ConnectionEventHub()

    /// Events observed by other window managers: window destroyed, window ordered, window
    /// created, window destroyed (alternate id), space created, space destroyed.
    // macos-behavior: connection-event-numbers
    static let defaultEvents: [UInt32] = [804, 808, 1325, 1326, 1327, 1328]

    /// Events of watched windows: closed, moved, resized, ordered, shown, hidden. The payload
    /// starts with the window ID.
    static let windowEvents: [UInt32] = [804, 806, 807, 808, 815, 816]
    static let windowMovedEvent: UInt32 = 806

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "events")

    private let lock = NSLock()
    private var handler: (@MainActor @Sendable () -> Void)?
    private var windowHandler: (@MainActor @Sendable (Int) -> Void)?
    private var moveHandler: (@Sendable (Int) -> Bool)?
    private var registeredEvents: Set<UInt32> = []
    /// Events that call `handler` (the others were registered only for watched windows)
    private var handlerEvents: Set<UInt32> = []
    private var registeredWindowEvents: Set<UInt32> = []
    private var loggedEvents: Set<UInt32> = []

    /// Sets the function called (on the main queue) for every received event; nil disables delivery.
    func setHandler(_ newHandler: (@MainActor @Sendable () -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        handler = newHandler
    }

    /// Sets the function called (on the main queue) with the window ID of every event of a watched window.
    func setWindowHandler(_ newHandler: (@MainActor @Sendable (Int) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        windowHandler = newHandler
    }

    /// Sets the function called on the window server's event thread, before any main queue work, with the window ID of
    /// every move of a watched window (the borders follow there without waiting for the main thread). When it returns
    /// true the move was handled and the window handler is not called for it: during a drag, that main queue work per
    /// event (reading the window list, ordering the border) kept the main thread busy and the events queued up.
    func setMoveHandler(_ newHandler: (@Sendable (Int) -> Bool)?) {
        lock.lock(); defer { lock.unlock() }
        moveHandler = newHandler
    }

    /// Registers for the given events if not already registered.
    ///
    /// - Returns: The events that are registered afterwards (empty if the function is unavailable)
    @discardableResult
    func register(api: SkyLightAPI, events: [UInt32] = ConnectionEventHub.defaultEvents) -> Set<UInt32> {
        lock.lock(); defer { lock.unlock() }
        let registered = registerLocked(api: api, events: events)
        handlerEvents.formUnion(registered)
        return registeredEvents
    }

    /// Asks the window server for the events of these windows (replacing the previous list) and
    /// registers the window events once.
    ///
    /// - Returns: False if the functions are missing or the window server refused
    @discardableResult
    func watchWindows(_ windowIDs: [Int], api: SkyLightAPI) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let connection = api.mainConnectionID?(), let request = api.requestNotificationsForWindows else { return false }
        registeredWindowEvents.formUnion(registerLocked(api: api, events: Self.windowEvents))
        guard !registeredWindowEvents.isEmpty else { return false }
        let ids = windowIDs.map { UInt32(truncatingIfNeeded: $0) }
        // An empty list stops the events; the function still needs a valid pointer
        let buffer: [UInt32] = ids.isEmpty ? [0] : ids
        return buffer.withUnsafeBufferPointer { request(connection, $0.baseAddress!, Int32(ids.count)) == 0 }
    }

    /// Registers events not registered yet; returns the ones registered now or before.
    private func registerLocked(api: SkyLightAPI, events: [UInt32]) -> Set<UInt32> {
        guard let connection = api.mainConnectionID?(), let register = api.registerConnectionNotifyProc else { return [] }
        for event in events where !registeredEvents.contains(event) {
            if register(connection, connectionEventCallback, event, nil) == 0 {
                registeredEvents.insert(event)
            } else {
                Self.logger.info("event \(event, privacy: .public): registration failed")
            }
        }
        return registeredEvents.intersection(events)
    }

    fileprivate func receive(event: UInt32, payload: ConnectionEventPayload) {
        let windowID = payload.windowID
        lock.lock()
        let current = handlerEvents.contains(event) ? handler : nil
        let currentWindowHandler = registeredWindowEvents.contains(event) ? windowHandler : nil
        let currentMoveHandler = event == Self.windowMovedEvent ? moveHandler : nil
        let firstTime = loggedEvents.insert(event).inserted
        lock.unlock()

        if firstTime { Self.logger.info("first window server event \(event, privacy: .public) received") }
        let moveHandled = windowID.map { currentMoveHandler?($0) ?? false } ?? false
        if let current { DispatchQueue.main.async { current() } }
        if let currentWindowHandler, let windowID, !moveHandled { DispatchQueue.main.async { currentWindowHandler(windowID) } }
    }
}

/// The IDs an event's payload carries, read at the offsets of its event number
nonisolated struct ConnectionEventPayload: Equatable {
    var spaceID: UInt64?
    var windowID: Int?

    /// Window created and destroyed (1325, 1326): the 64-bit space ID, then the window ID (OmniWM and Paneru read
    /// them so). The events of single windows (804-816) start with the window ID. Other events carry none of them.
    // macos-behavior: connection-event-numbers
    init(event: UInt32, bytes: UnsafeRawBufferPointer) {
        func load<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T? {
            bytes.count >= offset + MemoryLayout<T>.size ? bytes.loadUnaligned(fromByteOffset: offset, as: T.self) : nil
        }
        switch event {
        case 1325, 1326:
            spaceID = load(UInt64.self, at: 0)
            windowID = load(UInt32.self, at: 8).map(Int.init)
        case 804...816:
            windowID = load(UInt32.self, at: 0).map(Int.init)
        default:
            break
        }
    }
}

/// C callback for connection notifications; forwards to the hub.
nonisolated private let connectionEventCallback: @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void = {
    event, data, length, _, _ in
    let bytes = UnsafeRawBufferPointer(start: data, count: data == nil ? 0 : max(0, length))
    ConnectionEventHub.shared.receive(event: event, payload: ConnectionEventPayload(event: event, bytes: bytes))
}
