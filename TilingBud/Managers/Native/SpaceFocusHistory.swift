// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceFocusHistory.swift
//  TilingBud
//
//  Remembers which windows had focus: the order across all windows (most recent first) and the last
//  focused window per space. Switching to a space by focusing a window brings back exactly that
//  space's last window (the window server's list order does not tell it for spaces that are not shown).
//

import Foundation
import os

@MainActor
final class SpaceFocusHistory {

    /// A window with the app it belongs to.
    struct Entry: Equatable {
        let windowID: Int
        let pid: Int
    }

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "focus")

    private var lastFocused: [Int: Entry] = [:]

    /// Window IDs by the time they last had focus, most recent first
    private(set) var focusOrder: [Int] = []


    /// Smallest window that is remembered: the focused app's front window can be a popover or
    /// panel (Safari), and focusing that does not bring its space forward
    private let minimumSide: Double

    init(minimumSide: Double = Double(SystemSpaceSwitchDriver.minimumWindowSide)) {
        self.minimumSide = minimumSide
    }

    /// Records the focused window of a snapshot. Windows on all spaces say nothing about one space.
    func record(_ windows: [Window]) {
        // Closed windows leave the order; a window that moved away no longer stands for its old space
        let spaceByWindow = Dictionary(windows.map { ($0.id, $0.space) }, uniquingKeysWith: { first, _ in first })
        focusOrder.removeAll { spaceByWindow[$0] == nil }
        lastFocused = lastFocused.filter { space, entry in spaceByWindow[entry.windowID] == space }

        guard let focused = windows.first(where: \.hasFocus),
              focused.frame.w >= minimumSide, focused.frame.h >= minimumSide else { return }
        if focusOrder.first != focused.id {
            focusOrder.removeAll { $0 == focused.id }
            focusOrder.insert(focused.id, at: 0)
        }
        if !focused.isSticky {
            let entry = Entry(windowID: focused.id, pid: focused.pid)
            if lastFocused[focused.space] != entry {
                Self.logger.info("space \(focused.space, privacy: .public): last active window \(focused.id, privacy: .public) (\(focused.app, privacy: .public))")
            }
            lastFocused[focused.space] = entry
        }
    }

    /// The window last focused on the space, nil if none was seen.
    func lastFocused(onSpace spaceID: Int) -> Entry? {
        lastFocused[spaceID]
    }
}
