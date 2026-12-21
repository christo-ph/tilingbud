// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MCPServerTests.swift
//  TilingBudTests
//
//  The MCP server of `tilingbud mcp`, driven with input lines and a fake app: the handshake, the four tools, how a
//  call reaches the app, and how failures come back.
//

import XCTest
@testable import TilingBud

final class MCPServerTests: XCTestCase {

    /// The requests the fake app got, and what it answers
    private var sent: [CommandWire.Request] = []
    private var answer: (CommandWire.Request) throws -> CommandWire.Reply = { _ in .success(message: "done") }

    private var server: MCPServer {
        MCPServer(appVersion: "1.2.3") { [unowned self] request in
            sent.append(request)
            return try answer(request)
        }
    }

    private func object(_ line: String?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(line).utf8)) as? [String: Any])
    }

    private func call(_ tool: String, _ arguments: [String: Any], id: Int = 7) throws -> [String: Any] {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                      "params": ["name": tool, "arguments": arguments]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return try object(server.reply(to: line))
    }

    private func text(_ reply: [String: Any]) throws -> (text: String, isError: Bool) {
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (try XCTUnwrap(content.first?["text"] as? String), try XCTUnwrap(result["isError"] as? Bool))
    }

    // MARK: - Handshake and methods

    func testTheHandshakeNamesTheServerItsVersionAndARevisionItSpeaks() throws {
        let reply = try object(server.reply(to: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#))
        XCTAssertEqual(reply["id"] as? Int, 1)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let info = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(info["name"] as? String, "tilingbud")
        XCTAssertEqual(info["version"] as? String, "1.2.3")
        XCTAssertTrue((result["instructions"] as? String)?.contains("run_destructive") == true)

        let newer = try object(server.reply(to: #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#))
        XCTAssertEqual((newer["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.revisions[0])
        XCTAssertTrue(sent.isEmpty, "the handshake does not ask the app")
    }

    func testNotificationsGetNoReplyAndUnknownMethodsAndBrokenLinesGetErrors() throws {
        XCTAssertNil(server.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(server.reply(to: "   "))
        let ping = try object(server.reply(to: #"{"jsonrpc":"2.0","id":"a","method":"ping"}"#))
        XCTAssertEqual(ping["id"] as? String, "a")
        XCTAssertNotNil(ping["result"])

        let unknown = try object(server.reply(to: #"{"jsonrpc":"2.0","id":3,"method":"server/discover"}"#))
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601,
                       "a client of the stateless revision falls back to initialize")
        let broken = try object(server.reply(to: "{not json"))
        XCTAssertEqual((broken["error"] as? [String: Any])?["code"] as? Int, -32700)
        let invalid = try object(server.reply(to: #"{"id":4,"method":"ping"}"#))
        XCTAssertEqual((invalid["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertEqual(invalid["id"] as? Int, 4)
    }

    func testTheServerReadsLinesUntilTheInputEndsAndWritesOneLinePerRequest() {
        var input = [#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#]
        var output: [String] = []
        server.serve(readLine: { input.isEmpty ? nil : input.removeFirst() }, write: { output.append($0) })
        XCTAssertEqual(output.count, 2)
        XCTAssertFalse(output.contains { $0.contains("\n") }, "one message per line")
    }

    func testFourToolsWithReadOnlyAndDestructiveMarks() throws {
        let reply = try object(server.reply(to: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let tools = try XCTUnwrap((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["query", "help", "run", "run_destructive"])
        let hints = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"] as! String, $0["annotations"] as! [String: Any]) })
        XCTAssertEqual(hints["query"]?["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(hints["help"]?["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(hints["run"]?["destructiveHint"] as? Bool, false)
        XCTAssertEqual(hints["run_destructive"]?["destructiveHint"] as? Bool, true)
        XCTAssertTrue(sent.isEmpty, "listing the tools does not need the app")
    }

    // MARK: - Tools

    func testQueryWindowsOfASpaceSendsTheWordsOfTheCommandLineAndReturnsItsDocument() throws {
        answer = { _ in .success(data: Data(#"[{"id":4711}]"#.utf8)) }
        let reply = try text(call("query", ["what": "windows", "space": 2]))
        XCTAssertEqual(sent.last?.args, ["query", "--windows", "--space", "2"])
        XCTAssertEqual(sent.last?.access, .ai)
        XCTAssertEqual(reply.text, #"[{"id":4711}]"#)
        XCTAssertFalse(reply.isError)

        _ = try call("query", ["what": "windows", "fields": ["id", "app", "title"], "all": true])
        XCTAssertEqual(sent.last?.args, ["query", "--windows", "id,app,title", "--all"])
        _ = try call("query", ["what": "window", "id": 4711])
        XCTAssertEqual(sent.last?.args, ["query", "--window", "4711"])
    }

    func testAQueryOutsideItsFixedWordsIsAnInvalidCall() throws {
        let count = sent.count
        for arguments: [String: Any] in [[:], ["what": "spaces --all; rm"], ["what": "windows", "fields": ["id,--all"]],
                                         ["what": "windows", "space": "2"]] {
            let reply = try call("query", arguments)
            XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32602, "\(arguments)")
        }
        XCTAssertEqual(sent.count, count, "nothing reached the app")
    }

    func testHelpAsksForAllCommandsOrOneDomain() throws {
        answer = { _ in .success(message: "window --focus …") }
        XCTAssertEqual(try text(call("help", ["domain": "window"])).text, "window --focus …")
        XCTAssertEqual(sent.last?.args, ["window", "--help"])
        _ = try call("help", [:])
        XCTAssertEqual(sent.last?.args, ["help"])
    }

    func testRunSplitsTheCommandAsTheCommandLineDoesAndMarksItsAccess() throws {
        XCTAssertEqual(try text(call("run", ["command": #"tilingbud space --focus "Finance and Taxes""#])).text, "done")
        XCTAssertEqual(sent.last?.args, ["space", "--focus", "Finance and Taxes"])
        XCTAssertEqual(sent.last?.access, .ai)
        _ = try call("run_destructive", ["command": "window --close --id 4711"])
        XCTAssertEqual(sent.last?.access, .aiDestructive)

        let count = sent.count
        let unclosed = try text(call("run", ["command": #"space --focus "Finance"#]))
        XCTAssertTrue(unclosed.isError)
        let subscribe = try text(call("run", ["command": "subscribe window_focused"]))
        XCTAssertEqual(subscribe.text, "AI apps cannot run `subscribe`")
        XCTAssertTrue(subscribe.isError)
        XCTAssertEqual(sent.count, count, "neither reached the app")
    }

    func testRefusalsFailuresAndAnAppNotRunningAreResultsMarkedAsErrors() throws {
        answer = { _ in .failure(.failed, "space 12 does not exist (spaces: 9)") }
        let missing = try text(call("run", ["command": "space --focus 12"]))
        XCTAssertEqual(missing.text, "space 12 does not exist (spaces: 9)")
        XCTAssertTrue(missing.isError)

        answer = { _ in throw CommandWire.ClientError.notRunning(path: "/tmp/x.socket") }
        let notRunning = try text(call("query", ["what": "spaces"]))
        XCTAssertTrue(notRunning.text.contains("TilingBud is not running"))
        XCTAssertTrue(notRunning.isError)
    }

    func testAnUnknownToolOrAMissingCommandIsAnInvalidCall() throws {
        let shell = try call("shell", ["command": "ls"])
        XCTAssertEqual((shell["error"] as? [String: Any])?["code"] as? Int, -32602)
        let missing = try call("run", [:])
        XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? Int, -32602)
        XCTAssertTrue(sent.isEmpty)
    }
}

final class MCPSetupTests: XCTestCase {

    private let tool = URL(fileURLWithPath: "/Applications/Tiling Bud's/TilingBud.app/Contents/Helpers/tilingbud")

    func testTheCopiedConfigurationNamesTheToolInsideTheAppInBothForms() throws {
        let text = MCPSetup.configuration(tool: tool)
        let json = try XCTUnwrap(text.components(separatedBy: "\n").first)
        let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: [String: Any]]])
        XCTAssertEqual(entry["mcpServers"]?["tilingbud"]?["command"] as? String, tool.path, "encoded, so any path stays valid")
        XCTAssertEqual(entry["mcpServers"]?["tilingbud"]?["args"] as? [String], ["mcp"])
        XCTAssertTrue(text.contains(#"claude mcp add tilingbud -- '/Applications/Tiling Bud'\''s/TilingBud.app/Contents/Helpers/tilingbud' mcp"#))
    }

    func testTheExtensionStartsTheToolOfThisCopyAndSaysWhereItWasWhenItIsGone() throws {
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: MCPSetup.manifest(appVersion: "1.3.0")) as? [String: Any])
        XCTAssertEqual(manifest["manifest_version"] as? String, "0.3")
        XCTAssertEqual(manifest["name"] as? String, "tilingbud")
        XCTAssertEqual(manifest["version"] as? String, "1.3.0")
        let server = try XCTUnwrap(manifest["server"] as? [String: Any])
        XCTAssertEqual(server["type"] as? String, "binary")
        XCTAssertEqual(server["entry_point"] as? String, MCPSetup.launcherPath)
        XCTAssertEqual((server["mcp_config"] as? [String: Any])?["command"] as? String, "${__dirname}/server/tilingbud-mcp")
        XCTAssertEqual((manifest["compatibility"] as? [String: Any])?["platforms"] as? [String], ["darwin"])

        let archive = try MCPSetup.buildExtension(tool: tool, appVersion: "1.3.0", iconPNG: Data([0x89, 0x50]))
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        let launcher = archive.deletingLastPathComponent().appendingPathComponent("contents/\(MCPSetup.launcherPath)")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: launcher.path))
        XCTAssertTrue(try String(contentsOf: launcher, encoding: .utf8).contains(MCPSetup.shellQuoted(tool.path)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        let run = Process()
        run.executableURL = launcher
        let error = Pipe()
        run.standardError = error
        try run.run()
        run.waitUntilExit()
        XCTAssertEqual(run.terminationStatus, 1, "the tool is not there")
        XCTAssertTrue(String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("Add the extension again"))
    }

    func testACopyMacOSRunsFromATemporaryPlaceIsTold() {
        XCTAssertTrue(MCPSetup.isTranslocated(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1234/d/TilingBud.app")))
        XCTAssertFalse(MCPSetup.isTranslocated(URL(fileURLWithPath: "/Applications/TilingBud.app")))
    }
}
