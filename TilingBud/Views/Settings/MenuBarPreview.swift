// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarPreview.swift
//  TilingBud
//
//  The top of the Menu Bar page: example spaces drawn by the menu bar's own view with the current options.
//

import SwiftUI

struct MenuBarPreviewHeader: View {
    @ObservedObject private var configuration = ConfigStore.shared

    /// The shortcuts bound to switch to spaces 1 to 4, else ⌃1 to ⌃4, so the shortcut part always shows
    private var previewShortcuts: SpaceSwitchShortcuts {
        let bound = configuration.settingsConfig.switchSpaceShortcuts
        return SpaceSwitchShortcuts(entries: (1...4).compactMap { number in
            let space = Space(id: number, index: number, label: "", type: .bsp, display: 1, hasFocus: false, isVisible: false)
            return (bound.combo(for: space) ?? KeyCombo.parse("ctrl+\(number)")).map { .init(target: .index(number), combo: $0) }
        })
    }

    var body: some View {
        let options = configuration.settingsConfig.menuBar
        return SettingsPreviewHeader {
            Group {
                if options.show == .off {
                    // An empty piece of menu bar
                    Color.clear.frame(width: 120, height: MenuBarLayout.menuBarHeight)
                } else if options.show == .icon {
                    Image("MenuBarIcon")
                        .renderingMode(.template)
                        .frame(width: MenuBarLayout.menuBarHeight, height: MenuBarLayout.menuBarHeight)
                } else {
                    MenuBarPreview(options: options, shortcuts: previewShortcuts)
                }
            }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .allowsHitTesting(false)
                // Larger than in the menu bar, so the options are easy to see
                .scaleEffect(1.5)
                .padding(.vertical, 8)
            Text(Self.caption(options.show))
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

extension MenuBarPreviewHeader {
    static func caption(_ show: MenuBarConfig.Show) -> LocalizedStringResource {
        switch show {
        case .off:
            return "No item in the menu bar; opening TilingBud again opens Settings."
        case .spaces:
            return "Example spaces with your options: 1 \"Mail\" with the Split layout and the focus, 2 \"Dev\" with Main and Secondary, 3 without a name, stacked, 4 \"Chat\" left alone."
        case .current:
            return "Only the space you are on, with your options: here 1 \"Mail\" with the Split layout and the focus."
        case .icon:
            return "TilingBud's symbol alone; a click opens the menu."
        }
    }
}

// MARK: - Preview

/// The menu bar's own view with the example spaces, so the preview is exactly what the menu bar draws
private struct MenuBarPreview: NSViewRepresentable {
    let options: MenuBarConfig
    let shortcuts: SpaceSwitchShortcuts

    func makeNSView(context: Context) -> MenuBarStatusView {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 0, height: MenuBarLayout.menuBarHeight))
        view.isInteractive = false
        return view
    }

    func updateNSView(_ view: MenuBarStatusView, context: Context) {
        view.options = options
        view.switchShortcuts = shortcuts
        LabelPreviewExample.apply(to: view)
        view.updateSpaces(totalWidth: view.makeLayout().totalLength)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MenuBarStatusView, context: Context) -> CGSize? {
        CGSize(width: view.makeLayout().totalLength, height: MenuBarLayout.menuBarHeight)
    }
}

// MARK: - Example spaces

/// Four spaces on one display with apps every Mac has
private enum LabelPreviewExample {
    struct Entry {
        let name: String
        let layout: LayoutMode
        let apps: [(name: String, path: String)]
        /// The space's symbol, so the `icon` part shows: an SF Symbol and an emoji
        var icon: SpaceIcon?
        /// The space keeps a saved layout, so the `layout` part shows its symbol
        var keepsSavedLayout = false
    }

    static let entries: [Entry] = [
        Entry(name: "Mail", layout: .bsp, apps: [("Mail", "/System/Applications/Mail.app"), ("Calendar", "/System/Applications/Calendar.app")],
              icon: .symbol("envelope")),
        Entry(name: "Dev", layout: .main, apps: [("Terminal", "/System/Applications/Utilities/Terminal.app"),
                                                 ("Safari", "/Applications/Safari.app"), ("Notes", "/System/Applications/Notes.app")],
              icon: .symbol("hammer"), keepsSavedLayout: true),
        Entry(name: "", layout: .stacked, apps: [("Finder", "/System/Library/CoreServices/Finder.app"), ("Preview", "/System/Applications/Preview.app")]),
        Entry(name: "Chat", layout: .off, apps: [("Messages", "/System/Applications/Messages.app")], icon: .emoji("💬")),
    ]

    @MainActor
    static func apply(to view: MenuBarStatusView) {
        var windowID = 0
        view.spaces = []
        for (position, entry) in entries.enumerated() {
            let number = position + 1
            let windows = entry.apps.map { app -> Window in
                windowID += 1
                return Window(id: windowID, pid: windowID, app: app.name, title: app.name, space: number,
                              frame: Window.WindowFrame(x: 0, y: 0, w: 800, h: 600), hasFocus: windowID == 1,
                              state: number == 1 ? .shown : .otherSpace, isSticky: false)
            }
            view.spaces.append(Space(id: number, index: number, label: entry.name, icon: entry.icon,
                                     savedLayout: entry.keepsSavedLayout ? "Coding" : nil, type: .float, display: 1, hasFocus: number == 1, isVisible: number == 1))
            view.spaceWindows[number] = windows
        }
        // The sample windows' processes are made up: their icons come from the apps' files
        let paths = Dictionary(entries.flatMap(\.apps).map { ($0.name, $0.path) }, uniquingKeysWith: { first, _ in first })
        view.icon = { window in NSWorkspace.shared.icon(forFile: paths[window.app] ?? "/System/Applications/Mail.app") }
        view.focusedWindow = view.spaceWindows[1]?.first?.withTitle("Inbox")
        view.layoutMode = { space in entries.indices.contains(space.index - 1) ? entries[space.index - 1].layout : .off }
    }
}
