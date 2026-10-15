// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutHintPanel.swift
//  TilingBud
//
//  The hint of `[keyboard] shortcut_hints`: a shortcut that runs shows its keys and its command's title for a moment
//  near the bottom of the display with the focus, on every space and without taking the focus. A shortcut whose command
//  failed shows why, a little longer, and so does a command from the menu or the control bar that failed.
//

import AppKit
import SwiftUI

@MainActor
final class ShortcutHintPanel {

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private static let shownFor: Duration = .seconds(2)
    /// Long enough to read a reason and press the keys again
    private static let reasonShownFor: Duration = .seconds(6)

    /// - Parameter reason: Why the command failed; nil shows what it does
    func show(_ binding: ShortcutBinding, reason: String? = nil) {
        show(ShortcutHintView(combo: binding.combo, title: reason ?? binding.action.title, isReason: reason != nil), isReason: reason != nil)
    }

    /// Why a command without keys (from the menu, the control bar) failed
    func show(failure reason: String) {
        show(ShortcutHintView(combo: nil, title: reason, isReason: true), isReason: true)
    }

    /// What a command run from the menu or a bar did, where that is worth saying (applying a layout)
    func show(notice: String) {
        show(ShortcutHintView(combo: nil, title: notice, isReason: false), isReason: false)
    }

    private func show(_ view: ShortcutHintView, isReason: Bool) {
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        let content = NSHostingView(rootView: view)
        panel.contentView = content
        let size = content.fittingSize
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 80, width: size.width, height: size.height),
                           display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak panel] in
            try? await Task.sleep(for: isReason ? Self.reasonShownFor : Self.shownFor)
            guard !Task.isCancelled, let panel else { return }
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // On every space, also during a switch it started, and never in the window cycle
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }
}

private struct ShortcutHintView: View {
    let combo: KeyCombo?
    let title: String
    var isReason = false

    var body: some View {
        HStack(spacing: 12) {
            if let combo { KeyCaps(combo: combo) }
            if isReason {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: 560, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .padding(16)
    }
}
