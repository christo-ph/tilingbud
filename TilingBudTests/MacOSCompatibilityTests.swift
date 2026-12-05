// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MacOSCompatibilityTests.swift
//  TilingBudTests
//
//  Tests for what the app knows about the running system: SIP state, macOS version profiles,
//  the "Move left/right a space" shortcut settings and the list of missing requirements.
//

import XCTest
import SwiftUI
@testable import TilingBud

@MainActor
final class MacOSCompatibilityTests: XCTestCase {

    // MARK: - SIP

    func testSystemIntegrityClassification() {
        XCTAssertEqual(SystemIntegrity.from(flags: nil), .unknown)
        XCTAssertEqual(SystemIntegrity.from(flags: 0), .enabled)
        XCTAssertEqual(SystemIntegrity.from(flags: SystemIntegrity.disabledByCsrutil), .disabled)
        XCTAssertEqual(SystemIntegrity.from(flags: SystemIntegrity.disabledByCsrutil | 0x200), .disabled)
        XCTAssertEqual(SystemIntegrity.from(flags: 0x46), .custom(flags: 0x46))
        XCTAssertEqual(SystemIntegrity.custom(flags: 0x46).description, "custom (0x46)")
        XCTAssertEqual(SystemIntegrity.enabled.description, "on")
    }

    // MARK: - Version profiles

    func testVersionProfileForKnownRangePatchReleaseAndFutureVersion() {
        XCTAssertEqual(MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 0)).name, "macOS 26")
        XCTAssertEqual(
            MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2, build: "25G83")).moveStrategyOrder,
            [.bridgedOperation, .dragDuringSwitch], "the bridged operation moves windows on 26.6.2 with SIP on")
        XCTAssertEqual(MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 3)), .standard)
        XCTAssertEqual(MacOSVersionProfile.profile(for: MacOSVersion(major: 31, minor: 4, patch: 1)), .standard)
    }

    func testTheDragComesFirstFrom27Point3() {
        let order = { (version: MacOSVersion) in MacOSVersionProfile.profile(for: version).moveStrategyOrder }
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 0, patch: 1)), [.bridgedOperation, .dragDuringSwitch])
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 2, patch: 1)), [.bridgedOperation, .dragDuringSwitch])
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 3)), [.dragDuringSwitch, .bridgedOperation],
                       "27.3 rejects the bridged move from other apps")
        XCTAssertEqual(order(MacOSVersion(major: 28, minor: 0)), [.dragDuringSwitch, .bridgedOperation],
                       "a future version as the newest known")
    }

    func testProfilesCarryTheSwipePayloadAndDragParameters() {
        let macOS26 = MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2))
        XCTAssertFalse(macOS26.swipeCarriesIOHIDPayload)
        XCTAssertTrue(MacOSVersionProfile.standard.swipeCarriesIOHIDPayload)
        XCTAssertEqual(MacOSVersionProfile.standard.heldSwitchOrder, [.desktopShortcut, .stepShortcuts])
        XCTAssertEqual(macOS26.dragTiming, .standard)
    }

    func testTheSwipeComesFirstOnlyWhereItWasMeasuredFast() {
        let macOS26 = MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2))
        XCTAssertEqual(MacOSVersionProfile.standard.spaceSwitchOrder, [.dockSwipe, .windowFocus, .helperWindow, .desktopShortcut])
        XCTAssertTrue(MacOSVersionProfile.standard.switchesBySwipeFirst)
        XCTAssertEqual(macOS26.spaceSwitchOrder.first, .windowFocus)
        XCTAssertFalse(macOS26.switchesBySwipeFirst)
        for profile in MacOSVersionProfile.known + [.standard] {
            XCTAssertEqual(Set(profile.spaceSwitchOrder), Set(SpaceSwitchMechanism.allCases), profile.name)
        }
    }

    func testThePermissionDialogComesFirstUpTo27Point2() {
        let order = { (version: MacOSVersion) in MacOSVersionProfile.profile(for: version).permissionRequestOrder }
        XCTAssertEqual(order(MacOSVersion(major: 26, minor: 6, patch: 2)), [.systemDialog, .guidedGrant])
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 0, patch: 1)), [.systemDialog, .guidedGrant])
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 2, patch: 1)), [.systemDialog, .guidedGrant])
        XCTAssertEqual(order(MacOSVersion(major: 27, minor: 3)), [.guidedGrant, .systemDialog], "27.3 shows no dialog")
        XCTAssertEqual(order(MacOSVersion(major: 28, minor: 0)), [.guidedGrant, .systemDialog], "a future version as the newest known")
        for profile in MacOSVersionProfile.known + [.standard] {
            XCTAssertEqual(Set(profile.permissionRequestOrder), Set(PermissionRequestMechanism.allCases), profile.name)
        }
    }

    func testTheListNameFollowsTheVersion() {
        let list = { (version: MacOSVersion) in MacOSVersionProfile.profile(for: version).accessibilityList }
        XCTAssertEqual(list(MacOSVersion(major: 26, minor: 6, patch: 2)), .accessibility)
        XCTAssertEqual(list(MacOSVersion(major: 27, minor: 0, patch: 1)), .deviceControlAndDataAccess)
        XCTAssertEqual(list(MacOSVersion(major: 27, minor: 3)), .systemAndAppProtectionOverride)
        XCTAssertEqual(list(MacOSVersion(major: 28, minor: 0)), .systemAndAppProtectionOverride, "a future version as the newest known")
    }

    func testTheRangeUpTo27Point2DiffersFromTheDefaultOnlyInPermissionsAndMoveOrder() {
        let early27 = MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 0, patch: 1))
        XCTAssertEqual(early27.moveStrategyOrder, MacOSVersionProfile.standard.moveStrategyOrder.reversed())
        XCTAssertEqual(early27.swipeCarriesIOHIDPayload, MacOSVersionProfile.standard.swipeCarriesIOHIDPayload)
        XCTAssertEqual(early27.dragTiming, MacOSVersionProfile.standard.dragTiming)
        XCTAssertEqual(early27.heldSwitchOrder, MacOSVersionProfile.standard.heldSwitchOrder)
        XCTAssertEqual(early27.spaceSwitchOrder, MacOSVersionProfile.standard.spaceSwitchOrder)
    }

    func testEveryProfileKeepsEveryStrategy() {
        // A profile only orders strategies; dropping one would decide by version instead of by behavior. The process
        // assignment moves whole apps and is never part of the order.
        for profile in MacOSVersionProfile.known + [.standard] {
            XCTAssertEqual(Set(profile.moveStrategyOrder), Set(WindowMoveStrategyKind.singleWindowKinds), profile.name)
        }
    }

    func testVersionDescriptionAndOrder() {
        XCTAssertEqual(MacOSVersion(major: 26, minor: 6, patch: 2, build: "25G83").description, "26.6.2 (25G83)")
        XCTAssertLessThan(MacOSVersion(major: 26, minor: 6, patch: 1), MacOSVersion(major: 26, minor: 6, patch: 2))
        XCTAssertNotNil(MacOSVersion.current.build, "kern.osversion is readable")
    }

    // MARK: - Space step shortcuts

    func testSpaceStepShortcutDefaultsWhenTheEntryIsMissing() {
        XCTAssertEqual(SymbolicHotKeys.spaceStepShortcut(.right, in: [:]), SymbolicHotKeys.SpaceStep.right.defaultShortcut)
        XCTAssertEqual(SymbolicHotKeys.SpaceStep.left.defaultShortcut.keyCode, 123)
    }

    func testSpaceStepShortcutDisabledOrCustomized() {
        let disabled: [String: Any] = ["81": ["enabled": false, "value": ["parameters": [65535, 124, 8650752]]]]
        XCTAssertNil(SymbolicHotKeys.spaceStepShortcut(.right, in: disabled))
        XCTAssertNotNil(SymbolicHotKeys.spaceStepShortcut(.left, in: disabled))

        let custom: [String: Any] = ["79": ["enabled": true, "value": ["parameters": [65535, 0, 0x100000]]]]
        XCTAssertEqual(SymbolicHotKeys.spaceStepShortcut(.left, in: custom), SymbolicHotKeys.Shortcut(keyCode: 0, modifiers: 0x100000))
    }

    // MARK: - Requirements

    private let needs: [SystemRequirements.Need] = [
        .init(requirement: .permission(.accessibility), feature: "Tile windows", isRequired: true),
        .init(requirement: .permission(.screenRecording), feature: "Window titles", isRequired: false),
        .init(requirement: .permission(.accessibility), feature: "Move windows to other spaces", isRequired: true),
        .init(requirement: .systemShortcut(id: 81), feature: "Move windows to other spaces", isRequired: true)
    ]

    func testAccessibilityMissingListsEveryDependentFeature() {
        let missing = SystemRequirements.missing(from: needs) { $0 != .permission(.accessibility) }
        XCTAssertEqual(missing, [RequirementStatus(
            requirement: .permission(.accessibility), isMet: false, isRequired: true,
            dependentFeatures: ["Tile windows", "Move windows to other spaces"])])
    }

    func testDisabledShortcutIsRequiredForMove() {
        let missing = SystemRequirements.missing(from: needs) { $0 != .systemShortcut(id: 81) }
        XCTAssertEqual(missing.map(\.requirement), [.systemShortcut(id: 81)])
        XCTAssertEqual(missing.first?.isRequired, true)
        XCTAssertTrue(missing.first?.requirement.displayName.contains("Move right a space") ?? false)
    }

    func testOnlyScreenRecordingMissingIsOptional() {
        let missing = SystemRequirements.missing(from: needs) { $0 != .permission(.screenRecording) }
        XCTAssertEqual(missing.map(\.isRequired), [false])
    }

    func testRequiredRequirementsComeFirst() {
        let missing = SystemRequirements.missing(from: needs) { _ in false }
        XCTAssertEqual(missing.map(\.requirement),
                       [.permission(.accessibility), .systemShortcut(id: 81), .permission(.screenRecording)])
    }

    func testRecommendedSettingsAreNeverRequired() {
        let recommendations = SystemRequirements.fixedNeeds.filter { $0.requirement.isRecommendation }
        XCTAssertEqual(Set(recommendations.map(\.requirement)), Set(SystemSetting.allCases.map { .systemSetting($0) } + [.currentCommandLineTool]))
        XCTAssertTrue(recommendations.allSatisfy { !$0.isRequired })

        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isScreenRecordingGranted: { true }, probeAccessibility: { .working },
            promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        var fixedOrder = false   // every recommended setting, F keys included
        let model = RequirementsModel(
            permissions: monitor, needs: { SystemRequirements.fixedNeeds },
            isShortcutEnabled: { _ in true }, isSettingSet: { _ in fixedOrder })
        XCTAssertFalse(model.requiredMissing, "a recommendation never counts as missing requirement")
        XCTAssertEqual(model.missing.map(\.requirement), [.systemSetting(.fixedSpaceOrder), .systemSetting(.standardFunctionKeys), .systemSetting(.dockHidden)])
        fixedOrder = true
        model.refresh()
        XCTAssertTrue(model.missing.isEmpty)

        model.isCommandLineToolCurrent = false
        XCTAssertEqual(model.missing.map(\.requirement), [.currentCommandLineTool], "an outdated tilingbud is shown")
        XCTAssertFalse(model.requiredMissing)
    }

    /// The Dock's and the space order's preferences as macOS stores them: a Boolean, a number, or missing
    func testABooleanPreferenceIsReadWithItsDefaultWhenMissing() {
        XCTAssertTrue(SystemSetting.isOn(true as CFBoolean, whenMissing: false))
        XCTAssertTrue(SystemSetting.isOn(NSNumber(value: 1), whenMissing: false))
        XCTAssertFalse(SystemSetting.isOn(NSNumber(value: 0), whenMissing: true))
        XCTAssertFalse(SystemSetting.isOn(nil, whenMissing: false), "a Dock without autohide is shown")
        XCTAssertTrue(SystemSetting.isOn(nil, whenMissing: true), "spaces without mru-spaces rearrange")
    }

    func testTheRowSwipeRecommendsAFingerCountMacOSLeavesFree() {
        let requirement = SystemRequirement.swipeFingersFree(4)
        XCTAssertTrue(requirement.isRecommendation)
        XCTAssertNotNil(requirement.settingsURL)
        XCTAssertEqual(requirement.displayName, "Swiping with 4 fingers left to TilingBud")
        let statuses = SystemRequirements.statuses(from: [.init(requirement: requirement, feature: "Scroll rows by swipe", isRequired: false)]) { _ in false }
        XCTAssertEqual(statuses.map(\.isRequired), [false])
        XCTAssertEqual(statuses.first?.dependentFeatures, ["Scroll rows by swipe"])
    }

    func testStatusesListMetRequirementsToo() {
        let statuses = SystemRequirements.statuses(from: needs) { $0 == .permission(.accessibility) }
        XCTAssertEqual(statuses.map(\.isMet), [true, false, false])
        XCTAssertEqual(statuses.first?.dependentFeatures, ["Tile windows", "Move windows to other spaces"])
    }

    func testEveryRequirementPointsToSystemSettings() {
        let all: [SystemRequirement] = Permission.allCases.map { .permission($0) } + [.systemShortcut(id: 79)]
            + SystemSetting.allCases.map { .systemSetting($0) }
        for requirement in all {
            XCTAssertNotNil(requirement.settingsURL, requirement.displayName)
            XCTAssertFalse(requirement.instructions.isEmpty)
        }
    }

    /// No text promises a dialog where the guided grant comes first
    func testInstructionsNameTheListAndTheWayOfAsking() {
        let tahoe = MacOSVersionProfile.profile(for: MacOSVersion(major: 26, minor: 6, patch: 2))
        let early27 = MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 0, patch: 1))
        let late27 = MacOSVersionProfile.profile(for: MacOSVersion(major: 27, minor: 3))
        let accessibility = SystemRequirement.permission(.accessibility)
        XCTAssertEqual(accessibility.instructions(on: tahoe),
                       "Privacy & Security > \"Accessibility\": TilingBud has to be on. Click Request Access and macOS shows its dialog.")
        XCTAssertTrue(accessibility.instructions(on: early27).contains("\"Device Control and Data Access\""))
        XCTAssertTrue(accessibility.instructions(on: early27).contains("macOS shows its dialog"))
        XCTAssertEqual(accessibility.instructions(on: late27),
                       "Privacy & Security > \"System & App Protection Override\": TilingBud has to be listed with \"Override System Protections\". Click Request Access: System Settings opens and TilingBud shows you the steps.")
        let screenRecording = SystemRequirement.permission(.screenRecording).instructions(on: late27)
        XCTAssertTrue(screenRecording.contains("\"Screen & System Audio Recording\""), screenRecording)
        XCTAssertFalse(screenRecording.contains("dialog"), screenRecording)
        XCTAssertEqual(SystemRequirement.permission(.inputMonitoring).instructions(on: late27),
                       "Privacy & Security > \"Input Monitoring\": TilingBud has to be on.", "it cannot be requested")
    }

    func testAPermissionForSomeAppsIsMetButLimited() {
        let statuses = SystemRequirements.statuses(from: needs, isLimited: { $0 == .permission(.accessibility) }) {
            $0 != .systemShortcut(id: 81)
        }
        XCTAssertEqual(statuses.map(\.isLimited), [true, false, false])
        XCTAssertEqual(statuses.map(\.needsAttention), [true, true, false])
        let missing = SystemRequirements.statuses(from: needs, isLimited: { _ in true }) { _ in false }
        XCTAssertFalse(missing.contains(where: \.isLimited), "a missing permission is missing, not limited")
    }

    // MARK: - Requirements model

    func testModelShowsAccessibilityForSomeAppsAsLimited() {
        var allApps: Bool? = false
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { true }, isAccessibilityGrantedForAllApps: { allApps },
            isScreenRecordingGranted: { true }, probeAccessibility: { .working },
            promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let model = RequirementsModel(permissions: monitor, needs: { self.needs }, isShortcutEnabled: { _ in true })
        XCTAssertFalse(model.requiredMissing, "features keep working for the chosen apps")
        XCTAssertTrue(model.hasLimited)
        XCTAssertEqual(model.statuses.filter(\.needsAttention).map(\.requirement), [.permission(.accessibility)])
        XCTAssertFalse(model.statuses.first { $0.requirement == .permission(.screenRecording) }?.isLimited ?? true)

        allApps = true
        model.refresh()
        XCTAssertFalse(model.hasLimited, "Override System Protections is a full grant")
        allApps = nil
        model.refresh()
        XCTAssertFalse(model.hasLimited, "where macOS cannot tell, a grant counts as full")
    }

    func testModelFollowsPermissionGrantsAndShortcutChanges() {
        var accessibility = false
        var shortcutEnabled = true
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { accessibility },
            isScreenRecordingGranted: { true },
            probeAccessibility: { .working },
            promptForAccessibility: {},
            promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let model = RequirementsModel(permissions: monitor, needs: { self.needs }, isShortcutEnabled: { _ in shortcutEnabled })
        XCTAssertTrue(model.requiredMissing)
        XCTAssertEqual(model.missing.map(\.requirement), [.permission(.accessibility)])

        accessibility = true
        monitor.refresh()
        model.refresh()
        XCTAssertFalse(model.requiredMissing)
        XCTAssertTrue(model.missing.isEmpty)

        shortcutEnabled = false
        model.refresh()
        XCTAssertEqual(model.missing.map(\.requirement), [.systemShortcut(id: 81)])
    }

    func testShortcutEnabledCoversSpaceStepsAndDesktopShortcuts() {
        let settings: [String: Any] = [
            "81": ["enabled": false],
            "119": ["enabled": true, "value": ["parameters": [65535, 19, 262144]]]
        ]
        XCTAssertTrue(SymbolicHotKeys.isShortcutEnabled(id: 79, in: settings), "missing entry: default, enabled")
        XCTAssertFalse(SymbolicHotKeys.isShortcutEnabled(id: 81, in: settings))
        XCTAssertTrue(SymbolicHotKeys.isShortcutEnabled(id: 119, in: settings), "Desktop 2")
        XCTAssertFalse(SymbolicHotKeys.isShortcutEnabled(id: 118, in: settings), "Desktop 1 not set")
    }

    // MARK: - Overview window content

    func testOverviewRendersRequiredAndOptionalItems() {
        var accessibility = false
        let monitor = PermissionMonitor(system: PermissionMonitor.System(
            isAccessibilityGranted: { accessibility },
            isScreenRecordingGranted: { false },
            probeAccessibility: { .working },
            promptForAccessibility: {},
            promptForScreenRecording: {}, resetAccessibilityEntry: { true }))
        let model = RequirementsModel(permissions: monitor, needs: { self.needs }, isShortcutEnabled: { _ in false })
        let host = NSHostingView(rootView: RequirementsOverviewView(model: model, permissions: monitor))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 600)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, 200, "one row per missing requirement")

        accessibility = true
        monitor.refresh()
        model.refresh()
        let optionalOnly = NSHostingView(rootView: RequirementsOverviewView(model: model, permissions: monitor))
        optionalOnly.layoutSubtreeIfNeeded()
        XCTAssertLessThan(optionalOnly.fittingSize.height, host.fittingSize.height)
    }
}
