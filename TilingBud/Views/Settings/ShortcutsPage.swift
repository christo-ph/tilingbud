// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutsPage.swift
//  TilingBud
//
//  Every action with its shortcut: one row per space for switching and for moving a window there,
//  then the other actions. A click on a shortcut records a new one, which replaces the old; a
//  combination another action had moves over after asking. Each shortcut shows whether macOS uses
//  the same keys or whether it could not be registered at all.
//

import SwiftUI
import AppKit

struct ShortcutsPage: View {
    /// Number of spaces when the spaces are not known (tests)
    var spaceCount = 9
    /// The spaces, for their numbers and names
    var store: SpaceStore?
    /// Nil where the view is shown on its own (tests)
    var navigation: SettingsNavigation?

    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var savedLayouts = LayoutStore.shared
    @ObservedObject private var controller = ShortcutController.shared

    @StateObject private var recorder = ShortcutRecording()
    /// The command chosen to add a shortcut for: entry of `CommandCatalog.entries` and its argument
    @State private var chosenEntry = CommandCatalog.entries[0].title
    @State private var chosenArgument = 0
    /// An app to open, a shell command or a list chosen to add a shortcut for
    @State private var chosenAction: ShortcutAction?
    @State private var editing: ShortcutActionEditor.Kind?
    /// Where a new shortcut goes: `shortcuts` or a mode's table
    @State private var addTable = "shortcuts"
    /// The apps to choose from, read when the page appears
    @State private var catalog = AppCatalog(urls: [:])
    /// Recommended shortcuts that were left out because their keys belong to another action
    @State private var skippedRecommendations: [String] = []
    /// Words to find commands by; while it is not empty the page lists only what it finds
    @State private var query = ""
    /// While the search field has focus, TilingBud's shortcuts are suspended and a press of keys is looked up
    @FocusState private var isSearchFocused: Bool
    @State private var searchMonitor: Any?
    /// The keys last pressed in the search field, shown there as long as its text is their name
    @State private var searchPress: ShortcutPress?
    /// Programs that see key presses before the shortcuts, read again every few seconds while the page is shown
    @State private var interception = ShortcutInterception.none

    /// macOS's own shortcuts, read when the page appears and when TilingBud comes back to the front (they may have
    /// changed in System Settings); reading them per row made typing in the search field slow
    @State private var systemShortcuts: [KeyCombo: String] = [:]

    /// A space's rows: its number and name and the commands of its rows
    private struct SpaceRow {
        let number: Int
        let name: String?
        let commands: SpaceShortcutRows
    }

    private var spaces: [SpaceRow] {
        let known = store?.snapshot.spaces.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index } ?? []
        if known.isEmpty {
            return (1...max(1, spaceCount)).map { SpaceRow(number: $0, name: nil, commands: SpaceShortcutRows(reference: .index($0), references: [.index($0)])) }
        }
        let config = configuration.config
        return known.map {
            SpaceRow(number: $0.index, name: config.name(of: $0),
                     commands: SpaceShortcutRows(reference: config.reference(to: $0), references: config.references(reaching: $0)))
        }
    }

    /// The commands a row of the action stands for: a space's row also holds the shortcuts that reach its space another
    /// way, by number or by name
    private static func commands(of action: Command, in spaces: [SpaceRow]) -> Set<Command> {
        for space in spaces {
            if action == space.commands.switchCommand { return space.commands.switchCommands }
            if action == space.commands.moveCommand { return space.commands.moveCommands }
        }
        return [action]
    }

    private static let otherActions: [Command] = [
        .focusSpace(.next), .focusSpace(.prev), .tileSpace(nil), .balanceSpace, .toggleAutoBalance, .toggleFloat(), .createSpace, .refresh, .openSettings,
        .chooseLayoutPreset, .showOverview(space: nil), .askToSaveLayoutPreset, .clearLayoutPreset(space: nil),
    ]

    /// The other actions and arranging by each saved layout
    private var actions: [Command] {
        Self.otherActions + savedLayouts.layouts.keys.sorted().map { Command.applyLayoutPreset($0, space: nil) }
    }

    var body: some View {
        Form {
            SettingsPageHeader(page: .shortcuts)
            searchSection
            if let warning = recorder.warning {
                Section { Text(verbatim: warning).foregroundColor(.orange) }
            }
            interceptorSection
            if query.isEmpty {
                Section { FunctionKeysStatus() }
                ShortcutTesterSection()
                allSections
            }
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
        .confirmsShortcutMove(recorder)
        .onDisappear {
            recorder.stop()
            stopKeySearch()
        }
        // The search by keys comes back when recording ends
        .onChange(of: recorder.recording) { _, recording in if recording == nil, isSearchFocused { startKeySearch() } }
        .onChange(of: isSearchFocused) { _, focused in focused ? startKeySearch() : stopKeySearch() }
        .onAppear {
            readSystemShortcuts()
            catalog = AppCatalog.current(windows: store?.snapshot.windows ?? [])
        }
        .sheet(item: $editing) { kind in ShortcutActionEditor(kind: kind) { chosenAction = $0 } }
        // In another app the field keeps its focus, but the shortcuts must work there
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stopKeySearch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            readSystemShortcuts()
            if isSearchFocused { startKeySearch() }
        }
        .task {
            while !Task.isCancelled {
                interception = await Task.detached { ShortcutInterceptionReader.shared.read() }.value
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // Closing the window keeps this view alive; the window's close resumes the hot keys, which ends recording
        .onChange(of: controller.isSuspended) { _, suspended in
            if !suspended { stopKeySearch() }
        }
    }

    /// A field that finds every command, bound or not, by its title, its command text or its keys
    private var searchSection: some View {
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a command or shortcut", text: $query, prompt: Text("Find a command or press its keys"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                if isSearchFocused && query.isEmpty {
                    Label("Press keys", systemImage: "keyboard").font(.caption).foregroundStyle(.secondary)
                }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            if let searchPress, query == searchPress.shownCombo.displayString {
                ShortcutPressView(press: searchPress)
            } else if !query.isEmpty {
                let bindings = configuration.config.shortcuts
                let spaces = spaces
                let found = CommandSearch.matches(query, in: CommandSearch.candidates(spaceNumbers: spaces.map(\.number), bindings: bindings),
                                                  bindings: bindings)
                if found.isEmpty {
                    Text("No command matches.").foregroundStyle(.secondary)
                } else {
                    ForEach(found.prefix(30), id: \.command.text) { candidate in
                        shortcutRow(candidate.command, commands: Self.commands(of: candidate.command, in: spaces),
                                    title: Text(verbatim: candidate.title), explanation: candidate.command.text)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var allSections: some View {
        let spaces = spaces
        Section {
            ForEach(spaces, id: \.number) { space in
                shortcutRow(space.commands.switchCommand, commands: space.commands.switchCommands, title: Text("Space \(space.number)"), explanation: space.name)
                    // Both sections list the spaces: rows of the same number in one form need different identities
                    .id("switch \(space.number)")
            }
        } header: {
            // On the header: on a section of rows made by `ForEach`, the anchor would go to every row
            Text("Switch to Space").settingsAnchor(.shortcuts)
        } footer: {
            footer
        }

        Section {
            ForEach(spaces, id: \.number) { space in
                shortcutRow(space.commands.moveCommand, commands: space.commands.moveCommands, title: Text("Space \(space.number)"), explanation: space.name)
                    .id("move \(space.number)")
            }
        } header: {
            Text("Move the Focused Window to Space")
        }

        Section {
            ForEach(spaces, id: \.number) { space in
                shortcutRow(space.commands.followCommand, commands: space.commands.followCommands, title: Text("Space \(space.number)"), explanation: space.name)
                    .id("follow \(space.number)")
            }
        } header: {
            Text("Move the Focused Window and Follow to Space")
        }

        Section {
            ForEach(actions, id: \.self) { action in
                shortcutRow(action, commands: [action], title: Text(verbatim: action.title), explanation: nil)
            }
        } header: {
            Text("Spaces and Windows")
        }

        addShortcutSection
        fileOnlySection
        ShortcutModesSection(recorder: recorder, catalog: catalog, willRecord: stopKeySearch)
        ShortcutAppsSection(catalog: catalog)
        desktopShortcutsSection
    }

    private var footer: some View {
        Text("Click a shortcut to record new keys (at least one of ⌃ ⌥ ⇧ ⌘, or a function key); Escape cancels. Right-click a shortcut to bind its modifier keys to the left or right side only. ⚠ means macOS uses the same keys, ⛔ that the keys could not be registered or another app takes them first.")
            .font(.caption)
            .foregroundColor(.secondary)
    }

    private func readSystemShortcuts() {
        systemShortcuts = SymbolicHotKeys.enabledCombos(in: SymbolicHotKeys.systemSettings())
    }

    // MARK: - Search by keys

    private func startKeySearch() {
        guard searchMonitor == nil, !controller.isSuspended else { return }
        controller.suspend()
        searchMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let press = ShortcutPress(event, bindings: configuration.config.shortcuts) else { return event }
            // Keys TilingBud does not bind stay typing and editing in the field: capitals and ⌥ characters, copy, paste, undo
            if press.binding == nil, Self.typingModifiers.contains(press.combo.modifiers) { return event }
            searchPress = press
            query = press.shownCombo.displayString
            return nil
        }
    }

    /// Modifiers that type a character or edit the field when no shortcut of TilingBud's uses the keys
    private static let typingModifiers: [KeyCombo.Modifiers] = [[.shift], [.option], [.shift, .option], [.command], [.command, .shift]]

    private func stopKeySearch() {
        guard let searchMonitor else { return }
        NSEvent.removeMonitor(searchMonitor)
        self.searchMonitor = nil
        controller.resume()
    }

    /// One row per program that sees key presses before TilingBud: a warning for skhd, whose bindings are checked, a
    /// note for the others, whose keys TilingBud cannot see
    @ViewBuilder
    private var interceptorSection: some View {
        if !interception.interceptors.isEmpty {
            Section {
                ForEach(interception.interceptors, id: \.pid) { interceptor in
                    if ShortcutInterception.isSkhd(interceptor) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(interceptor.name) sees key presses before TilingBud and can keep shortcuts from working. Remove the same keys there or quit it.")
                                .foregroundColor(.orange)
                            Text(verbatim: skhdDetail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        Text("\(interceptor.name) sees key presses before TilingBud. Give it other keys than your TilingBud shortcuts.")
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("Apps Reading the Keyboard First")
            }
            .settingsAnchor(.keyboardReaders)
        }
    }

    /// How many shortcuts skhd takes, or why that is unknown
    private var skhdDetail: String {
        if interception.skhdUnreadable {
            return String(localized: "Its bindings could not be checked: the configuration file was not found or could not be read.")
        }
        let taken = interception.skhdTakenCount(of: configuration.config.shortcuts)
        return String(localized: "\(interception.skhdFileName) takes \(taken) of these shortcuts; they are marked ⛔ below.")
    }

    // MARK: - Rows

    /// - Parameters:
    ///   - commands: The commands the row stands for (`commands(of:in:)`)
    ///   - explanation: A space's name or a command's text, shown as it is
    private func shortcutRow(_ action: Command, commands: Set<Command>, title: Text, explanation: String?) -> some View {
        let combos = configuration.config.shortcuts.filter { $0.command.map(commands.contains) == true }.map(\.combo)
        let statuses = combos.map { ShortcutStatus.of($0, systemShortcuts: systemShortcuts, failed: controller.failedCombos, interception: interception, swallowed: controller.swallowedCombos) }
        let note = statuses.compactMap(Self.note).first
        return SettingRow(title: title, detail: [explanation, note].compactMap { $0 }.joined(separator: " · ").nilIfEmpty.map { Text(verbatim: $0) }) {
            if let symbol = statuses.compactMap(Self.symbol).first {
                Text(symbol)
            }
            ShortcutField(combos: combos, isRecording: recorder.recording == action) { record(action, sameAs: commands) }
            .contextMenu {
                if let combo = combos.first, !combo.modifiers.isEmpty {
                    Button("Modifier Keys on Either Side") { recorder.place(combo.eitherSide, for: action, sameAs: commands) }
                    Button("Left Modifier Keys Only") { recorder.place(KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers, leftOnly: combo.modifiers), for: action, sameAs: commands) }
                    Button("Right Modifier Keys Only") { recorder.place(KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers, rightOnly: combo.modifiers), for: action, sameAs: commands) }
                }
            }
            Button {
                recorder.clear(action, sameAs: commands)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove the shortcut")
            .opacity(combos.isEmpty ? 0 : 1)
            .disabled(combos.isEmpty)
        }
    }

    nonisolated private static func note(_ status: ShortcutStatus) -> String? {
        switch status {
        case .active: return nil
        case .sharedWithMacOS(let name): return String(localized: "macOS uses the same keys: \(name)")
        case .notActive: return String(localized: "Not active: macOS or another app holds these keys")
        case .takenBy(let program, let file, let line): return String(localized: "\(program) takes these keys: \(file) line \(line)")
        case .notArriving(macOS: let name?): return String(localized: "macOS takes these keys: \(name)")
        case .notArriving(macOS: nil): return String(localized: "Another app takes these keys")
        }
    }

    nonisolated private static func symbol(_ status: ShortcutStatus) -> String? {
        switch status {
        case .active: return nil
        case .sharedWithMacOS: return "⚠"
        case .notActive, .takenBy, .notArriving: return "⛔"
        }
    }

    // MARK: - Adding

    private var chosenChoices: [(label: String, command: Command)] {
        CommandCatalog.entries.first { $0.title == chosenEntry }?.choices ?? []
    }

    private var chosenCommand: Command? {
        let choices = chosenChoices
        return choices.indices.contains(chosenArgument) ? choices[chosenArgument].command : choices.first?.command
    }

    /// A shortcut for any command: choose the command and its argument, then record the keys
    private var addShortcutSection: some View {
        Section {
            SettingRow(title: Text("Command"), detail: chosenCommand.map { Text(verbatim: $0.text) }) {
                Picker("Command", selection: $chosenEntry) {
                    ForEach(CommandCatalog.entries) { Text(verbatim: $0.title).tag($0.title) }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: chosenEntry) { _, _ in chosenArgument = 0 }
                if chosenChoices.count > 1 {
                    Picker("Argument", selection: $chosenArgument) {
                        ForEach(chosenChoices.indices, id: \.self) { Text(verbatim: chosenChoices[$0].label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if let command = chosenCommand {
                    newShortcutField(.command(command))
                }
            }
            SettingRow(title: Text("Open an app, run a shell command or a list"),
                       detail: chosenAction.map { Text(verbatim: $0.text) }) {
                AddAppMenu(title: "Open App…", catalog: catalog, excluded: []) { name, _ in
                    let bundleID = catalog.urls[name].flatMap { Bundle(url: $0)?.bundleIdentifier }
                    chosenAction = .command(.openApp(AppOpening(app: bundleID ?? name)))
                }
                Button("Shell Command…") { editing = .shell }
                Button("List…") { editing = .list }
                if let chosenAction {
                    newShortcutField(chosenAction)
                }
            }
            if !configuration.config.shortcutModes.isEmpty {
                SettingRow(title: "Add to", explanation: nil) {
                    Picker("Add to", selection: $addTable) {
                        Text("All shortcuts").tag("shortcuts")
                        ForEach(configuration.config.shortcutModes, id: \.name) { mode in
                            Text("Mode \(mode.name)").tag(ShortcutTable.modePrefix + mode.name)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingRow(title: "Recommended shortcuts",
                       explanation: "With the left ⌥, so the right one still types special characters: focus with h j k l, o p in turn, x the last used; swap with left ⌃⌘, move into an area with right ⌃, resize with ⇧⌥; rotate R, mirror M, gaps A S, zoom D F. Spaces 7 to 10 with left ⌃ F1 to F4, a window to a space with left ⌃⌘ and 1 to 6 or F1 to F4. Keys in use stay as they are.") {
                Button("Add") { addRecommended() }
            }
            if !skippedRecommendations.isEmpty {
                Text("Not added, the keys are in use: \(skippedRecommendations.joined(separator: "; "))")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        } header: {
            Text("Add a Shortcut")
        }
    }

    /// Records keys for a new shortcut in the chosen table; a command of `[shortcuts]` replaces the keys it had
    private func newShortcutField(_ action: ShortcutAction) -> some View {
        let target = ShortcutTarget(action: action, table: addTable)
        return ShortcutField(combos: [], isRecording: recorder.target == target) {
            stopKeySearch()
            recorder.toggle(target, sameAs: action.command.map { Self.commands(of: $0, in: spaces) } ?? [])
        }
    }

    private func addRecommended() {
        let plan = CommandCatalog.recommendedPlan(existing: configuration.config.shortcuts)
        for combo in plan.remove {
            configuration.removeValue(forKey: combo.description, inTable: "shortcuts")
        }
        for (combo, command) in plan.add {
            configuration.setValue(.string(command.text), forKey: combo.description, inTable: "shortcuts")
        }
        skippedRecommendations = plan.skipped.map {
            String(localized: "\($0.combo.displayString) (\($0.command.title)) is \"\($0.holder.title)\"")
        }
    }

    /// Entries of `[shortcuts]` this page has no row for above (added here or written in the file, such as
    /// `window --space 3 --follow`, an app to open or a shell command), with the apps they apply in
    @ViewBuilder
    private var fileOnlySection: some View {
        let shown = Set(spaces.flatMap { $0.commands.switchCommands.union($0.commands.moveCommands) } + actions)
        let others = configuration.config.shortcuts.filter { binding in
            guard let command = binding.command, shown.contains(command) else { return true }
            return false
        }
        if !others.isEmpty {
            Section {
                ForEach(others, id: \.line) { binding in
                    ShortcutBindingRow(binding: binding, table: "shortcuts", recorder: recorder, catalog: catalog, willRecord: stopKeySearch)
                }
            } header: {
                Text("More Shortcuts")
            }
        }
    }

    private var desktopShortcutsSection: some View {
        Section {
            ForEach(SymbolicHotKeys.desktopShortcutStates(count: spaces.count, in: SymbolicHotKeys.systemSettings()), id: \.number) { state in
                SettingRow(title: "Switch to Desktop \(state.number)", explanation: nil) {
                    if let combo = state.combo {
                        KeyCaps(combo: combo)
                    } else {
                        Text("off").foregroundColor(.secondary)
                    }
                }
            }
            Button("Open Keyboard Shortcuts…") {
                if let url = SystemSettingsLink.keyboardShortcuts {
                    NSWorkspace.shared.open(url)
                }
            }
        } header: {
            Text("macOS: Switch to Desktop")
        } footer: {
            Text("The system's own shortcuts (Keyboard Shortcuts > Mission Control). TilingBud does not need them; when one is on, TilingBud also uses it to switch spaces.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// Records keys for the command; the search by keys stops first, since both suspend TilingBud's shortcuts
    private func record(_ action: Command, sameAs: Set<Command>) {
        stopKeySearch()
        recorder.toggle(action, sameAs: sameAs)
    }
}

/// The keys of a shortcut as a button; shows "Record" when there are none and a prompt while recording.
struct ShortcutField: View {
    let combos: [KeyCombo]
    let isRecording: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                if isRecording {
                    Text("Press keys…").foregroundColor(.accentColor)
                } else if combos.isEmpty {
                    Text("Record").foregroundColor(.secondary)
                } else {
                    // Several shortcuts for one command are allowed; a bar keeps them apart
                    ForEach(Array(combos.enumerated()), id: \.element) { position, combo in
                        if position > 0 { Text(verbatim: "|").foregroundStyle(.tertiary) }
                        KeyCaps(combo: combo)
                    }
                }
            }
            .frame(minWidth: 90, minHeight: 24)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isRecording ? Color.accentColor : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(isRecording ? "Press the new keys, or Escape to cancel"
              : combos.count > 1 ? "\(combos.count) shortcuts run this command. Click to record new keys" : "Click to record new keys")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A shortcut drawn as keyboard keys: one cap per modifier and one for the key.
struct KeyCaps: View {
    let combo: KeyCombo

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(combo.keyCapLabels.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, label.count > 1 ? 5 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.25), radius: 0, x: 0, y: 1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combo.displayString)
    }
}
