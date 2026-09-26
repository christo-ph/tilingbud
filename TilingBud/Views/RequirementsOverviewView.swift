// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RequirementsOverviewView.swift
//  TilingBud
//
//  TilingBud's own window for permissions and system settings: it lists what is missing, why
//  TilingBud needs it, which features depend on it, whether it is required or optional, and
//  offers "Request Access" and "Open Settings". It updates while open. At launch it opens when
//  something required is missing; the menu opens it at any time. macOS shows its permission
//  dialog, or System Settings opens with TilingBud's guide panel, only after the user clicked
//  "Request Access" here.
//

import SwiftUI
import AppKit
import Combine

@MainActor
final class RequirementsModel: ObservableObject {
    @Published private(set) var statuses: [RequirementStatus] = []

    /// The requirements that are not met, required ones first
    var missing: [RequirementStatus] { statuses.filter { !$0.isMet } }

    let permissions: PermissionMonitor
    private let needs: () -> [SystemRequirements.Need]
    private let isShortcutEnabled: (Int) -> Bool
    private let isSettingSet: (SystemSetting) -> Bool
    /// Whether the `tilingbud` on the PATH fits this app; checked at launch and after installing, as it runs a program
    var isCommandLineToolCurrent = true {
        didSet { refresh() }
    }
    /// Links the command to this app (the menu's "Install Command Line Tool…")
    var updateCommandLineTool: () -> Void = {}
    /// Switches "Automatically hide and show the Dock" on (`DockState.hide`)
    var hideDock: () -> Void = {}
    private var observation: AnyCancellable?
    private var timer: Timer?

    /// Views that currently show the requirements (welcome window, Settings); polling runs while any does
    private var watchers = 0

    /// - Parameters:
    ///   - permissions: Permission state, re-read with every refresh
    ///   - needs: The backend's needs per feature, read on every refresh (they change when a move strategy fails)
    ///   - isShortcutEnabled: Whether a system shortcut is enabled; injected so tests control it
    ///   - isSettingSet: Whether a recommended system setting is set; injected so tests control it
    init(permissions: PermissionMonitor,
         needs: @escaping () -> [SystemRequirements.Need],
         isShortcutEnabled: @escaping (Int) -> Bool = { SymbolicHotKeys.isShortcutEnabled(id: $0, in: SymbolicHotKeys.systemSettings()) },
         isSettingSet: @escaping (SystemSetting) -> Bool = { $0.isSet }) {
        self.permissions = permissions
        self.needs = needs
        self.isShortcutEnabled = isShortcutEnabled
        self.isSettingSet = isSettingSet
        refresh()
        observation = permissions.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// True if a feature cannot work until the user acts.
    var requiredMissing: Bool { missing.contains(where: \.isRequired) }

    /// True if a permission holds for some apps only
    var hasLimited: Bool { statuses.contains(where: \.isLimited) }

    func refresh() {
        permissions.refresh()
        let current = SystemRequirements.statuses(from: needs(), isLimited: { [permissions] requirement in
            if case .permission(let permission) = requirement { return permissions.isLimitedToSomeApps(permission) }
            return false
        }) { [permissions, isShortcutEnabled, isSettingSet, isCommandLineToolCurrent] requirement in
            switch requirement {
            case .permission(let permission): return permissions.isGranted(permission)
            case .systemShortcut(let id): return isShortcutEnabled(id)
            case .systemSetting(let setting): return isSettingSet(setting)
            case .currentCommandLineTool: return isCommandLineToolCurrent
            case .swipeFingersFree(let fingers): return !TrackpadGestures.spaceSwitchFingers.contains(fingers)
            }
        }
        if current != statuses { statuses = current }
    }

    /// Permissions and shortcut settings are re-read once per second while someone looks; shortcut settings have no
    /// change notification, and the permission monitor polls rarely once Accessibility works.
    /// Every call needs a matching `stopPolling`.
    func startPolling() {
        watchers += 1
        guard timer == nil else { return }
        // Scheduled on the main run loop, so the block runs on the main thread
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 0.1
    }

    func stopPolling() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }
}

struct RequirementsOverviewView: View {
    @ObservedObject var model: RequirementsModel
    @ObservedObject var permissions: PermissionMonitor
    /// Closes the window ("Later", "Done", or by itself once nothing required is missing)
    var onClose: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    (model.requiredMissing ? Text("Welcome to TilingBud") : Text("Everything required is set up"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    intro
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ForEach(model.statuses.filter(\.needsAttention)) { item in
                row(item)
            }

            HStack {
                Text("This window updates by itself. You find the same list in Settings > Permissions & Features.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(model.requiredMissing ? String(localized: "Later") : String(localized: "Done"), action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onChange(of: model.requiredMissing) { _, required in
            // A grant for some apps only stays on screen with its advice
            if !required, !model.hasLimited { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: onClose) }
        }
    }

    private var intro: Text {
        if model.requiredMissing {
            return Text("TilingBud shows your spaces in the menu bar and arranges your windows. For that, macOS needs your permission for the items below. Nothing happens until you click \"Request Access\": then macOS shows its dialog, or System Settings opens and TilingBud shows you the steps.")
        }
        if model.hasLimited {
            return Text("TilingBud may control some of your apps only. The item below says what to change.")
        }
        return Text("The items below are optional and add to single features. TilingBud works without them.")
    }

    private func row(_ item: RequirementStatus) -> some View {
        RequirementRow(status: item, permissions: permissions, model: model)
    }
}

/// One permission or system setting: state, why TilingBud needs it, what depends on it, and the
/// buttons to request it or open System Settings. Used by the welcome window and by Settings.
struct RequirementRow: View {
    let status: RequirementStatus
    @ObservedObject var permissions: PermissionMonitor
    let model: RequirementsModel

    /// Set after "Request Access": macOS shows its dialog only once per app, so a hint follows
    @State private var requested = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(color)
                Text(status.requirement.displayName).fontWeight(.medium)
                Text(badge)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.2)))
                Spacer()
                // Also when it is set up: a quick way to the place in System Settings
                if status.isMet, let url = status.requirement.settingsURL {
                    Button("Open Settings") { NSWorkspace.shared.open(url) }
                }
            }
            Text(status.requirement.purpose)
                .fixedSize(horizontal: false, vertical: true)
            if status.isLimited {
                Text(RequirementStatus.limitedExplanation)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Needed for: \(status.dependentFeatures.formatted(.list(type: .and)))")
                .font(.callout)
                .foregroundColor(.secondary)
            // Where it is in System Settings stays visible once it is set up
            if status.isMet, status.requirement != .currentCommandLineTool {
                Text(instructions)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !status.isMet {
                Text(instructions)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if status.requirement.canBeRequested, case .permission(let permission) = status.requirement {
                        Button("Request Access") { request(permission) }
                            .buttonStyle(.borderedProminent)
                    }
                    if let url = status.requirement.settingsURL {
                        Button("Open Settings") { NSWorkspace.shared.open(url) }
                    }
                    if status.requirement == .currentCommandLineTool {
                        Button("Update") { model.updateCommandLineTool() }
                            .buttonStyle(.borderedProminent)
                    }
                    if status.requirement == .systemSetting(.dockHidden) {
                        Button("Hide the Dock") {
                            model.hideDock()
                            model.refresh()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if requested {
                        Text("No dialog? macOS asks only once. Use \"Open Settings\".")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                if requested, status.requirement == .permission(.accessibility) {
                    HStack {
                        Text("Switched on in the list, but still required? That entry belongs to an earlier version of TilingBud. Reset it, then request access again.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Reset Entry") {
                            permissions.resetAccessibilityEntry()
                            requested = false
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }

    private var icon: String {
        if status.isLimited { return "exclamationmark.triangle.fill" }
        if status.isMet { return "checkmark.circle.fill" }
        if status.requirement.isRecommendation { return "lightbulb" }
        return status.isRequired ? "exclamationmark.circle.fill" : "info.circle"
    }

    private var color: Color {
        if status.isLimited { return .orange }
        if status.isMet { return .green }
        if status.requirement.isRecommendation { return .blue }
        return status.isRequired ? .orange : .secondary
    }

    private var badge: String {
        if status.isLimited { return String(localized: "Allowed for Some Apps") }
        if status.isMet {
            switch status.requirement {
            case .permission: return String(localized: "Granted")
            case .systemShortcut: return String(localized: "Enabled")
            case .systemSetting, .swipeFingersFree: return String(localized: "Set")
            case .currentCommandLineTool: return String(localized: "Current")
            }
        }
        if status.requirement.isRecommendation { return String(localized: "Recommended") }
        return status.isRequired ? String(localized: "Required") : String(localized: "Optional")
    }

    static let staleAccessibilityExplanation = String(localized: "macOS lists TilingBud as allowed, but that entry belongs to an earlier version of the app and is ignored. Remove TilingBud from the list with the minus button, then add it again with the plus button (or run TilingBud once more and switch it on).")

    private var instructions: String {
        if status.requirement == .permission(.accessibility), permissions.accessibilityStale {
            return Self.staleAccessibilityExplanation
        }
        return status.requirement.instructions
    }

    private func request(_ permission: Permission) {
        Task {
            switch await permissions.request(permission) {
            case .alreadyGranted:
                model.refresh()
            case .systemPromptShown:
                requested = true
            case .guidedGrantStarted:
                // The guide panel explains the steps; the hint about the dialog does not apply
                requested = false
            case .openSettingsInstead:
                if let url = status.requirement.settingsURL { NSWorkspace.shared.open(url) }
            }
        }
    }
}

/// Owns the overview window: at most one is shown; it closes itself once nothing required is missing.
@MainActor
final class RequirementsOverviewController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    let model: RequirementsModel

    init(model: RequirementsModel) {
        self.model = model
    }

    func show() {
        model.refresh()
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        model.startPolling()
        let view = RequirementsOverviewView(model: model, permissions: model.permissions) { [weak self] in
            self?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable]
        window.title = "TilingBud"
        window.isReleasedWhenClosed = false
        window.placeInTheMiddle()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        // Closed with the close button: stop re-reading the settings
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosed() }
        }
    }

    /// Closing the window posts `willCloseNotification`, which finishes the cleanup.
    func close() {
        window?.close()
    }

    private func windowClosed() {
        guard window != nil else { return }
        model.stopPolling()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        window = nil
    }
}
