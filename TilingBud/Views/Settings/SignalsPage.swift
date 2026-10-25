// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SignalsPage.swift
//  TilingBud
//
//  Signals: shell commands that run when something happens to windows, spaces, displays or apps. The page lists the
//  `[[signal]]` entries of the configuration file, adds, changes and removes them.
//

import SwiftUI

struct SignalsPage: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared

    @State private var newSignal = SignalDraft()
    @State private var message: String?
    /// Line of the signal whose editor is open
    @State private var editing: Int?
    @State private var catalog = AppCatalog(urls: [:])

    var body: some View {
        Form {
            SettingsPageHeader(page: .signals)
            Section {
                if configuration.config.signals.isEmpty {
                    Text("No signals yet. A signal runs a command when something happens, for example \"sketchybar --trigger space\" when the space changes.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                ForEach(configuration.config.signals, id: \.line) { signal in
                    row(signal)
                }
            } header: {
                Text("Your Signals")
            } footer: {
                Text("The command runs in your login shell. It gets the event's ids as TILINGBUD_ variables, never window titles.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .settingsAnchor(.signals)
            Section {
                SignalFields(draft: $newSignal, catalog: catalog)
                if let message { Text(message).font(.caption).foregroundColor(.orange) }
                HStack {
                    Button("Discard") { newSignal = SignalDraft() }
                    Spacer()
                    Button("Add Signal") { add() }.keyboardShortcut(.defaultAction)
                }
            } header: {
                Text("New Signal")
            }
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
        .onAppear { catalog = AppCatalog.current(windows: []) }
    }

    /// The event with its filter, the command under it, and buttons to change or remove the signal
    private func row(_ signal: Signal) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: ([signal.label ?? signal.event.title] + (signal.app.map { [$0] } ?? [])).joined(separator: " · "))
                Text(verbatim: signal.action)
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                editing = signal.line
            } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Change this signal")
                .popover(isPresented: Binding(get: { editing == signal.line }, set: { if !$0 { editing = nil } }), arrowEdge: .trailing) {
                    SignalEditSheet(signal: signal, catalog: catalog) { entries in
                        configuration.replaceArrayTable("signal", atLine: signal.line, entries: entries)
                        editing = nil
                    } cancel: {
                        editing = nil
                    }
                }
            Button(role: .destructive) {
                configuration.removeArrayTable("signal", atLine: signal.line)
            } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Remove this signal")
        }
    }

    private func add() {
        switch newSignal.entries() {
        case .failure(let error):
            message = error.message
        case .success(let entries):
            configuration.appendArrayTable("signal", entries: entries)
            message = nil
            newSignal = SignalDraft()
        }
    }
}

/// The fields of a signal: its event, command and name, and for window and app events the apps and titles
struct SignalFields: View {
    @Binding var draft: SignalDraft
    let catalog: AppCatalog

    var body: some View {
        Picker("Event", selection: $draft.event) {
            ForEach(Signal.Event.allCases, id: \.self) { event in
                Text(verbatim: event.title).tag(event)
            }
        }
        TextField("Command", text: $draft.action)
            .font(.body.monospaced())
        TextField("Name (optional)", text: $draft.label)
        if draft.event.hasApp {
            AppChoiceField(title: "App (optional, all apps without one)", name: $draft.app, titlePattern: $draft.title, catalog: catalog)
            TextField("Except apps (optional, comma separated)", text: $draft.exceptApps)
            TextField("Window title matches (optional, regular expression)", text: $draft.title)
            TextField("Except title (optional, regular expression)", text: $draft.exceptTitle)
        }
    }
}

struct SignalEditSheet: View {
    let catalog: AppCatalog
    let save: ([(key: String, value: TOMLValue)]) -> Void
    let cancel: () -> Void
    @State private var draft: SignalDraft
    @State private var message: String?

    init(signal: Signal, catalog: AppCatalog, save: @escaping ([(key: String, value: TOMLValue)]) -> Void, cancel: @escaping () -> Void) {
        self.catalog = catalog
        self.save = save
        self.cancel = cancel
        _draft = State(initialValue: SignalDraft(signal: signal))
    }

    var body: some View {
        Form {
            SignalFields(draft: $draft, catalog: catalog)
            if let message { Text(message).font(.caption).foregroundColor(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                Button("Save") {
                    switch draft.entries() {
                    case .failure(let error): message = error.message
                    case .success(let entries): save(entries)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}
