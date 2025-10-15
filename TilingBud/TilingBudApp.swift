// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingBudApp.swift
//  TilingBud
//

import SwiftUI

@main
struct TilingBudApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The Settings window is SwiftUI's own, so title, toolbar and sidebar behave as in System Settings. It is not
        // opened at launch (TilingBud is a menu bar app) and not restored after a restart.
        SwiftUI.Window(Text(verbatim: "TilingBud"), id: SettingsWindow.id) {
            SettingsWindowContent(appDelegate: appDelegate, navigation: appDelegate.settingsNavigation)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 820, height: 600)
        // The window cannot be made wider than its content grows
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // Keeps SwiftUI's action that opens the window, for the menu bar item (AppKit)
        .commands { SettingsWindow.OpenCommand() }
    }
}

/// Opens the Settings window from AppKit code: SwiftUI's `openWindow` action is only available inside a scene,
/// so the first scene that builds its commands hands it over.
@MainActor
enum SettingsWindow {
    static let id = "settings"
    private static var openWindow: OpenWindowAction?

    static func open() {
        openWindow?(id: id)
    }

    struct OpenCommand: Commands {
        @Environment(\.openWindow) private var openWindow

        var body: some Commands {
            let _ = SettingsWindow.openWindow = openWindow
            CommandGroup(after: .appInfo) {}
            // TilingBud has no Dock icon and keeps working without the window: Command-Q closes Settings, as Command-W
            // does, and quitting is the menu item without a shortcut (and "Quit TilingBud" in the menu bar item)
            CommandGroup(replacing: .appTermination) {
                Button("Close Settings") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("q")
                Button("Quit TilingBud") { NSApp.terminate(nil) }
            }
        }
    }
}

/// The window's content, built when the window opens: the scene's closure runs at launch, before AppDelegate has
/// set up the backend the pages read. A closed window shows nothing, so its pages stop following the store.
private struct SettingsWindowContent: View {
    let appDelegate: AppDelegate
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Group {
            if navigation.isWindowOpen {
                appDelegate.makeSettingsView()
            } else {
                Color.clear
            }
        }
        .background(WindowAccess { appDelegate.settingsWindowAppeared($0) })
    }
}

/// Hands the NSWindow a view is shown in to AppKit code, once it is known
private struct WindowAccess: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowReporter(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReporter: NSView {
        let found: (NSWindow) -> Void
        init(found: @escaping (NSWindow) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}
