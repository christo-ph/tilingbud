// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionGuideTests.swift
//  TilingBudTests
//
//  The guide panel of the guided grant: where it goes beside System Settings, how System Settings' window is found in
//  the window list, which list each permission names, and the System Settings links that open those lists.
//

import XCTest
@testable import TilingBud

final class PermissionGuideTests: XCTestCase {

    private let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private let panel = CGSize(width: 400, height: 500)
    private let gap = PermissionGuidePlacement.gap

    func testRightOfSystemSettingsWhenThereIsRoom() {
        let settings = CGRect(x: 200, y: 300, width: 700, height: 600)
        let origin = PermissionGuidePlacement.origin(settingsFrame: settings, panelSize: panel, visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: settings.maxX + gap, y: settings.maxY - panel.height), "right, tops level")
    }

    func testLeftOfSystemSettingsWhenOnlyThereIsRoom() {
        let settings = CGRect(x: 800, y: 300, width: 700, height: 600)
        let origin = PermissionGuidePlacement.origin(settingsFrame: settings, panelSize: panel, visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: settings.minX - gap - panel.width, y: settings.maxY - panel.height))
    }

    func testRightEdgeWhenThereIsNoRoomBeside() {
        let settings = CGRect(x: 300, y: 0, width: 1100, height: 1000)
        let origin = PermissionGuidePlacement.origin(settingsFrame: settings, panelSize: panel, visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: visible.maxX - panel.width - gap, y: visible.maxY - panel.height),
                       "over the window at the edge, kept inside the visible frame")
    }

    func testRightEdgeWithoutSystemSettingsWindow() {
        let shifted = visible.offsetBy(dx: 1600, dy: 25)
        let origin = PermissionGuidePlacement.origin(settingsFrame: nil, panelSize: panel, visibleFrame: shifted)
        XCTAssertEqual(origin, CGPoint(x: shifted.maxX - panel.width - gap, y: shifted.maxY - gap - panel.height))
    }

    func testPanelStaysAboveTheBottomOfTheVisibleFrame() {
        let low = CGRect(x: 100, y: 0, width: 600, height: 300)
        let origin = PermissionGuidePlacement.origin(settingsFrame: low, panelSize: panel, visibleFrame: visible)
        XCTAssertEqual(origin.y, visible.minY, "a short window near the bottom does not push the panel off the screen")
    }

    func testSystemSettingsWindowFromTheWindowList() {
        func entry(pid: Int, owner: String, layer: Int = 0, _ rect: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: owner, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
        }
        let main = CGRect(x: 100, y: 50, width: 700, height: 600)
        let list = [entry(pid: 10, owner: "Finder", CGRect(x: 0, y: 0, width: 1500, height: 900)),
                    entry(pid: 42, owner: "Systemeinstellungen", layer: 25, CGRect(x: 0, y: 0, width: 900, height: 900)),
                    entry(pid: 42, owner: "Systemeinstellungen", CGRect(x: 300, y: 300, width: 200, height: 100)),
                    entry(pid: 42, owner: "Systemeinstellungen", main)]
        XCTAssertEqual(PermissionGuidePlacement.settingsWindowBounds(in: list, processes: [42]), main,
                       "the largest normal window of the process, whatever its localized name")
        XCTAssertNil(PermissionGuidePlacement.settingsWindowBounds(in: list, processes: []), "not running")
        XCTAssertEqual(PermissionGuidePlacement.settingsWindowBounds(in: [entry(pid: 7, owner: "System Settings", main)], processes: []),
                       main, "found by its English name when the process is not known")
    }

    func testListNamesAsSystemSettingsShowsThem() {
        let late27 = MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 3))
        XCTAssertEqual(String(localized: PermissionGuide(permission: .accessibility, profile: late27).listName), "System & App Protection Override")
        XCTAssertEqual(String(localized: PermissionGuide(permission: .screenRecording, profile: late27).listName), "Screen & System Audio Recording")
        XCTAssertEqual(String(localized: PermissionGuide(permission: .inputMonitoring, profile: late27).listName), "Input Monitoring")
        XCTAssertTrue(String(localized: PermissionGuide(permission: .accessibility, profile: late27).lastStep).contains("Override System Protections"))
    }

    /// A guided grant after a dialog that did not show, on a macOS before 27.3: its list has a switch
    func testTheGuideBefore27Point3NamesTheListOfThatVersion() {
        let tahoe = MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2))
        let guide = PermissionGuide(permission: .accessibility, profile: tahoe)
        XCTAssertEqual(String(localized: guide.listName), "Accessibility")
        XCTAssertEqual(String(localized: guide.lastStep), "Switch TilingBud on.")
    }

    /// The sheet of "Override System Protections" lists far more than window control; the panel says macOS offers nothing
    /// narrower, and only where that sheet comes
    func testTheGuideExplainsWhyThePermissionIsThatWideOnlyWhereItIs() {
        let late27 = MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 3))
        let note = try? XCTUnwrap(PermissionGuide(permission: .accessibility, profile: late27).scopeNote)
        XCTAssertTrue(note.map { String(localized: $0).contains("macOS offers no permission for just that") } ?? false)
        XCTAssertNil(PermissionGuide(permission: .screenRecording, profile: late27).scopeNote)
        let tahoe = MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2))
        XCTAssertNil(PermissionGuide(permission: .accessibility, profile: tahoe).scopeNote)
    }

    /// The file dialog of "+" opens at Applications: only a build elsewhere needs help to find TilingBud
    func testFinderHelpOnlyOutsideApplications() {
        var guide = PermissionGuide(permission: .accessibility)
        guide.bundlePath = "/Applications/TilingBud.app"
        XCTAssertTrue(guide.isInApplications)
        guide.bundlePath = "/Users/someone/Library/Developer/Xcode/DerivedData/TilingBud/Build/Products/Debug/TilingBud.app"
        XCTAssertFalse(guide.isInApplications)
    }

    /// Screen Recording reaches the running TilingBud only after a restart (behavior `screen-recording-needs-relaunch`)
    func testOnlyScreenRecordingAsksForAReopen() {
        XCTAssertTrue(PermissionGuide(permission: .screenRecording).needsReopen)
        XCTAssertFalse(PermissionGuide(permission: .accessibility).needsReopen)
        XCTAssertFalse(PermissionGuide(permission: .inputMonitoring).needsReopen)
    }

    /// The anchors measured on 27.3 (behavior `system-settings-anchors`): each opens the list the guide panel names
    func testSystemSettingsLinksOpenTheLists() {
        XCTAssertEqual(SystemSettingsLink.accessibility?.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        XCTAssertEqual(SystemSettingsLink.screenRecording?.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        XCTAssertEqual(SystemSettingsLink.inputMonitoring?.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }
}
