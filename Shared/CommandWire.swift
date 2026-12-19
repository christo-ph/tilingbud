// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandWire.swift
//  TilingBud
//
//  What travels over the command socket, and the client side of it. Compiled into the app and into the
//  `tilingbud` tool, so it uses Foundation only. One request line and one reply line per connection:
//  request `{"args": ["window", "--space", "3"], "protocol": 2}` (with `"access": "ai"` from the MCP server), reply `{"ok": true, "data": ..., "message": "..."}` or
//  `{"ok": false, "code": "usage" | "failed" | "outdated", "error": "..."}`.
//
//  The tool is a thin wrapper that understands no command, so it keeps working across app versions. Only a change of
//  this wire format raises `protocolVersion`; the app answers every tool from `oldestSupportedProtocol` on and tells
//  an older one to update.
//

import Foundation

nonisolated enum CommandWire {

    /// Longest request the server reads; a longer one is dropped
    static let maxRequestSize = 64 * 1024

    /// The request that keeps its connection open and gets one JSON line per event (`tilingbud subscribe`)
    static let subscribeDomain = "subscribe"

    /// The wire format this build speaks; raised only for a change an older tool or app cannot handle. 2: requests of
    /// AI apps carry `access`, which an app of protocol 1 would ignore and run what it must refuse.
    static let protocolVersion = 2
    /// The oldest tool the app still answers
    static let oldestSupportedProtocol = 1

    /// `/tmp/tilingbud_<user>.socket`, or the path in `TILINGBUD_SOCKET`
    static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment["TILINGBUD_SOCKET"], !path.isEmpty { return path }
        return "/tmp/tilingbud_\(NSUserName()).socket"
    }

    /// A command string whose words cannot be read
    enum WordsError: LocalizedError, Equatable {
        case unclosedQuote(Character, in: String)

        var errorDescription: String? {
            switch self {
            case .unclosedQuote(let quote, let text): return "missing closing \(quote) in \"\(text)\""
            }
        }
    }

    /// Splits a command string into words like a shell: single and double quotes group, nothing is expanded. The app
    /// reads shortcut values this way, and the MCP server the commands an AI app sends.
    static func words(of text: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        if let open = quote { throw WordsError.unclosedQuote(open, in: text) }
        if inWord { words.append(current) }
        return words
    }

    struct Request: Codable, Equatable {
        let args: [String]
        /// The sender's `protocolVersion`; missing in the first tools, which spoke version 1
        var `protocol`: Int? = CommandWire.protocolVersion
        /// Set by the MCP server: the request comes from an AI app; missing for the command line
        var access: Access?

        /// The protocol the request was sent with
        var protocolVersion: Int { self.protocol ?? 1 }
    }

    /// Who sent a request through the MCP server, and through which tool
    enum Access: String, Codable {
        /// `query`, `help` and `run`
        case ai
        /// `run_destructive`: the AI app asked the user before
        case aiDestructive = "ai-destructive"
    }

    enum FailureCode: String {
        /// The command was not understood
        case usage
        /// The command ran and did not have its effect
        case failed
        /// The tool and the app speak protocols that do not fit; the error says which one to update
        case outdated
    }

    struct Reply: Equatable {
        var ok: Bool
        /// JSON document of a query
        var data: Data?
        var message: String?
        var code: FailureCode?
        var error: String?

        static func success(data: Data? = nil, message: String? = nil) -> Reply {
            Reply(ok: true, data: data, message: message)
        }

        static func failure(_ code: FailureCode, _ error: String) -> Reply {
            Reply(ok: false, code: code, error: error)
        }

        /// One line of JSON; `data` is embedded as a JSON value, not as a string
        func encoded() throws -> Data {
            var object: [String: Any] = ["ok": ok]
            if let data { object["data"] = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
            if let message { object["message"] = message }
            if let code { object["code"] = code.rawValue }
            if let error { object["error"] = error }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
        }

        static func decode(_ line: Data) throws -> Reply {
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any], let ok = object["ok"] as? Bool else {
                throw ClientError.badReply
            }
            let data = try object["data"].map { try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) }
            return Reply(ok: ok, data: data, message: object["message"] as? String,
                         code: (object["code"] as? String).flatMap(FailureCode.init(rawValue:)), error: object["error"] as? String)
        }
    }

    enum ClientError: LocalizedError, Equatable {
        /// Nothing listens at the path: the app is not running (or its server did not start)
        case notRunning(path: String)
        /// The path is not a socket of the current user; talking to it could reach another user's process
        case foreignSocket(path: String)
        case connectionFailed(String)
        case badReply
        /// The app did not answer within the time the client waits
        case timedOut

        var errorDescription: String? {
            switch self {
            case .notRunning(let path): return "TilingBud is not running (no command socket at \(path))"
            case .foreignSocket(let path): return "\(path) is not a socket owned by you; not connecting to it"
            case .connectionFailed(let reason): return "cannot talk to TilingBud: \(reason)"
            case .badReply: return "TilingBud sent a reply that could not be read"
            case .timedOut: return "TilingBud did not answer in time; the command may still finish"
            }
        }
    }

    /// Sends a `subscribe` request and hands every line after the first reply to `onLine` until the app closes the
    /// connection. Throws when the first reply cannot be read; returns that reply when it is a failure.
    static func subscribe(_ request: Request, to path: String, onLine: (Data) -> Void) throws -> Reply {
        let socket = try connect(sending: request, to: path)
        defer { close(socket) }
        var first: Reply?
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(socket, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = buffer[buffer.startIndex..<newline]
                buffer = buffer[(newline + 1)...]
                if first == nil {
                    first = try Reply.decode(Data(lineData))
                    if first?.ok == false { return first! }
                } else {
                    onLine(Data(lineData))
                }
            }
        }
        guard let first else { throw ClientError.connectionFailed("no reply") }
        return first
    }

    /// Sends one request to the server at `path` and waits for its reply, without limit unless a timeout is given.
    static func send(_ request: Request, to path: String, timeout: Duration? = nil) throws -> Reply {
        let socket = try connect(sending: request, to: path)
        defer { close(socket) }
        if let timeout { UnixSocket.setReceiveTimeout(timeout, on: socket) }
        guard let reply = UnixSocket.readLine(from: socket, limit: Int.max) else {
            if timeout != nil, errno == EAGAIN { throw ClientError.timedOut }
            throw ClientError.connectionFailed("no reply")
        }
        return try Reply.decode(reply)
    }

    /// Connects to the server at `path`, a socket of this user, and sends the request
    /// - Returns: The connected socket; the caller closes it
    private static func connect(sending request: Request, to path: String) throws -> Int32 {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw ClientError.notRunning(path: path) }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { throw ClientError.foreignSocket(path: path) }
        var line = try JSONEncoder().encode(request)
        line.append(UInt8(ascii: "\n"))
        let socket = try UnixSocket.connected(to: path)
        guard UnixSocket.writeAll(line, to: socket) else {
            close(socket)
            throw ClientError.connectionFailed("the request could not be sent")
        }
        return socket
    }
}

/// The few POSIX socket calls both sides need
nonisolated enum UnixSocket {

    /// `sockaddr_un` for a path; nil when the path is longer than the 104 bytes `sun_path` holds
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    static func connected(to path: String) throws -> Int32 {
        guard var address = address(path) else { throw CommandWire.ClientError.connectionFailed("socket path too long: \(path)") }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw CommandWire.ClientError.connectionFailed(String(cString: strerror(errno))) }
        // A server that closes early makes a write fail instead of ending the process with SIGPIPE
        var noSignal: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            let reason = errno
            close(socket)
            if reason == ECONNREFUSED || reason == ENOENT { throw CommandWire.ClientError.notRunning(path: path) }
            throw CommandWire.ClientError.connectionFailed(String(cString: strerror(reason)))
        }
        return socket
    }

    /// Lets a read on the socket fail with `EAGAIN` once nothing arrived for the given time
    static func setReceiveTimeout(_ timeout: Duration, on socket: Int32) {
        let (seconds, attoseconds) = timeout.components
        var value = timeval(tv_sec: Int(seconds), tv_usec: Int32(attoseconds / 1_000_000_000_000))
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(_ data: Data, to socket: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(socket, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    /// Reads up to the first newline (without it) or the end of the stream. Nil when nothing arrived, the
    /// read failed or timed out, or more than `limit` bytes came without a newline.
    static func readLine(from socket: Int32, limit: Int) -> Data? {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(socket, &chunk, chunk.count)
            if count < 0 { return nil }
            if count == 0 { return line.isEmpty ? nil : line }
            if let newline = chunk[0..<count].firstIndex(of: UInt8(ascii: "\n")) {
                line.append(contentsOf: chunk[0..<newline])
                return line.count <= limit ? line : nil
            }
            line.append(contentsOf: chunk[0..<count])
            if line.count > limit { return nil }
        }
    }
}
