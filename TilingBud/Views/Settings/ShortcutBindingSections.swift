// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutBindingSections.swift
//  TilingBud
//
//  The parts of the Shortcuts page for bindings beyond one command per row: a row for any binding with the apps it
//  applies in and whether its keys reach the app, the editor for a shell command or a list, the modes, the apps in
//  which every shortcut is off, and whether Input Monitoring is granted where something needs it.
//

import SwiftUI

/// A binding with its keys, what it does and where it applies; its menu sets the apps, lets the keys through and
/// removes it.
struct ShortcutBindingRow: View {
    let binding: ShortcutBinding
    /// `shortcuts` or a mode's table
    let table: String
    @ObservedObject var recorder: ShortcutRecording
    let catalog: AppCatalog
    /// Runs before recording starts (the page's search by keys stops)
    let willRecord: () -> Void

    @ObservedObject private var configuration = ConfigStore.shared
    @State private var addingApp: AppList?

    enum AppList: Identifiable {
        case only, except
        var id: Self { self }
    }

    private var target: ShortcutTarget { ShortcutTarget(action: binding.action, table: table) }

    var body: some View {
        SettingRow(title: Text(verbatim: binding.action.title), detail: Text(verbatim: details)) {
            ShortcutField(combos: [binding.combo], isRecording: recorder.target == target) {
                willRecord()
                recorder.toggle(target)
            }
            menu
        }
    }

    private var details: String {
        var parts = [binding.action.text]
        if !binding.apps.isEmpty { parts.append(String(localized: "only in \(binding.apps.joined(separator: ", "))")) }
        if !binding.exceptApps.isEmpty { parts.append(String(localized: "not in \(binding.exceptApps.joined(separator: ", "))")) }
        if binding.passesKey { parts.append(String(localized: "keys reach the app")) }
        return parts.joined(separator: " · ")
    }

    private var menu: some View {
        Menu {
            Toggle("Let the Keys Reach the App", isOn: Binding(get: { binding.passesKey }, set: { passes in change { $0.passesKey = passes } }))
            Section("Only in These Apps") {
                ForEach(binding.apps, id: \.self) { app in
                    Button("Remove \(app)") { change { $0.apps.removeAll { $0 == app } } }
                }
                Button("Add App…") { addingApp = .only }
            }
            Section("Not in These Apps") {
                ForEach(binding.exceptApps, id: \.self) { app in
                    Button("Remove \(app)") { change { $0.exceptApps.removeAll { $0 == app } } }
                }
                Button("Add App…") { addingApp = .except }
            }
            Divider()
            Button("Remove Shortcut", role: .destructive) { configuration.removeValue(forKey: binding.key, inTable: table) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .popover(item: $addingApp, arrowEdge: .bottom) { list in
            AppPicker(catalog: catalog, excluded: list == .only ? binding.apps : binding.exceptApps) { name, _ in
                addingApp = nil
                change { list == .only ? $0.apps.append(name) : $0.exceptApps.append(name) }
            }
        }
    }

    /// Writes the binding back with the change, under the same keys
    private func change(_ edit: (inout ShortcutBinding) -> Void) {
        var changed = binding
        edit(&changed)
        configuration.setValue(ShortcutTable.value(of: changed), forKey: binding.key, inTable: table)
    }
}

/// Asks for a shell command or a list of commands to bind.
struct ShortcutActionEditor: View {
    enum Kind: Identifiable {
        case shell, list
        var id: Self { self }
    }

    let kind: Kind
    let done: (ShortcutAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(kind == .shell ? "Shell Command" : "List of Commands").font(.headline)
            Text(kind == .shell
                 ? "Runs with your login shell, as a line typed in Terminal would."
                 : "One command per line, run in order: a TilingBud command such as space --focus 2, or a shell command. A line that fails stops the rest.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(height: kind == .shell ? 50 : 130)
            if let problem {
                Text(verbatim: problem).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") {
                    do {
                        done(try Self.action(from: text, kind: kind))
                        dismiss()
                    } catch {
                        problem = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    /// The action of the typed text: the whole text as one line, or one step per line; a line is a TilingBud command
    /// or a shell command as in the configuration file
    static func action(from text: String, kind: Kind) throws -> ShortcutAction {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .list else { return try ShortcutTable.action(trimmed) }
        let lines = trimmed.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return .sequence(try lines.map(ShortcutTable.action))
    }
}

/// The modes: each with the keys that turn it on, whether it catches other keys, and its bindings.
struct ShortcutModesSection: View {
    @ObservedObject var recorder: ShortcutRecording
    let catalog: AppCatalog
    let willRecord: () -> Void

    @ObservedObject private var configuration = ConfigStore.shared
    @State private var newName = ""

    private var modes: [ShortcutMode] { configuration.config.shortcutModes }

    var body: some View {
        Section {
            ForEach(modes, id: \.name) { mode in
                DisclosureGroup {
                    ForEach(mode.bindings, id: \.line) { binding in
                        ShortcutBindingRow(binding: binding, table: table(of: mode), recorder: recorder, catalog: catalog, willRecord: willRecord)
                    }
                    if mode.bindings.isEmpty {
                        Text("No shortcuts yet. Add them above, with \"Add to\" set to this mode.").foregroundStyle(.secondary)
                    }
                } label: {
                    modeRow(mode)
                }
            }
            HStack {
                TextField("New mode", text: $newName, prompt: Text("Name, e.g. resize"))
                    .labelsHidden()
                Button("Add Mode") {
                    configuration.setValue(.bool(false), forKey: "capture", inTable: ShortcutTable.modePrefix + newName)
                    newName = ""
                }
                .disabled(!isNewNameValid)
            }
        } header: {
            Text("Modes")
        } footer: {
            Text("After its keys only the mode's shortcuts work; Escape goes back to the others. With \"Catch other keys\" a key the mode does not use does nothing while the mode is on.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func modeRow(_ mode: ShortcutMode) -> some View {
        let enter = Command.setShortcutMode(mode.name)
        let combos = configuration.config.shortcuts.filter { $0.command == enter }.map(\.combo)
        return HStack {
            Text(verbatim: mode.name)
            Spacer()
            Toggle("Catch other keys", isOn: Binding(
                get: { mode.capture },
                set: { configuration.setValue(.bool($0), forKey: "capture", inTable: table(of: mode)) }))
                .toggleStyle(.checkbox)
            ShortcutField(combos: combos, isRecording: recorder.recording == enter) {
                willRecord()
                recorder.toggle(enter)
            }
            Button {
                remove(mode)
            } label: {
                Image(systemName: "trash").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove the mode and the shortcut that turns it on")
        }
    }

    private func table(of mode: ShortcutMode) -> String { ShortcutTable.modePrefix + mode.name }

    private var isNewNameValid: Bool {
        !newName.isEmpty && newName.allSatisfy { $0.isLetter || $0.isNumber || "_-".contains($0) }
            && !modes.contains { $0.name == newName } && newName != "default"
    }

    private func remove(_ mode: ShortcutMode) {
        for binding in configuration.config.shortcuts where binding.command == .setShortcutMode(mode.name) {
            configuration.removeValue(forKey: binding.key, inTable: "shortcuts")
        }
        for binding in mode.bindings { configuration.removeValue(forKey: binding.key, inTable: table(of: mode)) }
        configuration.removeValue(forKey: "capture", inTable: table(of: mode))
        configuration.edit { ConfigWriter.removingTableIfEmpty(table(of: mode), of: $0) }
    }
}

/// The apps in front of which every shortcut is off (`exclude_apps`), and whether Input Monitoring is granted where a
/// capturing mode or a media key needs it.
struct ShortcutAppsSection: View {
    let catalog: AppCatalog
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var controller = ShortcutController.shared

    /// Input Monitoring; read every 2 seconds while the section is shown, it changes in System Settings
    @State private var inputMonitoringAllowed = KeyEventTap.isAllowed

    private var excluded: [String] { configuration.config.shortcutExcludedApps }

    private var needsInputMonitoring: Bool {
        let config = configuration.config
        return config.shortcutModes.contains(where: \.capture)
            || (config.shortcuts + config.shortcutModes.flatMap(\.bindings)).contains { $0.combo.isMediaKey }
    }

    var body: some View {
        Section {
            ForEach(excluded, id: \.self) { app in
                HStack {
                    AppLabel(name: app, catalog: catalog)
                    Spacer()
                    Button {
                        write(excluded.filter { $0 != app })
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            AddAppMenu(title: "Add App…", catalog: catalog, excluded: excluded) { name, _ in write(excluded + [name]) }
            if needsInputMonitoring {
                inputMonitoringRow
            }
        } header: {
            Text("Off in These Apps")
        } footer: {
            Text("While one of these apps is in front, no TilingBud shortcut works: for games and virtual machines.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .task {
            while !Task.isCancelled {
                inputMonitoringAllowed = KeyEventTap.isAllowed
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder
    private var inputMonitoringRow: some View {
        if controller.keyTapMissing || !inputMonitoringAllowed {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text("Catching keys in a mode, media keys and finding shortcuts other apps take need Input Monitoring.").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Allow…") { _ = KeyEventTap.requestAccess() }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green).imageScale(.small)
                Text("Input Monitoring for modes, media keys and finding shortcuts other apps take")
                Spacer()
                Text("Granted").foregroundColor(.secondary)
            }
        }
    }

    private func write(_ apps: [String]) {
        if apps.isEmpty {
            configuration.removeValue(forKey: "exclude_apps", inTable: "shortcuts")
        } else {
            configuration.setValue(.array(apps.map(TOMLValue.string)), forKey: "exclude_apps", inTable: "shortcuts")
        }
    }
}
