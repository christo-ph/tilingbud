// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LeftOutWindowsSection.swift
//  TilingBud
//
//  Settings > Apps > Windows left out: the windows of regular apps that TilingBud does not list for their level or
//  their tags, with the reason, and "Arrange", which lists and arranges that one window until it closes.
//

import SwiftUI

struct LeftOutWindowsSection: View {
    /// Reads the windows left out now
    var read: () -> [UnlistedWindow]
    /// Lists and arranges one of them until it closes
    var arrange: (Int) -> Void
    /// The spaces and windows; the windows left out are read again whenever they change
    @ObservedObject var store: SpaceStore

    @State private var windows: [UnlistedWindow] = []

    var body: some View {
        Section {
            if windows.isEmpty {
                Text("No window is left out.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(windows) { window in
                row(window)
            }
        } header: {
            Text("Windows Left Out")
        } footer: {
            Text("Windows TilingBud does not arrange because of their window level or because macOS marks them as panels. Arrange takes one in until it closes. Menus, sheets and small helper windows are not shown.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .onAppear { windows = read() }
        .onReceive(store.$snapshot) { _ in windows = read() }
    }

    private func row(_ window: UnlistedWindow) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: window.title.isEmpty ? window.app : "\(window.app): \(window.title)")
                Text(window.reason.text)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let space = spaceNumber(window.space) {
                Text("Space \(space)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Button("Arrange") { arrange(window.id) }
                .disabled(!window.reason.canBeArranged)
        }
    }

    private func spaceNumber(_ id: Int) -> Int? {
        store.snapshot.spaces.first { $0.id == id }?.index
    }
}
