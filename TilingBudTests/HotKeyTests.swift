// SPDX-License-Identifier: GPL-3.0-or-later
//
//  HotKeyTests.swift
//  TilingBudTests
//
//  Tests for key combinations and the system hot key facility, including a real registration
//  that is triggered by a synthetic key press.
//

import XCTest
import CoreGraphics
@testable import TilingBud

final class KeyComboTests: XCTestCase {

    func testParsesModifiersInAnyOrderAndCase() throws {
        let a = try XCTUnwrap(KeyCombo.parse("ctrl+alt+1"))
        let b = try XCTUnwrap(KeyCombo.parse("Alt + Control + 1"))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.keyCode, 18)
        XCTAssertEqual(a.modifiers, [.control, .option])
        XCTAssertEqual(a.description, "ctrl+alt+1", "normalized text")
    }

    func testAliasesAndNamedKeys() throws {
        XCTAssertEqual(KeyCombo.parse("cmd+shift+left")?.keyCode, 123)
        XCTAssertEqual(KeyCombo.parse("opt+f19")?.keyCode, 80)
        XCTAssertEqual(KeyCombo.parse("command+enter"), KeyCombo.parse("cmd+return"))
        XCTAssertEqual(KeyCombo.parse("ctrl+space")?.keyCode, 49)
        XCTAssertEqual(KeyCombo.parse("ctrl+-")?.keyCode, 27)
    }

    func testInvalidCombinationsAreRejected() {
        for text in ["", "ctrl", "ctrl+alt", "ctrl+ctrl+1", "1+2", "ctrl+", "+1", "hyper+1", "ctrl+banana"] {
            XCTAssertNil(KeyCombo.parse(text), text)
        }
    }

    func testDescriptionRoundTrips() throws {
        for text in ["cmd+shift+left", "ctrl+alt+shift+cmd+f5", "alt+space", "ctrl+["] {
            let combo = try XCTUnwrap(KeyCombo.parse(text), text)
            XCTAssertEqual(KeyCombo.parse(combo.description), combo)
        }
    }

    func testCarbonAndEventFlagValues() throws {
        let combo = try XCTUnwrap(KeyCombo.parse("ctrl+alt+shift+cmd+a"))
        XCTAssertEqual(combo.carbonModifiers, 0x100 | 0x200 | 0x800 | 0x1000)
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("ctrl+3")).eventFlagBits, 262144, "control as the system stores it")
    }

    func testCombinationFromSystemShortcutBits() {
        let combo = KeyCombo(keyCode: 20, eventFlagBits: 262144)
        XCTAssertEqual(combo, KeyCombo.parse("ctrl+3"))
    }

    func testDisplayString() throws {
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("ctrl+alt+1")).displayString, "⌃⌥1")
        XCTAssertEqual(try XCTUnwrap(KeyCombo.parse("cmd+shift+left")).displayString, "⇧⌘LEFT")
    }

    // MARK: Keyboard layout

    func testCharacterKeysAreTheKeysPrintedWithThemOnTheLayout() {
        defer { KeyCombo.useKeyboardLayout(.ansi) }
        KeyCombo.useKeyboardLayout(KeyboardLayoutKeys(names: [6: "y", 16: "z", 41: "ö", 18: "1", 83: "1"]))
        XCTAssertEqual(KeyCombo.parse("alt+z")?.keyCode, 16, "Z is on another key on QWERTZ than on US keyboards")
        XCTAssertEqual(KeyCombo.parse("alt+ö")?.keyCode, 41)
        XCTAssertEqual(KeyCombo.parse("alt+1")?.keyCode, 18, "a character typed by two keys names the lower key code")
        XCTAssertEqual(KeyCombo(keyCode: 6, modifiers: [.option]).description, "alt+y")
        XCTAssertEqual(KeyCombo.parse("ctrl+f1")?.keyCode, 122, "named keys are the same on every layout")
        XCTAssertNil(KeyCombo.parse("alt+q"), "a character the layout does not type")
    }

    func testTheSelectedLayoutNamesItsLetterKeys() throws {
        let selected = try XCTUnwrap(KeyboardLayoutKeys.selected(), "the machine's keyboard layout has key layout data")
        XCTAssertNotNil(selected.codesByName["a"])
        XCTAssertNil(selected.codesByName["+"], "+ separates the parts of a shortcut")
        XCTAssertNil(selected.codesByName[" "])
    }

    // MARK: One-sided modifiers

    func testOneSidedModifiersParseRoundTripAndShowTheirSide() throws {
        let combo = try XCTUnwrap(KeyCombo.parse("rctrl+LAlt+h"))
        XCTAssertEqual(combo.modifiers, [.control, .option])
        XCTAssertEqual(combo.leftOnly, [.option])
        XCTAssertEqual(combo.rightOnly, [.control])
        XCTAssertEqual(combo.description, "rctrl+lalt+h")
        XCTAssertEqual(KeyCombo.parse(combo.description), combo)
        XCTAssertEqual(combo.displayString, "R⌃L⌥H")
        XCTAssertEqual(combo.keyCapLabels, ["R⌃", "L⌥", "H"])
        XCTAssertEqual(combo.carbonModifiers, try XCTUnwrap(KeyCombo.parse("ctrl+alt+h")).carbonModifiers, "the system registers either side")
    }

    func testOneSidedAndEitherSideAreDifferentShortcutsWithTheSameKeys() throws {
        let left = try XCTUnwrap(KeyCombo.parse("lalt+x"))
        let either = try XCTUnwrap(KeyCombo.parse("alt+x"))
        XCTAssertNotEqual(left, either)
        XCTAssertEqual(left.eitherSide, either)
        XCTAssertTrue(left.isOneSided)
        XCTAssertFalse(either.isOneSided)
    }

    func testAModifierAppearsOnlyOnce() {
        for text in ["lalt+alt+x", "lalt+ralt+x", "rcmd+cmd+1", "lctrl+lctrl+h"] {
            XCTAssertNil(KeyCombo.parse(text), text)
        }
    }

    func testHeldSidesComeFromTheDeviceBits() {
        XCTAssertEqual(HeldModifiers(deviceFlags: 0x80120), HeldModifiers(left: [.option]))
        XCTAssertEqual(HeldModifiers(deviceFlags: 0x80140), HeldModifiers(right: [.option]))
        XCTAssertEqual(HeldModifiers(deviceFlags: 0x42100), HeldModifiers(right: [.control]))
        XCTAssertEqual(HeldModifiers(deviceFlags: 0x40101 | 0x100110), HeldModifiers(left: [.control], right: [.command]))
        XCTAssertEqual(HeldModifiers(deviceFlags: 0x100), HeldModifiers())
    }

    func testAOneSidedCombinationMatchesOnlyItsSide() throws {
        let combo = try XCTUnwrap(KeyCombo.parse("lalt+shift+h"))
        XCTAssertTrue(combo.matches(HeldModifiers(left: [.option], right: [.shift])), "shift may be held on either side")
        XCTAssertTrue(combo.matches(HeldModifiers(left: [.option], right: [.option])), "both sides held includes the left one")
        XCTAssertFalse(combo.matches(HeldModifiers(right: [.option, .shift])))
        XCTAssertTrue(try XCTUnwrap(KeyCombo.parse("alt+h")).matches(HeldModifiers()), "either side is checked by the system")
    }
}

@MainActor
final class HotKeyCenterTests: XCTestCase {

    /// Registration is system wide and test classes may run in parallel processes, so every test uses its own combination.
    /// The modifier set also depends on the process, so a previous test process that is still shutting down
    /// cannot hold the same combination.
    private func combo(_ key: String) -> KeyCombo {
        let sets = ["ctrl+alt+shift+cmd", "ctrl+alt+cmd", "ctrl+shift+cmd", "alt+shift+cmd", "ctrl+alt+shift", "ctrl+cmd"]
        let modifiers = sets[Int(ProcessInfo.processInfo.processIdentifier) % sets.count]
        return KeyCombo.parse("\(modifiers)+\(key)")!
    }

    func testRegistrationIsAcceptedByTheSystem() {
        let center = HotKeyCenter()
        let failures = center.setRegistrations([.init(combo: combo("f1"), handler: {})])
        defer { center.unregisterAll() }
        XCTAssertTrue(failures.isEmpty, "registration failed: \(failures)")
        XCTAssertEqual(center.handlerInstallStatus, noErr, "the event handler must be installed")
        XCTAssertEqual(center.registeredCount, 1)
    }

    func testPressedCombinationRunsItsHandlerAndOthersDoNot() {
        let center = HotKeyCenter()
        var first = 0, second = 0
        center.setRegistrations([.init(combo: combo("f2"), handler: { first += 1 }), .init(combo: combo("f3"), handler: { second += 1 })])
        defer { center.unregisterAll() }

        center.trigger(combo("f2"))
        XCTAssertEqual([first, second], [1, 0])
        center.trigger(combo("f3"))
        XCTAssertEqual([first, second], [1, 1])
        center.trigger(combo("f4"))
        XCTAssertEqual([first, second], [1, 1], "an unregistered combination does nothing")
    }

    func testReplacingRegistrationsDropsTheOldOnes() {
        let center = HotKeyCenter()
        var fired = 0
        center.setRegistrations([.init(combo: combo("f5"), handler: { fired += 1 })])
        center.setRegistrations([])
        center.trigger(combo("f5"))
        XCTAssertEqual(fired, 0)
        XCTAssertEqual(center.registeredCount, 0)
    }

    func testTheSameCombinationCanBeRegisteredAgainAfterReplacing() {
        let center = HotKeyCenter()
        XCTAssertTrue(center.setRegistrations([.init(combo: combo("f6"), handler: {})]).isEmpty)
        XCTAssertTrue(center.setRegistrations([.init(combo: combo("f6"), handler: {})]).isEmpty)
        center.unregisterAll()
    }

    func testCombinationAlreadyTakenByAnotherRegistrationIsReported() {
        let first = HotKeyCenter()
        let second = HotKeyCenter()
        first.setRegistrations([.init(combo: combo("f7"), handler: {})])
        defer { first.unregisterAll(); second.unregisterAll() }
        let failures = second.setRegistrations([.init(combo: combo("f7"), handler: {})])
        XCTAssertEqual(failures.count, 1, "a claimed combination is reported instead of silently ignored")
    }
}

/// Opt in: presses F19 through the system (used to try the running app's shortcuts by hand).
final class LiveHotKeyPressTests: XCTestCase {
    func testPressF19() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_F19"] == "1", "opt in with TEST_RUNNER_TILINGBUD_LIVE_F19=1")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        for isDown in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 80, keyDown: isDown)?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}

// MARK: - Conflicts and system shortcuts

@MainActor
final class ShortcutAssignmentTests: XCTestCase {

    private let ctrl1 = KeyCombo.parse("ctrl+1")!

    private func binding(_ text: String, _ action: Command) -> ShortcutBinding {
        ShortcutBinding(combo: KeyCombo.parse(text)!, action: action, line: 1, key: text)
    }

    func testRecordingReplacesTheActionsOwnShortcut() {
        let bindings = [binding("ctrl+1", .focusSpace(.index(1))), binding("alt+1", .focusSpace(.index(1))), binding("ctrl+2", .focusSpace(.index(2)))]
        let change = ShortcutAssignment.assign(KeyCombo.parse("ctrl+shift+1")!, to: .command(.focusSpace(.index(1))), bindings: bindings)
        XCTAssertEqual(change, ShortcutAssignment(removedKeys: ["ctrl+1", "alt+1"], takenFrom: nil))
    }

    func testAShortcutOfAnotherActionMovesOverEvenWhenWrittenDifferently() {
        let bindings = [binding("Alt+Ctrl+2", .tileSpace(nil)), binding("ctrl+5", .focusSpace(.index(5)))]
        let change = ShortcutAssignment.assign(KeyCombo.parse("ctrl+alt+2")!, to: .command(.focusSpace(.index(5))), bindings: bindings)
        XCTAssertEqual(change, ShortcutAssignment(removedKeys: ["ctrl+5", "Alt+Ctrl+2"], takenFrom: .command(.tileSpace(nil))))
    }

    func testRecordingTheSameKeysAgainChangesNothingElse() {
        let change = ShortcutAssignment.assign(ctrl1, to: .command(.focusSpace(.index(1))), bindings: [binding("ctrl+1", .focusSpace(.index(1)))])
        XCTAssertEqual(change, ShortcutAssignment(removedKeys: [], takenFrom: nil))
    }

    func testRecordingForASpaceByNameReplacesItsShortcutsByNumber() {
        let byNumber = Command.focusSpace(.index(8)), byName = Command.focusSpace(.name("Chat"))
        let bindings = [binding("ctrl+8", byNumber), binding("alt+c", byName), binding("ctrl+9", .focusSpace(.index(9)))]
        let change = ShortcutAssignment.assign(KeyCombo.parse("ctrl+f2")!, to: .command(byName), sameAs: [byNumber], bindings: bindings)
        XCTAssertEqual(change, ShortcutAssignment(removedKeys: ["ctrl+8", "alt+c"], takenFrom: nil))
        let same = ShortcutAssignment.assign(KeyCombo.parse("ctrl+8")!, to: .command(byName), sameAs: [byNumber], bindings: bindings)
        XCTAssertEqual(same, ShortcutAssignment(removedKeys: ["alt+c"], takenFrom: nil), "the keys bound by number are not taken from another command")
    }

    func testStatusNamesTheMacOSShortcutWithTheSameKeysAndFailedRegistrations() {
        XCTAssertEqual(ShortcutStatus.of(ctrl1, systemShortcuts: [:], failed: []), .active)
        XCTAssertEqual(ShortcutStatus.of(ctrl1, systemShortcuts: [ctrl1: "Switch to Desktop 1"], failed: []), .sharedWithMacOS("Switch to Desktop 1"))
        XCTAssertEqual(ShortcutStatus.of(ctrl1, systemShortcuts: [ctrl1: "Switch to Desktop 1"], failed: [ctrl1]), .notActive,
                       "a failed registration matters more")
    }

    func testKeyCapsInTheOrderMacOSShowsThem() {
        XCTAssertEqual(KeyCombo.parse("cmd+shift+ctrl+alt+f1")!.keyCapLabels, ["⌃", "⌥", "⇧", "⌘", "F1"])
        XCTAssertEqual(KeyCombo.parse("ctrl+left")!.keyCapLabels, ["⌃", "←"])
        XCTAssertEqual(KeyCombo.parse("alt+space")!.keyCapLabels, ["⌥", "Space"])
    }

    func testFunctionKeysNeedNoModifier() {
        XCTAssertTrue(KeyCombo.parse("f19")!.isFunctionKey)
        XCTAssertTrue(KeyCombo.parse("ctrl+f1")!.isFunctionKey)
        XCTAssertFalse(KeyCombo.parse("ctrl+1")!.isFunctionKey)
    }

    func testEnabledSystemShortcutsAreReadWithNamesAndDisabledOnesAreSkipped() {
        let settings: [String: Any] = [
            "118": ["enabled": true, "value": ["parameters": [65535, 18, 262144], "type": "standard"]],
            "119": ["enabled": false, "value": ["parameters": [65535, 19, 262144], "type": "standard"]],
            "999": ["enabled": 1, "value": ["parameters": [65535, 40, 1048576], "type": "standard"]],
            "64": ["enabled": true, "value": ["parameters": [32, 49, 1048576]]]
        ]
        let combos = SymbolicHotKeys.enabledCombos(in: settings)
        XCTAssertEqual(combos[KeyCombo.parse("ctrl+1")!], "Switch to Desktop 1")
        XCTAssertNil(combos[KeyCombo.parse("ctrl+2")!], "disabled")
        XCTAssertEqual(combos[KeyCombo.parse("cmd+k")!], "system shortcut 999")
        XCTAssertEqual(combos[KeyCombo.parse("cmd+space")!], "Spotlight")
    }

    func testDesktopShortcutStates() {
        let settings: [String: Any] = ["118": ["enabled": true, "value": ["parameters": [65535, 18, 262144]]]]
        let states = SymbolicHotKeys.desktopShortcutStates(count: 3, in: settings)
        XCTAssertEqual(states.map(\.number), [1, 2, 3])
        XCTAssertEqual(states[0].combo, KeyCombo.parse("ctrl+1"))
        XCTAssertNil(states[1].combo)
    }

    func testStateCountIsCappedAtSixteen() {
        XCTAssertEqual(SymbolicHotKeys.desktopShortcutStates(count: 40, in: [:]).count, 16)
    }
}

final class ShortcutConfigTests: XCTestCase {

    func testShortcutsAreReadFromTheConfigurationWithProblemsReported() {
        let result = AppConfig.from(TOMLLite.parse("""
        [shortcuts]
        "ctrl+alt+1" = "space --focus 1"
        "alt+ctrl+1" = "space --focus 2"
        "hyper+1" = "space --tile"
        "ctrl+alt+2" = "space --fly"
        "cmd+shift+t" = "space --tile"
        "ctrl+alt+3" = "window --space 3 --follow"
        "ctrl+alt+4" = "window --spce 4"
        """))
        XCTAssertEqual(result.config.shortcuts.map(\.command), [
            .focusSpace(.index(1)), .tileSpace(nil), .moveWindow(to: .index(3), follow: true, wholeApp: false, windowID: nil),
        ], "a bad command does not disable the other bindings")
        XCTAssertEqual(result.config.shortcuts.first?.key, "ctrl+alt+1")
        XCTAssertEqual(result.issues.map(\.line), [3, 4, 5, 8])
        XCTAssertTrue(result.issues[3].message.contains("--spce"), result.issues[3].message)
        XCTAssertTrue(result.issues[0].message.contains("already used on line 2"))
    }
}

final class SystemShortcutStateTests: XCTestCase {
    func testReadingTheRealSystemSettingsGivesAConsistentPicture() throws {
        let settings = SymbolicHotKeys.systemSettings()
        let states = SymbolicHotKeys.desktopShortcutStates(count: 4, in: settings)
        let summary = states.map { "Desktop \($0.number): \($0.combo?.description ?? "off")" }.joined(separator: "; ")
        try LiveReport.write(summary, to: "/tmp/tilingbud_desktop_shortcuts.txt")
        XCTAssertEqual(states.count, 4)
        // Every enabled desktop shortcut also shows up in the list of all enabled system combinations
        let all = SymbolicHotKeys.enabledCombos(in: settings)
        for state in states { if let combo = state.combo { XCTAssertEqual(all[combo], "Switch to Desktop \(state.number)") } }
    }
}

@MainActor
final class ShortcutSuspensionTests: XCTestCase {

    /// Same per-process modifier choice as `HotKeyCenterTests`, other keys
    private func combo(_ key: String) -> KeyCombo {
        let sets = ["ctrl+alt+shift+cmd", "ctrl+alt+cmd", "ctrl+shift+cmd", "alt+shift+cmd", "ctrl+alt+shift", "ctrl+cmd"]
        let modifiers = sets[Int(ProcessInfo.processInfo.processIdentifier) % sets.count]
        return KeyCombo.parse("\(modifiers)+\(key)")!
    }

    private func binding(_ key: String) -> ShortcutBinding {
        ShortcutBinding(combo: combo(key), action: .focusSpace(.index(1)), line: 1)
    }

    func testRecordingSwitchesTheHotKeysOffAndOnAgain() {
        let center = HotKeyCenter()
        let controller = ShortcutController(center: center)
        defer { center.unregisterAll() }
        controller.apply([binding("f8")])
        XCTAssertEqual(center.registeredCount, 1)
        XCTAssertEqual(controller.failedCombos, [])

        controller.suspend()
        XCTAssertEqual(center.registeredCount, 0, "a bound combination must reach the recorder")
        controller.resume()
        XCTAssertEqual(center.registeredCount, 1)
        XCTAssertEqual(controller.registered.map(\.combo), [combo("f8")])
    }

    func testAConfigurationReloadDuringRecordingIsRegisteredAfterwards() {
        let center = HotKeyCenter()
        let controller = ShortcutController(center: center)
        defer { center.unregisterAll() }
        controller.apply([binding("f9")])
        controller.suspend()

        controller.apply([binding("f9"), binding("f10")])
        XCTAssertEqual(center.registeredCount, 0, "nothing is registered while recording")
        controller.resume()
        XCTAssertEqual(center.registeredCount, 2)
    }

    /// Settings marks a shortcut whose keys another registration holds
    func testAClaimedCombinationIsListedAsFailed() {
        let other = HotKeyCenter()
        other.setRegistrations([.init(combo: combo("f12"), handler: {})])
        let center = HotKeyCenter()
        let controller = ShortcutController(center: center)
        defer { other.unregisterAll(); center.unregisterAll() }
        controller.apply([binding("f12"), binding("f13")])
        XCTAssertEqual(controller.failedCombos, [combo("f12")])
        XCTAssertEqual(controller.registered.map(\.combo), [combo("f13")])
    }

    /// Presses the key press listener saw whose hot key never fired mark the shortcut; a press that fires clears it
    func testPressesWithoutTheirHotKeyMarkTheShortcut() {
        let center = HotKeyCenter()
        var time = Date(timeIntervalSince1970: 0)
        let controller = ShortcutController(center: center, now: { time })
        defer { center.unregisterAll() }
        controller.apply([binding("f7")])
        for _ in 0..<2 {
            controller.keyPressSeen(combo("f7"))
            time += 1
            controller.settleSwallowed()
        }
        XCTAssertEqual(controller.swallowedCombos, [combo("f7")])

        controller.keyPressSeen(combo("f7"))
        center.trigger(combo("f7"))
        XCTAssertEqual(controller.swallowedCombos, [], "the hot key fired again")
    }

    /// While a shortcut is recorded the hot keys are off, so their presses are not lost
    func testASuspendedControllerExpectsNoPress() {
        let center = HotKeyCenter()
        var time = Date(timeIntervalSince1970: 0)
        let controller = ShortcutController(center: center, now: { time })
        defer { center.unregisterAll() }
        controller.apply([binding("f6")])
        controller.suspend()
        for _ in 0..<3 {
            controller.keyPressSeen(combo("f6"))
            time += 1
            controller.settleSwallowed()
        }
        XCTAssertEqual(controller.swallowedCombos, [])
    }

    func testClosingTheWindowWithoutRecordingChangesNothing() {
        let center = HotKeyCenter()
        let controller = ShortcutController(center: center)
        defer { center.unregisterAll() }
        controller.apply([binding("f11")])

        controller.resume()   // the Settings window closes while nothing is recorded
        XCTAssertEqual(center.registeredCount, 1)
        controller.suspend()
        controller.suspend()
        controller.resume()
        XCTAssertEqual(center.registeredCount, 1, "a second suspend does not need a second resume")
    }
}

@MainActor
final class OneSidedShortcutTests: XCTestCase {

    /// Same per-process modifier choice as `HotKeyCenterTests`, with the first modifier bound to a side
    private func combo(_ key: String, side: String = "") -> KeyCombo {
        let sets = ["ctrl+alt+shift+cmd", "ctrl+alt+cmd", "ctrl+shift+cmd", "alt+shift+cmd", "ctrl+alt+shift", "ctrl+cmd"]
        let modifiers = sets[Int(ProcessInfo.processInfo.processIdentifier) % sets.count]
        return KeyCombo.parse("\(side)\(modifiers)+\(key)")!
    }

    /// The first modifier of `combo(_:)` held on one side
    private func held(_ side: String) -> HeldModifiers {
        let first: KeyCombo.Modifiers = combo("f1").modifiers.contains(.control) ? .control : .option
        return side == "l" ? HeldModifiers(left: first) : HeldModifiers(right: first)
    }

    private func binding(_ combo: KeyCombo, _ action: Command = .focusSpace(.index(1))) -> ShortcutBinding {
        ShortcutBinding(combo: combo, action: action, line: 1)
    }

    private final class MonitorCount { var started = 0 }

    private func controller(_ center: HotKeyCenter, held: HeldModifiers = HeldModifiers(), observable: Bool = true,
                            monitors: MonitorCount = MonitorCount()) -> ShortcutController {
        ShortcutController(center: center, heldModifiers: { held }, sidesObservable: { observable },
                           startSideMonitor: { _ in monitors.started += 1; return NSObject() })
    }

    func testTheKeysGoBackToTheSystemWhileTheOtherSideIsHeld() {
        let center = HotKeyCenter()
        let controller = controller(center)
        defer { center.unregisterAll() }
        let left = combo("f14", side: "l")
        controller.apply([binding(left)])

        XCTAssertFalse(center.isActive(left.eitherSide), "no modifier held: the keys belong to the app in front")
        controller.modifiersChanged(held("l"))
        XCTAssertTrue(center.isActive(left.eitherSide))
        controller.modifiersChanged(held("r"))
        XCTAssertFalse(center.isActive(left.eitherSide), "the right side types what the keyboard layout says")
    }

    func testBindingsSharingTheirKeysAreRegisteredOnceAndChosenBySide() {
        let center = HotKeyCenter()
        let controller = controller(center)
        defer { center.unregisterAll() }
        let left = binding(combo("f15", side: "l"), .focusWindow(.recent))
        let either = binding(combo("f15"), .mirrorSpace(.vertical))
        controller.apply([left, either])

        XCTAssertEqual(center.registeredCount, 1)
        XCTAssertEqual(controller.failedCombos, [])
        controller.modifiersChanged(held("r"))
        XCTAssertTrue(center.isActive(either.combo), "the either-side binding keeps the keys")
        XCTAssertEqual(ShortcutController.binding(in: [either, left], held: held("l")), left, "one side wins on its side")
        XCTAssertEqual(ShortcutController.binding(in: [either, left], held: held("r")), either)
        XCTAssertNil(ShortcutController.binding(in: [left], held: held("r")))
    }

    func testTheModifierMonitorRunsOnlyForOneSidedBindings() {
        let center = HotKeyCenter()
        let monitors = MonitorCount()
        let controller = controller(center, monitors: monitors)
        defer { center.unregisterAll() }
        controller.apply([binding(combo("f16"))])
        XCTAssertEqual(monitors.started, 0)
        XCTAssertTrue(center.isActive(combo("f16")), "either-side shortcuts stay registered")
        controller.apply([binding(combo("f16")), binding(combo("f17", side: "r"))])
        controller.apply([binding(combo("f16")), binding(combo("f17", side: "r"))])
        XCTAssertEqual(monitors.started, 1, "one monitor across reloads")
    }

    func testWithoutAccessibilityOneSidedBindingsAreReportedInactive() {
        let center = HotKeyCenter()
        let controller = controller(center, observable: false)
        defer { center.unregisterAll() }
        let left = combo("f18", side: "l")
        controller.apply([binding(left), binding(combo("f19"))])
        XCTAssertEqual(controller.failedCombos, [left])
        XCTAssertEqual(controller.registered.map(\.combo), [combo("f19")])
        XCTAssertTrue(controller.registrationProblems.contains { $0.contains("needs Accessibility") })
    }
}
