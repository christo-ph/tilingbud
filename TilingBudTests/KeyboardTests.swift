// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardTests.swift
//  TilingBudTests
//
//  Tests for `[keyboard]`: reading it, the key mapping it asks for, the tap that sends Escape, and that TilingBud only
//  ever takes back its own mapping. Nothing here changes the real keyboard.
//

import XCTest
@testable import TilingBud

@MainActor
final class KeyboardTests: XCTestCase {

    private func parse(_ text: String) -> (config: KeyboardConfig, issues: [ConfigIssue]) {
        KeyboardConfig.parse(TOMLLite.parse(text).table("keyboard"))
    }

    func testTheTableIsPartOfTheConfiguration() {
        let result = AppConfig.from(TOMLLite.parse("[keyboard]\ncaps_lock_control_escape = true\n"))
        XCTAssertTrue(result.config.keyboard.capsLockControlEscape)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testTheTableIsRead() {
        let result = parse("[keyboard]\ncaps_lock_control_escape = true\ntap_ms = 200\nshortcut_hints = true\n")
        XCTAssertEqual(result.config, KeyboardConfig(capsLockControlEscape: true, tapMilliseconds: 200, shortcutHints: true))
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testWrongValuesAreReportedAndKeepTheDefaults() {
        let result = parse("[keyboard]\ncaps_lock_control_escape = \"yes\"\ntap_ms = 5\nshift = 1\n")
        XCTAssertEqual(result.config, KeyboardConfig())
        XCTAssertEqual(result.issues.map(\.line), [2, 3, 4])
    }

    func testTheMappingFollowsTheSettings() {
        XCTAssertEqual(KeyRemapper.mapping(for: KeyboardConfig()), [])
        let both = KeyRemapper.mapping(for: KeyboardConfig(capsLockControlEscape: true))
        XCTAssertEqual(both.map { $0["HIDKeyboardModifierMappingSrc"] }, [KeyRemapper.capsLockUsage, KeyRemapper.escapeUsage])
        XCTAssertEqual(both.map { $0["HIDKeyboardModifierMappingDst"] }, [KeyRemapper.leftControlUsage, KeyRemapper.capsLockUsage])
    }

    func testOnlyItsOwnMappingIsTakenBack() {
        var calls: [[[String: UInt64]]] = []
        let remapper = KeyRemapper(setMapping: { calls.append($0); return true }, currentMapping: { [] }, guardMapping: { _ in nil })
        remapper.apply(KeyboardConfig())
        remapper.restore()
        XCTAssertTrue(calls.isEmpty, "a mapping of another tool is never touched")

        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        XCTAssertEqual(calls.count, 1, "set once")
        remapper.restore()
        XCTAssertEqual(calls.last, [], "taken back on quit")
        XCTAssertNil(remapper.appliedMapping)
    }

    func testAMappingOfAnotherToolIsReportedWhenReplaced() {
        let remapper = KeyRemapper(setMapping: { _ in true }, currentMapping: { [[KeyRemapper.capsLockUsage, 0x7_0000_006D]] },
                                   guardMapping: { _ in nil })
        remapper.apply(KeyboardConfig())
        XCTAssertFalse(remapper.replacedOtherMapping, "nothing set by TilingBud, nothing replaced")
        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        XCTAssertTrue(remapper.replacedOtherMapping)
    }

    func testItsOwnMappingLeftFromAKilledRunIsNotAnotherTools() {
        let own = KeyRemapper.pairs(KeyRemapper.mapping(for: KeyboardConfig(capsLockControlEscape: true)))
        let remapper = KeyRemapper(setMapping: { _ in true }, currentMapping: { own }, guardMapping: { _ in nil })
        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        XCTAssertFalse(remapper.replacedOtherMapping)
    }

    /// A stand-in for `hidutil` in a temporary folder: `--get` prints `listing`, `--set` appends its argument to `sets`
    private func fakeHidutil(listing: String) throws -> (path: String, sets: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let listingFile = folder.appendingPathComponent("listing")
        let sets = folder.appendingPathComponent("sets")
        try listing.write(to: listingFile, atomically: true, encoding: .utf8)
        let tool = folder.appendingPathComponent("hidutil")
        try """
        #!/bin/sh
        if [ "$2" = "--get" ]; then cat "\(listingFile.path)"; else echo "$3" >> "\(sets.path)"; fi
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return (tool.path, sets)
    }

    private func waitUntilEnded(_ mappingGuard: KeyMappingGuard) {
        let deadline = Date().addingTimeInterval(5)
        while mappingGuard.isRunning, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static let ownListing = """
        HIDKeyboardModifierMappingDst = 30064771296;
        HIDKeyboardModifierMappingSrc = 30064771129;
        HIDKeyboardModifierMappingDst = 30064771129;
        HIDKeyboardModifierMappingSrc = 30064771113;
        """

    func testTheGuardTakesTheMappingBackWhenTilingBudEndsWithoutQuitting() throws {
        let hidutil = try fakeHidutil(listing: Self.ownListing)
        let mapping = KeyRemapper.mapping(for: KeyboardConfig(capsLockControlEscape: true))
        let mappingGuard = try XCTUnwrap(KeyMappingGuard.start(for: mapping, hidutil: hidutil.path))
        XCTAssertTrue(mappingGuard.isRunning, "waits while TilingBud runs")
        mappingGuard.release()
        waitUntilEnded(mappingGuard)
        XCTAssertEqual(try String(contentsOf: hidutil.sets, encoding: .utf8), "{\"UserKeyMapping\":[]}\n")
    }

    func testTheGuardLeavesAMappingOfAnotherToolAlone() throws {
        let hidutil = try fakeHidutil(listing: "HIDKeyboardModifierMappingDst = 30064771296;\nHIDKeyboardModifierMappingSrc = 30064771181;\n")
        let mapping = KeyRemapper.mapping(for: KeyboardConfig(capsLockControlEscape: true))
        let mappingGuard = try XCTUnwrap(KeyMappingGuard.start(for: mapping, hidutil: hidutil.path))
        mappingGuard.release()
        waitUntilEnded(mappingGuard)
        XCTAssertFalse(FileManager.default.fileExists(atPath: hidutil.sets.path), "another tool's mapping stays")
    }

    func testQuittingStopsTheGuardWithoutASecondTakeBack() throws {
        let hidutil = try fakeHidutil(listing: Self.ownListing)
        var guards: [KeyMappingGuard] = []
        let remapper = KeyRemapper(setMapping: { _ in true }, currentMapping: { [] }, guardMapping: { mapping in
            let mappingGuard = KeyMappingGuard.start(for: mapping, hidutil: hidutil.path)
            if let mappingGuard { guards.append(mappingGuard) }
            return mappingGuard
        })
        remapper.apply(KeyboardConfig())
        XCTAssertTrue(guards.isEmpty, "no mapping, no guard")
        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        XCTAssertEqual(guards.count, 1)
        remapper.restore()
        let mappingGuard = try XCTUnwrap(guards.first)
        waitUntilEnded(mappingGuard)
        XCTAssertFalse(mappingGuard.isRunning)
        XCTAssertNil(remapper.mappingGuard)
        XCTAssertFalse(FileManager.default.fileExists(atPath: hidutil.sets.path), "TilingBud took the mapping back itself")
    }

    func testTurningTheSettingOffStopsTheGuard() throws {
        let hidutil = try fakeHidutil(listing: Self.ownListing)
        let remapper = KeyRemapper(setMapping: { _ in true }, currentMapping: { [] },
                                   guardMapping: { KeyMappingGuard.start(for: $0, hidutil: hidutil.path) })
        remapper.apply(KeyboardConfig(capsLockControlEscape: true))
        let mappingGuard = try XCTUnwrap(remapper.mappingGuard)
        remapper.apply(KeyboardConfig())
        waitUntilEnded(mappingGuard)
        XCTAssertNil(remapper.mappingGuard)
        XCTAssertFalse(FileManager.default.fileExists(atPath: hidutil.sets.path))
    }

    func testTheHidutilListingIsRead() {
        let listing = """
        RegistryID  Key                   Value
        100000908   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingDst = 30064771296;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        100000dce   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingDst = 30064771296;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        XCTAssertEqual(KeyboardConflicts.pairs(inListing: listing), [[KeyRemapper.capsLockUsage, KeyRemapper.leftControlUsage]])
    }

    func testModifierKeysThatChangeCapsLockOrEscapeAreFound() {
        func pair(_ source: UInt64, _ destination: UInt64) -> [String: Any] {
            ["HIDKeyboardModifierMappingSrc": NSNumber(value: source), "HIDKeyboardModifierMappingDst": NSNumber(value: destination)]
        }
        XCTAssertTrue(KeyboardConflicts.changesCapsLockOrEscape([pair(KeyRemapper.capsLockUsage, KeyRemapper.leftControlUsage)]))
        XCTAssertFalse(KeyboardConflicts.changesCapsLockOrEscape([pair(KeyRemapper.capsLockUsage, KeyRemapper.capsLockUsage)]),
                       "Caps Lock to itself is the default")
        XCTAssertFalse(KeyboardConflicts.changesCapsLockOrEscape([pair(KeyRemapper.leftControlUsage, KeyRemapper.capsLockUsage)]))
    }

    func testFunctionKeysAreRecommendedOnlyForShortcutsOnF1ToF12() throws {
        XCTAssertTrue(KeyboardConflicts.usesTopRowFunctionKeys([try XCTUnwrap(KeyCombo.parse("ctrl+f5"))]))
        XCTAssertFalse(KeyboardConflicts.usesTopRowFunctionKeys([try XCTUnwrap(KeyCombo.parse("f13"))]), "F13 and above have no media function")
        XCTAssertFalse(KeyboardConflicts.usesTopRowFunctionKeys([]))
        let on: KeyboardConflicts.PreferenceReader = { $0 == KeyboardConflicts.standardFunctionKeysKey ? NSNumber(value: 1) : nil }
        XCTAssertTrue(KeyboardConflicts.standardFunctionKeys(readPreference: on))
        XCTAssertFalse(KeyboardConflicts.standardFunctionKeys(readPreference: { _ in nil }))
    }

    func testAShortLonePressIsATap() {
        var tap = ControlTap(limit: .milliseconds(150))
        let start = ContinuousClock.now
        tap.controlDown(at: start)
        XCTAssertEqual(tap.controlUp(at: start + .milliseconds(100)), ControlPress(kind: .tap, milliseconds: 100))
    }

    func testAHeldPressOrOneWithAKeyIsControlOnly() {
        var tap = ControlTap(limit: .milliseconds(150))
        let start = ContinuousClock.now
        tap.controlDown(at: start)
        XCTAssertEqual(tap.controlUp(at: start + .milliseconds(300))?.kind, .hold, "held too long")
        tap.controlDown(at: start)
        tap.otherInput("C")
        tap.otherInput("V")
        XCTAssertEqual(tap.controlUp(at: start + .milliseconds(50))?.kind, .holdWith("C"), "Control-C, the first key")
        XCTAssertNil(tap.controlUp(at: start + .milliseconds(60)), "a release without a press")
    }

    func testAnEscapeOfAnotherToolRightAfterATapIsAnEcho() {
        var echo = EscapeEcho()
        XCTAssertFalse(echo.escapeDown(at: 10, isOwn: false), "no tap before")
        XCTAssertNil(echo.tapped(at: 10), "the first tap")
        XCTAssertFalse(echo.escapeDown(at: 10.01, isOwn: true), "TilingBud's own Escape")
        XCTAssertTrue(echo.escapeDown(at: 10.02, isOwn: false), "another tool's Escape for the same tap")
        XCTAssertEqual(echo.tapped(at: 20), true, "the tap before was answered twice")
        XCTAssertFalse(echo.escapeDown(at: 20.5, isOwn: false), "an Escape long after the tap is typed")
        XCTAssertEqual(echo.tapped(at: 30), false, "the tap before was TilingBud's alone: the other tool stopped")
    }
}
