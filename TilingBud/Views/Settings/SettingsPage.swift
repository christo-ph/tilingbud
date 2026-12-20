// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingsPage.swift
//  TilingBud
//
//  The map of the Settings window: its pages and the sections a page can be opened at. The
//  sidebar, the menu bar menu and links from other pages all use it.
//

import SwiftUI
import Combine

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case menuBar
    case controlBar
    case borders
    case spaces
    case layout
    case savedLayouts
    case apps
    case keyboard
    case shortcuts
    case signals
    case commandLine
    case displays
    case features
    case configurationFile

    var id: String { rawValue }

    var title: String { String(localized: titleResource) }

    var titleResource: LocalizedStringResource {
        switch self {
        case .general: return "General"
        case .menuBar: return "Menu Bar"
        case .controlBar: return "Control Bar"
        case .borders: return "Borders"
        case .spaces: return "Spaces"
        case .layout: return "Layout & Tiling"
        case .savedLayouts: return "Saved Layouts"
        case .apps: return "Apps"
        case .shortcuts: return "Shortcuts"
        case .signals: return "Signals"
        case .keyboard: return "Keyboard"
        case .commandLine: return "Command Line"
        case .displays: return "Displays"
        case .features: return "Permissions & Features"
        case .configurationFile: return "Configuration File"
        }
    }

    /// What the page is for, under its title in the page header
    var explanation: LocalizedStringResource {
        switch self {
        case .general:
            return "TilingBud shows your spaces in the menu bar and arranges their windows. Here you choose whether it starts with your Mac, see whether everything works, support it and keep it up to date."
        case .menuBar:
            return "Every space is a pill in the menu bar with the icons of its windows. Choose what a pill shows and how it looks."
        case .controlBar:
            return "A small bar at the edge of a space shows its layout, its windows and its floating windows. Choose when it shows, where and what it holds."
        case .borders:
            return "A colored border marks the window you work in. Choose its width, corners and colors, or turn it off."
        case .spaces:
            return "The spaces of every display as Mission Control shows them. Name them, choose their layout and display, add or remove them."
        case .layout:
            return "A layout arranges the windows of a space side by side without overlap. Choose the default layout, its options and the gaps."
        case .savedLayouts:
            return "A saved layout remembers where the window of each app goes. Save the arrangement of a space and apply it to any space again."
        case .apps:
            return "Rules for single apps: open on a space, float, dock to an edge, assign to all spaces or draw no border."
        case .shortcuts:
            return "Keyboard shortcuts for switching spaces, moving windows and every other command."
        case .signals:
            return "Commands that run when something happens: a window opens, the space changes, an app starts. A bar like SketchyBar redraws this way."
        case .keyboard:
            return "Caps Lock as Control, the key TilingBud's shortcuts are made for, and Escape when tapped. It applies in every app."
        case .commandLine:
            return "The tilingbud command runs every command from the terminal or a script, as the shortcuts do."
        case .displays:
            return "Profiles give a display its own settings, for example a simpler layout on the laptop's screen."
        case .features:
            return "The permissions TilingBud needs from macOS and which of its features work on this Mac."
        case .configurationFile:
            return "Every setting is stored in a text file you can edit. Here you find the file, its problems and its backups."
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gear"
        case .menuBar: return "menubar.rectangle"
        case .controlBar: return "sidebar.left"
        case .borders: return "square.dashed"
        case .spaces: return "rectangle.3.group"
        case .layout: return "rectangle.split.3x1"
        case .savedLayouts: return "rectangle.split.2x2"
        case .apps: return "square.grid.2x2"
        case .shortcuts: return "command"
        case .signals: return "bolt.horizontal"
        case .keyboard: return "keyboard"
        case .commandLine: return "terminal"
        case .displays: return "display"
        case .features: return "lock.shield"
        case .configurationFile: return "doc.text"
        }
    }
    /// The color of the page's icon, after the System Settings page it is closest to (General, Menu Bar, Desktop & Dock,
    /// Displays, Keyboard, Privacy & Security): gray or blue, as most of System Settings; nil for the black tile of
    /// Desktop & Dock
    var tint: Color? {
        switch self {
        case .general, .menuBar, .shortcuts, .signals, .keyboard, .commandLine, .configurationFile: return .gray
        case .spaces: return nil
        case .layout, .savedLayouts, .controlBar, .borders, .apps, .displays, .features: return .blue
        }
    }

    /// The sidebar group the page is listed in; nil for General, which stands first without a header
    var group: SettingsPageGroup? {
        switch self {
        case .general: return nil
        case .menuBar, .controlBar, .borders: return .appearance
        case .spaces, .layout, .savedLayouts, .apps: return .spacesAndWindows
        case .shortcuts, .signals, .keyboard, .commandLine: return .control
        case .displays, .features, .configurationFile: return .system
        }
    }
}

/// A header of the sidebar over the pages that belong together, as System Settings groups its panes
enum SettingsPageGroup: CaseIterable {
    case appearance
    case spacesAndWindows
    case control
    case system

    var title: LocalizedStringResource {
        switch self {
        case .appearance: return "Appearance"
        case .spacesAndWindows: return "Spaces & Windows"
        case .control: return "Keyboard & Scripts"
        case .system: return "System"
        }
    }

    var pages: [SettingsPage] { SettingsPage.allCases.filter { $0.group == self } }
}

/// How System Settings draws the icons of its sidebar: in color, or dark with a colored symbol, as the user chose under
/// Appearance > Icon & widget style
enum SettingsIconStyle {
    case standard
    case dark

    /// Defaults key of the icon style; `@AppStorage` on it redraws the icons when the user changes the style
    static let themeKey = "AppleIconAppearanceTheme"

    /// The style System Settings uses now. The choice is stored as `AppleIconAppearanceTheme` ("RegularDark",
    /// "RegularAutomatic", …; missing for the default); "Automatic" follows light and dark mode. Clear and tinted
    /// icons are drawn as the standard style.
    // macos-behavior: icon-appearance-theme
    static func current(darkMode: Bool, theme: String) -> SettingsIconStyle {
        if theme.hasSuffix("Dark") { return .dark }
        if theme.hasSuffix("Automatic") && darkMode { return .dark }
        return .standard
    }
}

/// A page's symbol on a rounded square, drawn like the icons of System Settings' sidebar: a light-to-dark gradient, a
/// hairline rim and a soft shadow; in the dark style a nearly black tile with the symbol in the page's color
struct SettingsIcon: View {
    let symbol: String
    let tint: Color?
    var size: CGFloat = 24
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SettingsIconStyle.themeKey) private var iconTheme = ""

    init(page: SettingsPage, size: CGFloat = 24) {
        symbol = page.symbol
        tint = page.tint
        self.size = size
    }

    var body: some View {
        let style = SettingsIconStyle.current(darkMode: colorScheme == .dark, theme: iconTheme)
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        shape
            .fill(fill(style))
            .overlay {
                // Scaled into the tile, so a wide symbol fits as a narrow one does
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .foregroundStyle(symbolColor(style))
                    // On the dark tile the colors are the dark appearance's (a lighter blue), in light mode too
                    .environment(\.colorScheme, style == .dark ? .dark : colorScheme)
                    .padding(size * 0.16)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(style == .dark ? 0.12 : 0.3), lineWidth: 0.5) }
            // Drawn as one image: in the light sidebar the list blends its content with the background, which
            // darkened the symbol's color
            .drawingGroup()
            .shadow(color: .black.opacity(0.18), radius: size * 0.03, y: size * 0.02)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private func fill(_ style: SettingsIconStyle) -> LinearGradient {
        // The dark tile is nearly black, darker than the sidebar, as in System Settings
        let base: Color = style == .dark ? Color(white: 0.05) : (tint ?? Color(white: 0.1))
        let top: Color = style == .dark ? Color(white: 0.11) : (tint.map { $0.mix(with: .white, by: 0.25) } ?? Color(white: 0.3))
        return LinearGradient(colors: [top, base], startPoint: .top, endPoint: .bottom)
    }

    private func symbolColor(_ style: SettingsIconStyle) -> Color {
        guard style == .dark else { return .white }
        return tint == .gray || tint == nil ? Color(white: 0.85) : (tint ?? .white)
    }
}

/// A section a page can be opened at; it is scrolled into view.
enum SettingsAnchor: String, CaseIterable {
    case startup, status, updates
    case menuBar, appearance, icons, spaceLabels, windowTitle, menuBarDisplay
    case spaceMode, spaces
    case gaps, splitOptions, mainOptions, stackedOptions, scrollOptions, floatToggle, notArranged, movingByHand, dockedZone, layoutDefaults
    case controlBar, controlBarAppearance, controlBarSections, controlBarLabel, controlBarActions
    case borders, focus, unpluggedDisplay
    case rules
    case shortcuts, shortcutHelp, keyboardReaders, signals, keyboardKeys, windowDrag, commandLine, aiApps
    case permissions, features, displays, configurationFile, unusedSpaces, problems, backups, performance, ownUse

    var page: SettingsPage {
        switch self {
        case .startup, .status, .updates: return .general
        case .menuBar, .appearance, .icons, .spaceLabels, .windowTitle, .menuBarDisplay: return .menuBar
        case .controlBar, .controlBarAppearance, .controlBarSections, .controlBarLabel, .controlBarActions: return .controlBar
        case .borders: return .borders
        case .spaceMode, .spaces, .focus, .unpluggedDisplay: return .spaces
        case .layoutDefaults, .splitOptions, .mainOptions, .stackedOptions, .scrollOptions, .gaps, .dockedZone, .floatToggle, .notArranged, .movingByHand:
            return .layout
        case .rules: return .apps
        case .shortcuts, .shortcutHelp, .keyboardReaders: return .shortcuts
        case .signals: return .signals
        case .keyboardKeys, .windowDrag: return .keyboard
        case .commandLine, .aiApps: return .commandLine
        case .displays: return .displays
        case .permissions, .features, .performance, .ownUse: return .features
        case .configurationFile, .unusedSpaces, .problems, .backups: return .configurationFile
        }
    }

    /// Configuration keys (`table.key`, the root table without a prefix) each section edits. Every key of the
    /// file's schema is in exactly one section, except `fileOnlyKeys`.
    static let keys: [SettingsAnchor: [String]] = [
        .menuBar: ["menu_bar.show"],
        .appearance: ["menu_bar.theme", "menu_bar.segmented", "menu_bar.label_block", "menu_bar.block_color"],
        .icons: ["menu_bar.show_icons", "menu_bar.icon_grouping", "menu_bar.highlight_active_icon", "menu_bar.show_sticky_windows",
                 "menu_bar.compact_icons"],
        .spaceLabels: ["menu_bar.label"],
        .windowTitle: ["menu_bar.show_window_title", "menu_bar.title_width"],
        .menuBarDisplay: ["menu_bar.displays", "menu_bar.auto_shrink", "menu_bar.hover_panel_width", "menu_bar.left_margin", "menu_bar.right_margin"],
        .spaceMode: ["spaces"],
        .spaces: ["space.name", "space.icon", "space.layout", "space.display", "space.layout_preset"],
        .layoutDefaults: ["tiling.layout", "tiling.layout_cycle", "tiling.ratio_steps"],
        .floatToggle: ["tiling.float_position", "tiling.tile_position"],
        .movingByHand: ["tiling.drag_keeps_place"],
        .splitOptions: ["tiling.split_ratio", "tiling.new_window_placement", "tiling.auto_balance", "tiling.split_width_multiplier",
                        "tiling.bsp_inner_gap", "tiling.bsp_outer_gap"],
        .mainOptions: ["tiling.main_position", "tiling.main_ratio", "tiling.main_count", "tiling.main_inner_gap", "tiling.main_outer_gap"],
        .stackedOptions: ["tiling.stacked_inner_gap", "tiling.stacked_outer_gap"],
        .scrollOptions: ["tiling.scroll_width", "tiling.scroll_widths", "tiling.scroll_heights", "tiling.scroll_reveal", "tiling.scroll_swipe_fingers",
                         "tiling.scroll_modifier", "tiling.scroll_inner_gap", "tiling.scroll_outer_gap"],
        .gaps: ["tiling.inner_gap", "tiling.outer_gap"],
        .dockedZone: ["tiling.dock_zone", "tiling.dock_size"],
        .controlBar: ["control_bar.show", "control_bar.edge", "control_bar.replaces_stack_bar",
                      "control_bar.covered_floating", "control_bar.all_spaces_windows",
                      "control_bar.icon_grouping"],
        .controlBarAppearance: ["control_bar.theme", "control_bar.size", "control_bar.background_opacity", "control_bar.border",
                                "control_bar.label_block", "control_bar.block_color"],
        .controlBarSections: ["control_bar.sections", "control_bar.sections_center", "control_bar.sections_end"],
        .controlBarLabel: ["control_bar.label"],
        .controlBarActions: ["control_bar.actions"],
        .borders: ["borders.enabled", "borders.width", "borders.radius", "borders.focused_color", "borders.unfocused_color",
                   "borders.order", "borders.follow_without_events"],
        .focus: ["tiling.mouse_follows_focus", "tiling.focus_follows_mouse"],
        .unpluggedDisplay: ["stand_in_first_spaces"],
        .rules: ["apply_rules_at_launch"],
        .displays: ["display_profile.*"],
        .performance: ["performance.title_update_interval", "performance.poll_interval"],
        .keyboardKeys: ["keyboard.caps_lock_control_escape", "keyboard.tap_ms"],
        .windowDrag: ["keyboard.drag_windows", "keyboard.drag_modifier", "keyboard.right_drag"],
        .updates: ["updates.check", "updates.install"],
        .shortcutHelp: ["keyboard.shortcut_hints"],
        .aiApps: ["mcp.enabled"],
    ]

    /// Keys only written by TilingBud itself: the identifier of a `[[space]]` entry
    static let fileOnlyKeys: Set<String> = ["space.id"]

    /// Menu entries for what needs the user, each with the section that explains it: problems in the configuration
    /// file, features not available
    static func attention(problems: Int, unavailableFeatures: Int) -> [(title: String, anchor: SettingsAnchor)] {
        var entries: [(title: String, anchor: SettingsAnchor)] = []
        if problems > 0 {
            entries.append((String(localized: "\(problems) problems in the configuration file…"), .problems))
        }
        if unavailableFeatures > 0 {
            entries.append((String(localized: "\(unavailableFeatures) features not available…"), .features))
        }
        return entries
    }

    /// The section that edits a key (`table.key`), else the section for its table, for opening Settings at a problem
    static func editing(key: String) -> SettingsAnchor {
        if let exact = keys.first(where: { $0.value.contains(key) })?.key { return exact }
        let table = key.split(separator: ".").first.map(String.init) ?? ""
        switch table {
        case "space": return .spaces
        case "rule": return .rules
        case "display_profile": return .displays
        case "shortcuts": return .shortcuts
        case "signal": return .signals
        case "menu_bar": return .icons
        case "tiling": return .gaps
        case "borders": return .borders
        case "keyboard": return .keyboardKeys
        default: return table.hasPrefix("space.") ? .spaces : .configurationFile
        }
    }
}

/// Which page is shown and which section to bring into view; the sidebar, the menu and links set it.
/// A saved layout to edit, and the space whose layout menu asked for it: the editor offers to take its windows
struct LayoutEditRequest: Equatable {
    let name: String
    let space: Int?
}

@MainActor
final class SettingsNavigation: ObservableObject {
    /// Where the window is; every change is remembered for the back and forward buttons
    @Published private(set) var location = SettingsPage.general
    @Published private(set) var backLocations: [SettingsPage] = []
    @Published private(set) var forwardLocations: [SettingsPage] = []
    /// The section to scroll to once the page shows; cleared by the page after scrolling
    @Published var anchor: SettingsAnchor?
    /// A new rule to fill in (the window menu's "Rule for <app>…"); taken over by the rules section
    @Published var ruleDraft: RuleDraft?
    /// A saved layout whose editor opens (the layout menu's "Edit “<name>”…"); taken over by the Saved Layouts page
    @Published var layoutToEdit: LayoutEditRequest?
    /// False while the window is closed: SwiftUI keeps a closed window with its views, which would go on updating
    @Published var isWindowOpen = true

    /// The page shown; the sidebar's selection
    var page: SettingsPage {
        get { location }
        set { go(to: newValue) }
    }

    func open(_ page: SettingsPage) {
        go(to: page)
    }

    func open(_ anchor: SettingsAnchor) {
        go(to: anchor.page)
        self.anchor = anchor
    }

    /// Where the window was before, as the back arrow of System Settings
    func goBack() {
        guard let previous = backLocations.popLast() else { return }
        forwardLocations.append(location)
        location = previous
    }

    func goForward() {
        guard let next = forwardLocations.popLast() else { return }
        backLocations.append(location)
        location = next
    }

    private func go(to target: SettingsPage) {
        guard target != location else { return }
        backLocations.append(location)
        forwardLocations.removeAll()
        location = target
    }
}

extension View {

    /// Marks a section as a destination of `SettingsNavigation.open(_:)`
    func settingsAnchor(_ anchor: SettingsAnchor) -> some View {
        id(anchor)
    }

    /// Scrolls to the requested section of this page when it appears or the request changes; nothing without
    /// navigation (a page shown on its own, as in tests)
    @ViewBuilder
    func scrollsToSettingsAnchor(_ navigation: SettingsNavigation?) -> some View {
        if let navigation {
            modifier(ScrollToAnchor(navigation: navigation))
        } else {
            self
        }
    }
}

private struct ScrollToAnchor: ViewModifier {
    @ObservedObject var navigation: SettingsNavigation

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear { scroll(proxy) }
                .onChange(of: navigation.anchor) { scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let anchor = navigation.anchor, anchor.page == navigation.location else { return }
        // The page's rows are laid out on the next turn
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(anchor, anchor: .top) }
            navigation.anchor = nil
        }
    }
}
