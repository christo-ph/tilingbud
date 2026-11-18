// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowPlacement.swift
//  TilingBud
//
//  Where TilingBud's own windows open: in the middle of the screen the pointer is on, both ways. AppKit's `center()`
//  puts a window higher than the middle, and a SwiftUI window sizes itself only after it shows, so the size is set
//  first. The Settings window is the one exception: it opens where the user left it.
//

import AppKit

extension NSWindow {
    /// Takes the size its content asks for, then lies in the middle of the screen with the pointer, else the main one
    func placeInTheMiddle() {
        if let content = contentView { setContentSize(content.fittingSize) }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        setFrameOrigin(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded()))
    }
}
