// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandWireTests.swift
//  TilingBudTests
//
//  The wire format shared by the app and the `tilingbud` tool: splitting a command string into words, the fields of a
//  request, and a client that waits a bounded time.
//

import XCTest
@testable import TilingBud

final class CommandWireTests: XCTestCase {

    func testWordsGroupByQuotesAndSplitAtBlanks() throws {
        XCTAssertEqual(try CommandWire.words(of: #"space --focus "Finance and Taxes""#), ["space", "--focus", "Finance and Taxes"])
        XCTAssertEqual(try CommandWire.words(of: "  window\t--space   3 "), ["window", "--space", "3"])
        XCTAssertEqual(try CommandWire.words(of: #"rules --app 'it"s'"#), ["rules", "--app", #"it"s"#])
        XCTAssertEqual(try CommandWire.words(of: ""), [])
        XCTAssertThrowsError(try CommandWire.words(of: #"space --focus 'Finance"#)) { error in
            XCTAssertEqual(error as? CommandWire.WordsError, .unclosedQuote("'", in: #"space --focus 'Finance"#))
        }
    }

    func testARequestCarriesItsAccessOnlyWhenAnAIAppSentIt() throws {
        let fromCommandLine = String(decoding: try JSONEncoder().encode(CommandWire.Request(args: ["refresh"])), as: UTF8.self)
        XCTAssertFalse(fromCommandLine.contains("access"), "the command line sends no access")

        let decoded = try JSONDecoder().decode(CommandWire.Request.self,
                                               from: Data(#"{"args":["window","--close"],"protocol":2,"access":"ai-destructive"}"#.utf8))
        XCTAssertEqual(decoded.access, .aiDestructive)
        XCTAssertEqual(decoded.protocolVersion, 2)
        let first = try JSONDecoder().decode(CommandWire.Request.self, from: Data(#"{"args":["refresh"],"protocol":1}"#.utf8))
        XCTAssertNil(first.access)
    }

    func testASendToAnAppThatDoesNotAnswerEndsAfterItsTimeout() throws {
        let path = NSTemporaryDirectory() + "tb-wire-\(UUID().uuidString.prefix(8)).sock"
        let server = try SilentServer(path: path)
        defer { server.stop() }

        let started = ContinuousClock.now
        XCTAssertThrowsError(try CommandWire.send(CommandWire.Request(args: ["refresh"]), to: path, timeout: .milliseconds(300))) { error in
            XCTAssertEqual(error as? CommandWire.ClientError, .timedOut)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }
}

/// A socket that takes connections and never answers
private final class SilentServer {
    private let socket: Int32
    private let path: String
    private var clients: [Int32] = []
    private let queue = DispatchQueue(label: "silent-server")

    init(path: String) throws {
        self.path = path
        socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard var address = UnixSocket.address(path) else { throw CommandWire.ClientError.connectionFailed("path") }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(socket, 4) == 0 else { throw CommandWire.ClientError.connectionFailed("bind") }
        queue.async { [socket] in
            while true {
                let client = accept(socket, nil, nil)
                if client < 0 { return }
                self.clients.append(client)
            }
        }
    }

    func stop() {
        close(socket)
        queue.sync { clients.forEach { close($0) } }
        unlink(path)
    }
}
