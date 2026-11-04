// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppIcons.swift
//  TilingBud
//
//  The app icon of a window, by the process that owns it: one lookup for the menu bar, its hover list and the control
//  bar. `NSRunningApplication.icon` returns a new image on every call, so one per process is kept.
//

import AppKit

@MainActor
final class AppIcons {
    static let shared = AppIcons()

    private let lookUp: (Int) -> NSImage?
    private var byProcess: [Int: NSImage] = [:]

    init(lookUp: @escaping (Int) -> NSImage? = { NSRunningApplication(processIdentifier: pid_t($0))?.icon }) {
        self.lookUp = lookUp
    }

    func icon(for window: Window) -> NSImage { icon(forProcess: window.pid) }

    /// The icon of the app with this process; the generic app icon while it has none (asked again next time)
    func icon(forProcess pid: Int) -> NSImage {
        if let kept = byProcess[pid] { return kept }
        guard let icon = lookUp(pid) else { return NSImage(named: NSImage.applicationIconName) ?? NSImage() }
        byProcess[pid] = icon
        return icon
    }

    /// Lets go of the icons of processes that no longer have windows
    func keep(processes: Set<Int>) {
        byProcess = byProcess.filter { processes.contains($0.key) }
    }
}
