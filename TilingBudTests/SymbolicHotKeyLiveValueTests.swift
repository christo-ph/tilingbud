// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SymbolicHotKeyLiveValueTests.swift
//  TilingBudTests
//
//  Tests for reading the space shortcuts from the window server: the registered value replaces
//  the preference file, an ID the window server does not answer for keeps the file's value, and
//  without the functions the file decides alone.
//

import XCTest
@testable import TilingBud

/// Window server answers: "Move left a space" remapped to Control-Option-H, "Move right a space"
/// unanswered, Desktop 1 without a key, Desktop 2 disabled.
private let fakeHotKeyValue: SkyLightAPI.GetSymbolicHotKeyValue = { id, character, keyCode, modifiers in
    switch id {
    case 79:
        character.pointee = 104
        keyCode.pointee = 4
        // An extra bit outside the modifier keys is dropped
        modifiers.pointee = 0x40000 | 0x80000 | 0x1
        return 0
    case 118:
        keyCode.pointee = 0xFFFF
        return 0
    case 119:
        keyCode.pointee = 19
        modifiers.pointee = 0x40000
        return 0
    default:
        return 1000
    }
}

private let fakeHotKeyEnabled: SkyLightAPI.IsSymbolicHotKeyEnabled = { id in id != 119 }

final class SymbolicHotKeyLiveValueTests: XCTestCase {

    private let api = SkyLightAPI(lookup: { name in
        switch name {
        case "SLSGetSymbolicHotKeyValue": return unsafeBitCast(fakeHotKeyValue, to: UnsafeMutableRawPointer.self)
        case "SLSIsSymbolicHotKeyEnabled": return unsafeBitCast(fakeHotKeyEnabled, to: UnsafeMutableRawPointer.self)
        default: return nil
        }
    })

    /// The preference file: Desktop 1 and 2 enabled on Control-1/Control-2, nothing for 79/81
    private let file: [String: Any] = [
        "118": ["enabled": true, "value": ["parameters": [49, 18, 0x40000]]],
        "119": ["enabled": true, "value": ["parameters": [50, 19, 0x40000]]]
    ]

    private func settings(api: SkyLightAPI) -> [String: Any] {
        SymbolicHotKeys.applying(SymbolicHotKeys.liveEntries(ids: SymbolicHotKeys.spaceShortcutIDs, api: api), to: file)
    }

    func testTheRegisteredValueReplacesThePreferenceFile() {
        let settings = settings(api: api)
        XCTAssertEqual(SymbolicHotKeys.spaceStepShortcut(.left, in: settings),
                       SymbolicHotKeys.Shortcut(keyCode: 4, modifiers: 0x40000 | 0x80000))
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 1, in: settings), "no key assigned")
        XCTAssertNil(SymbolicHotKeys.desktopShortcut(number: 2, in: settings), "switched off in System Settings")
    }

    func testAnUnansweredIDKeepsThePreferenceFilesValue() {
        XCTAssertEqual(SymbolicHotKeys.spaceStepShortcut(.right, in: settings(api: api)),
                       SymbolicHotKeys.SpaceStep.right.defaultShortcut)
    }

    func testWithoutTheFunctionsThePreferenceFileDecides() {
        let settings = settings(api: SkyLightAPI(lookup: { _ in nil }))
        XCTAssertEqual(SymbolicHotKeys.desktopShortcut(number: 1, in: settings),
                       SymbolicHotKeys.Shortcut(keyCode: 18, modifiers: 0x40000))
        XCTAssertEqual(SymbolicHotKeys.spaceStepShortcut(.left, in: settings), SymbolicHotKeys.SpaceStep.left.defaultShortcut)
    }
}
