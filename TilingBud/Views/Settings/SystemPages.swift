// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SystemPages.swift
//  TilingBud
//
//  The pages of the sidebar's System group: Displays (profiles), Permissions & Features (permissions, the backend and
//  which features work, performance) and Configuration File (the file, its problems, old space entries, backups).
//

import SwiftUI
import Combine
import AppKit

struct DisplaysPage: View {
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Form {
            SettingsPageHeader(page: .displays)
            DisplaysSection(navigation: navigation)
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}

struct FeaturesPage: View {
    let readCapabilities: () -> [Capability: CapabilityStatus]
    let requirements: RequirementsModel
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Form {
            SettingsPageHeader(page: .features)
            PermissionsSection(model: requirements)
            FeaturesSection(readCapabilities: readCapabilities)
            PerformanceSection()
            OwnUseSection()
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}

struct ConfigurationFilePage: View {
    var store: SpaceStore?
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        Form {
            SettingsPageHeader(page: .configurationFile)
            ConfigurationSections(store: store, navigation: navigation)
        }
        .formStyle(.grouped)
        .scrollsToSettingsAnchor(navigation)
    }
}

/// Every permission and system setting TilingBud depends on, granted or not, with why it is needed
/// and the buttons to request it or open System Settings (same rows as the welcome window).
struct PermissionsSection: View {
    @ObservedObject var model: RequirementsModel

    var body: some View {
        Section {
            if model.statuses.isEmpty {
                Text("The running backend reports no permissions.")
                    .foregroundColor(.secondary)
            }
            ForEach(model.statuses) { status in
                RequirementRow(status: status, permissions: model.permissions, model: model)
            }
        } header: {
            Text("Permissions")
        } footer: {
            (model.requiredMissing
                 ? Text("Some features cannot work until the items marked \"Required\" are set up. Nothing is requested until you click \"Request Access\".")
                 : Text("Everything required is set up."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.permissions)
        .onAppear {
            model.permissions.refresh()
            model.refresh()
            model.startPolling()
        }
        .onDisappear { model.stopPolling() }
    }
}

struct FeaturesSection: View {
    /// Reads which features work; they change when a mechanism is verified or fails
    let readCapabilities: () -> [Capability: CapabilityStatus]

    @State private var capabilities: [Capability: CapabilityStatus] = [:]
    private let capabilityRefresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    /// What works, in the user's terms; how each feature works is only in the log and `tilingbud query --capabilities`
    var body: some View {
        Section {
            ForEach(Capability.allCases, id: \.self) { capability in
                if let status = capabilities[capability] {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StatusSymbol(status: status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(capability.displayName)
                            // What the user can do instead: the feature's own advice, else what macOS itself offers
                            if !status.isAvailable {
                                Text(status.advice ?? capability.workaround)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        (status.isAvailable ? Text("Available") : Text("Not available"))
                            .foregroundColor(.secondary)
                    }
                }
            }
        } header: {
            Text("Features")
        }
        .settingsAnchor(.features)
        .onReceive(capabilityRefresh) { _ in capabilities = readCapabilities() }
        .onAppear { capabilities = readCapabilities() }
    }
}


/// Shows the configuration file, its status and problems, and edits values by writing them
/// back into the file.
struct ConfigurationSections: View {
    @ObservedObject private var configuration = ConfigStore.shared
    /// The current spaces, to find entries of spaces that no longer exist
    var store: SpaceStore?
    /// Opens the page that edits the entry of a problem
    var navigation: SettingsNavigation?

    var body: some View {
        Section {
            LabeledContent("File") {
                Text(configuration.fileURL.path)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            LabeledContent("Status") {
                Text(verbatim: configuration.lastReloadOutcome.localizedSummary)
                    .foregroundColor(configuration.issues.isEmpty ? .secondary : .orange)
            }
            if let reloaded = configuration.lastReload {
                LabeledContent("Last read") { Text(reloaded.formatted(date: .omitted, time: .standard)) }
            }
            HStack {
                Button("Show in Finder") { configuration.openFolder() }
                Button("Reload now") { configuration.reload() }
            }
        } header: {
            Text("Configuration File")
        } footer: {
            Text("The file is plain text. Changes you save in an editor apply immediately, and changes made here are written into the same file.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.configurationFile)

        if let store { UnusedSpaceEntriesSection(store: store).settingsAnchor(.unusedSpaces) }

        BackupsSection()

        if !configuration.issues.isEmpty {
            Section {
                ForEach(Array(configuration.issues.enumerated()), id: \.offset) { _, issue in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: issue.localizedDescription)
                            .font(.caption)
                            .foregroundColor(.orange)
                            .textSelection(.enabled)
                        Spacer()
                        if let navigation, let line = issue.line {
                            Button("Show") {
                                navigation.open(.editing(key: ConfigWriter.qualifiedKey(atLine: line, of: configuration.text)))
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            } header: {
                Text("Problems")
            }
            .settingsAnchor(.problems)
        }
    }
}

/// How often window titles and the window state are read
struct PerformanceSection: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        Section {
            SettingStepper(
                title: "Window titles", explanation: "How often a title that keeps changing (a terminal's spinner) is redrawn in the menu bar",
                value: Binding(
                    get: { configuration.config.titleUpdateInterval },
                    set: { configuration.setValue(.double($0), forKey: "title_update_interval", inTable: "performance") }),
                range: AppConfig.titleIntervalRange, step: 0.5, unit: .seconds,
                reset: configuration.reset("title_update_interval", inTable: "performance",
                                           value: configuration.config.titleUpdateInterval, default: AppConfig().titleUpdateInterval))
            SettingStepper(
                title: "Refresh interval", explanation: "Read again this often in case a system event is missed",
                value: Binding(
                    get: { configuration.config.pollInterval },
                    set: { configuration.setValue(.double($0), forKey: "poll_interval", inTable: "performance") }),
                range: AppConfig.pollIntervalRange, step: 0.25, unit: .seconds,
                reset: configuration.reset("poll_interval", inTable: "performance",
                                           value: configuration.config.pollInterval, default: AppConfig().pollInterval))
        } header: {
            Text("Performance")
        } footer: {
            Text("Titles that change constantly (for example a terminal spinner) are shown with this delay so the menu bar does not redraw all the time.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.performance)
    }
}


/// What TilingBud itself costs, read while the page shows: figures only, since
/// what is much differs per Mac
struct OwnUseSection: View {
    @State private var samples: [OwnUse.Sample] = []

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 2)) { context in
                let use = OwnUse(samples: samples)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("CPU", value: use.cpuText)
                    LabeledContent("Memory", value: use.memoryText)
                }
                .onChange(of: context.date, initial: true) { _, _ in
                    if let sample = OwnUse.Sample.now() { samples = OwnUse.keepLastMinute(samples + [sample]) }
                }
            }
        } header: {
            Text("TilingBud's own use")
        } footer: {
            Text("Updated every 2 seconds while this page is shown.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.ownUse)
    }
}

/// CPU time and memory of TilingBud's own process
nonisolated struct OwnUse {
    struct Sample: Equatable {
        /// Seconds of system uptime
        let time: TimeInterval
        let cpuSeconds: TimeInterval
        let footprint: UInt64

        static func now() -> Sample? {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
            let cpu = TimeInterval(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + TimeInterval(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            guard result == KERN_SUCCESS else { return nil }
            return Sample(time: ProcessInfo.processInfo.systemUptime, cpuSeconds: cpu, footprint: info.phys_footprint)
        }
    }

    let samples: [Sample]

    /// The samples of the last minute, the newest last
    static func keepLastMinute(_ samples: [Sample]) -> [Sample] {
        guard let newest = samples.last else { return [] }
        return samples.filter { newest.time - $0.time <= 60 }
    }

    /// Share of one CPU core over the sampled stretch, up to the last minute; nil before two samples
    var lastMinutePercent: Double? {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return nil }
        return (last.cpuSeconds - first.cpuSeconds) / (last.time - first.time) * 100
    }

    var cpuText: String {
        guard let last = samples.last else { return "…" }
        let total = Duration.seconds(last.cpuSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        guard let percent = lastMinutePercent else { return String(localized: "\(total) since launch") }
        return String(localized: "\(total) since launch · \(percent.formatted(.number.precision(.fractionLength(1)))) % last minute")
    }

    var memoryText: String {
        guard let last = samples.last else { return "…" }
        return ByteCountFormatter.string(fromByteCount: Int64(last.footprint), countStyle: .memory)
    }
}

// MARK: - Helper Views

/// `[[space]]` entries of spaces that no longer exist, with a way to remove them.
struct UnusedSpaceEntriesSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @ObservedObject var store: SpaceStore

    var body: some View {
        UnusedSpaceEntriesList(entries: configuration.config.unusedSpaceEntries(spaces: store.snapshot.spaces)) {
            configuration.removeSpaceEntry(id: $0)
        }
    }
}

struct UnusedSpaceEntriesList: View {
    let entries: [SpaceEntry]
    let remove: (String) -> Void

    /// The entry waiting for the user to confirm its removal
    @State private var pendingRemoval: SpaceEntry?

    var body: some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries, id: \.id) { entry in
                    SettingRow(title: entry.name.map { Text(verbatim: $0) } ?? Text("Unnamed space"),
                               detail: Text(verbatim: [entry.layout.map { String(localized: "Layout: \($0.shortName)") }, entry.id]
                                   .compactMap { $0 }.joined(separator: " · "))) {
                        Button("Remove…") { pendingRemoval = entry }
                    }
                }
            } header: {
                Text("Settings of Spaces That No Longer Exist")
            } footer: {
                Text("A space that was removed never comes back with the same identifier, so these entries are not used again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .confirmationDialog(Text("Remove the settings of \"\(pendingRemoval?.name ?? String(localized: "Unnamed space"))\"?"),
                                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
                Button("Remove Settings", role: .destructive) {
                    if let entry = pendingRemoval { remove(entry.id) }
                    pendingRemoval = nil
                }
            } message: {
                Text("Its name and layout are deleted from the configuration file.")
            }
        }
    }
}

/// A check only for what was seen working (or needs no check); a question mark for a way not tried yet on this
/// macOS, which may still fail on first use.
struct StatusSymbol: View {
    let status: CapabilityStatus

    var body: some View {
        Group {
            if status.isAvailable {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            } else {
                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
        }
        .imageScale(.small)
    }
}

/// The copies of the file and the way back to the defaults: both save the file as it is first, so every step can be
/// undone from this list.
struct BackupsSection: View {
    @ObservedObject private var configuration = ConfigStore.shared
    @State private var reviewingDefaults = false
    @State private var pendingRestore: ConfigBackups.Backup?
    @State private var problem: String?

    var body: some View {
        Section {
            if configuration.backupList.isEmpty {
                Text("No backups yet. TilingBud saves one before it replaces the file.").foregroundStyle(.secondary)
            }
            ForEach(configuration.backupList) { backup in
                LabeledContent {
                    Button("Restore…") { pendingRestore = backup }
                } label: {
                    Text(backup.date.formatted(date: .abbreviated, time: .standard))
                    Text(Self.occasion(backup.occasion))
                }
            }
            HStack {
                Button("Show Backups in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([configuration.backupList.first?.url ?? configuration.backups.directory])
                }
                .disabled(configuration.backupList.isEmpty)
                Spacer()
                Button("Restore Defaults…") { reviewingDefaults = true }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        } header: {
            Text("Backups")
        } footer: {
            Text("Before the defaults or a backup replace the file, the file is saved here. The newest 20 copies are kept.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .settingsAnchor(.backups)
        .sheet(isPresented: $reviewingDefaults) {
            RestoreDefaultsReview(differences: configuration.differencesFromDefaults) {
                reviewingDefaults = false
                run { try configuration.restoreDefaults() }
            } cancel: {
                reviewingDefaults = false
            }
        }
        .confirmationDialog(Text("Restore the file from \(pendingRestore?.date.formatted(date: .abbreviated, time: .standard) ?? "")?"),
                            isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } })) {
            Button("Restore") {
                if let backup = pendingRestore { run { try configuration.restore(backup) } }
                pendingRestore = nil
            }
        } message: {
            Text("The file as it is now is saved as a backup first.")
        }
    }

    private func run(_ change: () throws -> Void) {
        do {
            try change()
            problem = nil
        } catch {
            problem = String(localized: "The file was not changed: no backup could be saved (\(error.localizedDescription)).")
        }
    }

    private static func occasion(_ occasion: ConfigBackups.Occasion?) -> LocalizedStringKey {
        switch occasion {
        case .defaults?: return "Before restoring the defaults"
        case .restore?: return "Before restoring a backup"
        case nil: return "Saved by hand"
        }
    }
}

/// Everything the defaults would discard, listed before the user agrees
struct RestoreDefaultsReview: View {
    let differences: ConfigDifferences
    let restore: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore the defaults?").font(.headline)
            if differences.isEmpty {
                Text("The file has the default settings; nothing would change.")
            } else {
                Text("These settings and entries go back to the defaults. The file is saved as a backup first; Backups brings it back.")
                    .fixedSize(horizontal: false, vertical: true)
                List {
                    if !differences.options.isEmpty {
                        Section("Settings") { lines(differences.options) }
                    }
                    ForEach(differences.entries.keys.sorted(), id: \.self) { name in
                        Section(Self.title(of: name)) { lines(differences.entries[name] ?? []) }
                    }
                }
                .frame(minHeight: 220)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Restore Defaults", role: .destructive, action: restore).disabled(differences.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func lines(_ texts: [String]) -> some View {
        ForEach(texts, id: \.self) { Text(verbatim: $0).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
    }

    private static func title(of table: String) -> LocalizedStringKey {
        switch table {
        case "rule": return "Rules"
        case "space": return "Spaces"
        case "display_profile": return "Display Profiles"
        default: return LocalizedStringKey(table)
        }
    }
}
