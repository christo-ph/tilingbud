// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MCPServer.swift
//  TilingBud
//
//  The MCP server of `tilingbud mcp`: JSON-RPC 2.0, one message per line on standard input, one reply per line on
//  standard output, tools only. It keeps no state; every tool call is one command sent to the running app, which
//  decides what an AI app may run. Compiled into the tool and, for the tests, into the app, so Foundation only.
//
//  Protocol revisions: 2025-11-25 and 2025-06-18, both with the `initialize` handshake (checked 2026-12-21 on
//  modelcontextprotocol.io). The stateless revision 2026-07-28 has no handshake and starts with `server/discover`;
//  this server answers that with "method not found", on which a client that speaks both revisions falls back to
//  `initialize`, as the revision's stdio transport says.
//

import Foundation

nonisolated struct MCPServer {

    /// The revisions this server implements, newest first; a client asking for another one gets the newest
    static let revisions = ["2025-11-25", "2025-06-18"]

    /// How long a tool call waits for the app
    static let callTimeout: Duration = .seconds(30)

    static let instructions = """
        TilingBud shows and arranges the macOS Mission Control spaces and their windows. Read them with `query`, find \
        commands with `help`, change spaces and windows with `run`. `run_destructive` closes windows, removes spaces \
        or rules, or saves over a layout: ask the user before using it.
        """

    /// The version of the TilingBud the tool belongs to
    let appVersion: String
    /// Sends one request to the running app and returns its reply
    let send: (CommandWire.Request) throws -> CommandWire.Reply

    // MARK: - Lines

    /// Reads lines until the input ends and writes a reply line for each request
    func serve(readLine: () -> String?, write: (String) -> Void) {
        while let line = readLine() {
            if let reply = reply(to: line) { write(reply) }
        }
    }

    /// The reply line to one input line; nil for a notification or a blank line
    func reply(to line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return Self.encode(id: NSNull(), error: (-32700, "Parse error"))
        }
        guard let request = message as? [String: Any], request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            let id = (message as? [String: Any])?["id"] ?? NSNull()
            return Self.encode(id: id, error: (-32600, "Invalid Request"))
        }
        // A message without an id is a notification (`notifications/initialized`, `notifications/cancelled`)
        guard let id = request["id"], id is String || id is NSNumber else { return nil }
        let params = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize": return Self.encode(id: id, result: initializeResult(params))
        case "ping": return Self.encode(id: id, result: [:])
        case "tools/list": return Self.encode(id: id, result: ["tools": Self.tools])
        case "tools/call":
            switch call(params) {
            case .success(let result): return Self.encode(id: id, result: result)
            case .failure(let error): return Self.encode(id: id, error: (-32602, error.message))
            }
        default: return Self.encode(id: id, error: (-32601, "Method not found: \(method)"))
        }
    }

    private func initializeResult(_ params: [String: Any]) -> [String: Any] {
        let asked = params["protocolVersion"] as? String
        return [
            "protocolVersion": asked.flatMap { Self.revisions.contains($0) ? $0 : nil } ?? Self.revisions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "tilingbud", "title": "TilingBud", "version": appVersion],
            "instructions": Self.instructions
        ]
    }

    // MARK: - Tools

    static let queryKinds = ["spaces", "windows", "displays", "capabilities", "shortcuts", "rules", "signals", "window"]

    static let tools: [[String: Any]] = [
        [
            "name": "query",
            "title": "Read spaces and windows",
            "description": "Reads TilingBud's state as JSON: the spaces, the windows (of one space with `space`, also "
                + "hidden and minimized ones with `all`), the displays, what works on this Mac, the shortcuts, the "
                + "window rules, the signals, or one window by `id`.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "what": ["type": "string", "enum": queryKinds],
                    "fields": ["type": "array", "items": ["type": "string"],
                               "description": "Only these fields, for spaces, windows and displays (e.g. id, app, title)"],
                    "space": ["type": "integer", "description": "Windows of the space with this index"],
                    "all": ["type": "boolean", "description": "Windows: also hidden and minimized ones"],
                    "id": ["type": "integer", "description": "Window: its id; the focused window without it"]
                ],
                "required": ["what"],
                "additionalProperties": false
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "help",
            "title": "List commands",
            "description": "Lists TilingBud's commands, or the flags of one domain (space, window, display, query, app, rules, …).",
            "inputSchema": [
                "type": "object",
                "properties": ["domain": ["type": "string", "description": "A domain such as window or space"]],
                "additionalProperties": false
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ],
        [
            "name": "run",
            "title": "Run a command",
            "description": "Runs one TilingBud command as the tilingbud command line takes it, e.g. "
                + "`window --space 3 --id 4711` or `space --focus \"Mail\"`; quotes group words. Destructive commands "
                + "need run_destructive.",
            "inputSchema": [
                "type": "object",
                "properties": ["command": ["type": "string"]],
                "required": ["command"],
                "additionalProperties": false
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
        ],
        [
            "name": "run_destructive",
            "title": "Run a destructive command",
            "description": "Runs a command that closes a window, removes a space or a rule, or saves over a layout "
                + "(window --close, space --destroy, rules --remove, space --layout-save --replace). Ask the user first.",
            "inputSchema": [
                "type": "object",
                "properties": ["command": ["type": "string"]],
                "required": ["command"],
                "additionalProperties": false
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": false]
        ]
    ]

    /// A tool call that cannot be made: an unknown tool or an argument missing or of the wrong kind
    struct CallError: Error, Equatable {
        let message: String
    }

    /// The result of a tool call; a refusal, a failure or an app that is not reached is a result marked as an error
    private func call(_ params: [String: Any]) -> Result<[String: Any], CallError> {
        guard let name = params["name"] as? String else { return .failure(CallError(message: "Missing tool name")) }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let request: CommandWire.Request
        do {
            switch name {
            case "query": request = CommandWire.Request(args: try Self.queryWords(arguments), access: .ai)
            case "help":
                let domain = arguments["domain"] as? String
                request = CommandWire.Request(args: domain.map { [$0, "--help"] } ?? ["help"], access: .ai)
            case "run", "run_destructive":
                guard let command = arguments["command"] as? String else {
                    return .failure(CallError(message: "\(name) needs a command"))
                }
                let words: [String]
                do {
                    words = try Self.commandWords(command)
                } catch {
                    return .success(Self.toolResult(error.localizedDescription, isError: true))
                }
                request = CommandWire.Request(args: words, access: name == "run" ? .ai : .aiDestructive)
            default:
                return .failure(CallError(message: "Unknown tool: \(name)"))
            }
        } catch let error as CallError {
            return .failure(error)
        } catch {
            return .failure(CallError(message: error.localizedDescription))
        }
        do {
            let reply = try send(request)
            guard reply.ok else { return .success(Self.toolResult(reply.error ?? "the command failed", isError: true)) }
            let data = reply.data.map { String(decoding: $0, as: UTF8.self) }
            let text = [data, reply.message].compactMap { $0 }.joined(separator: "\n")
            return .success(Self.toolResult(text.isEmpty ? "done" : text, isError: false))
        } catch {
            return .success(Self.toolResult(error.localizedDescription, isError: true))
        }
    }

    /// `query --<what>` with the fields and filters the call gives, built from fixed words
    static func queryWords(_ arguments: [String: Any]) throws -> [String] {
        guard let what = arguments["what"] as? String, queryKinds.contains(what) else {
            throw CallError(message: "query needs `what`: one of \(queryKinds.joined(separator: ", "))")
        }
        var words = ["query", "--\(what)"]
        if let fields = arguments["fields"] {
            guard let list = fields as? [String], list.allSatisfy({ !$0.isEmpty && !$0.contains(",") && !$0.hasPrefix("-") }) else {
                throw CallError(message: "fields must be a list of field names")
            }
            if !list.isEmpty { words.append(list.joined(separator: ",")) }
        }
        if let space = arguments["space"] {
            guard let index = (space as? NSNumber)?.intValue, index > 0 else { throw CallError(message: "space must be a positive number") }
            words += ["--space", String(index)]
        }
        if arguments["all"] as? Bool == true { words.append("--all") }
        if let id = arguments["id"] {
            guard let number = (id as? NSNumber)?.intValue, number > 0 else { throw CallError(message: "id must be a positive number") }
            words.append(String(number))
        }
        return words
    }

    /// The words of a command string as the command line takes it; a leading `tilingbud` is left out, and `subscribe`
    /// is not a command an AI app can run
    static func commandWords(_ command: String) throws -> [String] {
        var words = try CommandWire.words(of: command)
        if words.first == "tilingbud" { words.removeFirst() }
        if words.first == CommandWire.subscribeDomain { throw CallError(message: "AI apps cannot run `subscribe`") }
        return words
    }

    private static func toolResult(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    // MARK: - JSON-RPC

    private static func encode(id: Any, result: [String: Any]) -> String {
        line(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func encode(id: Any, error: (code: Int, message: String)) -> String {
        line(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    }

    /// One line of JSON: JSONSerialization escapes newlines inside strings
    private static func line(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

nonisolated extension MCPServer.CallError: LocalizedError {
    var errorDescription: String? { message }
}
