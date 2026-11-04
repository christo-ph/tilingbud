// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandLineToolFlow.swift
//  TilingBud
//
//  What the user sees of `CommandLineInstaller`: whether the `tilingbud` on the PATH fits this app, and installing it
//  with an alert that says how it went.
//

import AppKit

@MainActor
enum CommandLineToolFlow {

    /// Whether the `tilingbud` on the PATH is this app's, and whether "Install Command Line Tool…" is to be offered
    static func check() async -> (isCurrent: Bool, needsInstall: Bool) {
        let installer = await CommandLineInstaller.forShellPath()
        let isCurrent = await installer.installedToolIsCurrent()
        return (isCurrent, installer.needsInstall(isCurrent: isCurrent))
    }

    /// Links `tilingbud` into a folder on the PATH, as VS Code's "Install 'code' command in PATH" does; macOS asks
    /// for the administrator password where the folder needs it. Returns once the user closed the alert.
    static func install() async {
        let report = await CommandLineInstaller.forShellPath().performInstall()
        let alert = NSAlert()
        switch report {
        case .done(let location):
            alert.messageText = String(localized: "The tilingbud command is installed")
            alert.informativeText = String(localized: "\(location?.path ?? "")\n\nTry tilingbud query --spaces in a new terminal window.")
        case .cancelled:
            return
        case .copyCommand(let command):
            alert.messageText = String(localized: "Install the tilingbud command in Terminal")
            alert.informativeText = String(localized: "Run this command once; it asks for your password:\n\n\(command)")
            alert.addButton(withTitle: String(localized: "Copy Command"))
            alert.addButton(withTitle: String(localized: "Cancel"))
        case .failed(let reason):
            alert.messageText = String(localized: "The tilingbud command was not installed")
            alert.informativeText = reason
        }
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn, case .copyCommand(let command) = report {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }
    }
}
