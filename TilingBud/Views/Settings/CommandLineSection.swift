// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandLineSection.swift
//  TilingBud
//
//  Settings > Command Line: whether the command server runs, and installing or removing the
//  `tilingbud` command (the same as "Install Command Line Tool…" in the menu).
//

import SwiftUI
import AppKit

struct CommandLinePage: View {
    var server: CommandServer?
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Form {
            SettingsPageHeader(page: .commandLine)
            CommandLineSection(server: server)
            AIAppsSection()
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}

struct CommandLineSection: View {
    /// Nil where the app did not start a server (tests, or the server failed)
    var server: CommandServer?

    /// Nil until the shell's PATH was read
    @State private var installer: CommandLineInstaller?
    /// Read again after every change
    @State private var state: CommandLineInstaller.State?
    /// The `sudo` command, where macOS offered no password dialog
    @State private var administratorCommand: String?
    @State private var problem: String?

    var body: some View {
        Section {
            SettingRow(title: Text("Command server"), detail: Text(verbatim: server?.path ?? CommandWire.socketPath())) {
                if server?.isRunning == true {
                    Label("Running", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                } else {
                    Label("Not running", systemImage: "xmark.circle").foregroundColor(.secondary)
                }
            }
            SettingRow(title: Text("tilingbud command"), detail: explanation) {
                buttons
            }
            if let administratorCommand {
                SettingRow(title: Text("Run in Terminal"), detail: Text(verbatim: administratorCommand)) {
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(administratorCommand, forType: .string)
                    }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundColor(.red)
            }
        } header: {
            Text("Command Line")
        } footer: {
            Text("Scripts and shortcut tools (skhd, Karabiner-Elements, Hammerspoon, BetterTouchTool, Raycast, Alfred, Keyboard Maestro, Apple Shortcuts and the like) control TilingBud with commands like tilingbud window --space 3 --follow; the same commands work as shortcut values. tilingbud help lists every command, [the reference](https://tilingbud.com/reference/command-line/) explains each one.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.commandLine)
        .task {
            let found = await CommandLineInstaller.forShellPath()
            installer = found
            state = found.state
        }
    }

    private var explanation: Text {
        guard let installer, let state else { return Text("Looking at the PATH of your shell…") }
        switch state {
        case .installed(let location):
            return CommandLineInstaller.isHomebrew(location) ? Text("\(location.path), installed by Homebrew") : Text(verbatim: location.path)
        case .broken(let location):
            return Text("\(location.path) points to a TilingBud that is gone")
        case .other(let location):
            return Text("\(location.path) is another program and comes first on the PATH")
        case .notInstalled:
            return installer.target.map { Text("Not installed; Install puts a link at \($0.path)") }
                ?? Text("Not installed; Install puts a link at \(installer.systemFolder.path) and asks for your password")
        }
    }

    @ViewBuilder private var buttons: some View {
        if let installer, let state {
            switch state {
            case .installed(let location):
                if !CommandLineInstaller.isHomebrew(location) { Button("Uninstall") { run(installer.performUninstall) } }
            case .broken:
                Button("Repair") { run(installer.performInstall) }
            case .other:
                EmptyView()
            case .notInstalled:
                Button("Install") { run(installer.performInstall) }
            }
        }
    }

    private func run(_ step: @escaping () async -> CommandLineInstaller.Report) {
        Task { @MainActor in
            let report = await step()
            administratorCommand = nil
            problem = nil
            switch report {
            case .done, .cancelled: break
            case .copyCommand(let command): administratorCommand = command
            case .failed(let reason): problem = reason
            }
            state = installer?.state
        }
    }
}
