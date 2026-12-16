// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingsView.swift
//  TilingBud
//
//  The Settings window: a sidebar with the pages of `SettingsPage` in their groups and the page shown. The pages are in
//  Views/Settings/, one file each.
//

import SwiftUI
import Combine
import ApplicationServices
import CoreGraphics

struct SettingsView: View {
    /// Which features work, shown on Permissions & Features
    var readCapabilities: () -> [Capability: CapabilityStatus] = { [:] }
    var spaceCount = 9

    /// Permissions and system settings of the running backend
    let requirements: RequirementsModel

    /// Spaces and windows, for the space tiles of the Layout page
    var store: SpaceStore?
    /// Adds and removes spaces; nil when the backend cannot
    var spaceActions: SpaceActions?
    /// Whose spaces TilingBud started with
    var runningSpaceMode: SpaceMode = .native
    /// Per display (UUID), the Mission Control desktops workspaces leave unused
    var unusedDesktops: () -> [String: Int] = { [:] }
    /// The space a window rule's `space` reaches now, for the apps a space's details list
    var ruleSpace: (WindowRule) -> Space? = { _ in nil }
    /// Arranges the managed spaces (native backend), for the list of windows it left floating
    var layoutManager: LayoutManager?
    /// Applies the window rules, for the rules' reports and the window properties they can set
    var ruleEngine: RuleEngine?
    /// The windows TilingBud leaves out for their level or tags, for Settings > Apps
    var unlistedWindows: () -> [UnlistedWindow] = { [] }
    /// Lists and arranges one of them until it closes
    var arrangeAnyway: (Int) -> Void = { _ in }
    /// The apps whose windows TilingBud cannot arrange because they refuse Accessibility, for Settings > Apps
    var refusingApps: () -> [RefusingApp] = { [] }
    /// Name of a window by its ID
    var windowName: (Int) -> String = { String(localized: "Window \($0)") }
    /// The socket of the `tilingbud` tool
    var commandServer: CommandServer?
    /// Runs a command as a shortcut does (saving and applying layouts)
    var perform: (Command) async throws -> CommandResult = { _ in CommandResult() }
    /// Opens the first start's assistant again (Settings > General)
    var openSetupAssistant: () -> Void = {}

    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared
    @State private var search = ""

    private static let contentMaxWidth: CGFloat = 760
    private static let sidebarWidth: CGFloat = 210

    private var searchResults: [SettingsSearchResult] { SettingsSearch.results(for: search) }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            // Sidebar (like System Settings)
            List(selection: $navigation.page) {
                // Where System Settings shows the Apple Account: TilingBud and whether it works as expected
                Section {
                    SidebarAppRow()
                    SidebarStatusRows(requirements: requirements, readCapabilities: readCapabilities, navigation: navigation)
                }
                if search.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        pageRow(.general)
                    }
                    // The pages that belong together under one header, as System Settings groups its panes
                    ForEach(SettingsPageGroup.allCases, id: \.self) { group in
                        Section {
                            ForEach(group.pages) { pageRow($0) }
                        } header: {
                            Text(group.title)
                        }
                    }
                } else {
                    Section {
                        if searchResults.isEmpty {
                            Text("No Results").foregroundStyle(.secondary)
                        }
                        ForEach(searchResults) { result in
                            Button {
                                if let anchor = result.anchor { navigation.open(anchor) } else { navigation.open(result.page) }
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: result.title)
                                        Text(verbatim: result.path).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    SettingsIcon(page: result.page)
                                }
                                // The whole row answers a click, not only its text
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar)
            // System Settings has no button to hide its sidebar
            .toolbar(removing: .sidebarToggle)
            // Fixed, as in System Settings: dragging its edge does not make it wider
            .navigationSplitViewColumnWidth(Self.sidebarWidth)
            .listStyle(.sidebar)
        } detail: {
            // The page title stands in the window's toolbar, as in System Settings
            VStack(spacing: 0) {
                if hasDisplayPicker {
                    DisplayChoiceBar()
                    Divider()
                }
                detail
            }
                .navigationTitle(navigation.location.title)
                .toolbar {
                    // Back and forward through the pages seen, as in System Settings
                    ToolbarItem(placement: .navigation) {
                        ControlGroup {
                            Button { navigation.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                                .disabled(navigation.backLocations.isEmpty)
                            Button { navigation.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                                .disabled(navigation.forwardLocations.isEmpty)
                        }
                        .controlGroupStyle(.navigation)
                    }
                }
                // The grouped form stops growing at about this width; a wider window would only add empty margins
                .frame(minWidth: 540, maxWidth: Self.contentMaxWidth, minHeight: 500)
        }
        .frame(minWidth: 760, maxWidth: Self.sidebarWidth + Self.contentMaxWidth, minHeight: 560)
        // A display chosen on one page would edit the next page's values without a sign of it
        .onChange(of: navigation.page) { if !hasDisplayPicker { configuration.settingsDisplay = nil } }
    }

    /// The pages whose values a display can have on its own
    private var hasDisplayPicker: Bool {
        [.menuBar, .controlBar, .borders, .layout].contains(navigation.page)
    }

    private func pageRow(_ page: SettingsPage) -> some View {
        Label {
            Text(verbatim: page.title)
        } icon: {
            SettingsIcon(page: page)
        }
        .tag(page)
    }

    @ViewBuilder private var detail: some View {
        switch navigation.page {
        case .general:
            GeneralPage(readCapabilities: readCapabilities, openSetupAssistant: openSetupAssistant, navigation: navigation)
        case .menuBar:
            MenuBarPage(navigation: navigation)
        case .spaces:
            if let store {
                SpacesPage(store: store, spaceActions: spaceActions, ruleSpace: ruleSpace, navigation: navigation, perform: perform,
                           placeCount: { [weak layoutManager] space in layoutManager?.placeCount(ofSpace: space.id) },
                           runningSpaceMode: runningSpaceMode, unusedDesktops: unusedDesktops)
            } else {
                Text("The spaces are not known yet.").foregroundColor(.secondary)
            }
        case .layout:
            if let store {
                LayoutPage(store: store, layoutManager: layoutManager, windowName: windowName, navigation: navigation)
            } else {
                Text("The spaces are not known yet.").foregroundColor(.secondary)
            }
        case .savedLayouts:
            if let store {
                SavedLayoutsPage(store: store, layoutManager: layoutManager, perform: perform, navigation: navigation)
            } else {
                Text("The spaces are not known yet.").foregroundColor(.secondary)
            }
        case .controlBar:
            ControlBarPage(navigation: navigation)
        case .borders:
            BordersPage(navigation: navigation)
        case .apps:
            AppsPage(store: store, ruleEngine: ruleEngine, unlistedWindows: unlistedWindows, arrangeAnyway: arrangeAnyway,
                     refusingApps: refusingApps, navigation: navigation)
        case .shortcuts:
            ShortcutsPage(spaceCount: spaceCount, store: store, navigation: navigation)
        case .signals:
            SignalsPage(navigation: navigation)
        case .keyboard:
            KeyboardPage(navigation: navigation)
        case .commandLine:
            CommandLinePage(server: commandServer, navigation: navigation)
        case .displays:
            DisplaysPage(navigation: navigation)
        case .features:
            FeaturesPage(readCapabilities: readCapabilities, requirements: requirements,
                         navigation: navigation)
        case .configurationFile:
            ConfigurationFilePage(store: store, navigation: navigation)
        }
    }
}
