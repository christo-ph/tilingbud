// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MCPSetup.swift
//  TilingBud
//
//  Adding `tilingbud mcp` to AI apps: the configuration other AI apps take, and the Claude Desktop extension (`.mcpb`:
//  a zip with `manifest.json`, a launcher and the icon) that starts the tool inside this copy of TilingBud.
//

import Foundation

nonisolated enum MCPSetup {

    /// Claude Desktop's bundle identifier; the "Add to Claude Desktop" row shows only where it is installed
    static let claudeDesktopBundleID = "com.anthropic.claudefordesktop"

    /// The `mcpServers` entry and the `claude mcp add` line for the tool at `tool`. AI apps start servers without the
    /// login shell's PATH, so both name the tool inside the app, not the link on the PATH.
    static func configuration(tool: URL) -> String {
        let entry = ["mcpServers": ["tilingbud": ["command": tool.path, "args": ["mcp"]]]]
        let json = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        return json + "\n\nclaude mcp add tilingbud -- \(shellQuoted(tool.path)) mcp\n"
    }

    /// Whether macOS runs the app from a temporary copy (App Translocation), whose path is gone after a restart
    static func isTranslocated(_ app: URL) -> Bool {
        app.path.contains("/AppTranslocation/")
    }

    // MARK: - Claude Desktop extension

    static let launcherPath = "server/tilingbud-mcp"

    static func manifest(appVersion: String) throws -> Data {
        let manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "tilingbud",
            "display_name": "TilingBud",
            "version": appVersion,
            "description": "Read and arrange your Mission Control spaces and windows with TilingBud.",
            "author": ["name": "TilingBud", "url": "https://tilingbud.com"],
            "homepage": "https://tilingbud.com",
            "documentation": "https://tilingbud.com/reference/command-line/#ai-apps",
            "icon": "icon.png",
            "server": [
                "type": "binary",
                "entry_point": launcherPath,
                "mcp_config": ["command": "${__dirname}/\(launcherPath)", "args": [], "env": [:]]
            ],
            "tools": [
                ["name": "query", "description": "Read spaces, windows, displays and the configuration"],
                ["name": "help", "description": "List TilingBud's commands"],
                ["name": "run", "description": "Run one TilingBud command"],
                ["name": "run_destructive", "description": "Close a window, remove a space or rule, or save over a layout"]
            ],
            "compatibility": ["platforms": ["darwin"]]
        ]
        return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The launcher: runs the tool inside the copy of TilingBud that built the extension, or says where it expected it
    static func launcher(tool: URL) -> String {
        let quoted = shellQuoted(tool.path)
        return """
            #!/bin/sh
            tool=\(quoted)
            if [ ! -x "$tool" ]; then
              echo "TilingBud is not at $tool any more. Add the extension again in TilingBud: Settings > Command Line > Add to Claude Desktop." >&2
              exit 1
            fi
            exec "$tool" mcp

            """
    }

    /// Writes the extension's files into a new folder and packs them into `TilingBud.mcpb` there
    /// - Returns: The `.mcpb` file
    static func buildExtension(tool: URL, appVersion: String, iconPNG: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TilingBud-mcpb-\(UUID().uuidString)")
        let contents = folder.appendingPathComponent("contents")
        let launcher = contents.appendingPathComponent(launcherPath)
        try FileManager.default.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manifest(appVersion: appVersion).write(to: contents.appendingPathComponent("manifest.json"))
        try iconPNG.write(to: contents.appendingPathComponent("icon.png"))
        try Data(self.launcher(tool: tool).utf8).write(to: launcher)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        let archive = folder.appendingPathComponent("TilingBud.mcpb")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", contents.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return archive
    }

    /// A word for `/bin/sh` that stays one word whatever the path holds
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
