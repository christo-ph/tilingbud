// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppLauncher.swift
//  TilingBud
//
//  Finds and opens apps for `app --open`. A bundle identifier wins; a name is matched (case does not matter, with or
//  without ".app") against the running apps first, then the app folders.
//

import AppKit

struct AppLauncher {
    /// An app that runs now
    struct RunningApp: Equatable {
        let name: String
        let bundleID: String?
        let url: URL?
        let pid: pid_t
    }

    /// An app that was found: where it is, and its process when it runs
    struct Found: Equatable {
        let url: URL
        let pid: pid_t?
    }

    static let appFolders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                             "/System/Applications/Utilities", NSString(string: "~/Applications").expandingTildeInPath]

    var urlForBundleID: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    var runningApps: () -> [RunningApp] = {
        NSWorkspace.shared.runningApplications.map {
            RunningApp(name: $0.localizedName ?? "", bundleID: $0.bundleIdentifier, url: $0.bundleURL, pid: $0.processIdentifier)
        }
    }
    /// The `.app` bundles in the app folders
    var installedApps: () -> [URL] = {
        appFolders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }
                .map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        }
    }
    /// Starts the app, or opens the document or link in it
    /// The name an app bundle gives itself, which can differ from its file name ("Affinity Photo 2" in
    /// Affinity Photo 2.app)
    var bundleName: (URL) -> String? = { url in
        let info = Bundle(url: url)?.infoDictionary
        return info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String
    }
    var open: (URL, AppOpening) async throws -> Void = AppLauncher.openWithWorkspace
    /// Brings a running app without windows to the front; TilingBud is rarely the active app, so it hands the
    /// activation over
    var activate: (pid_t) -> Void = { pid in
        if let app = NSRunningApplication(processIdentifier: pid) { ActivationHandoff.activate(app) }
    }

    func find(_ written: String) -> Found? {
        let running = runningApps()
        if let url = urlForBundleID(written) {
            let pid = running.first { $0.bundleID?.caseInsensitiveCompare(written) == .orderedSame }?.pid
            return Found(url: url, pid: pid)
        }
        let name = Self.bareName(written)
        if let app = running.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame
                                            || $0.url.map { Self.bareName($0.lastPathComponent).caseInsensitiveCompare(name) == .orderedSame } == true }),
           let url = app.url {
            return Found(url: url, pid: app.pid)
        }
        // An app that does not run: by its file name, else by the name its bundle gives it (as a window lists it)
        let installed = installedApps()
        return (installed.first { Self.bareName($0.lastPathComponent).caseInsensitiveCompare(name) == .orderedSame }
            ?? installed.first { bundleName($0)?.caseInsensitiveCompare(name) == .orderedSame })
            .map { Found(url: $0, pid: nil) }
    }

    private static func bareName(_ name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func openWithWorkspace(_ app: URL, _ opening: AppOpening) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = opening.newInstance
        configuration.arguments = opening.arguments
        let document = opening.file.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
            ?? opening.url.flatMap(URL.init(string:))
        if opening.url != nil && document == nil { throw CommandFailure(message: "\"\(opening.url ?? "")\" is not a link") }
        if let document {
            _ = try await NSWorkspace.shared.open([document], withApplicationAt: app, configuration: configuration)
        } else {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    }
}

extension AppLauncher {
    /// Quits an app and opens it again once it has ended; the app asks about unsaved documents itself
    static func restart(pid: Int) {
        guard let app = NSRunningApplication(processIdentifier: pid_t(pid)), let url = app.bundleURL else { return }
        Task {
            app.terminate()
            // An app that asks about unsaved documents may take a while, or stay open when the user cancels
            for _ in 0..<600 where !app.isTerminated {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard app.isTerminated else { return }
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
