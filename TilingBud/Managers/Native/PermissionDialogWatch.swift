// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PermissionDialogWatch.swift
//  TilingBud
//
//  Tells whether the system's permission dialog appeared after a request. The
//  request calls return nothing that says whether macOS showed its dialog, so the window list is read for a window
//  that was not there before and belongs to a program under /System/ other than System Settings. Owner and pid in
//  the window list need no permission.
//

import CoreGraphics
import Foundation

// macos-behavior: permission-prompt-shown
nonisolated struct PermissionDialogWatch: Sendable {
    /// One on-screen window of the window list
    struct ListedWindow: Equatable, Sendable {
        let id: Int
        let pid: pid_t
    }

    /// The on-screen windows now
    var windows: @Sendable () -> [ListedWindow]
    /// The program a process runs; nil when it is gone
    var programPath: @Sendable (pid_t) -> String?
    /// How often the window list is read while waiting
    var interval: Duration = .milliseconds(200)
    /// How long a dialog may take to appear
    var timeout: Duration = .seconds(2)

    static let live = PermissionDialogWatch(windows: onScreenWindows, programPath: { ProcessLookup.executablePath(of: $0) })

    /// The windows on screen before the request: only a window that appears after it counts as the dialog.
    func shownWindows() -> Set<Int> {
        Set(windows().map(\.id))
    }

    /// Waits up to `timeout` for a dialog window that was not among `shown`.
    @concurrent
    func dialogAppears(after shown: Set<Int>) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        while true {
            if containsDialog(windows(), shown: shown) { return true }
            guard clock.now < end else { return false }
            try? await Task.sleep(for: interval)
        }
    }

    /// Whether one of `windows` is new and belongs to a system program other than System Settings.
    func containsDialog(_ windows: [ListedWindow], shown: Set<Int>) -> Bool {
        windows.contains { window in
            guard !shown.contains(window.id), let path = programPath(window.pid) else { return false }
            return Self.isSystemDialogProgram(path)
        }
    }

    /// A program under /System/ draws the permission dialogs; System Settings, which a request may open, does not count.
    static func isSystemDialogProgram(_ path: String) -> Bool {
        path.hasPrefix("/System/") && !path.contains("/System Settings.app/")
    }

    private static func onScreenWindows() -> [ListedWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
            return ListedWindow(id: id, pid: pid_t(pid))
        }
    }
}
