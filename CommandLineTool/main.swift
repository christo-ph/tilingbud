// SPDX-License-Identifier: GPL-3.0-or-later
//
//  main.swift
//  CommandLineTool
//
//  The command line tool: sends its arguments as one command to the running TilingBud app and prints the
//  reply. It interprets nothing itself; the app parses and executes (docs/cli.md).
//  Exit status: 0 done, 1 the command failed, 2 the command was not understood, 3 the app was not reached or speaks
//  a protocol this tool does not fit. `tilingbud --protocol` prints the tool's protocol without asking the app
//  (TilingBud checks an installed tool with it). `tilingbud mcp` runs the MCP server for AI apps on standard input and
//  output until the input ends (exit 0).
//

import Foundation

enum ExitStatus: Int32 {
    case done = 0
    case failed = 1
    case usage = 2
    case unreachable = 3
}

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let given = Array(CommandLine.arguments.dropFirst())
if given == ["--protocol"] {
    print(CommandWire.protocolVersion)
    exit(ExitStatus.done.rawValue)
}
if given == ["mcp"] {
    // An AI app that quits closes the pipe: a reply written then must not end the tool
    signal(SIGPIPE, SIG_IGN)
    let path = CommandWire.socketPath()
    let server = MCPServer(appVersion: appVersion()) { request in
        try CommandWire.send(request, to: path, timeout: MCPServer.callTimeout)
    }
    server.serve(readLine: { readLine() }, write: { line in
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    })
    exit(ExitStatus.done.rawValue)
}

/// The version of the TilingBud this tool is part of (`Contents/Helpers/tilingbud` inside the app)
func appVersion() -> String {
    let tool = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let info = tool.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    let plist = NSDictionary(contentsOf: info)
    return plist?["CFBundleShortVersionString"] as? String ?? "unknown"
}

// Without arguments the app lists its commands
let arguments = given.isEmpty ? ["help"] : given

let path = CommandWire.socketPath()
let reply: CommandWire.Reply
do {
    if arguments.first == CommandWire.subscribeDomain {
        // One line per event until the app ends the connection (or the user stops the tool)
        reply = try CommandWire.subscribe(CommandWire.Request(args: arguments), to: path) { line in
            FileHandle.standardOutput.write(line + Data("\n".utf8))
        }
    } else {
        reply = try CommandWire.send(CommandWire.Request(args: arguments), to: path)
    }
} catch {
    printError("tilingbud: \(error.localizedDescription)")
    exit(ExitStatus.unreachable.rawValue)
}

if reply.ok {
    if let data = reply.data { FileHandle.standardOutput.write(data + Data("\n".utf8)) }
    if let message = reply.message { printError(message) }
    exit(ExitStatus.done.rawValue)
}
printError("tilingbud: \(reply.error ?? "the command failed")")
switch reply.code {
case .usage: exit(ExitStatus.usage.rawValue)
case .outdated: exit(ExitStatus.unreachable.rawValue)
default: exit(ExitStatus.failed.rawValue)
}
