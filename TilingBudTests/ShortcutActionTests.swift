// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutActionTests.swift
//  TilingBudTests
//
//  Shortcut values beyond a command (shell commands, lists, table options), modes, per-app bindings and passthrough:
//  reading them from the configuration, the shell runner with a fake launcher, and the controller with real hot key
//  registrations on unusual combinations.
//

import XCTest
@testable import TilingBud

@MainActor
final class ShortcutValueTests: XCTestCase {

    private func parse(_ text: String) -> (config: AppConfig, issues: [ConfigIssue]) {
        AppConfig.from(TOMLLite.parse(text))
    }

    func testTheFormsOfAShortcutValueAreRead() throws {
        let result = parse("""
        [shortcuts]
        exclude_apps = ["Factorio", "com.vmware.fusion"]
        "alt+return" = "app --open iTerm"
        "ctrl+alt+s" = "~/bin/screenshot.sh"
        "ctrl+alt+m" = ["space --focus Mail", "app --open Mail", "say hi"]
        "alt+h" = { command = "window --focus west", except_apps = ["iTerm"] }
        "cmd+s" = { command = "~/bin/note-save.sh", pass = true }
        "alt+r" = { command = "shortcuts --mode resize", every_mode = true, apps = ["Safari"] }

        [shortcuts.mode.resize]
        capture = true
        "h" = "window --resize west 50"
        "return" = "shortcuts --mode default"
        """)
        XCTAssertEqual(result.issues.map(\.description), ["line 5: no space is named \"Mail\""], "a name in a list is checked as well")
        let config = result.config
        XCTAssertEqual(config.shortcutExcludedApps, ["Factorio", "com.vmware.fusion"])
        XCTAssertEqual(config.shortcuts.map(\.key), ["alt+return", "ctrl+alt+s", "ctrl+alt+m", "alt+h", "cmd+s", "alt+r"])
        XCTAssertEqual(config.shortcuts[0].action, .command(.openApp(AppOpening(app: "iTerm"))))
        XCTAssertEqual(config.shortcuts[1].action, .shell("~/bin/screenshot.sh"))
        XCTAssertEqual(config.shortcuts[2].action, .sequence([.command(.focusSpace(.name("Mail"))),
                                                              .command(.openApp(AppOpening(app: "Mail"))), .shell("say hi")]))
        XCTAssertEqual(config.shortcuts[3].exceptApps, ["iTerm"])
        XCTAssertTrue(config.shortcuts[4].passesKey)
        XCTAssertEqual(config.shortcuts[4].action, .shell("~/bin/note-save.sh"))
        XCTAssertTrue(config.shortcuts[5].everyMode)
        XCTAssertEqual(config.shortcuts[5].apps, ["Safari"])
        let mode = try XCTUnwrap(config.shortcutModes.first)
        XCTAssertEqual(mode.name, "resize")
        XCTAssertTrue(mode.capture)
        XCTAssertEqual(mode.bindings.map(\.command), [.resizeWindow(.west, points: 50), .setShortcutMode(nil)])
    }

    func testABadValueIsReportedWithItsLineAndTheOthersStay() {
        let result = parse("""
        [shortcuts]
        "ctrl+alt+1" = { pass = true }
        "ctrl+alt+2" = { command = "a", passs = true }
        "ctrl+alt+3" = { command = "" }
        "ctrl+alt+4" = [3]
        "ctrl+alt+5" = { command = "window --spce 3" }
        "ctrl+alt+6" = "refresh"
        exclude_apps = "Factorio"

        [shortcuts.mode.move]
        capture = "yes"
        "h" = { command = "refresh", every_mode = true }
        """)
        XCTAssertEqual(result.config.shortcuts.map(\.key), ["ctrl+alt+6"])
        XCTAssertEqual(result.issues.compactMap(\.line), [2, 3, 4, 5, 6, 8, 11, 12])
        XCTAssertTrue(result.issues[0].message.contains("a table value needs command"), result.issues[0].message)
        XCTAssertTrue(result.issues[4].message.contains("--spce"), "a mistyped TilingBud command is reported, not run as shell: \(result.issues[4].message)")
        XCTAssertTrue(result.issues[1].message.contains("unknown key passs"), result.issues[1].message)
        XCTAssertEqual(result.config.shortcutModes.first?.bindings, [], "every_mode belongs to [shortcuts]")
    }

    func testAnAppThatIsNotInstalledIsReportedWithItsLine() {
        let config = parse("""
        [shortcuts]
        "alt+return" = "app --open iTerm"
        "alt+n" = ["refresh", "app --open Nonexistent"]
        """).config
        XCTAssertEqual(config.unknownAppIssues { $0 == "iTerm" }.map(\.description),
                       ["line 3: alt+n: no app named \"Nonexistent\" was found"])
    }

    func testAModeTableIsNotAnUnknownSection() {
        let result = parse("[shortcuts.mode.resize]\n\"h\" = \"refresh\"\n[shortcuts.other]\n")
        XCTAssertEqual(result.issues.map(\.description), ["line 3: unknown section [shortcuts.other]"])
    }

    func testANameInAListIsCheckedLikeASingleCommand() {
        let result = parse("""
        [shortcuts]
        "ctrl+alt+1" = ["space --focus Travel", "refresh"]
        """)
        XCTAssertEqual(result.config.spaceNameIssues().map(\.description), ["line 2: no space is named \"Travel\""])
    }

    func testAWrittenBindingReadsBackTheSame() throws {
        let written = parse("""
        [shortcuts]
        "alt+return" = "app --open com.googlecode.iterm2"
        "ctrl+alt+s" = { command = "~/bin/shot.sh", pass = true, apps = ["Safari"] }
        "ctrl+alt+m" = { command = ["refresh", "say hi"], except_apps = ["iTerm2"], every_mode = true }
        """).config.shortcuts
        var text = "[shortcuts]\n"
        for binding in written {
            text = ConfigWriter.setting(binding.key, to: ShortcutTable.value(of: binding), inTable: "shortcuts", of: text)
        }
        let read = parse(text)
        XCTAssertEqual(read.issues, [])
        XCTAssertEqual(read.config.shortcuts.map { [$0.action.text, "\($0.passesKey)", "\($0.everyMode)"] + $0.apps + $0.exceptApps },
                       written.map { [$0.action.text, "\($0.passesKey)", "\($0.everyMode)"] + $0.apps + $0.exceptApps })
        XCTAssertEqual(ConfigWriter.serialize(ShortcutTable.value(of: written[0])), "\"app --open com.googlecode.iterm2\"",
                       "without options a binding stays a plain string")
    }

    func testAValueIsATilingBudCommandOrAShellLine() throws {
        XCTAssertEqual(try ShortcutTable.action("space --focus 2"), .command(.focusSpace(.index(2))))
        XCTAssertEqual(try ShortcutTable.action("tilingbud space --focus 2"), .command(.focusSpace(.index(2))), "a line from skhd")
        XCTAssertEqual(try ShortcutTable.action("switch_space:2"), .shell("switch_space:2"), "the action names of earlier versions are gone")
        XCTAssertEqual(try ShortcutTable.action("open -n ~"), .shell("open -n ~"))
        XCTAssertThrowsError(try ShortcutTable.action("window --spce 3"), "a mistyped command never reaches the shell")
        XCTAssertThrowsError(try ShortcutTable.action("tilingbud nonsense"))
    }

    func testTheEditorReadsAShellCommandAndAList() throws {
        XCTAssertEqual(try ShortcutActionEditor.action(from: "  ~/bin/shot.sh\n", kind: .shell), .shell("~/bin/shot.sh"))
        XCTAssertEqual(try ShortcutActionEditor.action(from: "refresh\n\nsay hi", kind: .list),
                       .sequence([.command(.refresh), .shell("say hi")]))
        XCTAssertThrowsError(try ShortcutActionEditor.action(from: "window --nope", kind: .list))
    }
}

final class ShellRunnerTests: XCTestCase {

    private final class Launches: @unchecked Sendable {
        var calls: [(URL, [String])] = []
        var statuses: [Int32] = []
    }

    private func runner(_ launches: Launches, fails: Bool = false) -> ShellRunner {
        var runner = ShellRunner()
        runner.loginShell = { "/bin/fish" }
        runner.launch = { executable, arguments, _, onExit in
            if fails { throw CocoaError(.fileNoSuchFile) }
            launches.calls.append((executable, arguments))
            onExit(launches.statuses.isEmpty ? 0 : launches.statuses.removeFirst())
        }
        return runner
    }

    func testTheCommandRunsThroughTheLoginShellWithItsProfile() throws {
        let launches = Launches()
        try runner(launches).start("~/bin/screenshot.sh --area")
        XCTAssertEqual(launches.calls.first?.0.path, "/bin/fish")
        XCTAssertEqual(launches.calls.first?.1, ["-l", "-c", "~/bin/screenshot.sh --area"])
    }

    func testRunReturnsTheExitStatusAndAFailedStartThrows() async throws {
        let launches = Launches()
        launches.statuses = [3]
        let status = try await runner(launches).run("false")
        XCTAssertEqual(status, 3)
        do {
            _ = try await runner(launches, fails: true).run("x")
            XCTFail("a shell that cannot start throws")
        } catch {}
    }

    func testTheShellComesFromThePasswordDatabase() {
        XCTAssertTrue(ShellRunner.userShell().hasPrefix("/"))
    }
}

@MainActor
final class ShortcutModeAndAppTests: XCTestCase {

    /// Same per-process modifier choice as `HotKeyCenterTests`, other keys
    private func combo(_ key: String) -> KeyCombo {
        let sets = ["ctrl+alt+shift+cmd", "ctrl+alt+cmd", "ctrl+shift+cmd", "alt+shift+cmd", "ctrl+alt+shift", "ctrl+cmd"]
        let modifiers = sets[Int(ProcessInfo.processInfo.processIdentifier) % sets.count]
        return KeyCombo.parse("\(modifiers)+\(key)")!
    }

    private func binding(_ key: String, _ action: ShortcutAction = .command(.refresh)) -> ShortcutBinding {
        ShortcutBinding(combo: combo(key), action: action, line: 1, key: key)
    }

    private final class Front {
        var app: AppIdentity?
        var onChange: (@MainActor @Sendable () -> Void)?
    }

    private final class Launches: @unchecked Sendable {
        var lines: [String] = []
        var statuses: [Int32] = []
    }

    /// The key tap: the handler the controller gave it, and whether it could be created
    private final class Tap {
        var allowed = true
        var started = 0
        var handler: (@MainActor (TappedKey) -> Bool)?
    }

    private func controller(_ center: HotKeyCenter, front: Front = Front(), launches: Launches = Launches(), tap: Tap = Tap(),
                            captureTimeout: Duration = .seconds(120),
                            posted: @escaping (KeyCombo) -> Void = { _ in }) -> ShortcutController {
        var shell = ShellRunner()
        shell.loginShell = { "/bin/zsh" }
        shell.launch = { _, arguments, _, onExit in
            launches.lines.append(arguments.last ?? "")
            onExit(launches.statuses.isEmpty ? 0 : launches.statuses.removeFirst())
        }
        return ShortcutController(center: center, heldModifiers: { HeldModifiers() }, sidesObservable: { true },
                                  startSideMonitor: { _ in NSObject() }, frontmostApp: { front.app },
                                  startAppMonitor: { front.onChange = $0; return NSObject() }, shell: shell, postKey: posted,
                                  startKeyTap: { handler in
                                      guard tap.allowed else { return nil }
                                      tap.started += 1
                                      tap.handler = handler
                                      return NSObject()
                                  }, captureTimeout: captureTimeout)
    }

    func testABindingAppliesOnlyInItsAppsAndNotInExcludedOnes() {
        let center = HotKeyCenter()
        let front = Front()
        let controller = controller(center, front: front)
        defer { center.unregisterAll() }
        var onlySafari = binding("f1")
        onlySafari.apps = ["com.apple.Safari"]
        var notInTerm = binding("f2")
        notInTerm.exceptApps = ["iTerm2"]
        controller.apply([onlySafari, notInTerm], excludedApps: ["Factorio"])

        front.app = AppIdentity(name: "Safari", bundleID: "com.apple.Safari")
        front.onChange?()
        XCTAssertTrue(center.isActive(combo("f1")))
        XCTAssertTrue(center.isActive(combo("f2")))
        front.app = AppIdentity(name: "iTerm2", bundleID: "com.googlecode.iterm2")
        front.onChange?()
        XCTAssertFalse(center.isActive(combo("f1")), "only in Safari: the keys reach iTerm")
        XCTAssertFalse(center.isActive(combo("f2")), "not in iTerm")
        front.app = AppIdentity(name: "Factorio", bundleID: nil)
        front.onChange?()
        XCTAssertEqual(controller.currentBindings, [], "no shortcut runs in an excluded app")
        XCTAssertFalse(center.isActive(combo("f2")))
    }

    func testAModeSwapsTheShortcutsAndEscapeLeavesIt() throws {
        let center = HotKeyCenter()
        let controller = controller(center)
        defer { center.unregisterAll() }
        var everywhere = binding("f3")
        everywhere.everyMode = true
        let mode = ShortcutMode(name: "resize", line: 9, bindings: [binding("f5")])
        controller.apply([binding("f4"), everywhere], modes: [mode])
        let escape = try XCTUnwrap(KeyCombo.parse("escape"))
        XCTAssertFalse(center.isActive(combo("f5")))
        XCTAssertFalse(center.isActive(escape), "Escape belongs to the apps while no mode is on")

        try controller.setMode("resize")
        XCTAssertTrue(center.isActive(combo("f5")))
        XCTAssertTrue(center.isActive(combo("f3")), "every_mode bindings stay")
        XCTAssertFalse(center.isActive(combo("f4")))
        XCTAssertTrue(center.isActive(escape))
        XCTAssertEqual(controller.currentBindings.last?.command, .setShortcutMode(nil))

        XCTAssertThrowsError(try controller.setMode("move")) { error in
            XCTAssertEqual(error.localizedDescription, "no mode is named \"move\"; modes: resize")
        }
        controller.apply([binding("f4")])
        XCTAssertNil(controller.activeMode, "a mode that was removed from the file is left")
        XCTAssertTrue(center.isActive(combo("f4")))
    }

    func testAModeThatBindsEscapeKeepsIt() throws {
        let center = HotKeyCenter()
        let controller = controller(center)
        defer { center.unregisterAll() }
        let escape = try XCTUnwrap(KeyCombo.parse("escape"))
        controller.apply([], modes: [ShortcutMode(name: "vim", line: 1, bindings: [
            ShortcutBinding(combo: escape, action: .refresh, line: 2)])])
        try controller.setMode("vim")
        XCTAssertEqual(controller.currentBindings.map(\.command), [.refresh])
    }

    func testAMediaKeyRunsItsBindingThroughTheTapAndIsSwallowed() throws {
        let center = HotKeyCenter()
        let tap = Tap()
        let controller = controller(center, tap: tap)
        defer { center.unregisterAll() }
        var ran: [ShortcutBinding] = []
        controller.onRun = { ran.append($0) }
        let next = try XCTUnwrap(KeyCombo.parse("shift+next"))
        controller.apply([ShortcutBinding(combo: next, action: .focusSpace(.next), line: 1), binding("f7")])
        XCTAssertEqual(center.registeredCount, 1, "a media key is no hot key")
        XCTAssertEqual(tap.started, 1)

        let handler = try XCTUnwrap(tap.handler)
        XCTAssertTrue(handler(.media(next, isDown: true)))
        XCTAssertTrue(handler(.media(next, isDown: false)), "the release is swallowed too, no track is skipped")
        XCTAssertEqual(ran.map(\.command), [.focusSpace(.next)])
        XCTAssertFalse(handler(.media(try XCTUnwrap(KeyCombo.parse("next")), isDown: true)), "next without shift reaches the player")
        XCTAssertFalse(handler(.key(combo("f8"), isDown: true)), "no mode captures: keys pass")

        controller.apply([binding("f7")])
        XCTAssertNil(controller.currentBindings.first { $0.combo.isMediaKey })
    }

    func testWithoutInputMonitoringMediaKeysAreInactiveAndACaptureModeWorksWithoutCapturing() throws {
        let center = HotKeyCenter()
        let tap = Tap()
        tap.allowed = false
        let controller = controller(center, tap: tap)
        defer { center.unregisterAll() }
        let play = try XCTUnwrap(KeyCombo.parse("play"))
        controller.apply([ShortcutBinding(combo: play, action: .refresh, line: 1)],
                         modes: [ShortcutMode(name: "resize", line: 3, capture: true, bindings: [binding("f9")])])
        XCTAssertTrue(controller.keyTapMissing)
        XCTAssertEqual(controller.failedCombos, [play])
        XCTAssertTrue(controller.registrationProblems.contains { $0.contains("media keys as shortcuts need Input Monitoring") })
        XCTAssertTrue(controller.registrationProblems.contains { $0.contains("mode resize does not capture") })
        try controller.setMode("resize")
        XCTAssertTrue(center.isActive(combo("f9")), "the mode's shortcuts work")
    }

    func testACapturingModeSwallowsUnboundKeysAndEndsWhenForgotten() async throws {
        let center = HotKeyCenter()
        let tap = Tap()
        let controller = controller(center, tap: tap, captureTimeout: .milliseconds(200))
        defer { center.unregisterAll() }
        controller.apply([binding("f10")], modes: [ShortcutMode(name: "resize", line: 3, capture: true, bindings: [binding("f11")])])
        let handler = try XCTUnwrap(tap.handler)
        XCTAssertFalse(handler(.key(combo("f12"), isDown: true)), "no mode on: keys pass")

        try controller.setMode("resize")
        XCTAssertTrue(handler(.key(combo("f12"), isDown: true)), "an unbound key is swallowed")
        XCTAssertFalse(handler(.key(combo("f11"), isDown: true)), "a bound key passes on to its hot key")
        XCTAssertFalse(handler(.key(try XCTUnwrap(KeyCombo.parse("escape")), isDown: true)), "Escape leaves")
        try await Task.sleep(for: .milliseconds(120))
        _ = handler(.key(combo("f12"), isDown: true))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(controller.activeMode, "resize", "a press starts the time again")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(controller.activeMode, "two minutes (here 200 ms) without a press end the mode")
        XCTAssertFalse(handler(.key(combo("f12"), isDown: true)))
    }

    func testAListRunsInOrderAndStopsAtAFailingStep() async throws {
        let center = HotKeyCenter()
        let launches = Launches()
        launches.statuses = [0, 1]
        let controller = controller(center, launches: launches)
        do {
            try await controller.perform(.sequence([.shell("first"), .shell("second"), .shell("third")]), waitsForShell: false)
            XCTFail("the failing step is reported")
        } catch {
            XCTAssertEqual(error.localizedDescription, "the shell command ended with status 1")
        }
        XCTAssertEqual(launches.lines, ["first", "second"])
    }

    func testAPassedPressIsPostedWhileTheKeysBelongToTheAppAndTakenBackAfterwards() async throws {
        let center = HotKeyCenter()
        let launches = Launches()
        var steps: [String] = []
        var controller: ShortcutController!
        controller = self.controller(center, launches: launches) { combo in
            steps.append("post \(combo.description), registered: \(center.isActive(combo))")
        }
        defer { center.unregisterAll() }
        var passing = binding("f6", .shell("~/bin/note-save.sh"))
        passing.passesKey = true
        controller.apply([passing])

        center.trigger(combo("f6"))
        XCTAssertEqual(steps, ["post \(combo("f6").description), registered: false"])
        await controller.lastRun?.value
        XCTAssertEqual(launches.lines, ["~/bin/note-save.sh"], "the action ran")
        XCTAssertFalse(center.isActive(combo("f6")), "the posted press is still on its way")
        try await Task.sleep(for: ShortcutController.postedKeyDelay + .milliseconds(100))
        XCTAssertTrue(center.isActive(combo("f6")), "the keys are TilingBud's again")
    }
}

final class MediaKeyComboTests: XCTestCase {

    func testMediaKeysParseAndKeepTheirNames() throws {
        for name in ["play", "next", "previous", "volume_up", "volume_down", "mute", "brightness_up", "brightness_down"] {
            let combo = try XCTUnwrap(KeyCombo.parse(name), name)
            XCTAssertTrue(combo.isMediaKey)
            XCTAssertEqual(combo.description, name)
        }
        let shifted = try XCTUnwrap(KeyCombo.parse("shift+next"))
        XCTAssertEqual(shifted.displayString, "⇧⏭")
        XCTAssertFalse(try XCTUnwrap(KeyCombo.parse("f5")).isMediaKey)
        XCTAssertEqual(KeyCombo(mediaKeyType: 19, eventFlagBits: CGEventFlags.maskShift.rawValue), shifted, "fast forward counts as next")
        XCTAssertEqual(KeyCombo(mediaKeyType: 16, eventFlagBits: 0), KeyCombo.parse("play"))
    }
}

@MainActor
final class AppLauncherTests: XCTestCase {

    private func launcher(running: [AppLauncher.RunningApp] = [], installed: [String] = [],
                          bundles: [String: String] = [:]) -> AppLauncher {
        var launcher = AppLauncher()
        launcher.runningApps = { running }
        launcher.installedApps = { installed.map { URL(fileURLWithPath: $0) } }
        launcher.urlForBundleID = { id in bundles[id].map { URL(fileURLWithPath: $0) } }
        return launcher
    }

    func testABundleIdentifierWinsThenRunningAppsThenTheAppFolders() {
        let code = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        let running = [AppLauncher.RunningApp(name: "Code", bundleID: "com.microsoft.VSCode", url: code, pid: 42)]
        let apps = launcher(running: running, installed: ["/Applications/iTerm.app", "/Applications/Visual Studio Code.app"],
                            bundles: ["com.microsoft.VSCode": code.path])
        XCTAssertEqual(apps.find("com.microsoft.VSCode"), .init(url: code, pid: 42))
        XCTAssertEqual(apps.find("visual studio code"), .init(url: code, pid: 42), "the bundle's name counts for a running app")
        XCTAssertEqual(apps.find("code"), .init(url: code, pid: 42))
        XCTAssertEqual(apps.find("iTerm.app"), .init(url: URL(fileURLWithPath: "/Applications/iTerm.app"), pid: nil))
        XCTAssertNil(apps.find("Nonexistent"))
    }

    /// A layout did not open Ledger Pro: its file is LedgerPro.app
    func testAnAppThatDoesNotRunIsFoundByTheNameItsBundleGivesIt() {
        var apps = launcher(installed: ["/Applications/LedgerPro.app", "/Applications/iTerm.app"])
        apps.bundleName = { $0.lastPathComponent == "LedgerPro.app" ? "Ledger Pro" : nil }
        XCTAssertEqual(apps.find("Ledger Pro"), .init(url: URL(fileURLWithPath: "/Applications/LedgerPro.app"), pid: nil))
    }
}

@MainActor
final class ShortcutRecordingTests: XCTestCase {

    private func makeStore(_ text: String) throws -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBudTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let store = ConfigStore(directory: directory)
        store.isAppInstalled = { _ in true }
        store.start()
        addTeardownBlock { store.stop() }
        return store
    }

    func testNewKeysKeepTheOptionsOfTheEarlierBinding() throws {
        let store = try makeStore("""
        [shortcuts]
        "ctrl+alt+s" = { command = "~/bin/shot.sh", pass = true, apps = ["Safari"] }
        """)
        let center = HotKeyCenter()
        defer { center.unregisterAll() }
        let recorder = ShortcutRecording(configuration: store, controller: ShortcutController(center: center))

        recorder.place(try XCTUnwrap(KeyCombo.parse("ctrl+alt+x")), for: ShortcutTarget(action: .shell("~/bin/shot.sh")), sameAs: [])

        let binding = try XCTUnwrap(store.config.shortcuts.first)
        XCTAssertEqual(store.config.shortcuts.count, 1, "the earlier keys are gone")
        XCTAssertEqual(binding.key, "ctrl+alt+x")
        XCTAssertTrue(binding.passesKey)
        XCTAssertEqual(binding.apps, ["Safari"])
    }

    func testKeysRecordedForAModeGoIntoItsTable() throws {
        let store = try makeStore("[shortcuts.mode.resize]\ncapture = false\n")
        let center = HotKeyCenter()
        defer { center.unregisterAll() }
        let recorder = ShortcutRecording(configuration: store, controller: ShortcutController(center: center))

        recorder.place(try XCTUnwrap(KeyCombo.parse("h")), for: ShortcutTarget(action: .command(.refresh), table: "shortcuts.mode.resize"), sameAs: [])

        XCTAssertEqual(store.config.shortcutModes.first?.bindings.map(\.command), [.refresh])
        XCTAssertEqual(store.config.shortcuts, [])
    }
}
