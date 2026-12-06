// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RefusingAppsSection.swift
//  TilingBud
//
//  Settings > Apps > Apps TilingBud cannot control: the apps whose windows stay unarranged because they refuse
//  Accessibility, one row per app with the reason and what helps. Hidden while every app answers.
//

import SwiftUI

struct RefusingAppsSection: View {
    /// Reads the refusing apps now (`LayoutManager.refusingAppList`)
    var read: () -> [RefusingApp]
    /// The spaces and windows; the apps are read again whenever they change
    @ObservedObject var store: SpaceStore
    /// Whether TilingBud may control some apps only, which decides the reason; read again when it changes
    @ObservedObject private var permissions = PermissionMonitor.shared

    @State private var apps: [RefusingApp] = []

    var body: some View {
        Group {
            if !apps.isEmpty {
                Section {
                    ForEach(apps) { app in
                        row(app)
                    }
                } header: {
                    Text("Apps TilingBud Cannot Control")
                } footer: {
                    Text("Their windows stay as they are and are not arranged.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .onAppear { apps = read() }
        .onReceive(store.$snapshot) { _ in apps = read() }
        .onReceive(permissions.$accessibilityScope) { _ in apps = read() }
    }

    private func row(_ app: RefusingApp) -> some View {
        HStack(alignment: .center) {
            Image(nsImage: AppIcons.shared.icon(forProcess: app.pid))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: app.name)
                Text(app.refusal.text)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if app.refusal == .notAllowed {
                Button("Open System Settings") { PermissionMonitor.openAccessibilitySettings() }
            }
        }
    }
}
