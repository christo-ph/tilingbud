// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AIAppsSection.swift
//  TilingBud
//
//  Settings > Command Line > AI apps (MCP): whether AI apps may control TilingBud through `tilingbud mcp`, and adding
//  the server to Claude Desktop or, by its configuration, to other AI apps. Both turn AI apps on.
//

import SwiftUI
import AppKit

struct AIAppsSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @State private var problem: String?
    @State private var copied = false

    private var tool: URL { CommandLineInstaller.ownTool }
    private var claudeDesktop: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: MCPSetup.claudeDesktopBundleID)
    }

    var body: some View {
        Section {
            SettingToggle(title: "Let AI apps control TilingBud",
                          explanation: "Claude and other AI apps read and arrange your spaces and windows. They cannot type, open files or run shell commands. What they read, such as app names and window titles, goes to the AI app's provider.",
                          isOn: Binding(get: { configuration.config.mcp.enabled }, set: setEnabled))
            if let claudeDesktop {
                SettingRow(title: Text("Claude Desktop"), detail: nil) {
                    Button("Add to Claude Desktop") { addToClaudeDesktop(claudeDesktop) }
                }
            }
            SettingRow(title: Text("Other AI apps (Claude Code, Cursor, …)"),
                       detail: Text(verbatim: MCPSetup.configuration(tool: tool).components(separatedBy: "\n").first ?? "")) {
                Button(copied ? "Copied" : "Copy Configuration") { copyConfiguration() }
            }
            if let problem {
                Text(problem).font(.caption).foregroundColor(.red)
            }
        } header: {
            Text("AI Apps (MCP)")
        } footer: {
            Text("Closing windows and removing spaces or rules need the AI app to ask you first. [What AI apps can do](https://tilingbud.com/reference/command-line/#ai-apps)")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.aiApps)
    }

    private func setEnabled(_ enabled: Bool) {
        configuration.setValue(.bool(enabled), forKey: "enabled", inTable: "mcp")
    }

    private func copyConfiguration() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MCPSetup.configuration(tool: tool), forType: .string)
        setEnabled(true)
        copied = true
    }

    private func addToClaudeDesktop(_ claudeDesktop: URL) {
        problem = nil
        guard !MCPSetup.isTranslocated(Bundle.main.bundleURL) else {
            problem = String(localized: "Move TilingBud to Applications first: macOS runs this copy from a temporary place that is gone after a restart.")
            return
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let icon = Self.iconPNG()
        let tool = self.tool
        Task {
            do {
                let archive = try await Task.detached { try MCPSetup.buildExtension(tool: tool, appVersion: version, iconPNG: icon) }.value
                _ = try await NSWorkspace.shared.open([archive], withApplicationAt: claudeDesktop, configuration: NSWorkspace.OpenConfiguration())
                setEnabled(true)
            } catch {
                problem = String(localized: "The extension could not be built or opened: \(error.localizedDescription)")
            }
        }
    }

    /// The app icon as a 512-point PNG for the extension
    private static func iconPNG() -> Data {
        let size = NSSize(width: 512, height: 512)
        let image = NSImage(size: size, flipped: false) { rect in
            NSApp.applicationIconImage.draw(in: rect)
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}
