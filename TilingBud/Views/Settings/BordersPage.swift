// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BordersPage.swift
//  TilingBud
//
//  Borders: the preview and the border settings.
//

import SwiftUI

struct BordersPage: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        VStack(spacing: 0) {
            BorderPreviewHeader()
            form
        }
    }

    private var form: some View {
        Form {
            SettingsPageHeader(page: .borders, isOn: Binding(
                get: { configuration.settingsConfig.borders.enabled },
                set: { configuration.setValue(.bool($0), forKey: "enabled", inTable: "borders") }))
            // Off, nothing below applies
            if configuration.settingsConfig.borders.enabled {
                BorderSections()
            }
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}
