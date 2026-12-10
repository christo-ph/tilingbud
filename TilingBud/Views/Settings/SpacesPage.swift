// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpacesPage.swift
//  TilingBud
//
//  Settings > Spaces: the spaces of every display as Mission Control shows them, grouped by display (main first; a
//  display that a space prefers and that is away keeps its spaces, with their place for now); a tile opens the space's name,
//  layout, display, the apps that open on it, its shortcuts and its removal, a "+" tile adds a space. Every change is written into the configuration file.
//

import SwiftUI

/// Adding and removing spaces (Mission Control through Accessibility).
struct SpaceActions {
    /// Adds a space at the end of the display with this number
    let create: (_ display: Int) async throws -> Void
    /// Removes the space with this ID; its windows move to a neighboring space
    let remove: (_ spaceID: Int) async throws -> Void
    /// Whether adding and removing works now, read on every redraw (a failure turns it off)
    let status: () -> CapabilityStatus?
    /// Offers the way again after it failed
    let retry: () -> Void
}

/// The spaces of the page by display: the connected displays main first, then each display a space prefers
/// (`[[space]] display`) that is away, holding those spaces with the place macOS gave them on a connected display
nonisolated enum SpaceGroups {
    struct Group {
        let name: String
        let isMain: Bool
        /// The display that holds the spaces of an away display for now; nil while the display is connected
        let awayOn: String?
        var spaces: [Space]
    }

    /// - Parameter displays: The connected displays, main display first
    static func groups(spaces: [Space], displays: [DisplayFacts], entries: [SpaceEntry]) -> [Group] {
        func isConnected(_ name: String) -> Bool {
            name.caseInsensitiveCompare("main") == .orderedSame || displays.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        // The display a space prefers while it is away: its first preferred display, unless one before it is connected
        var awayDisplay: [String: String] = [:]
        for entry in entries {
            if let away = entry.displays.first(where: { !isConnected($0) }),
               !entry.displays.prefix(while: { $0 != away }).contains(where: isConnected) {
                awayDisplay[entry.id] = away
            }
        }
        var away: [Group] = []
        var connected = displays.enumerated().map { position, display in
            Group(name: display.name, isMain: position == 0, awayOn: nil, spaces: [])
        }
        for space in spaces {
            let host = displays.firstIndex { $0.uuid.caseInsensitiveCompare(space.displayIdentifier ?? "") == .orderedSame }
                ?? (space.display - 1)
            if let name = space.stableID.flatMap({ awayDisplay[$0] }), connected.indices.contains(host) {
                if let index = away.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    away[index].spaces.append(space)
                } else {
                    away.append(Group(name: name, isMain: false, awayOn: connected[host].name, spaces: [space]))
                }
            } else if connected.indices.contains(host) {
                connected[host].spaces.append(space)
            }
        }
        return connected.filter { !$0.spaces.isEmpty } + away
    }
}

struct SpacesPage: View {
    /// The shared store; tests pass their own
    @ObservedObject var configuration = ConfigStore.shared
    @ObservedObject var store: SpaceStore
    /// The space whose details are open
    @State private var openSpace: Int?
    @State private var busy = false
    @State private var problem: String?

    /// Adds and removes spaces; nil when the backend cannot
    let spaceActions: SpaceActions?
    /// The space a window rule's `space` reaches now
    var ruleSpace: (WindowRule) -> Space? = { _ in nil }
    @ObservedObject var navigation: SettingsNavigation
    /// Runs a command (stopping a saved layout)
    var perform: (Command) async throws -> CommandResult = { _ in CommandResult() }
    /// How many places of the saved layout arranging a space are taken, of how many
    var placeCount: (Space) -> (taken: Int, all: Int)? = { _ in nil }
    /// The connected displays, main display first; tests pass their own
    var readDisplays: () -> [DisplayFacts] = { DisplayFacts.connected() }
    /// Whose spaces TilingBud started with
    var runningSpaceMode: SpaceMode = .native
    /// Per display (UUID), the Mission Control desktops workspaces leave unused
    var unusedDesktops: () -> [String: Int] = { [:] }
    /// Read again when the displays change; nil until then
    @State private var changedDisplays: [DisplayFacts]?

    private var config: AppConfig { configuration.config }

    private var editingStatus: CapabilityStatus? { spaceActions?.status() }
    private var canEditSpaces: Bool { editingStatus?.isAvailable == true }

    /// All spaces by display in Mission Control's order, full-screen spaces included (shown, never arranged)
    private var groups: [SpaceGroups.Group] {
        SpaceGroups.groups(spaces: store.snapshot.spaces.sorted { $0.index < $1.index }, displays: changedDisplays ?? readDisplays(), entries: config.spaceEntries)
    }

    var body: some View {
        Form {
            SettingsPageHeader(page: .spaces)
            SpaceModeSection(configuration: configuration, running: runningSpaceMode,
                             unused: SpaceModeSection.unused(unusedDesktops(), displays: changedDisplays ?? readDisplays()))
            spacesSection
            UnpluggedDisplaySection()
            MovingWindowPreviewSection(openShortcuts: { navigation.open(SettingsAnchor.shortcuts) })
            FocusSection()
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            changedDisplays = readDisplays()
        }
    }

    // MARK: - Spaces

    /// The height of a space tile, which the "+" and full-screen tiles take too
    private static let tileHeight: CGFloat = 82

    /// One card per display; the hint, a problem and the explanation follow the last one
    private var spacesSection: some View {
        ForEach(Array(groups.enumerated()), id: \.element.name) { position, group in
            if position == 0 {
                displayCard(group, isLast: groups.count == 1).settingsAnchor(.spaces)
            } else {
                displayCard(group, isLast: position == groups.count - 1)
            }
        }
    }

    private func displayCard(_ group: SpaceGroups.Group, isLast: Bool) -> some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(group.spaces, id: \.id) { space in
                    if space.type == .fullscreen {
                        fullScreenTile(space)
                    } else {
                        spaceTile(space, spacesOnDisplay: store.snapshot.spaces.filter { $0.display == space.display && $0.type != .fullscreen }.count,
                                  isAway: group.awayOn != nil)
                    }
                }
                if canEditSpaces, group.awayOn == nil, let display = group.spaces.first?.display { addTile(display: display) }
            }
            .padding(.vertical, 4)
            if isLast {
                if !canEditSpaces {
                    NativeSpaceEditingHint(reason: editingStatus?.advice.map { String(localized: $0) }, retry: spaceActions.map { actions in { run { actions.retry() } } })
                }
                if let problem {
                    Text(problem).font(.caption).foregroundColor(.orange)
                }
            }
        } header: {
            groupHeader(group)
        } footer: {
            if isLast {
                Text("Click a space for its name, layout, display and removal. A dimmed layout symbol follows the default layout (Layout). Names and layouts stay with their space when another space is added, removed or moved.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func addTile(display: Int) -> some View {
        Button {
            run { try await spaceActions?.create(display) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus").font(.title2)
                Text("Add Space").font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .help("Add a space at the end of display \(display)")
    }

    /// The icons of the apps with windows on the space, windows on all spaces left out, at most four
    private func appIcons(on space: Space) -> [NSImage] {
        var seen: Set<Int> = []
        let pids = store.snapshot.windows.filter { $0.space == space.id && !$0.isSticky }.map(\.pid).filter { seen.insert($0).inserted }
        return pids.prefix(4).compactMap { NSRunningApplication(processIdentifier: pid_t($0))?.icon }
    }

    /// Runs a space change and shows what went wrong; the store is read again afterwards.
    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        problem = nil
        Task {
            do { try await action() } catch { problem = error.localizedDescription }
            await store.refresh(force: true)
            busy = false
        }
    }

    /// The display's name with a symbol; the main display has a badge, an away display says where its spaces are for now
    private func groupHeader(_ group: SpaceGroups.Group) -> some View {
        HStack(spacing: 6) {
            Image(systemName: group.awayOn == nil ? "display" : "exclamationmark.triangle")
                .foregroundStyle(group.awayOn == nil ? Color.secondary : Color.orange)
            Text(verbatim: group.name).fontWeight(.semibold)
            if group.isMain && groups.count > 1 {
                Text("Main")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.25)))
            }
            if let host = group.awayOn {
                Text("not connected · on \(host) for now").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// A space of an away display shows its place on the display that holds it now, with a dashed outline
    private func spaceTile(_ space: Space, spacesOnDisplay: Int, isAway: Bool = false) -> some View {
        let own = config.ownLayoutMode(of: space)
        let mode = own ?? config.layout
        let label = config.name(of: space) ?? ""
        let number = space.displayPosition ?? space.index
        let tileName = label.isEmpty ? "\(number)" : "\(number) \(label)"
        let apps = appIcons(on: space)
        return Button {
            openSpace = space.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: "\(number)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Circle().fill(space.isVisible ? Color.accentColor : Color.secondary.opacity(0.25)))
                        .foregroundStyle(space.isVisible ? Color.white : Color.primary)
                    Spacer()
                    if space.isStandIn {
                        Text("Stand-in").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Image(nsImage: LayoutSymbol.image(for: mode, size: 14))
                            .opacity(own == nil ? 0.45 : 1)
                            .help(mode.displayName)
                    }
                }
                HStack(spacing: 4) {
                    if let icon = config.spaceEntry(of: space)?.icon { SpaceIconView(icon: icon) }
                    Text(verbatim: label.isEmpty ? String(localized: "Space \(number)") : label)
                        .font(.callout.weight(space.isVisible ? .semibold : .regular))
                        .foregroundStyle(label.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(1)
                }
                // The saved layout arranging the space
                if let layout = config.keptLayout(of: space) {
                    Label { Text(verbatim: layout) } icon: { Image(systemName: "rectangle.3.group") }
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .help("Arranged by the saved layout \(layout)")
                }
                HStack(spacing: 3) {
                    ForEach(apps.indices, id: \.self) { Image(nsImage: apps[$0]).resizable().frame(width: 18, height: 18) }
                }
                .frame(height: 18)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isAway {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4]))
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(space.isVisible ? Color.accentColor : .clear, lineWidth: 1.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(get: { openSpace == space.id }, set: { if !$0 { openSpace = nil } }), arrowEdge: .bottom) {
            SpaceDetail(space: space, windows: store.snapshot.windows, canRemove: canEditSpaces && spacesOnDisplay > 1, busy: busy, ruleSpace: ruleSpace,
                        openRules: { openSpace = nil; navigation.open(SettingsAnchor.rules) },
                        stopLayout: { run { _ = try await perform(.clearLayoutPreset(space: space.index)) } },
                        placeCount: placeCount(space)) {
                openSpace = nil
                run { try await spaceActions?.remove(space.id) }
            }
        }
        .help(own == nil ? String(localized: "Space \(space.index): default layout") : String(localized: "Space \(space.index): \(mode.displayName)"))
        .accessibilityLabel(own == nil
            ? Text("Space \(tileName), \(mode.shortName), default")
            : Text("Space \(tileName), \(mode.shortName)"))
    }

    /// A full-screen app's space, as Mission Control shows it among the desktops: no name, layout or removal here
    private func fullScreenTile(_ space: Space) -> some View {
        let app = store.snapshot.windows.first { $0.space == space.id }?.app
        return VStack(spacing: 4) {
            Text(verbatim: app ?? String(localized: "Full screen"))
                .font(.caption.weight(space.isVisible ? .bold : .regular))
                .lineLimit(1)
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.title2)
            Text("Full screen").font(.caption2)
        }
        .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
        .foregroundStyle(.secondary)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3])))
        .help(String(localized: "Full-screen space; it ends when the app leaves full screen"))
        .accessibilityElement(children: .combine)
    }

}

/// Name, layout and display of one space, the apps that open on it, its shortcuts, and its removal.
private struct SpaceDetail: View {
    @ObservedObject private var configuration = ConfigStore.shared
    let space: Space
    /// The open windows, whose titles the app list offers
    let windows: [Window]
    let canRemove: Bool
    let busy: Bool
    let ruleSpace: (WindowRule) -> Space?
    /// Opens the rules under Apps, for a rule that does more than open an app here
    let openRules: () -> Void
    /// Ends the saved layout the space keeps, as "Stop Using" does
    let stopLayout: () -> Void
    /// How many places of its saved layout are taken, of how many
    let placeCount: (taken: Int, all: Int)?
    let remove: () -> Void
    @State private var name = ""
    @State private var confirmRemoval = false
    @StateObject private var recorder = ShortcutRecording()
    @ObservedObject private var savedLayouts = LayoutStore.shared
    @State private var catalog = AppCatalog(urls: [:])

    /// The layout of the space's display for spaces without one of their own: `[tiling] layout`, or a display
    /// profile's on that display
    private var defaultLayout: LayoutMode {
        let connected = DisplayFacts.connected()
        guard let display = DisplayFacts.of(space, in: connected) else { return configuration.config.layout }
        return configuration.resolved(for: display, in: connected).config.layout
    }

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Space \(space.index)"))
                .onSubmit(saveName)
            LabeledContent("Symbol") {
                SpaceIconPicker(icon: Binding(
                    get: { configuration.config.spaceEntry(of: space)?.icon },
                    set: { icon in
                        if let icon {
                            configuration.setSpaceValue(.string(icon.text), forKey: "icon", of: space)
                        } else {
                            configuration.removeSpaceValue(forKey: "icon", of: space)
                        }
                    }))
            }
            Picker("Layout", selection: Binding<LayoutMode?>(
                get: { configuration.config.ownLayoutMode(of: space) },
                set: { mode in
                    if let mode {
                        configuration.setSpaceValue(.string(mode.rawValue), forKey: "layout", of: space)
                    } else {
                        configuration.removeSpaceValue(forKey: "layout", of: space)
                    }
                }
            )) {
                Label { Text("Default (\(defaultLayout.shortName))") } icon: { Image(nsImage: LayoutSymbol.image(for: defaultLayout)) }
                    .tag(LayoutMode?.none)
                ForEach(LayoutMode.allCases, id: \.self) { mode in
                    Label { Text(mode.shortName) } icon: { Image(nsImage: LayoutSymbol.image(for: mode)) }.tag(LayoutMode?.some(mode))
                }
            }
            Picker("Display", selection: Binding<String?>(
                get: { configuration.config.spaceEntry(of: space)?.displays.first },
                set: { name in
                    if let name {
                        configuration.setSpaceValue(.string(name), forKey: "display", of: space)
                    } else {
                        configuration.removeSpaceValue(forKey: "display", of: space)
                    }
                }
            )) {
                Text("Where macOS puts it").tag(String?.none)
                Text("Main display").tag(String?.some("main"))
                ForEach(displayChoices, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
            }
            .help("The display this space belongs on. While it is not connected, the space is on the main display; when it is connected again, TilingBud moves the space back through Mission Control.")
            Picker("Saved layout", selection: Binding<String?>(
                get: { configuration.config.keptLayout(of: space) },
                set: { name in
                    // Kept from now on and arranged at once; "None" ends it as "Stop Using" does
                    if let name {
                        configuration.setSpaceValue(.string(name), forKey: "layout_preset", of: space)
                    } else {
                        stopLayout()
                    }
                }
            )) {
                Text("None").tag(String?.none)
                ForEach(savedLayouts.layouts.keys.sorted(), id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
            }
            .help("The space is arranged by this layout whenever it is managed: each window in its place (Layout & Tiling › Saved Layouts).")
            if let placeCount, configuration.config.keptLayout(of: space) != nil {
                LabeledContent("Places") { Text("\(placeCount.taken) of \(placeCount.all) taken") }
            }
            opensHereSection
            shortcutsSection
            if canRemove {
                Button("Remove Space…", role: .destructive) { confirmRemoval = true }
                    .disabled(busy)
                    .confirmationDialog("Remove space \(space.index)?", isPresented: $confirmRemoval) {
                        Button("Remove Space", role: .destructive, action: remove)
                    } message: {
                        Text("Its windows move to a neighboring space. The spaces after it move down by one number and keep their names and layouts. Its own name and layout stay in the configuration file; Configuration File lists them for removal.")
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .onAppear {
            name = configuration.config.name(of: space) ?? ""
            catalog = AppCatalog.current(windows: windows)
        }
        .onDisappear {
            saveName()
            recorder.stop()
        }
        .confirmsShortcutMove(recorder)
    }

    /// The apps whose rule opens their windows here: a rule of only the app and this space is added and removed here,
    /// a rule that does more is changed under Apps
    private var opensHereSection: some View {
        let rules = SpaceOpeningRules.rules(configuration.config.rules, reaching: space, target: ruleSpace)
        return Section {
            ForEach(rules, id: \.line) { rule in
                let app = rule.app ?? rule.bundle ?? rule.titlePattern ?? ""
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        AppLabel(name: app, catalog: catalog)
                        if let title = rule.titlePattern, rule.app != nil {
                            Text("titled /\(title)/").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if SpaceOpeningRules.isPlain(rule) {
                        Button {
                            configuration.removeArrayTable("rule", atLine: rule.line)
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove the rule")
                    } else {
                        Button("More under Apps", action: openRules)
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            AddAppMenu(title: "Add App", catalog: catalog, excluded: rules.filter { $0.titlePattern == nil }.compactMap(\.app)) { app, pattern in
                configuration.appendArrayTable("rule", entries: SpaceOpeningRules.newRule(
                    app: app, title: pattern, target: configuration.config.ruleEntries(sendingTo: space)))
            }
        } header: {
            Text("Opens Here")
        }
    }

    /// Switching to this space and moving the focused window here, recorded as on the Shortcuts page
    private var shortcutsSection: some View {
        let config = configuration.config
        let commands = SpaceShortcutRows(reference: config.reference(to: space), references: config.references(reaching: space))
        let rows: [(title: LocalizedStringKey, command: Command, sameAs: Set<Command>)] = [
            ("Switch here", commands.switchCommand, commands.switchCommands),
            ("Move the window here", commands.moveCommand, commands.moveCommands),
            ("Move the window here and follow", commands.followCommand, commands.followCommands),
        ]
        return Section {
            ForEach(rows, id: \.command) { row in
                LabeledContent(row.title) {
                    ShortcutRecorderField(recorder: recorder, command: row.command, sameAs: row.sameAs)
                }
            }
            if let warning = recorder.warning {
                Text(verbatim: warning).foregroundColor(.orange).font(.caption)
            }
        } header: {
            Text("Shortcuts")
        }
    }

    /// The other connected displays by name, and the one the file names if it is not connected now
    private var displayChoices: [String] {
        var names = DisplayFacts.connected().dropFirst().map(\.name)
        if let chosen = configuration.config.spaceEntry(of: space)?.displays.first, chosen.caseInsensitiveCompare("main") != .orderedSame,
           !names.contains(where: { $0.caseInsensitiveCompare(chosen) == .orderedSame }) {
            names.append(chosen)
        }
        return names
    }

    /// An empty name removes the entry, so the menu bar shows the number again.
    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed != (configuration.config.name(of: space) ?? "") else { return }
        if trimmed.isEmpty {
            configuration.removeSpaceValue(forKey: "name", of: space)
        } else {
            configuration.renameSpace(space, to: trimmed)
        }
    }
}

/// Shown instead of "Add Space" when TilingBud cannot add or remove spaces: why, and how to do it in macOS.
struct NativeSpaceEditingHint: View {
    let reason: String?
    /// Nil when there is nothing to try again (the backend has no way at all)
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TilingBud cannot add or remove spaces here").font(.subheadline)
            if let reason {
                Text(reason).font(.caption).foregroundColor(.secondary)
            }
            Text("In macOS: open Mission Control (F3, Control-Up Arrow, or swipe up with three fingers) and click + at the right end of the spaces bar at the top. To remove a space, move the pointer onto it there and click ×.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Mission Control", action: openMissionControl)
                if let retry { Button("Try Again", action: retry) }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Whose spaces TilingBud works on (`spaces`): the Mission Control spaces, or workspaces of its own on the one space each
/// display shows, each a card with a small picture and what the user notices of it. The choice applies at the next start,
/// so a change offers the restart.
struct SpaceModeSection: View {
    @ObservedObject var configuration = ConfigStore.shared
    /// The mode TilingBud started with
    let running: SpaceMode
    /// Displays with Mission Control spaces that workspaces leave unused, main display first
    let unused: [(display: String, count: Int)]
    var restart: () -> Void = { PermissionGuidePanel.reopenTilingBud() }
    /// The mode recommended for this Mac's macOS
    var recommended = SpaceMode.recommended()

    /// The displays of `counts` (by UUID) with their names, in the order of `displays`
    static func unused(_ counts: [String: Int], displays: [DisplayFacts]) -> [(display: String, count: Int)] {
        let byDisplay = Dictionary(counts.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: +)
        return displays.compactMap { display in
            byDisplay[display.uuid.uppercased()].flatMap { $0 > 0 ? (display.name, $0) : nil }
        }
    }

    static func choose(_ mode: SpaceMode, in configuration: ConfigStore) {
        configuration.setValue(.string(mode.rawValue), forKey: "spaces")
    }

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                ForEach(SpaceMode.allCases, id: \.self) { mode in
                    SpaceModeCard(mode: mode, isChosen: configuration.config.spaces == mode, isRecommended: recommended == mode) {
                        Self.choose(mode, in: configuration)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            if recommended == .virtual {
                Text("Recommended on this Mac: this macOS moves a window to another Mission Control space only by a visible drag.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if configuration.config.spaces != running {
                HStack {
                    Label("Takes effect when TilingBud starts again.", systemImage: "info.circle")
                    Spacer()
                    Button("Restart TilingBud", action: restart)
                }
            }
            if running == .virtual, !unused.isEmpty {
                HStack(alignment: .top) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(unused, id: \.display) { entry in
                                Text("Unused Mission Control spaces on \(entry.display): \(entry.count)")
                            }
                            Text("Remove all but the one each display shows in Mission Control; each window goes into the workspace of its space.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Open Mission Control", action: openMissionControl)
                }
            }
        } header: {
            Text("Space Mode")
        }
        .settingsAnchor(.spaceMode)
    }
}

/// One space mode as a card to choose: a small picture, its name and three things the user notices of it
private struct SpaceModeCard: View {
    let mode: SpaceMode
    let isChosen: Bool
    let isRecommended: Bool
    let choose: () -> Void

    private var title: String {
        switch mode {
        case .native: String(localized: "Mission Control spaces")
        case .virtual: String(localized: "TilingBud workspaces")
        }
    }

    private var points: [String] {
        switch mode {
        case .native:
            [String(localized: "The spaces of macOS: Mission Control, swiping between desktops"),
             String(localized: "Switching slides as in macOS"),
             String(localized: "Moving a window to another space works as far as macOS allows it")]
        case .virtual:
            [String(localized: "TilingBud's own, on the one space each display shows"),
             String(localized: "Switching is instant"),
             String(localized: "Hidden windows wait at the lower edge of their display; a thin strip stays in view")]
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    SpaceModePicture(mode: mode)
                    Spacer()
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                }
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if isRecommended {
                        Text("Recommended")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(points, id: \.self) { point in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "•")
                            Text(point).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Color.primary.opacity(isChosen ? 0.06 : 0.03)))
            .overlay(shape.strokeBorder(isChosen ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isChosen ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// A small picture of a space mode: three desktops side by side, or one display whose hidden windows wait at its lower
/// edge
struct SpaceModePicture: View {
    let mode: SpaceMode

    var body: some View {
        switch mode {
        case .native:
            HStack(spacing: 4) {
                ForEach(0..<3) { index in
                    desktop(highlighted: index == 0).frame(width: 30, height: 20)
                }
                Image(systemName: "arrow.left.and.right").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(height: 44)
        case .virtual:
            ZStack(alignment: .bottomTrailing) {
                desktop(highlighted: true)
                HStack(spacing: 3) {
                    window.frame(width: 22, height: 14)
                    window.frame(width: 22, height: 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                // The hidden windows: only their top edge in view at the lower edge of the display
                HStack(spacing: 2) {
                    ForEach(0..<3) { _ in Capsule().fill(Color.secondary).frame(width: 8, height: 2) }
                }
                .padding(.trailing, 5)
                .padding(.bottom, 2)
            }
            .frame(width: 96, height: 44)
        }
    }

    private func desktop(highlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(highlighted ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
    }

    private var window: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Color.primary.opacity(0.18))
    }
}

/// Opens Mission Control, where macOS adds and removes spaces
private func openMissionControl() {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher") {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// What happens to the first space of a display that goes away (`stand_in_first_spaces`)
struct UnpluggedDisplaySection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        Section {
            SettingToggle(title: "Stand in for the first space",
                          explanation: "When a display goes away, macOS removes its first space and puts that space's windows on the first space of the main display. TilingBud adds a stand-in space with the same name and windows on the main display, before the display's other spaces. When the display returns, macOS takes the windows back and the stand-in is removed.",
                          isOn: Binding(
                              get: { configuration.config.standInFirstSpaces },
                              set: { configuration.setValue(.bool($0), forKey: "stand_in_first_spaces") }),
                          reset: configuration.reset("stand_in_first_spaces", value: configuration.config.standInFirstSpaces,
                                                     default: AppConfig().standInFirstSpaces))
            Label("Experimental: this goes through Mission Control, which opens for a moment. Some displays report that they went away only 10 to 25 seconds later. When Mission Control refuses, the windows stay on the first space of the main display.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundColor(.secondary)
        } header: {
            Text("When a Display Is Unplugged")
        }
        .settingsAnchor(.unpluggedDisplay)
    }
}

/// Where the pointer goes when the focus moves to another display
struct FocusSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        Section {
            SettingToggle(title: "Pointer follows the focus to another display",
                          explanation: "When a space or window on another display gets the focus, move the pointer to it",
                          isOn: Binding(
                              get: { configuration.config.mouseFollowsFocus },
                              set: { configuration.setValue(.bool($0), forKey: "mouse_follows_focus", inTable: "tiling") }),
                          reset: configuration.reset("mouse_follows_focus", inTable: "tiling", value: configuration.config.mouseFollowsFocus,
                                                     default: AppConfig().mouseFollowsFocus))
            SettingRow(title: Text("Focus follows the mouse"),
                       explanation: Text("The window under the pointer gets the focus"),
                       detail: configuration.config.focusFollowsMouse == .autofocus && !FocusFollowsMouse.canFocusWithoutRaise
                           ? Text("Focus Only is not available on this Mac: the window comes to the front") : nil,
                       reset: configuration.reset("focus_follows_mouse", inTable: "tiling", value: configuration.config.focusFollowsMouse,
                                                  default: AppConfig().focusFollowsMouse)) {
                Picker("Focus follows the mouse", selection: Binding(
                    get: { configuration.config.focusFollowsMouse },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "focus_follows_mouse", inTable: "tiling") }
                )) {
                    Text("Off").tag(FocusFollowsMouseMode.off)
                    Text("Raise").tag(FocusFollowsMouseMode.autoraise)
                    Text("Focus Only").tag(FocusFollowsMouseMode.autofocus)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        } header: {
            Text("Focus")
        }
        .settingsAnchor(.focus)
    }
}
