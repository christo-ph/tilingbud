// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayChoiceBar.swift
//  TilingBud
//
//  The bar on top of the pages whose values one display can have on its own (Menu Bar, Control Bar, Borders,
//  Layout): which display the page edits, all of them or one, also one with values of its own that is not connected
//  now, and a sentence saying where a change applies.
//

import SwiftUI

struct DisplayChoiceBar: View {
    @ObservedObject var configuration = ConfigStore.shared
    /// Read again when a display is connected, disconnected or rearranged while Settings are open
    @State private var connected = DisplayFacts.connected()
    /// The connected displays, then those with values of their own that are not connected now
    private var displays: [DisplayFacts] { connected + configuration.absentDisplays(besides: connected) }

    var body: some View {
        VStack(spacing: 6) {
            Picker("Applies To", selection: Binding(
                get: { configuration.settingsDisplay?.display.uuid },
                set: { uuid in
                    configuration.settingsDisplay = displays.first { $0.uuid == uuid }
                        .map { ConfigStore.SettingsDisplay(display: $0, setup: isConnected($0) ? connected : connected + [$0]) }
                })) {
                Label("All Displays", systemImage: "rectangle.on.rectangle").tag(String?.none)
                ForEach(displays, id: \.uuid) { display in
                    Text(isConnected(display) ? display.name : String(localized: "\(display.name) (not connected)"))
                        .tag(String?.some(display.uuid))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Group {
                if let display = configuration.settingsDisplay?.display, !isConnected(display) {
                    Text("\"\(display.name)\" is not connected now; its values apply when it is. A dot marks the values it has of its own.")
                } else if let display = configuration.settingsDisplay?.display {
                    Text("Changes apply only on \"\(display.name)\". A dot marks the values it has of its own.")
                } else {
                    Text("Changes apply on every display without a value of its own.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            connected = DisplayFacts.connected()
            // The display being edited keeps its values; the displays connected with it are those connected now
            if let edited = configuration.settingsDisplay {
                configuration.settingsDisplay = ConfigStore.SettingsDisplay(
                    display: edited.display, setup: isConnected(edited.display) ? connected : connected + [edited.display])
            }
        }
    }

    private func isConnected(_ display: DisplayFacts) -> Bool { connected.contains { $0.uuid == display.uuid } }
}
