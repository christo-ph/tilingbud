// SPDX-License-Identifier: GPL-3.0-or-later
//
//  EventStream.swift
//  TilingBud
//
//  The subscribers of `tilingbud subscribe`: clients of the command socket that keep their connection open and get
//  one JSON line per event, the occurrences the signals get. Writing happens on a queue of its own and never blocks:
//  a subscriber's socket is non-blocking, and one that closed or stopped reading (its buffer is full) is dropped.
//

import Foundation

nonisolated final class EventStream: @unchecked Sendable {

    private struct Subscriber {
        let socket: Int32
        /// Nil: every event
        let events: Set<Signal.Event>?
    }

    /// The most subscribers kept at once; another one is refused
    static let limit = 32

    private let lock = NSLock()
    private var subscribers: [Subscriber] = []
    private let queue = DispatchQueue(label: "com.quantor.TilingBud.event-stream")

    var hasSubscribers: Bool { lock.withLock { !subscribers.isEmpty } }

    /// The events named in a `subscribe` request, nil for all; throws the problem for an unknown name
    static func events(named names: [String]) throws(SubscribeProblem) -> Set<Signal.Event>? {
        guard !names.isEmpty else { return nil }
        var events: Set<Signal.Event> = []
        for name in names {
            guard let event = Signal.Event(rawValue: name) else {
                throw SubscribeProblem(text: "unknown event \"\(name)\"; events: \(Signal.Event.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            events.insert(event)
        }
        return events
    }

    /// Keeps a connected client as a subscriber
    /// - Returns: False when there are too many already; the caller closes the socket
    func add(_ socket: Int32, events: Set<Signal.Event>?) -> Bool {
        lock.withLock {
            guard subscribers.count < Self.limit else { return false }
            _ = fcntl(socket, F_SETFL, fcntl(socket, F_GETFL) | O_NONBLOCK)
            subscribers.append(Subscriber(socket: socket, events: events))
            return true
        }
    }

    /// Ends every subscription (the command server stops)
    func closeAll() {
        let sockets = lock.withLock {
            defer { subscribers.removeAll() }
            return subscribers.map(\.socket)
        }
        sockets.forEach { close($0) }
    }

    func publish(_ occurrence: SignalOccurrence) {
        guard hasSubscribers, let line = try? Self.line(occurrence) else { return }
        queue.async { [self] in
            let receivers = lock.withLock { subscribers.filter { $0.events?.contains(occurrence.event) ?? true } }
            let gone = receivers.filter { !UnixSocket.writeAll(line, to: $0.socket) }.map(\.socket)
            guard !gone.isEmpty else { return }
            lock.withLock { subscribers.removeAll { gone.contains($0.socket) } }
            gone.forEach { close($0) }
        }
    }

    /// One JSON line: the values of the signal's environment, named in lower case without the prefix, numbers as numbers
    static func line(_ occurrence: SignalOccurrence) throws -> Data {
        var object: [String: Any] = [:]
        for (key, value) in occurrence.environment {
            let name = key.replacingOccurrences(of: "TILINGBUD_", with: "").lowercased()
            object[name] = Int(value).map { $0 as Any } ?? value
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }
}

nonisolated struct SubscribeProblem: Error {
    let text: String
}
