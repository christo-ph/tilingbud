// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionMonitorTests.swift
//  TilingBudTests
//
//  Tests permission tracking with injected system answers.
//

import XCTest
import Combine
@testable import TilingBud

@MainActor
final class PermissionMonitorTests: XCTestCase {

    private final class FakeSystem {
        var accessibility = false
        var allApps: Bool? = nil
        var screenRecording = false
        var probe: PermissionMonitor.AccessibilityProbeResult = .working
        var prompts = 0
        var screenRecordingPrompts = 0
        var resets = 0
        var openedLists: [Permission] = []
        var system: PermissionMonitor.System {
            PermissionMonitor.System(
                isAccessibilityGranted: { self.accessibility },
                isAccessibilityGrantedForAllApps: { self.allApps },
                isScreenRecordingGranted: { self.screenRecording },
                probeAccessibility: { self.probe },
                promptForAccessibility: { self.prompts += 1 },
                promptForScreenRecording: { self.screenRecordingPrompts += 1 },
                resetAccessibilityEntry: { self.resets += 1; return true },
                openList: { self.openedLists.append($0) })
        }
    }

    /// A window list that shows a new dialog window of a system program on every read after the first, or never
    private static func watch(dialogAppears: Bool) -> PermissionDialogWatch {
        let reads = Reads()
        return PermissionDialogWatch(
            windows: {
                let count = reads.next()
                let before = [PermissionDialogWatch.ListedWindow(id: 1, pid: 10)]
                return dialogAppears && count > 0 ? before + [.init(id: 100 + count, pid: 20)] : before
            },
            programPath: { $0 == 20 ? "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter" : "/Applications/Other.app/Contents/MacOS/Other" },
            interval: .milliseconds(1), timeout: .milliseconds(30))
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
    }

    private func monitor(_ fake: FakeSystem, order: [PermissionRequestMechanism], dialogAppears: Bool,
                         center: NotificationCenter = NotificationCenter()) -> PermissionMonitor {
        PermissionMonitor(system: fake.system, dialogWatch: Self.watch(dialogAppears: dialogAppears),
                          requestOrder: order, distributedCenter: center)
    }

    func testInitialStateMirrorsSystem() {
        let fake = FakeSystem()
        fake.screenRecording = true
        let monitor = PermissionMonitor(system: fake.system)
        XCTAssertFalse(monitor.accessibilityGranted)
        XCTAssertTrue(monitor.screenRecordingGranted)
    }

    func testGrantAfterStartIsPublishedOnRefresh() {
        let fake = FakeSystem()
        let monitor = PermissionMonitor(system: fake.system)
        var values: [Bool] = []
        let cancellable = monitor.$accessibilityGranted.sink { values.append($0) }

        fake.accessibility = true
        monitor.refresh()
        monitor.refresh()

        XCTAssertEqual(values, [false, true], "one change, published once, no restart needed")
        cancellable.cancel()
    }

    func testRevocationIsPublishedToo() {
        let fake = FakeSystem()
        fake.accessibility = true
        let monitor = PermissionMonitor(system: fake.system)
        fake.accessibility = false
        monitor.refresh()
        XCTAssertFalse(monitor.accessibilityGranted)
    }

    func testCreatingTheMonitorNeverShowsASystemPrompt() {
        let fake = FakeSystem()
        _ = PermissionMonitor(system: fake.system)
        XCTAssertEqual(fake.prompts, 0)
        XCTAssertEqual(fake.screenRecordingPrompts, 0)
    }

    func testRequestShowsTheSystemPromptForTheRequestedPermissionOnly() async {
        let fake = FakeSystem()
        let monitor = monitor(fake, order: [.systemDialog, .guidedGrant], dialogAppears: true)
        var guides: [Permission] = []
        monitor.showGuide = { guides.append($0) }
        let accessibility = await monitor.request(.accessibility)
        XCTAssertEqual(accessibility, .systemPromptShown)
        XCTAssertEqual(fake.prompts, 1)
        XCTAssertEqual(fake.screenRecordingPrompts, 0)
        let screenRecording = await monitor.request(.screenRecording)
        XCTAssertEqual(screenRecording, .systemPromptShown)
        XCTAssertEqual(fake.screenRecordingPrompts, 1)
        XCTAssertEqual(guides, [], "no guide panel when the dialog shows")
        XCTAssertEqual(fake.openedLists, [])
    }

    func testGuidedGrantFirstOpensTheListAndTheGuideWithoutTheDialog() async {
        let fake = FakeSystem()
        let monitor = monitor(fake, order: [.guidedGrant, .systemDialog], dialogAppears: true)
        var guides: [Permission] = []
        monitor.showGuide = { guides.append($0) }
        let outcome = await monitor.request(.screenRecording)
        XCTAssertEqual(outcome, .guidedGrantStarted)
        XCTAssertEqual(fake.screenRecordingPrompts, 0, "nobody waits for a dialog that does not come")
        XCTAssertEqual(fake.openedLists, [.screenRecording])
        XCTAssertEqual(guides, [.screenRecording])
    }

    func testDialogWithoutAWindowIsDroppedAndTheGuidedGrantFollows() async {
        let fake = FakeSystem()
        let monitor = monitor(fake, order: [.systemDialog, .guidedGrant], dialogAppears: false)
        var guides: [Permission] = []
        monitor.showGuide = { guides.append($0) }
        let first = await monitor.request(.accessibility)
        XCTAssertEqual(first, .guidedGrantStarted, "no second click needed")
        XCTAssertEqual(fake.prompts, 1)
        XCTAssertEqual(monitor.droppedMechanisms, [.systemDialog])
        XCTAssertEqual(guides, [.accessibility])

        let later = await monitor.request(.screenRecording)
        XCTAssertEqual(later, .guidedGrantStarted)
        XCTAssertEqual(fake.screenRecordingPrompts, 0, "dropped for the rest of the session")
        XCTAssertEqual(fake.openedLists, [.accessibility, .screenRecording])
    }

    func testAnOrderWithoutTheGuidedGrantStillEndsThere() async {
        let fake = FakeSystem()
        let monitor = monitor(fake, order: [.systemDialog], dialogAppears: false)
        let outcome = await monitor.request(.accessibility)
        XCTAssertEqual(outcome, .guidedGrantStarted)
    }

    func testGuidedGrantPollsForAPermissionOtherThanAccessibility() async throws {
        let fake = FakeSystem()
        fake.accessibility = true
        let monitor = monitor(fake, order: [.guidedGrant], dialogAppears: false)
        monitor.startPolling(missingInterval: 0.02)
        XCTAssertFalse(monitor.isPolling, "nothing polls while Accessibility works")
        _ = await monitor.request(.screenRecording)
        XCTAssertTrue(monitor.isPolling, "polled so the guide panel closes when the grant arrives")
        fake.screenRecording = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(monitor.screenRecordingGranted)
        XCTAssertFalse(monitor.isPolling, "and not after it arrived")
        monitor.stopPolling()
    }

    func testResetRemovesTheEntryAndRereadsTheState() {
        let fake = FakeSystem()
        let monitor = PermissionMonitor(system: fake.system)
        XCTAssertTrue(monitor.resetAccessibilityEntry())
        XCTAssertEqual(fake.resets, 1)
        XCTAssertEqual(fake.prompts, 0, "the reset does not ask by itself")
    }

    func testNoPromptWhenAlreadyGranted() async {
        let fake = FakeSystem()
        fake.accessibility = true
        fake.screenRecording = true
        let monitor = PermissionMonitor(system: fake.system)
        let accessibility = await monitor.request(.accessibility)
        let screenRecording = await monitor.request(.screenRecording)
        XCTAssertEqual(accessibility, .alreadyGranted)
        XCTAssertEqual(screenRecording, .alreadyGranted)
        XCTAssertEqual(fake.prompts + fake.screenRecordingPrompts, 0)
        XCTAssertEqual(fake.openedLists, [])
    }

    func testTrustedButRefusedByMacOSIsReportedAsStaleNotGranted() async {
        let fake = FakeSystem()
        fake.accessibility = true          // the list says "allowed" ...
        fake.probe = .disabled             // ... but a real call is refused
        let monitor = PermissionMonitor(system: fake.system)
        XCTAssertFalse(monitor.accessibilityGranted)
        XCTAssertTrue(monitor.accessibilityStale)
        XCTAssertNotNil(monitor.error(requiring: .accessibility))
        XCTAssertEqual(monitor.accessibilityScope, .none)
        let outcome = await monitor.request(.accessibility)
        XCTAssertEqual(outcome, .openSettingsInstead, "the system prompt would not help for a stale entry")
        XCTAssertEqual(fake.prompts, 0)
    }

    func testStaleEntryRecoversWhenTheCallWorksAgain() {
        let fake = FakeSystem()
        fake.accessibility = true
        fake.probe = .disabled
        let monitor = PermissionMonitor(system: fake.system)
        fake.probe = .working
        monitor.refresh()
        XCTAssertTrue(monitor.accessibilityGranted)
        XCTAssertFalse(monitor.accessibilityStale)
    }

    func testInconclusiveProbeTrustsTheSystemAnswer() {
        let fake = FakeSystem()
        fake.accessibility = true
        fake.probe = .inconclusive
        XCTAssertTrue(PermissionMonitor(system: fake.system).accessibilityGranted)
    }

    func testScopeTellsAFullGrantFromOneForSomeApps() {
        let fake = FakeSystem()
        let monitor = PermissionMonitor(system: fake.system)
        XCTAssertEqual(monitor.accessibilityScope, .none)

        fake.accessibility = true
        fake.allApps = false
        monitor.refresh()
        XCTAssertEqual(monitor.accessibilityScope, .some)
        XCTAssertTrue(monitor.accessibilityGranted, "features keep working for the chosen apps")
        XCTAssertNil(monitor.error(requiring: .accessibility))

        fake.allApps = true
        monitor.refresh()
        XCTAssertEqual(monitor.accessibilityScope, .all)
    }

    func testScopeCountsAsFullWhereMacOSCannotTell() {
        let fake = FakeSystem()
        fake.accessibility = true
        fake.allApps = nil
        XCTAssertEqual(PermissionMonitor(system: fake.system).accessibilityScope, .all)
    }

    func testScopeForSomeAppsNeedsPlainTrustAsWell() {
        let fake = FakeSystem()
        fake.allApps = false
        let monitor = PermissionMonitor(system: fake.system)
        XCTAssertEqual(monitor.accessibilityScope, .none)
        XCTAssertFalse(monitor.accessibilityGranted)
    }

    func testTheAccessibilityNotificationRefreshesWithoutPolling() {
        let fake = FakeSystem()
        fake.accessibility = true
        let center = NotificationCenter()
        let monitor = monitor(fake, order: [.guidedGrant], dialogAppears: false, center: center)
        monitor.startPolling(missingInterval: 60)
        XCTAssertFalse(monitor.isPolling, "no timer while everything needed is granted")

        fake.allApps = false
        center.post(name: PermissionMonitor.accessibilityChanged, object: nil)
        XCTAssertEqual(monitor.accessibilityScope, .some)
        XCTAssertFalse(monitor.isPolling)

        fake.accessibility = false
        center.post(name: PermissionMonitor.accessibilityChanged, object: nil)
        XCTAssertFalse(monitor.accessibilityGranted, "a revocation is noticed at once")
        XCTAssertTrue(monitor.isPolling, "and polled again while it is missing")
        monitor.stopPolling()

        fake.accessibility = true
        center.post(name: PermissionMonitor.accessibilityChanged, object: nil)
        XCTAssertFalse(monitor.accessibilityGranted, "not observed after stopping")
    }

    func testErrorRequiringMissingPermission() {
        let fake = FakeSystem()
        let monitor = PermissionMonitor(system: fake.system)
        guard case .permissionDenied(.accessibility)? = monitor.error(requiring: .accessibility) else {
            return XCTFail("expected a permission error")
        }
        fake.accessibility = true
        monitor.refresh()
        XCTAssertNil(monitor.error(requiring: .accessibility))
    }

    func testPollingPicksUpAGrant() async throws {
        let fake = FakeSystem()
        let monitor = PermissionMonitor(system: fake.system)
        monitor.startPolling(missingInterval: 0.05)
        XCTAssertTrue(monitor.isPolling)
        fake.accessibility = true
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(monitor.accessibilityGranted)
        XCTAssertFalse(monitor.isPolling, "once Accessibility works nothing polls")

        fake.accessibility = false
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(monitor.accessibilityGranted, "not read again on a timer")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(monitor.accessibilityGranted, "read again when TilingBud becomes active")
        XCTAssertTrue(monitor.isPolling, "and polled again while it is missing")
        monitor.stopPolling()
    }
}
