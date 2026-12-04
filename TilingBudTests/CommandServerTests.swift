// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandServerTests.swift
//  TilingBudTests
//
//  The command server over a real socket in the temporary directory, with a fake handler.
//

import XCTest
@testable import TilingBud

@MainActor
final class CommandServerTests: XCTestCase {

    private var path: String!
    private var server: CommandServer?

    override func setUp() async throws {
        // Short: `sun_path` holds 104 bytes
        path = (NSTemporaryDirectory() as NSString).appendingPathComponent("tb-\(UUID().uuidString.prefix(8)).sock")
    }

    override func tearDown() async throws {
        server?.stop()
        unlink(path)
    }

    /// Starts a server whose handler answers with the arguments joined, after `delay` for the first word "slow"
    private func startServer(log: @escaping (String) -> Void = { _ in }) throws {
        let server = CommandServer(path: path, readTimeout: 0.3) { request in
            if request.args.first == "slow" { try? await Task.sleep(for: .milliseconds(200)) }
            log(request.args.joined(separator: " "))
            return .success(message: request.args.joined(separator: " "))
        }
        try server.start()
        self.server = server
    }

    /// The blocking client runs off the main actor, where the handler runs
    private nonisolated func send(_ args: [String], to path: String) async throws -> CommandWire.Reply {
        try await Task.detached { try CommandWire.send(CommandWire.Request(args: args), to: path) }.value
    }

    private nonisolated func rawExchange(_ bytes: Data, path: String, closeAfterSending: Bool = true) async -> Data? {
        await Task.detached {
            guard let socket = try? UnixSocket.connected(to: path) else { return nil }
            defer { close(socket) }
            if !bytes.isEmpty { _ = UnixSocket.writeAll(bytes, to: socket) }
            if closeAfterSending { shutdown(socket, SHUT_WR) }
            return UnixSocket.readLine(from: socket, limit: Int.max)
        }.value
    }

    func testASubscriberGetsTheEventsItNamedAndAnUnknownNameFails() async throws {
        let events = EventStream()
        let server = CommandServer(path: path, readTimeout: 0.3, events: events) { _ in .success(message: "a command") }
        try server.start()
        self.server = server

        let failed = try await send(["subscribe", "space_changd"], to: path)
        XCTAssertEqual(failed.code, .usage)
        XCTAssertTrue(failed.error?.contains("space_changed") == true, failed.error ?? "")

        let path = self.path!
        let lines = Task.detached { () -> [String] in
            var received: [String] = []
            _ = try CommandWire.subscribe(CommandWire.Request(args: ["subscribe", "space_changed"]), to: path) { line in
                received.append(String(decoding: line, as: UTF8.self))
            }
            return received
        }
        for _ in 0..<100 where !events.hasSubscribers { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(events.hasSubscribers)
        events.publish(SignalOccurrence(event: .windowCreated, windowID: 7))
        events.publish(SignalOccurrence(event: .spaceChanged, spaceIndex: 5, recentSpaceIndex: 2))
        try await Task.sleep(for: .milliseconds(100))
        server.stop()
        self.server = nil
        let received = try await lines.value
        XCTAssertFalse(events.hasSubscribers, "stopping the server ends the subscriptions")
        XCTAssertEqual(received.first, #"{"event":"space_changed","recent_space_index":2,"space_index":5}"#, "only the named event")
    }

    func testRoundTripAndSocketOnlyForTheOwner() async throws {
        try startServer()
        let reply = try await send(["space", "--focus", "2"], to: path)
        XCTAssertEqual(reply, .success(message: "space --focus 2"))

        var info = stat()
        XCTAssertEqual(lstat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        server?.stop()
        XCTAssertNotEqual(lstat(path, &info), 0, "the socket is removed on stop")
    }

    func testCommandsRunOneAtATimeInArrivalOrder() async throws {
        var order: [String] = []
        try startServer { order.append($0) }
        async let slow = send(["slow"], to: path)
        try await Task.sleep(for: .milliseconds(50))
        async let fast = send(["fast"], to: path)
        _ = try await (slow, fast)
        XCTAssertEqual(order, ["slow", "fast"])
    }

    func testACommandTakingSecondsKeepsItsConnectionUntilItsResult() async throws {
        // A move by drag takes a second or more; `just live CLI` got "no reply" for the second move (2026-12-05)
        let server = CommandServer(path: path, readTimeout: 0.3) { request in
            try? await Task.sleep(for: .seconds(2))
            return .success(message: request.args.joined(separator: " "))
        }
        try server.start()
        self.server = server
        let reply = try await send(["window", "--space", "1", "--follow"], to: path)
        XCTAssertEqual(reply, .success(message: "window --space 1 --follow"))
    }

    func testACommandOverTheLimitIsAnsweredWithAnErrorAndTheNextOneWaitsForIt() async throws {
        var finished: [String] = []
        let server = CommandServer(path: path, readTimeout: 0.3, replyLimit: 0.5) { request in
            if request.args.first == "slow" { try? await Task.sleep(for: .seconds(1)) }
            finished.append(request.args.joined(separator: " "))
            return .success(message: request.args.joined(separator: " "))
        }
        try server.start()
        self.server = server
        let started = ContinuousClock.now
        let reply = try await send(["slow"], to: path)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(900), "answered at the limit, not at the end")
        XCTAssertEqual(reply.code, .failed)
        XCTAssertTrue(reply.error?.contains("within 0.5 s") == true, reply.error ?? "")
        XCTAssertEqual(finished, [], "the command runs on")
        let next = try await send(["refresh"], to: path)
        XCTAssertEqual(next, .success(message: "refresh"))
        XCTAssertEqual(finished, ["slow", "refresh"], "commands still run one at a time in arrival order")
    }

    func testMalformedRequestGetsAUsageErrorAndTheServerKeepsServing() async throws {
        try startServer()
        let reply = await rawExchange(Data("not json\n".utf8), path: path)
        let decoded = try CommandWire.Reply.decode(XCTUnwrap(reply))
        XCTAssertEqual(decoded.code, .usage)
        let next = try await send(["refresh"], to: path)
        XCTAssertTrue(next.ok)
    }

    func testOversizedAndSilentClientsAreDroppedWithoutReply() async throws {
        try startServer()
        let oversized = Data(repeating: UInt8(ascii: "a"), count: CommandWire.maxRequestSize + 10)
        let dropped = await rawExchange(oversized, path: path)
        XCTAssertNil(dropped)
        let silent = await rawExchange(Data(), path: path, closeAfterSending: false)
        XCTAssertNil(silent, "dropped after the read timeout")
        let next = try await send(["refresh"], to: path)
        XCTAssertTrue(next.ok)
    }

    func testAStaleSocketOfAnEarlierRunIsReplaced() async throws {
        try startServer()
        let stale = server
        server = nil
        stale?.stop()
        // A socket file left behind by a crashed run
        let leftover = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try XCTUnwrap(UnixSocket.address(path))
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(leftover, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(leftover)

        try startServer()
        let reply = try await send(["refresh"], to: path)
        XCTAssertTrue(reply.ok)
    }

    func testAPathThatIsNotASocketIsNeitherReplacedNorContacted() async throws {
        FileManager.default.createFile(atPath: path, contents: Data("keep".utf8))
        XCTAssertThrowsError(try CommandServer(path: path) { _ in .success() }.start())
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep".utf8))
        do {
            _ = try await send(["refresh"], to: path)
            XCTFail("expected an error")
        } catch let error as CommandWire.ClientError {
            XCTAssertEqual(error, .foreignSocket(path: path))
        }
    }

    func testNoServerMeansNotRunning() async {
        do {
            _ = try await send(["refresh"], to: path)
            XCTFail("expected an error")
        } catch let error as CommandWire.ClientError {
            XCTAssertEqual(error, .notRunning(path: path))
        } catch {
            XCTFail("wrong error \(error)")
        }
    }

    func testRepliesCarryQueryDataAsJSON() throws {
        let reply = CommandWire.Reply.success(data: Data(#"[{"index":1}]"#.utf8))
        let line = try reply.encoded()
        XCTAssertEqual(String(decoding: line, as: UTF8.self), #"{"data":[{"index":1}],"ok":true}"# + "\n")
        XCTAssertEqual(try CommandWire.Reply.decode(line.dropLast()), reply)
        XCTAssertEqual(CommandWire.socketPath(environment: ["TILINGBUD_SOCKET": "/tmp/x.sock"]), "/tmp/x.sock")
        XCTAssertEqual(CommandWire.socketPath(environment: [:]), "/tmp/tilingbud_\(NSUserName()).socket")
    }
}

/// The built `tilingbud` tool (inside the test host app) against a test server
@MainActor
final class CommandLineToolTests: XCTestCase {

    private var path: String!
    private var server: CommandServer?

    override func setUp() async throws {
        path = (NSTemporaryDirectory() as NSString).appendingPathComponent("tb-\(UUID().uuidString.prefix(8)).sock")
    }

    override func tearDown() async throws {
        server?.stop()
        unlink(path)
    }

    private struct Run: Sendable {
        let status: Int32
        let output: String
        let errors: String
    }

    private nonisolated func runTool(_ args: [String], socket: String) async throws -> Run {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tilingbud")
        return try await Task.detached {
            let process = Process()
            process.executableURL = tool
            process.arguments = args
            // Coverage runs build the tool instrumented; its profile would go to a read-only directory
            process.environment = ["TILINGBUD_SOCKET": socket, "LLVM_PROFILE_FILE": "/dev/null"]
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            process.waitUntilExit()
            return Run(status: process.terminationStatus,
                       output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                       errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }.value
    }

    func testExitStatusesAndStreams() async throws {
        let server = CommandServer(path: path) { request in
            switch request.args.first {
            case "query": return .success(data: Data(#"[{"index":1}]"#.utf8))
            case "space": return .success()
            case "fail": return .failure(.failed, "space 12 does not exist")
            default: return .failure(.usage, "unknown domain")
            }
        }
        try server.start()
        self.server = server

        let query = try await runTool(["query", "--spaces"], socket: path)
        XCTAssertEqual(query.status, 0)
        XCTAssertEqual(query.output, #"[{"index":1}]"# + "\n")
        XCTAssertEqual(query.errors, "")

        let quiet = try await runTool(["space", "--focus", "2"], socket: path)
        XCTAssertEqual(quiet.status, 0)
        XCTAssertEqual(quiet.errors, "", "nothing on standard error for a successful command")

        let failed = try await runTool(["fail"], socket: path)
        XCTAssertEqual(failed.status, 1)
        XCTAssertTrue(failed.errors.contains("space 12 does not exist"))

        let usage = try await runTool(["dance"], socket: path)
        XCTAssertEqual(usage.status, 2)
        XCTAssertTrue(usage.errors.contains("unknown domain"))
    }

    func testNotRunningNamesWhereItLooked() async throws {
        let run = try await runTool(["query", "--spaces"], socket: path)
        XCTAssertEqual(run.status, 3)
        XCTAssertTrue(run.errors.contains("TilingBud is not running"))
        XCTAssertTrue(run.errors.contains(path))
    }
}

/// Installing the `tilingbud` command, with every folder in a temporary one
@MainActor
final class CommandLineInstallerTests: XCTestCase {

    private var folder: URL!
    private var tool: URL!
    private var system: URL!
    private var userBin: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        tool = folder.appendingPathComponent("TilingBud.app/Contents/Helpers/tilingbud")
        system = folder.appendingPathComponent("usr/local/bin")
        userBin = folder.appendingPathComponent("home/.local/bin")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tool.path, contents: Data(), attributes: [.posixPermissions: 0o755])
    }

    override func tearDown() async throws {
        // A read-only folder of a test has to be writable again to be removed
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: system.path)
        try? FileManager.default.removeItem(at: folder)
    }

    private func installer(path: [URL]) -> CommandLineInstaller {
        CommandLineInstaller(toolURL: tool, pathFolders: path, userFolders: [userBin], systemFolder: system)
    }

    /// `/usr/local/bin` owned by root, as on Apple silicon
    private func makeSystemFolderReadOnly() throws {
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: system.path)
    }

    func testTheSystemFolderIsUsedWhenItCanBeWritten() throws {
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let installer = installer(path: [system, userBin])
        XCTAssertEqual(installer.state, .notInstalled)
        XCTAssertEqual(try installer.install(), .linked(system.appendingPathComponent("tilingbud")))
        XCTAssertEqual(installer.state, .installed(system.appendingPathComponent("tilingbud")))
        XCTAssertEqual(try installer.install(), .linked(system.appendingPathComponent("tilingbud")), "installing again changes nothing")
    }

    func testAnOwnFolderOnThePathIsUsedWhenTheSystemFolderIsNotWritable() throws {
        try makeSystemFolderReadOnly()
        let installer = installer(path: [system, userBin])
        XCTAssertEqual(try installer.install(), .linked(userBin.appendingPathComponent("tilingbud")), "the folder is created")
    }

    func testWithoutAWritableFolderOnThePathTheAdministratorCommandIsGiven() throws {
        try makeSystemFolderReadOnly()
        let installer = installer(path: [system])
        guard case .needsAdministrator(let steps) = try installer.install() else { return XCTFail("expected steps for the administrator") }
        XCTAssertEqual(AdministratorStep.sudoCommand(steps),
                       "sudo '/bin/mkdir' '-p' '\(system.path)' && sudo '/bin/ln' '-sf' '\(tool.path)' '\(system.path)/tilingbud'")
        XCTAssertFalse(FileManager.default.fileExists(atPath: userBin.path), "an own folder not on the PATH is not used")
    }

    func testACommandAlreadyOnThePathIsLeftAlone() throws {
        let other = folder.appendingPathComponent("brew/bin")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("tilingbud"), withDestinationURL: tool)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let installer = installer(path: [other, system])
        XCTAssertEqual(try installer.install(), .linked(other.appendingPathComponent("tilingbud")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: system.appendingPathComponent("tilingbud").path))
    }

    func testABrokenLinkIsRepairedWhereItIs() throws {
        try FileManager.default.createDirectory(at: userBin, withIntermediateDirectories: true)
        let link = userBin.appendingPathComponent("tilingbud")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/Applications/Gone/TilingBud.app/Contents/Helpers/tilingbud")
        let installer = installer(path: [userBin])
        XCTAssertEqual(installer.state, .broken(link))
        XCTAssertEqual(try installer.install(), .linked(link))
        XCTAssertEqual(installer.state, .installed(link))
    }

    func testAnotherProgramWithTheNameStays() throws {
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let other = system.appendingPathComponent("tilingbud")
        FileManager.default.createFile(atPath: other.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        let installer = installer(path: [userBin, system])
        XCTAssertEqual(installer.state, .other(other))
        XCTAssertThrowsError(try installer.install()) { XCTAssertEqual($0 as? CommandLineInstaller.InstallerError, .occupied(other)) }
        XCTAssertEqual(FileManager.default.contents(atPath: other.path), Data("#!/bin/sh\n".utf8))
        XCTAssertThrowsError(try installer.uninstall(), "not a link to TilingBud's tool")
    }

    func testUninstallRemovesTheLinkAndHomebrewKeepsItsOwn() throws {
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let installer = installer(path: [system])
        try installer.install()
        XCTAssertNil(try installer.uninstall())
        XCTAssertEqual(installer.state, .notInstalled)

        XCTAssertTrue(CommandLineInstaller.isHomebrew(URL(fileURLWithPath: "/opt/homebrew/bin/tilingbud")))
        XCTAssertTrue(CommandLineInstaller.isHomebrew(URL(fileURLWithPath: "/usr/local/Caskroom/tilingbud/1.0/tilingbud")))
        XCTAssertFalse(CommandLineInstaller.isHomebrew(URL(fileURLWithPath: "/usr/local/bin/tilingbud")))
    }

    func testPathFolders() {
        XCTAssertEqual(CommandLineInstaller.folders(ofPath: "/usr/bin::/bin").map(\.path), ["/usr/bin", "/bin"])
    }
}

/// A tool of another TilingBud on the PATH: checked by its protocol and pointed at this app on Update
@MainActor
final class CommandLineToolUpdateTests: XCTestCase {

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func tool(in app: String) throws -> URL {
        let tool = folder.appendingPathComponent("\(app).app/Contents/Helpers/tilingbud")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tool.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        return tool
    }

    func testAnOlderToolIsFlaggedAndUpdateLinksThisApp() async throws {
        let own = try tool(in: "TilingBud")
        let old = try tool(in: "Old/TilingBud")
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("tilingbud")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        let installer = CommandLineInstaller(toolURL: own, pathFolders: [bin], userFolders: [], systemFolder: bin)

        let fits = await installer.installedToolIsCurrent(protocolOf: { _ in CommandWire.oldestSupportedProtocol })
        XCTAssertTrue(fits)
        let tooOld = await installer.installedToolIsCurrent(protocolOf: { _ in CommandWire.oldestSupportedProtocol - 1 })
        XCTAssertFalse(tooOld)

        XCTAssertEqual(try installer.install(), .linked(link))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), own.path)
        let ownIsCurrent = await installer.installedToolIsCurrent(protocolOf: { _ in 0 })
        XCTAssertTrue(ownIsCurrent, "the app's own tool fits without asking it")
    }

    func testTheMenuOffersInstallingOnlyWhileItHelps() async throws {
        let own = try tool(in: "TilingBud")
        let old = try tool(in: "Old/TilingBud")
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let installer = CommandLineInstaller(toolURL: own, pathFolders: [bin], userFolders: [], systemFolder: bin)
        let missing = await installer.needsInstall(protocolOf: { _ in nil })
        XCTAssertTrue(missing, "nothing on the PATH")

        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("tilingbud"), withDestinationURL: old)
        let tooOld = await installer.needsInstall(protocolOf: { _ in CommandWire.oldestSupportedProtocol - 1 })
        XCTAssertTrue(tooOld)
        let fits = await installer.needsInstall(protocolOf: { _ in CommandWire.oldestSupportedProtocol })
        XCTAssertFalse(fits)
    }

    /// Shell commands come only from the configuration file: whatever a client sends is parsed as a command
    func testAShellCommandThroughTheSocketIsNotACommandAndNothingRuns() async throws {
        let manager = CommandManager()
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let executor = CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: folder))
        for args in [["{ run = \"touch /tmp/x\" }"], ["run", "touch", "/tmp/x"], ["{", "run", "=", "\"touch /tmp/x\"", "}"]] {
            let reply = await executor.reply(to: CommandWire.Request(args: args))
            XCTAssertEqual(reply.code, .usage, "\(args)")
            XCTAssertTrue(reply.error?.contains("unknown domain") == true, reply.error ?? "")
        }
        XCTAssertEqual(manager.calls, [])
    }

    func testRequestsOfAnotherProtocolAreAnsweredWithWhatToUpdate() async throws {
        let manager = CommandManager()
        let store = SpaceStore(manager: manager, windowExists: { _ in false })
        let executor = CommandExecutor(manager: manager, store: store, config: ConfigStore(directory: folder))
        let old = await executor.reply(to: CommandWire.Request(args: ["refresh"], protocol: CommandWire.oldestSupportedProtocol - 1))
        XCTAssertEqual(old.code, .outdated)
        XCTAssertTrue(old.error?.contains("Install Command Line Tool") == true)
        let newer = await executor.reply(to: CommandWire.Request(args: ["refresh"], protocol: CommandWire.protocolVersion + 1))
        XCTAssertTrue(newer.error?.contains("update TilingBud") == true)
        let first = try JSONDecoder().decode(CommandWire.Request.self, from: Data(#"{"args":["refresh"]}"#.utf8))
        XCTAssertEqual(first.protocolVersion, 1, "the first tools sent no protocol")
    }
}
