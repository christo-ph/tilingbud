// SPDX-License-Identifier: GPL-3.0-or-later
//
//  GeneralPage.swift
//  TilingBud
//
//  General: startup and the setup assistant, what the running backend can do, paying and updates.
//

import SwiftUI

struct GeneralPage: View {
    let readCapabilities: () -> [Capability: CapabilityStatus]
    let openSetupAssistant: () -> Void
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Form {
            SettingsPageHeader(page: .general)
            StartupSection(openSetupAssistant: openSetupAssistant)
            StatusSection(readCapabilities: readCapabilities, navigation: navigation)
            UpdatesSection()
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}

/// One line on which features work, with a link to the list on Permissions & Features.
struct StatusSection: View {
    let readCapabilities: () -> [Capability: CapabilityStatus]
    @ObservedObject var navigation: SettingsNavigation
    @State private var capabilities: [Capability: CapabilityStatus] = [:]

    var body: some View {
        let available = capabilities.values.filter(\.isAvailable).count
        Section {
            SettingRow(title: Text("Features"),
                       detail: capabilities.isEmpty ? nil : Text("\(available) of \(capabilities.count) features available")) {
                Button("Details") { navigation.open(SettingsAnchor.features) }
            }
        } header: {
            Text("Status")
        }
        .settingsAnchor(.status)
        .onAppear { capabilities = readCapabilities() }
    }
}

/// New versions: the installed one, the last check and its result, whether TilingBud looks by itself and installs.
struct UpdatesSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        let config = configuration.config.updates
        Section {
            SettingRow(title: Text("Version \(AppVersion.text)"), detail: Text(lastCheck)) {
                Button("Check for Updates…") { updates.checkNow() }
                    .disabled(!updates.isAvailable)
            }
            if let version = updates.available {
                SettingRow(title: Text("TilingBud \(version) is available"),
                           detail: updates.installedWithHomebrew ? Text("Update with: \(UpdateController.homebrewCommand)") : nil) {
                    if !updates.installedWithHomebrew {
                        Button("Show…") { updates.showAvailable() }
                    }
                }
            }
            SettingToggle(title: "Check for updates automatically",
                          explanation: "At launch and once a day. The check sends only the version of TilingBud and macOS and the type of processor.",
                          isOn: Binding(get: { config.check },
                                        set: { configuration.setValue(.bool($0), forKey: "check", inTable: "updates") }))
            SettingToggle(title: "Download and install updates automatically",
                          explanation: "A new version is downloaded in the background and installed when TilingBud quits.",
                          isOn: Binding(get: { config.install == .automatic },
                                        set: { configuration.setValue(.string(($0 ? UpdateInstall.automatic : .ask).rawValue), forKey: "install", inTable: "updates") }))
                .disabled(updates.installedWithHomebrew)
        } header: {
            Text("Updates")
        }
        .settingsAnchor(.updates)
    }

    private var lastCheck: LocalizedStringResource {
        guard updates.isAvailable else { return "This build was made from source and does not look for updates." }
        guard let date = updates.lastCheck else { return "Not checked yet" }
        let when = date.formatted(.relative(presentation: .named))
        switch updates.result {
        case .failed(let reason): return "Last checked \(when): \(reason)"
        case .available, .upToDate, nil: return "Last checked \(when)"
        }
    }
}

/// Launch at login and the setup assistant.
struct StartupSection: View {
    let openSetupAssistant: () -> Void
    @StateObject private var loginItem = LoginItemModel()

    var body: some View {
        Section {
            SettingToggle(title: "Launch at login", explanation: "Registered with macOS as a login item",
                          isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
            if loginItem.status == .requiresApproval {
                SettingRow(title: "Waiting for your approval", explanation: "Allow TilingBud in System Settings > General > Login Items") {
                    Button("Open Login Items") { loginItem.openApprovalSettings() }
                }
            }
            if let problem = loginItem.problem {
                Text(problem).font(.caption).foregroundColor(.orange)
            }
            SettingRow(title: "Setup assistant",
                       explanation: "The steps of the first start again: the permissions and the recommended settings.") {
                Button("Open…", action: openSetupAssistant)
            }
        } header: {
            Text("Startup")
        }
        .onAppear { loginItem.refresh() }
        .settingsAnchor(.startup)
    }
}

