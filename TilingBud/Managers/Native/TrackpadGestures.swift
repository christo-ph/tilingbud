// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TrackpadGestures.swift
//  TilingBud
//
//  The finger counts macOS switches spaces with, from the trackpad preferences, so Settings can warn when the `scroll`
//  swipe uses one of them. Read only; TilingBud never changes the user's gestures.
//

import Foundation

nonisolated enum TrackpadGestures {
    /// The preference value that makes a horizontal swipe switch between full-screen apps and spaces
    private static let switchesSpaces = 2

    /// Finger counts whose horizontal swipe switches spaces; a key not written yet counts as macOS's default (on)
    // macos-behavior: trackpad-swipe-prefs
    static var spaceSwitchFingers: Set<Int> {
        let keys = [(3, "TrackpadThreeFingerHorizSwipeGesture"), (4, "TrackpadFourFingerHorizSwipeGesture")]
        return Set(keys.compactMap { fingers, key in
            let value = CFPreferencesCopyAppValue(key as CFString, "com.apple.AppleMultitouchTrackpad" as CFString) as? Int
            return (value ?? switchesSpaces) == switchesSpaces ? fingers : nil
        })
    }
}
