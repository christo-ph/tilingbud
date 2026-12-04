// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandServer.swift
//  TilingBud
//
//  The app's end of the command socket. Listens on a Unix domain socket that only the owning user can
//  reach (mode 0600, peer uid checked), reads one request per connection and hands it to the executor.
//  Commands run one at a time in arrival order on the main actor; reading and writing happen on
//  background queues, so a slow or silent client never blocks the interface. A command keeps its connection until its
//  result is there (a move by drag takes a second or more); one that takes longer than `replyLimit` is answered with an
//  error and runs on. A `subscribe` request is no command: its connection stays open and goes to the event stream.
//

import Foundation
import os

nonisolated final class CommandServer: @unchecked Sendable {

    enum ServerError: LocalizedError {
        case pathTaken(String)
        case socketFailed(String)

        var errorDescription: String? {
            switch self {
            case .pathTaken(let path): return "\(path) exists and is not a socket of this user; the command server did not start"
            case .socketFailed(let reason): return "the command server did not start: \(reason)"
            }
        }
    }

    typealias Handler = @MainActor (CommandWire.Request) async -> CommandWire.Reply

    let path: String
    /// How long a client may take to send its request
    let readTimeout: TimeInterval
    /// How long a client waits for a command's result before it gets an error; above a move by drag's worst case
    let replyLimit: TimeInterval

    private let handler: Handler
    /// Where `subscribe` requests go; nil: they fail
    private let events: EventStream?
    private let queue = DispatchQueue(label: "com.quantor.TilingBud.command-server", attributes: .concurrent)
    private var listener: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    /// Requests in arrival order, run one at a time; a server serves once (after `stop()` a new one is made)
    private let requests: AsyncStream<(client: Int32, request: CommandWire.Request)>
    private let continuation: AsyncStream<(client: Int32, request: CommandWire.Request)>.Continuation

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "commands")

    init(path: String = CommandWire.socketPath(), readTimeout: TimeInterval = 2, replyLimit: TimeInterval = 5,
         events: EventStream? = nil, handler: @escaping Handler) {
        self.path = path
        self.readTimeout = readTimeout
        self.replyLimit = replyLimit
        self.events = events
        self.handler = handler
        (requests, continuation) = AsyncStream.makeStream()
    }

    var isRunning: Bool { acceptSource != nil }

    func start() throws {
        guard !isRunning else { return }
        try removeStaleSocket()
        guard var address = UnixSocket.address(path) else { throw ServerError.socketFailed("socket path too long: \(path)") }

        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw ServerError.socketFailed(String(cString: strerror(errno))) }
        // Created with mode 0600: only the owning user can connect
        let previousMask = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(previousMask)
        guard bound == 0, listen(socket, 16) == 0 else {
            let reason = String(cString: strerror(errno))
            close(socket)
            throw ServerError.socketFailed(reason)
        }
        listener = socket

        Task { @MainActor [handler, queue, requests, replyLimit] in
            for await (client, request) in requests {
                let answer = Answer(client: client)
                // Fires off the main actor, so it also answers while the command blocks it
                let limit = DispatchWorkItem {
                    Self.logger.error("command server: \(request.args.first ?? "", privacy: .public) took longer than \(replyLimit, privacy: .public) s, answered with an error")
                    answer.send(.failure(.failed, "TilingBud did not finish the command within \(Self.seconds(replyLimit)); it may still take effect"))
                }
                queue.asyncAfter(deadline: .now() + replyLimit, execute: limit)
                let reply = await handler(request)
                limit.cancel()
                queue.async { answer.send(reply) }
            }
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClient() }
        source.setCancelHandler { close(socket) }
        source.resume()
        acceptSource = source
        Self.logger.info("command server listening at \(self.path, privacy: .public)")
    }

    func stop() {
        guard let source = acceptSource else { return }
        acceptSource = nil
        source.cancel()
        continuation.finish()
        events?.closeAll()
        if isOwnSocket() { unlink(path) }
        Self.logger.info("command server stopped")
    }

    // MARK: - Clients

    private func acceptClient() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
            Self.logger.error("command server: connection of another user refused")
            close(client)
            return
        }
        var noSignal: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(readTimeout), tv_usec: Int32((readTimeout - Double(Int(readTimeout))) * 1_000_000))
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        queue.async { [weak self] in self?.read(from: client) }
    }

    private func read(from client: Int32) {
        guard let line = UnixSocket.readLine(from: client, limit: CommandWire.maxRequestSize) else {
            // Silent, closed early or oversized: dropped without a reply
            close(client)
            return
        }
        guard let request = try? JSONDecoder().decode(CommandWire.Request.self, from: line) else {
            Self.send(.failure(.usage, "the request is not valid: expected {\"args\": [...]}"), to: client)
            return
        }
        if request.args.first == CommandWire.subscribeDomain {
            subscribe(client, names: Array(request.args.dropFirst()))
            return
        }
        if case .terminated = continuation.yield((client, request)) { close(client) }
    }

    /// Answers with one ok line and keeps the connection as a subscriber of the event stream
    private func subscribe(_ client: Int32, names: [String]) {
        guard let events else { return Self.send(.failure(.failed, "events cannot be subscribed to"), to: client) }
        let chosen: Set<Signal.Event>?
        do {
            chosen = try EventStream.events(named: names)
        } catch {
            return Self.send(.failure(.usage, error.text), to: client)
        }
        guard let line = try? CommandWire.Reply.success(message: "subscribed").encoded(), UnixSocket.writeAll(line, to: client),
              events.add(client, events: chosen) else {
            return Self.send(.failure(.failed, "too many subscribers (at most \(EventStream.limit))"), to: client)
        }
        Self.logger.info("command server: a subscriber for \(names.isEmpty ? "all events" : names.joined(separator: ", "), privacy: .public)")
    }

    private static func send(_ reply: CommandWire.Reply, to client: Int32) {
        if let data = try? reply.encoded() { _ = UnixSocket.writeAll(data, to: client) }
        close(client)
    }

    private static func seconds(_ interval: TimeInterval) -> String {
        interval == interval.rounded() ? "\(Int(interval)) s" : String(format: "%.1f s", interval)
    }

    /// A command's connection, answered once: by its result or by the error at the limit, whichever comes first
    nonisolated private final class Answer: Sendable {
        private let client: Int32
        private let answered = OSAllocatedUnfairLock(initialState: false)

        init(client: Int32) { self.client = client }

        func send(_ reply: CommandWire.Reply) {
            let first = answered.withLock { answered in
                defer { answered = true }
                return !answered
            }
            if first { CommandServer.send(reply, to: client) }
        }
    }

    // MARK: - The socket file

    /// A socket left by an earlier run of this user is replaced; any other file at the path is left alone.
    private func removeStaleSocket() throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard isOwnSocket() else { throw ServerError.pathTaken(path) }
        unlink(path)
    }

    private func isOwnSocket() -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK && info.st_uid == getuid()
    }
}
