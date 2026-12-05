// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionGuidePanel.swift
//  TilingBud
//
//  The guided grant's panel: where macOS shows no dialog for a permission, TilingBud
//  opens the list in System Settings and this panel beside its window names the list and the steps to add TilingBud
//  with "+", with a button that shows TilingBud in the Finder and one that copies its path for ⌘⇧G in the file dialog.
//  It floats above System Settings without taking the focus from it and closes itself once the permission is granted.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class PermissionGuidePanel {

    static let shared = PermissionGuidePanel()

    /// The window server's on-screen window list (owner and bounds need no permission)
    private let windowList: () -> [[String: Any]]
    /// Processes of System Settings, for finding its window in the list
    private let settingsProcesses: () -> Set<pid_t>

    private var panel: NSPanel?
    private var watching: AnyCancellable?
    private var placing: Task<Void, Never>?

    /// How often and how long the panel looks for System Settings' window after showing: the link opens it a moment later
    private static let placementRetries = 10
    private static let placementInterval: Duration = .milliseconds(300)

    init(windowList: @escaping () -> [[String: Any]] = PermissionGuidePanel.onScreenWindows,
         settingsProcesses: @escaping () -> Set<pid_t> = PermissionGuidePanel.systemSettingsProcesses) {
        self.windowList = windowList
        self.settingsProcesses = settingsProcesses
    }

    /// Shows the steps for `permission`; a panel already open shows them instead of its earlier content.
    func show(for permission: Permission, monitor: PermissionMonitor) {
        guard !monitor.isGranted(permission) else { close(); return }
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        let content = MovableHostingView(rootView: PermissionGuideView(guide: PermissionGuide(permission: permission),
                                                                  close: { [weak self] in self?.close() }))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        place(panel)
        panel.orderFrontRegardless()
        followSystemSettings(panel)
        // objectWillChange fires before the new value is set: read it on the next turn of the main queue
        watching = monitor.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self, weak monitor] _ in
            guard let monitor, monitor.isGranted(permission) else { return }
            self?.close()
        }
    }

    func close() {
        watching = nil
        placing?.cancel()
        placing = nil
        panel?.orderOut(nil)
    }

    /// Places the panel again while System Settings' window is not there yet
    private func followSystemSettings(_ panel: NSPanel) {
        placing?.cancel()
        placing = Task { [weak self] in
            for _ in 0..<Self.placementRetries {
                try? await Task.sleep(for: Self.placementInterval)
                guard let self, !Task.isCancelled, panel.isVisible else { return }
                if place(panel) { return }
            }
        }
    }

    /// Moves the panel beside System Settings' window, or to the right edge of the main display without it.
    /// - Returns: whether System Settings' window was found
    @discardableResult
    private func place(_ panel: NSPanel) -> Bool {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let settings = PermissionGuidePlacement.settingsWindowBounds(in: windowList(), processes: settingsProcesses())
            .map { ScreenGeometry.windowRect(fromAppKit: $0, primaryDisplayHeight: primaryHeight) }  // the flip is its own inverse
        let screen = settings.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return settings != nil }
        let origin = PermissionGuidePlacement.origin(settingsFrame: settings, panelSize: panel.frame.size, visibleFrame: visible)
        panel.setFrameOrigin(origin)
        return settings != nil
    }

    /// Quits TilingBud and opens it again once it has ended, so a new Screen Recording grant applies
    static func reopenTilingBud() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        // It may cover the part of System Settings the user needs; the hosting view lets a drag on its background move it
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }

    nonisolated static func onScreenWindows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    nonisolated static func systemSettingsProcesses() -> Set<pid_t> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: PermissionGuidePlacement.systemSettingsBundleID)
            .map(\.processIdentifier))
    }
}

/// Where the guide panel goes, apart from the screen: pure functions for the tests.
nonisolated enum PermissionGuidePlacement {

    static let systemSettingsBundleID = "com.apple.systempreferences"
    /// The owner name in the window list when the process is not found by its bundle (English system language)
    static let systemSettingsOwnerName = "System Settings"
    /// Space between System Settings' window and the panel's frame; the panel's transparent margin (16 pt, room for its
    /// shadow) adds to it
    static let gap: CGFloat = 4

    /// The bounds (window server coordinates, origin top-left) of System Settings' largest normal window in `infos`.
    static func settingsWindowBounds(in infos: [[String: Any]], processes: Set<pid_t>) -> CGRect? {
        infos.compactMap { info -> CGRect? in
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            let pid = (info[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) }
            let owner = info[kCGWindowOwnerName as String] as? String
            guard pid.map(processes.contains) == true || owner == systemSettingsOwnerName,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 0, rect.height > 0 else { return nil }
            return rect
        }
        .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// The panel's origin (AppKit coordinates): right of System Settings' window if it fits, else left of it, else at
    /// the right edge of the visible frame; its top is level with the window's top, kept inside the visible frame.
    static func origin(settingsFrame: CGRect?, panelSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let edgeX = visibleFrame.maxX - panelSize.width - gap
        guard let settings = settingsFrame else {
            return CGPoint(x: edgeX, y: clampedY(visibleFrame.maxY - gap - panelSize.height, panelSize, visibleFrame))
        }
        let y = clampedY(settings.maxY - panelSize.height, panelSize, visibleFrame)
        let right = settings.maxX + gap
        if right + panelSize.width <= visibleFrame.maxX { return CGPoint(x: right, y: y) }
        let left = settings.minX - gap - panelSize.width
        if left >= visibleFrame.minX { return CGPoint(x: left, y: y) }
        return CGPoint(x: edgeX, y: y)
    }

    private static func clampedY(_ y: CGFloat, _ size: CGSize, _ visible: CGRect) -> CGFloat {
        max(visible.minY, min(y, visible.maxY - size.height))
    }
}

/// What the panel says for a permission.
nonisolated struct PermissionGuide: Equatable {
    let permission: Permission
    /// The macOS whose System Settings the panel describes
    var profile: MacOSVersionProfile = .current

    /// The list as System Settings names it
    var listName: LocalizedStringResource { permission.listName(on: profile) }

    var reason: LocalizedStringResource {
        switch permission {
        case .accessibility:
            return "TilingBud arranges the windows of every app: it moves and focuses them and does not read their contents."
        case .screenRecording:
            return "TilingBud reads the titles of other apps' windows to show them; it never records the screen."
        case .inputMonitoring:
            return "TilingBud receives the keys of shortcut modes and the media keys."
        }
    }

    /// Why the sheet lists far more than TilingBud uses; nil where macOS asks only for window control
    var scopeNote: LocalizedStringResource? {
        guard permission == .accessibility, profile.accessibilityList == .systemAndAppProtectionOverride else { return nil }
        return "TilingBud only needs to move, resize and focus the windows of other apps. macOS offers no permission for just that: control of other apps comes only with \"Override System Protections\", and its sheet lists everything that permission would allow. TilingBud uses none of the rest."
    }

    /// Where TilingBud runs from; the file dialog of "+" opens at Applications
    var bundlePath = Bundle.main.bundlePath

    /// Whether TilingBud is in Applications, where the file dialog of "+" opens; elsewhere (a development build) the
    /// panel helps to find it
    var isInApplications: Bool { bundlePath.hasPrefix("/Applications/") }

    /// Screen Recording reaches a running app only after it starts again
    // macos-behavior: screen-recording-needs-relaunch
    var needsReopen: Bool { permission == .screenRecording }

    /// The last step, after choosing TilingBud in the file dialog
    var lastStep: LocalizedStringResource {
        switch permission {
        case .accessibility where profile.accessibilityList == .systemAndAppProtectionOverride:
            return "Choose \"Override System Protections\". Confirm each item of the sheet \"Your Mac will not be able to protect your data from TilingBud\", then click \"Allow System & App Protection Override\"."
        case .accessibility, .screenRecording, .inputMonitoring:
            return "Switch TilingBud on."
        }
    }
}

private struct PermissionGuideView: View {
    let guide: PermissionGuide
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "lock.shield").foregroundStyle(.tint)
                Text("Allow TilingBud in System Settings").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close")
            }
            Text("List: \"\(String(localized: guide.listName))\"").fontWeight(.semibold)
            Text(guide.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let scopeNote = guide.scopeNote {
                Text(scopeNote).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            step(1) { Text("Click \"+\" below the list.") }
            step(2) {
                if guide.isInApplications {
                    Text("Choose TilingBud: it is in the list \"+\" shows, or in the file dialog at Applications.")
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Choose TilingBud in the file dialog.")
                        HStack {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                            Button("Copy Path") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Bundle.main.bundlePath, forType: .string)
                            }
                        }
                        Text("Or press ⌘⇧G in the file dialog, paste the path and press Return.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            step(3) { Text(guide.lastStep).fixedSize(horizontal: false, vertical: true) }
            if guide.needsReopen {
                step(4) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("macOS applies this permission only when TilingBud starts again.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Reopen TilingBud") { PermissionGuidePanel.reopenTilingBud() }
                    }
                }
            }
            Text(guide.needsReopen
                 ? "TilingBud cannot give itself the permission: only you can, in System Settings."
                 : "TilingBud cannot give itself the permission: only you can, in System Settings. This panel closes once it is given.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 360)
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        // A drag anywhere but on a button moves the panel; the hosting view alone does not let the window server do it
        .gesture(WindowDragGesture())
        .padding(16)
    }

    private func step<Content: View>(_ number: Int, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(number).").fontWeight(.semibold).monospacedDigit()
            content()
        }
    }
}

/// SwiftUI's hosting view keeps mouse downs for itself, so a borderless panel cannot be dragged at its background
private final class MovableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}
