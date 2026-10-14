// SPDX-License-Identifier: GPL-3.0-or-later
//
//  HiddenWindowFollower.swift
//  TilingBud
//
//  Finds the windows that hide with their app: shown while the app is active, ordered out while it is not
//  (`hidesOnDeactivate`, such as the update dialog of Sparkle 1.x). When the app becomes active again, it shows such a
//  window on the space it was on, and macOS switches the display there (the Dock: "switching to space N for window …
//  ordered on non-visible space"; 27.0.1, with TilingBud running or not). `NativeManager` moves them along while they
//  are hidden, so they come back where the user is.
//

import Foundation

@MainActor
final class HiddenWindowFollower {

    /// Windows seen ordered in while their app was in front
    private var shownWhileActive: Set<Int> = []

    /// Updates what is known of the windows and returns those that hide with their app now. Only the front app's
    /// windows and the ones seen shown are read: a window minimized while its app is in front is ordered out then and
    /// never counts, so a minimized window is never taken for a hidden one.
    /// - Parameters:
    ///   - windows: The windows of the snapshot
    ///   - frontmostPid: The app in front
    ///   - source: Reads whether a window is ordered in and whether an app is hidden
    // macos-behavior: ordered-out-while-app-inactive
    func hidingWindows(in windows: [Window], frontmostPid: Int?, source: WindowServerSource) -> [Window] {
        shownWhileActive.formIntersection(windows.map(\.id))
        var hiding: [Window] = []
        for window in windows where !window.isSticky {
            if window.pid == frontmostPid {
                switch source.isOrderedIn(windowID: window.id) {
                case true?: shownWhileActive.insert(window.id)
                case false?: shownWhileActive.remove(window.id)
                case nil: break
                }
            } else if shownWhileActive.contains(window.id), source.isOrderedIn(windowID: window.id) == false,
                      !source.isHiddenApplication(pid: window.pid) {
                hiding.append(window)
            }
        }
        return hiding
    }
}
