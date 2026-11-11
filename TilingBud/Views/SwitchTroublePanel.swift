// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SwitchTroublePanel.swift
//  TilingBud
//
//  Shown when several space switches in a row did not arrive: says that macOS does not switch, names a process that
//  keeps the Mac busy (with a button to quit it where macOS starts it again), and offers what usually helps: starting
//  the Dock again and the system's "Switch to Desktop N" shortcuts as a second way. It stays until it is closed, on
//  every space and without taking the focus.
//

import AppKit
import SwiftUI

@MainActor
final class SwitchTroublePanel {

    private var panel: NSPanel?

    func show() {
        Task {
            let busy = await BusyProcesses.busiest()
            present(busy: busy, hasDesktopShortcuts: SymbolicHotKeys.isDesktopShortcutEnabled(number: 1))
        }
    }

    private func present(busy: BusyProcesses.Busy?, hasDesktopShortcuts: Bool) {
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        let view = SwitchTroubleView(busy: busy, hasDesktopShortcuts: hasDesktopShortcuts,
                                     quit: { [weak self] pid in kill(pid, SIGTERM); self?.close() },
                                     restartDock: { [weak self] in Self.restartDock(); self?.close() },
                                     openShortcuts: { [weak self] in
                                         if let url = SystemSettingsLink.keyboardShortcuts { NSWorkspace.shared.open(url) }
                                         self?.close()
                                     },
                                     close: { [weak self] in self?.close() })
        let content = NSHostingView(rootView: view)
        panel.contentView = content
        let size = content.fittingSize
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 80, width: size.width, height: size.height),
                           display: true)
        }
        panel.orderFrontRegardless()
    }

    private func close() {
        panel?.orderOut(nil)
    }

    /// The Dock quits and launchd starts it again at once; windows and spaces stay as they are
    private static func restartDock() {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
        kill(dock.processIdentifier, SIGTERM)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }
}

private struct SwitchTroubleView: View {
    let busy: BusyProcesses.Busy?
    let hasDesktopShortcuts: Bool
    let quit: (pid_t) -> Void
    let restartDock: () -> Void
    let openShortcuts: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Spaces are not switching right now").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close")
            }
            Text("macOS does not show the space, or only seconds late.").foregroundStyle(.secondary)
            if let busy {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The Mac is busy:")
                    HStack {
                        Text(verbatim: busy.name).fontWeight(.semibold)
                        Text("\(busy.percent) % CPU").monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        if BusyProcesses.restartable[busy.name] != nil {
                            Button("Quit") { quit(busy.pid) }
                        }
                    }
                    if let purpose = BusyProcesses.restartable[busy.name] {
                        Text("\(String(localized: purpose)); macOS starts it again by itself.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Quit it in Activity Monitor if it is not needed.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text("Often helps: starting the Dock again (windows and spaces stay)")
                Spacer()
                Button("Restart Dock", action: restartDock)
            }
            if !hasDesktopShortcuts {
                HStack {
                    Text("Second way: the shortcuts \"Switch to Desktop N\"")
                    Spacer()
                    Button("Turn On…", action: openShortcuts)
                }
            }
        }
        .frame(width: 460)
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .padding(16)
    }
}
