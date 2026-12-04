// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutInterceptorTests.swift
//  TilingBudTests
//
//  Programs that intercept key presses before the hot keys: the event tap filter, skhd's configuration
//  and how its bindings meet TilingBud's shortcuts.
//

import XCTest
import CoreGraphics
@testable import TilingBud

final class KeyboardInterceptorTests: XCTestCase {

    private let keyDown = CGEventMask(1) << CGEventType.keyDown.rawValue
    private let flagsChanged = CGEventMask(1) << CGEventType.flagsChanged.rawValue

    private func tap(_ pid: pid_t, target: pid_t = 0, listenOnly: Bool = false, enabled: Bool = true, mask: CGEventMask? = nil) -> KeyboardInterceptors.Tap {
        KeyboardInterceptors.Tap(pid: pid, targetPID: target, isListenOnly: listenOnly, isEnabled: enabled, eventsOfInterest: mask ?? keyDown)
    }

    func testOnlyEnabledActiveKeyboardTapsOfOtherProcessesIntercept() {
        let taps = [
            tap(10),                                  // skhd: intercepts
            tap(11, listenOnly: true),                // listens only
            tap(12, enabled: false),                  // switched off
            tap(13, mask: flagsChanged),              // no key presses
            tap(14, target: 99),                      // only one process's events
            tap(99),                                  // TilingBud itself
            tap(10, mask: keyDown | flagsChanged),    // a second tap of skhd
        ]
        XCTAssertEqual(KeyboardInterceptors.interceptingPIDs(in: taps, ownPID: 99), [10])
    }

    func testMacOSComponentsAreNotTheUsersTools() {
        XCTAssertTrue(KeyboardInterceptors.isPartOfMacOS("/System/Library/CoreServices/Siri.app/Contents/MacOS/Siri"))
        XCTAssertTrue(KeyboardInterceptors.isPartOfMacOS("/usr/sbin/universalaccessd"))
        XCTAssertFalse(KeyboardInterceptors.isPartOfMacOS("/usr/local/bin/skhd"))
        XCTAssertFalse(KeyboardInterceptors.isPartOfMacOS("/opt/homebrew/bin/skhd"))
        XCTAssertFalse(KeyboardInterceptors.isPartOfMacOS("/Applications/Hammerspoon.app/Contents/MacOS/Hammerspoon"))
    }

    func testProcessArgumentsAreReadFromTheKernelLayout() throws {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: Int32(3)) { bytes.append(contentsOf: $0) }
        for text in ["/opt/homebrew/bin/skhd", "", "", "skhd", "-c", "/tmp/my skhdrc", "HOME=/Users/x"] {
            bytes.append(contentsOf: Array(text.utf8) + [0])
        }
        let parsed = try XCTUnwrap(KeyboardInterceptors.parseProcessArguments(bytes))
        XCTAssertEqual(parsed.executable, "/opt/homebrew/bin/skhd")
        XCTAssertEqual(parsed.arguments, ["-c", "/tmp/my skhdrc"])
        XCTAssertNil(KeyboardInterceptors.parseProcessArguments([1, 0]))
    }

    func testTheOwnProcessArgumentsCanBeRead() throws {
        let own = try XCTUnwrap(KeyboardInterceptors.processArguments(of: getpid()))
        XCTAssertTrue(own.executable.hasSuffix("/" + ProcessInfo.processInfo.processName), own.executable)
    }
}

final class SkhdConfigTests: XCTestCase {

    private func combo(_ text: String) -> KeyCombo { KeyCombo.parse(text)! }

    /// Lines of an skhdrc that kept every TilingBud shortcut from firing
    private let skhdrc = """
    # open apps
    rctrl - return : open -a /Applications/iTerm.app
    rctrl + shift - v : open -na /usr/local/bin/code
    ctrl + alt + cmd - r : yabai --restart-service

    lctrl - 1 : yabai -m space --focus 1
    lctrl - 2 : yabai -m space --focus 2 || skhd -k "ctrl + alt + cmd - 2"
    lctrl + lcmd - h : yabai -m window --swap west
    lctrl - f1 : yabai -m space --focus 7 || \\
                 skhd -k "ctrl + alt + cmd - 7"
    lalt - x : yabai -m window --focus recent
    """

    func testBindingsOfARealConfigurationWithTheirLines() {
        let bindings = SkhdConfig.parse(skhdrc)
        XCTAssertEqual(bindings.map(\.line), [2, 3, 4, 6, 7, 8, 9, 11])
        XCTAssertEqual(bindings.map(\.combo), [
            combo("rctrl+return"), combo("rctrl+shift+v"), combo("ctrl+alt+cmd+r"), combo("lctrl+1"), combo("lctrl+2"),
            combo("lctrl+lcmd+h"), combo("lctrl+f1"), combo("lalt+x"),
        ])
        XCTAssertTrue(bindings.allSatisfy { $0.isDefaultMode && !$0.passesThrough })
    }

    func testModesPassThroughAndDirectives() {
        let bindings = SkhdConfig.parse("""
        :: resize @ : echo resize
        resize < h : yabai -m window --resize left:-20:0
        default, resize < cmd - 1 : echo one
        cmd - a -> : echo passes on
        .load "other"
        .blacklist [
            "Terminal"
        ]
        cmd - b : echo b
        """)
        XCTAssertEqual(bindings.map(\.line), [2, 3, 4, 9])
        XCTAssertEqual(bindings.map(\.isDefaultMode), [false, true, true, true])
        XCTAssertEqual(bindings.map(\.passesThrough), [false, false, true, false])
    }

    func testProcessListsSpanLinesAndCountAsTaking() {
        let bindings = SkhdConfig.parse("""
        cmd - n [
            "kitty" : echo kitty
            *       : echo other
        ]
        cmd - m : echo m
        """)
        XCTAssertEqual(bindings.map(\.line), [1, 5])
        XCTAssertEqual(bindings.first?.combo, combo("cmd+n"))
    }

    func testModifierAliasesKeysAndUnreadableLines() {
        let bindings = SkhdConfig.parse("""
        hyper - a : echo hyper
        meh - 0x12 : echo meh
        cmd - delete : echo forward delete
        cmd - backspace : echo backspace
        fn - a : echo fn
        cmd - nosuchkey : echo nothing
        super - a : echo nothing
        f13 : echo f13
        """)
        XCTAssertEqual(bindings.map(\.combo), [
            combo("ctrl+alt+shift+cmd+a"), combo("ctrl+alt+shift+1"), KeyCombo(keyCode: 0x75, modifiers: .command),
            combo("cmd+delete"), combo("f13"),
        ])
    }

    func testOverlappingSides() {
        XCTAssertTrue(combo("lctrl+h").overlaps(combo("lctrl+h")))
        XCTAssertTrue(combo("ctrl+h").overlaps(combo("lctrl+h")))
        XCTAssertTrue(combo("lctrl+h").overlaps(combo("ctrl+h")))
        XCTAssertFalse(combo("rctrl+h").overlaps(combo("lctrl+h")))
        XCTAssertFalse(combo("lctrl+lcmd+h").overlaps(combo("lctrl+rcmd+h")))
        XCTAssertFalse(combo("ctrl+h").overlaps(combo("ctrl+shift+h")))
        XCTAssertFalse(combo("ctrl+h").overlaps(combo("ctrl+j")))
    }

    func testConfigPathFollowsSkhdsOrder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: home + "/.config/skhd", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }

        XCTAssertNil(SkhdConfig.configPath(arguments: [], environment: [:], home: home))
        FileManager.default.createFile(atPath: home + "/.skhdrc", contents: Data())
        XCTAssertEqual(SkhdConfig.configPath(arguments: [], environment: [:], home: home), home + "/.skhdrc")
        FileManager.default.createFile(atPath: home + "/.config/skhd/skhdrc", contents: Data())
        XCTAssertEqual(SkhdConfig.configPath(arguments: [], environment: [:], home: home), home + "/.config/skhd/skhdrc")
        XCTAssertEqual(SkhdConfig.configPath(arguments: [], environment: ["XDG_CONFIG_HOME": home + "/xdg"], home: home), home + "/.skhdrc")
        XCTAssertEqual(SkhdConfig.configPath(arguments: ["-c", "/etc/skhdrc"], environment: [:], home: home), "/etc/skhdrc")
        XCTAssertEqual(SkhdConfig.configPath(arguments: ["--config", "/etc/other"], environment: [:], home: home), "/etc/other")
    }
}

@MainActor
final class ShortcutInterceptionStatusTests: XCTestCase {

    private func combo(_ text: String) -> KeyCombo { KeyCombo.parse(text)! }
    private let skhd = KeyboardInterceptor(pid: 10, name: "skhd", path: "/opt/homebrew/bin/skhd")
    private let hammerspoon = KeyboardInterceptor(pid: 11, name: "Hammerspoon", path: nil)

    private func interception(_ interceptors: [KeyboardInterceptor], _ config: String?) -> ShortcutInterception {
        ShortcutInterception(interceptors: interceptors, skhdFile: "/Users/x/.config/skhd/skhdrc", skhdBindings: config.map(SkhdConfig.parse))
    }

    func testAShortcutSkhdTakesNamesTheFileAndLine() {
        let state = interception([hammerspoon, skhd], "# spaces\nlctrl - 2 : yabai -m space --focus 2")
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+2"), systemShortcuts: [:], failed: [], interception: state),
                       .takenBy(program: "skhd", file: "skhdrc", line: 2))
        XCTAssertEqual(ShortcutStatus.of(combo("rctrl+2"), systemShortcuts: [:], failed: [], interception: state), .active)
    }

    func testSkhdCountsOnlyWhileItIntercepts() {
        let state = interception([hammerspoon], "lctrl - 2 : echo")
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+2"), systemShortcuts: [:], failed: [], interception: state), .active)
    }

    func testPassedOnAndOtherModeBindingsDoNotTake() {
        let state = interception([skhd], "lctrl - 2 -> : echo\nresize < lctrl - 3 : echo")
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+2"), systemShortcuts: [:], failed: [], interception: state), .active)
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+3"), systemShortcuts: [:], failed: [], interception: state), .active)
    }

    func testPrecedenceOfTheStatuses() {
        let state = interception([skhd], "ctrl - 1 : echo")
        let ctrl1 = combo("ctrl+1")
        XCTAssertEqual(ShortcutStatus.of(ctrl1, systemShortcuts: [ctrl1: "Switch to Desktop 1"], failed: [ctrl1], interception: state), .notActive)
        XCTAssertEqual(ShortcutStatus.of(ctrl1, systemShortcuts: [ctrl1: "Switch to Desktop 1"], failed: [], interception: state),
                       .takenBy(program: "skhd", file: "skhdrc", line: 1))
    }

    /// A shortcut whose presses were seen without their hot key: after a failed registration and skhd's file, before a
    /// macOS shortcut on the same keys, which it then names
    func testAShortcutThatDoesNotArriveIsMarkedUnlessSomethingMoreExactIsKnown() {
        let state = interception([skhd], "lctrl - 2 : echo")
        let ctrl3 = combo("ctrl+3")
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+3"), systemShortcuts: [:], failed: [], interception: state, swallowed: [ctrl3]),
                       .notArriving(macOS: nil), "marked on either side, as registered")
        XCTAssertEqual(ShortcutStatus.of(ctrl3, systemShortcuts: [ctrl3: "Switch to Desktop 3"], failed: [], swallowed: [ctrl3]),
                       .notArriving(macOS: "Switch to Desktop 3"))
        XCTAssertEqual(ShortcutStatus.of(ctrl3, systemShortcuts: [:], failed: [ctrl3], swallowed: [ctrl3]), .notActive)
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+2"), systemShortcuts: [:], failed: [], interception: state, swallowed: [combo("ctrl+2")]),
                       .takenBy(program: "skhd", file: "skhdrc", line: 1), "skhd's file names the line")
    }

    func testAnUnreadableSkhdFileIsReported() {
        let state = interception([skhd], nil)
        XCTAssertTrue(state.skhdUnreadable)
        XCTAssertFalse(interception([hammerspoon], nil).skhdUnreadable)
        XCTAssertEqual(ShortcutStatus.of(combo("lctrl+2"), systemShortcuts: [:], failed: [], interception: state), .active)
    }
}
