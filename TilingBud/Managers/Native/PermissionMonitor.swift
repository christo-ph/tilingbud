// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionMonitor.swift
//  TilingBud
//
//  Tracks the system permissions the app depends on. Accessibility is required for
//  window control; Screen Recording is optional (titles of other apps' windows).
//  Permissions can be granted while the app runs, so they are read again on the system's
//  notification and by polling while one is missing, and changes are published, which lets
//  dependent features switch on without a restart. A request uses the system dialog or the
//  guided grant (System Settings with TilingBud's guide panel), in the version profile's
//  order; the dialog counts only when its window appears.
//

import Foundation
import ApplicationServices
import CoreGraphics
import Combine
import os
import AppKit

@MainActor
final class PermissionMonitor: ObservableObject {

    /// Result of trying a real Accessibility call.
    enum AccessibilityProbeResult {
        /// The call worked
        case working
        /// macOS refuses Accessibility for this process
        case disabled
        /// The call failed for another reason (e.g. nothing to read); says nothing about permission
        case inconclusive
    }

    /// For which apps TilingBud may use Accessibility.
    enum AccessibilityScope: Equatable {
        /// Every app ("Override System Protections"), or macOS cannot tell a limited grant apart
        case all
        /// Only the apps chosen under "Choose Apps": windows of the others cannot be arranged
        case some
        /// Not granted, or the grant is not honored (stale entry)
        case none
    }

    /// Reads and requests permissions. Injected so tests control the system's answers.
    struct System {
        var isAccessibilityGranted: () -> Bool
        /// Whether control is granted for every app; nil when macOS cannot tell (no limited grant there)
        var isAccessibilityGrantedForAllApps: () -> Bool? = { nil }
        var isScreenRecordingGranted: () -> Bool
        /// Tries a real Accessibility call. `AXIsProcessTrusted` can say "yes" for an entry that
        /// macOS does not actually honor (a grant made for an earlier signature of the app).
        var probeAccessibility: () -> AccessibilityProbeResult
        /// Shows the system's Accessibility prompt (which also lists the app in Privacy settings)
        var promptForAccessibility: () -> Void
        /// Shows the system's Screen Recording prompt (which also lists the app in Privacy settings)
        var promptForScreenRecording: () -> Void
        /// Removes this app's Accessibility entry from Privacy settings; true if it worked
        var resetAccessibilityEntry: () -> Bool
        /// Opens the list in System Settings where the permission is given
        var openList: (Permission) -> Void = { _ in }

        static let live = System(
            isAccessibilityGranted: { AXIsProcessTrusted() },
            isAccessibilityGrantedForAllApps: { AccessibilityTargetPrivateAPI.isTrustedForAllApps() },
            isScreenRecordingGranted: { CGPreflightScreenCaptureAccess() },
            probeAccessibility: {
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(
                    AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value)
                switch result {
                case .apiDisabled: return .disabled
                case .success, .noValue, .attributeUnsupported: return .working
                default: return .inconclusive
                }
            },
            promptForAccessibility: {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            },
            promptForScreenRecording: { _ = CGRequestScreenCaptureAccess() },
            resetAccessibilityEntry: {
                // tccutil may reset the entries of the calling user's own apps without admin rights
                guard let bundleID = Bundle.main.bundleIdentifier else { return false }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", "Accessibility", bundleID]
                process.standardOutput = Pipe()
                process.standardError = Pipe()
                do { try process.run() } catch { return false }
                process.waitUntilExit()
                return process.terminationStatus == 0
            },
            openList: { permission in
                if let url = SystemRequirement.permission(permission).settingsURL { NSWorkspace.shared.open(url) }
            })
    }

    static let shared = PermissionMonitor()

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "permissions")
    private static let capabilityLogger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    /// Posted by macOS when an Accessibility grant changes (seen on 27.3 on adding the app and on a full grant)
    static let accessibilityChanged = Notification.Name("com.apple.accessibility.api")

    /// How long after a guided grant a missing permission other than Accessibility is polled for, so the guide panel
    /// closes once it arrives (Screen Recording posts no notification)
    static let guidedGrantPolling: Duration = .seconds(300)

    /// True only if Accessibility is granted and macOS actually honors it.
    @Published private(set) var accessibilityGranted: Bool

    /// True if the system reports the permission as granted but refuses Accessibility calls: the
    /// entry in Privacy settings belongs to an earlier signature of the app and has to be removed
    /// and added again.
    @Published private(set) var accessibilityStale: Bool

    /// For which apps the Accessibility grant holds; `accessibilityGranted` stays true for `.some`, so features keep
    /// working for the chosen apps
    @Published private(set) var accessibilityScope: AccessibilityScope

    @Published private(set) var screenRecordingGranted: Bool

    /// Shows TilingBud's guide panel for a permission while System Settings shows its list; set by the app delegate, so
    /// tests open no window
    var showGuide: (Permission) -> Void = { _ in }

    private let system: System
    private let dialogWatch: PermissionDialogWatch
    private let requestOrder: [PermissionRequestMechanism]
    private let distributedCenter: NotificationCenter
    /// Mechanisms without effect on this system, left out for the rest of the session
    private(set) var droppedMechanisms: Set<PermissionRequestMechanism> = []
    private var verifiedMechanisms: Set<PermissionRequestMechanism> = []
    /// Permissions of a guided grant still awaited, and until when they are polled for
    private var awaited: Set<Permission> = []
    private var awaitedUntil: ContinuousClock.Instant?
    private var timer: Timer?
    /// Set while polling runs
    private var missingInterval: TimeInterval?
    private var observers: [NSObjectProtocol] = []
    private var distributedObserver: NSObjectProtocol?

    /// - Parameters:
    ///   - requestOrder: The order in which request mechanisms are tried; nil takes the running system's profile
    ///   - distributedCenter: Where macOS posts `accessibilityChanged`
    init(system: System? = nil, dialogWatch: PermissionDialogWatch = .live,
         requestOrder: [PermissionRequestMechanism]? = nil,
         distributedCenter: NotificationCenter = DistributedNotificationCenter.default()) {
        let system = system ?? .live
        self.system = system
        self.dialogWatch = dialogWatch
        self.requestOrder = requestOrder ?? MacOSVersionProfile.current.permissionRequestOrder
        self.distributedCenter = distributedCenter
        let accessibility = Self.evaluateAccessibility(system)
        accessibilityGranted = accessibility.granted
        accessibilityStale = accessibility.stale
        accessibilityScope = accessibility.scope
        screenRecordingGranted = system.isScreenRecordingGranted()
    }

    private static func evaluateAccessibility(_ system: System) -> (granted: Bool, stale: Bool, scope: AccessibilityScope) {
        guard system.isAccessibilityGranted() else { return (false, false, .none) }
        switch system.probeAccessibility() {
        case .disabled: return (false, true, .none)
        case .working, .inconclusive:
            // A limited grant needs plain trust as well, checked above; a missing option counts as full
            return (true, false, system.isAccessibilityGrantedForAllApps() == false ? .some : .all)
        }
    }

    /// Whether the permission is currently granted.
    func isGranted(_ permission: Permission) -> Bool {
        switch permission {
        case .accessibility: return accessibilityGranted
        case .screenRecording: return screenRecordingGranted
        case .inputMonitoring: return accessibilityGranted  // covered by Accessibility for the event tap in use
        }
    }

    /// Whether the permission is granted for some apps only ("Choose Apps"); only control of other apps can be limited.
    func isLimitedToSomeApps(_ permission: Permission) -> Bool {
        permission == .accessibility && accessibilityScope == .some
    }

    /// The error an operation should throw if it needs `permission` and it is missing; nil if granted.
    func error(requiring permission: Permission) -> TilingManagerError? {
        isGranted(permission) ? nil : .permissionDenied(permission)
    }

    /// What a request for a permission did.
    enum RequestOutcome: Equatable {
        /// Nothing to do
        case alreadyGranted
        /// macOS showed its dialog
        case systemPromptShown
        /// System Settings shows the list and TilingBud's guide panel the steps
        case guidedGrantStarted
        /// Neither way can help: the user has to fix the entry in System Settings
        case openSettingsInstead
    }

    /// Asks for a permission with the mechanisms of the version profile, in its order. The system dialog counts only when
    /// its window appears within the watch's timeout; otherwise it is dropped for the session and the guided grant
    /// follows without a second click. The app never calls this on its own: only the "Request Access" button of the
    /// requirements window does, after it explained why the permission is needed.
    @discardableResult
    func request(_ permission: Permission) async -> RequestOutcome {
        guard !isGranted(permission) else { return .alreadyGranted }
        // A stale entry already exists; neither the dialog nor "+" replaces it
        if permission != .screenRecording, accessibilityStale { return .openSettingsInstead }
        Self.logger.info("requesting \(permission.rawValue, privacy: .public) permission (user action)")
        for mechanism in requestOrder where !droppedMechanisms.contains(mechanism) {
            switch mechanism {
            case .systemDialog:
                if await requestBySystemDialog(permission) { return .systemPromptShown }
            case .guidedGrant:
                return startGuidedGrant(permission)
            }
        }
        // The guided grant is never dropped; an order without it still ends there
        return startGuidedGrant(permission)
    }

    /// Calls the system's request and watches for its dialog; drops the mechanism when none appears.
    private func requestBySystemDialog(_ permission: Permission) async -> Bool {
        let shown = dialogWatch.shownWindows()
        switch permission {
        case .accessibility, .inputMonitoring: system.promptForAccessibility()
        case .screenRecording: system.promptForScreenRecording()
        }
        if await dialogWatch.dialogAppears(after: shown) {
            if verifiedMechanisms.insert(.systemDialog).inserted {
                Self.capabilityLogger.info("permissionRequest: systemDialog verified on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public)")
            }
            return true
        }
        droppedMechanisms.insert(.systemDialog)
        Self.capabilityLogger.info("permissionRequest: systemDialog failed on macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public): no dialog window appeared for \(permission.rawValue, privacy: .public); guided grant for the rest of the session")
        return false
    }

    /// Opens the permission's list and the guide panel, and polls until the permission arrives.
    private func startGuidedGrant(_ permission: Permission) -> RequestOutcome {
        Self.logger.info("guided grant for \(permission.rawValue, privacy: .public)")
        system.openList(permission)
        showGuide(permission)
        awaited.insert(permission)
        awaitedUntil = ContinuousClock.now.advanced(by: Self.guidedGrantPolling)
        if missingInterval != nil { schedule() }
        return .guidedGrantStarted
    }

    /// Removes TilingBud's own Accessibility entry. An entry made for an earlier build (ad-hoc signed
    /// builds change their signature every time) shows as switched on but does not apply to this one,
    /// and macOS does not replace it on a new request. Only the user triggers this, in the
    /// requirements rows; afterwards "Request Access" creates a fresh entry.
    @discardableResult
    func resetAccessibilityEntry() -> Bool {
        Self.logger.info("resetting the Accessibility entry (user action)")
        let reset = system.resetAccessibilityEntry()
        refresh()
        return reset
    }

    /// Re-reads the permissions and publishes changes.
    func refresh() {
        let accessibility = Self.evaluateAccessibility(system)
        let screenRecording = system.isScreenRecordingGranted()
        if accessibility.granted != accessibilityGranted {
            Self.logger.info("Accessibility permission is now \(accessibility.granted ? "granted" : "not effective", privacy: .public)")
            accessibilityGranted = accessibility.granted
        }
        if accessibility.stale != accessibilityStale {
            if accessibility.stale { Self.logger.info("Accessibility entry is stale (signature changed)") }
            accessibilityStale = accessibility.stale
        }
        if accessibility.scope != accessibilityScope {
            Self.logger.info("Accessibility is now allowed for \(Self.text(of: accessibility.scope), privacy: .public)")
            accessibilityScope = accessibility.scope
        }
        if screenRecording != screenRecordingGranted {
            Self.logger.info("Screen Recording permission is now \(screenRecording ? "granted" : "revoked", privacy: .public)")
            screenRecordingGranted = screenRecording
        }
        awaited = awaited.filter { !isGranted($0) }
    }

    private static func text(of scope: AccessibilityScope) -> String {
        switch scope {
        case .all: "all apps"
        case .some: "some apps"
        case .none: "no app"
        }
    }

    /// Opens the Accessibility list in Privacy & Security.
    static func openAccessibilitySettings() {
        if let url = SystemSettingsLink.accessibility {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens the Privacy & Security pane of System Settings.
    static func openPrivacySettings() {
        if let url = SystemSettingsLink.privacy {
            NSWorkspace.shared.open(url)
        }
    }

    /// Polls so a grant takes effect without a restart: every `missingInterval` while Accessibility is missing, and not
    /// at all once it works (each read is a request to the system's privacy service).
    /// After a guided grant a permission still missing is polled for as well, for
    /// `guidedGrantPolling`. A granted permission is read again on macOS's notification about Accessibility changes,
    /// when TilingBud becomes active and when the Mac wakes, and polling starts again if it was revoked. The
    /// requirements window and Settings re-read the permissions on their own every second while they are open.
    func startPolling(missingInterval: TimeInterval = 1) {
        self.missingInterval = missingInterval
        if observers.isEmpty {
            let recheck: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.schedule()
                }
            }
            observers = [
                NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                       queue: .main, using: recheck),
                NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                  queue: .main, using: recheck)
            ]
            distributedObserver = distributedCenter.addObserver(forName: Self.accessibilityChanged, object: nil,
                                                                queue: .main, using: recheck)
        }
        schedule()
    }

    /// Whether the timer runs (for tests)
    var isPolling: Bool { timer != nil }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let missingInterval, !accessibilityGranted || awaitsGuidedGrant else { return }
        let timer = Timer(timeInterval: missingInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.schedule()
            }
        }
        timer.tolerance = missingInterval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A permission of a guided grant is still missing and its polling time has not run out
    private var awaitsGuidedGrant: Bool {
        guard let awaitedUntil, ContinuousClock.now < awaitedUntil else { return false }
        return awaited.contains { !isGranted($0) }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        missingInterval = nil
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        if let distributedObserver { distributedCenter.removeObserver(distributedObserver) }
        distributedObserver = nil
    }
}
