// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingsWindowController.swift
//  TilingBud
//
//  The Settings window's life: opening it at a section, its size and place, TilingBud's own window rules for it,
//  and the activation policy (a regular app while it is open, a menu bar app again once it closes). The window is
//  SwiftUI's own (`Window` scene `SettingsWindow.id`), so its title, toolbar and sidebar behave as in System Settings.
//

import AppKit

@MainActor
final class SettingsWindowController {

    private let navigation: SettingsNavigation
    /// Reads the windows again: a focus change of an own window changes no other app, so no backend event reports it
    private let ownWindowChanged: () -> Void
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []

    private static let frameName = "TilingBudSettings"

    init(navigation: SettingsNavigation, ownWindowChanged: @escaping () -> Void) {
        self.navigation = navigation
        self.ownWindowChanged = ownWindowChanged
    }

    /// Opens Settings at a section, or at the page shown last
    func show(at anchor: SettingsAnchor?) {
        if let anchor { navigation.open(anchor) }
        navigation.isWindowOpen = true
        // While Settings is open TilingBud is a regular app: in Cmd-Tab, the Dock and Mission Control
        _ = NSApp.setActivationPolicy(.regular)
        SettingsWindow.open()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The window rules for TilingBud itself (always on top, all spaces), after the rules changed
    func apply(rules: [WindowRule]) {
        guard let window else { return }
        OwnWindowRules.apply(OwnWindowRules.outcome(for: window, rules: rules), to: window)
    }

    /// Called once the Settings window exists: the store follows its focus changes, and closing it makes TilingBud a
    /// menu bar app again
    func windowAppeared(_ window: NSWindow) {
        guard window !== self.window else { return }
        // Size and position stay as the user left them (SwiftUI's own restoration is off: it would open the window at launch)
        window.setFrameUsingName(Self.frameName)
        window.setFrameAutosaveName(Self.frameName)
        OwnWindowRules.apply(OwnWindowRules.outcome(for: window, rules: ConfigStore.shared.config.rules), to: window)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        self.window = window
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Back to a menu bar app once no TilingBud window is left
                _ = NSApp.setActivationPolicy(.accessory)
                // A shortcut recording that was not finished must not leave the hot keys off
                ShortcutController.shared.resume()
                self?.window = nil
                self?.navigation.isWindowOpen = false
                ConfigStore.shared.settingsDisplay = nil
            }
            // The window is still visible while it closes: its border goes on the next turn
            DispatchQueue.main.async { self?.ownWindowChanged() }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ownWindowChanged() }
            })
        }
    }
}
