// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplaysSection.swift
//  TilingBud
//
//  Settings > Displays: the connected displays with what TilingBud knows about them and the values each has of its
//  own (set with "Applies To" on the pages, each opening its page for that display), and the other profiles of the
//  file to rename and remove.
//

import SwiftUI

struct DisplaysSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    /// The connected displays, main display first; tests pass their own
    private let readDisplays: () -> [DisplayFacts]
    @State private var displays: [DisplayFacts]

    @State private var renaming: DisplayProfile?
    @State private var newName = ""
    @State private var removing: DisplayProfile?

    /// Opens a page for one display; nil in tests
    private let navigation: SettingsNavigation?

    /// The profiles of the file, without those shown as a display's own values
    private var profiles: [DisplayProfile] {
        let own = Set((displays + absentDisplays).flatMap { configuration.ownProfiles(of: $0).map(\.line) })
        return configuration.config.displayProfiles.filter { !own.contains($0.line) }
    }

    private var absentDisplays: [DisplayFacts] { configuration.absentDisplays(besides: displays) }

    init(navigation: SettingsNavigation? = nil, readDisplays: @escaping () -> [DisplayFacts] = { DisplayFacts.connected() }) {
        self.navigation = navigation
        self.readDisplays = readDisplays
        _displays = State(initialValue: readDisplays())
    }

    var body: some View {
        Section {
            ForEach(displays, id: \.uuid) { display in
                SettingRow(title: Text(verbatim: display.name), detail: Text(verbatim: description(of: display, in: displays))) {
                    EmptyView()
                }
                ForEach(configuration.ownProfiles(of: display).flatMap(\.overrides), id: \.line) { entry in
                    ownValueRow(entry, of: display)
                }
            }
            ForEach(absentDisplays, id: \.uuid) { display in
                SettingRow(title: Text(verbatim: display.name), detail: Text("not connected")) {
                    EmptyView()
                }
                .foregroundStyle(.secondary)
                ForEach(configuration.ownProfiles(of: display).flatMap(\.overrides), id: \.line) { entry in
                    ownValueRow(entry, of: display)
                }
            }
            if displays.count > 1 {
                Label("What happens to the first space of a display that goes away: Spaces › When a Display Is Unplugged.",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if displays.hasExternalMainDisplayBesideBuiltin {
                Label("The main display is an external one. When it is unplugged, macOS moves its spaces and does not always bring them back. The built-in display as the main display keeps the spaces more stable (System Settings › Displays › Use as main display).",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(profiles, id: \.line) { profile in
                SettingRow(title: Text(verbatim: profile.name), detail: Text(verbatim: summary(of: profile))) {
                    Button("Rename") {
                        newName = profile.name
                        renaming = profile
                    }
                    Button("Remove") { removing = profile }
                }
            }
        } header: {
            Text("Displays")
        } footer: {
            Text("A display gets values of its own on the pages Menu Bar, Control Bar, Borders and Layout: choose it at the top under \"Applies To\". Profiles for a setup of displays or other conditions are written in the configuration file ([[display_profile]]); the file TilingBud creates has a commented example with every condition, and [the reference](https://tilingbud.com/reference/configuration/) explains each one.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.displays)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = readDisplays()
        }
        .alert("Rename Profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    configuration.setValue(.string(newName.trimmingCharacters(in: .whitespaces)), forKey: "name",
                                           inArrayTable: "display_profile", atLine: renaming.line)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Remove the profile \"\(removing?.name ?? "")\"?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let removing { configuration.removeArrayTable("display_profile", atLine: removing.line) }
                removing = nil
            }
        } message: {
            Text("Its values are removed from the configuration file; every display then uses the file's own values or other profiles.")
        }
    }

    // MARK: - Text

    /// The shape stays the value a profile's `when.shape` takes
    private func description(of display: DisplayFacts, in displays: [DisplayFacts]) -> String {
        var parts = [kindName(display.kind),
                     String(localized: "\(Int(display.usableSize.width)) × \(Int(display.usableSize.height)) pt"),
                     display.shape.rawValue, "\(display.scale.formatted())×"]
        if let diagonal = display.diagonal { parts.append("\(Int(diagonal.rounded()).formatted())″") }
        let applied = profiles.filter { $0.condition.holds(for: display, in: displays) }.map(\.name)
        parts.append(applied.isEmpty ? String(localized: "no profile") : String(localized: "profiles: \(applied.formatted(.list(type: .and)))"))
        return parts.joined(separator: " · ")
    }

    private func kindName(_ kind: DisplayFacts.Kind) -> String {
        switch kind {
        case .builtin: return String(localized: "built-in")
        case .external: return String(localized: "external")
        case .sidecar: return String(localized: "iPad (Sidecar)")
        case .airplay: return String(localized: "AirPlay")
        }
    }

    private func summary(of profile: DisplayProfile) -> String {
        let values = profile.overrides.map(\.key)
        let sets = values.isEmpty ? String(localized: "sets nothing yet") : String(localized: "sets \(values.joined(separator: ", "))")
        return String(localized: "line \(profile.line) · \(sets)")
    }

    // MARK: - Own values

    /// A value the display has of its own; Show opens the page that edits it, for this display
    private func ownValueRow(_ entry: TOMLEntry, of display: DisplayFacts) -> some View {
        let anchor = SettingsAnchor.editing(key: entry.key)
        return SettingRow(title: Text(verbatim: "\(entry.key) = \(ConfigWriter.serialize(entry.value))"),
                          detail: Text(verbatim: anchor.page.title)) {
            Button("Show") {
                configuration.settingsDisplay = ConfigStore.SettingsDisplay(display: display,
                                                                            setup: displays.contains(display) ? displays : displays + [display])
                navigation?.open(anchor)
            }
        }
        .padding(.leading, 16)
    }
}
