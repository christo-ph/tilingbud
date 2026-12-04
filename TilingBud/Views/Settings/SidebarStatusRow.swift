// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SidebarStatusRow.swift
//  TilingBud
//
//  The top of the Settings sidebar, where System Settings shows the Apple Account: TilingBud's icon, name and version,
//  and under it one row per thing that needs the user, as System Settings shows "Software Update Available". A click
//  on a row opens the place that shows it; with nothing to do there are no rows.
//

import SwiftUI
import Combine

/// Name and version of the running app, "1.0 (42)"
enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// One thing that needs the user: an error stops features until the user acts (a missing required permission), a
/// warning is a problem in the configuration file, shortcuts a running skhd takes or shortcuts whose presses do not
/// reach TilingBud. Features not available are told under `FeatureSummary`.
struct SidebarIssue: Equatable, Identifiable {
    enum Level { case warning, error }

    let id: String
    let title: String
    let level: Level
    let anchor: SettingsAnchor

    /// Missing required permissions and settings first, then problems in the file, then shortcuts skhd takes, then
    /// other shortcuts whose presses do not reach TilingBud
    static func issues(missingRequired: [String], fileProblems: Int, skhdTaken: Int, notArriving: Int) -> [SidebarIssue] {
        missingRequired.map { SidebarIssue(id: "requirement:\($0)", title: String(localized: "\($0) is required"), level: .error, anchor: .permissions) }
            + (fileProblems > 0
               ? [SidebarIssue(id: "file", title: String(localized: "\(fileProblems) problems in the configuration file"), level: .warning, anchor: .problems)]
               : [])
            + (skhdTaken > 0
               ? [SidebarIssue(id: "skhd", title: String(localized: "skhd takes \(skhdTaken) shortcuts"), level: .warning, anchor: .keyboardReaders)]
               : [])
            + (notArriving > 0
               ? [SidebarIssue(id: "notArriving", title: String(localized: "\(notArriving) shortcuts do not reach TilingBud"), level: .warning, anchor: .shortcuts)]
               : [])
    }
}

/// The features of the running backend in one line: all available, or how many of them, with the ones not available
/// under it
struct FeatureSummary: Equatable {
    let available: Int
    let total: Int
    /// Names of the features not available
    var unavailable: [String] = []

    var title: String {
        available == total ? String(localized: "All features available") : String(localized: "\(available) of \(total) features available")
    }

    /// "Space creation not available", one line per feature; nil when all are available
    var detail: String? {
        unavailable.isEmpty ? nil : unavailable.map { String(localized: "\($0) not available") }.joined(separator: "\n")
    }
}

/// TilingBud's icon, name and version
struct SidebarAppRow: View {
    /// The icon image is 1024 pt with the body at 824 pt (Apple's grid), so it carries an empty margin of 100/1024
    private static let iconSize: CGFloat = 44
    private static let iconMargin = iconSize * 100 / 1024

    var body: some View {
        HStack(spacing: 10 - Self.iconMargin) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: Self.iconSize, height: Self.iconSize)
                // The body, not the empty margin, lines up with the rows below
                .padding(-Self.iconMargin)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "TilingBud").font(.headline)
                Text("Version \(AppVersion.text)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The features at a glance, then one row per issue; each opens where it is shown. The state stands at the right end
/// of the row, as System Settings shows its badges there.
struct SidebarStatusRows: View {
    @ObservedObject var requirements: RequirementsModel
    @ObservedObject var configuration = ConfigStore.shared
    @ObservedObject var shortcuts = ShortcutController.shared
    let readCapabilities: () -> [Capability: CapabilityStatus]
    @ObservedObject var navigation: SettingsNavigation

    @State private var capabilities: [Capability: CapabilityStatus] = [:]
    @State private var interception = ShortcutInterception.none
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var issues: [SidebarIssue] {
        SidebarIssue.issues(
            missingRequired: requirements.missing.filter(\.isRequired).map(\.requirement.displayName),
            fileProblems: configuration.issues.count,
            skhdTaken: interception.skhdTakenCount(of: configuration.config.shortcuts),
            notArriving: configuration.config.shortcuts.filter {
                shortcuts.swallowedCombos.contains($0.combo.eitherSide) && interception.skhdBinding(taking: $0.combo) == nil
            }.count)
    }

    private var features: FeatureSummary {
        FeatureSummary(available: capabilities.values.filter(\.isAvailable).count, total: capabilities.count,
                       unavailable: Capability.allCases.filter { capabilities[$0]?.isAvailable == false }.map(\.displayName))
    }

    var body: some View {
        Group {
            if !capabilities.isEmpty {
                row(features.title, detail: features.detail, state: features.available == features.total ? nil : .warning, anchor: .features)
            }
            ForEach(issues) { issue in
                row(issue.title, state: issue.level, anchor: issue.anchor)
            }
        }
        .onAppear { capabilities = readCapabilities() }
        .onReceive(refresh) { _ in capabilities = readCapabilities() }
        // Off the main thread: the tap list and, when it changed, skhd's file
        .task {
            while !Task.isCancelled {
                interception = await Task.detached { ShortcutInterceptionReader.shared.read() }.value
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// - Parameters:
    ///   - detail: A second line in gray, as System Settings shows under its account row
    ///   - state: nil for all good (a green check)
    private func row(_ title: String, detail: String? = nil, state: SidebarIssue.Level?, anchor: SettingsAnchor) -> some View {
        Button {
            navigation.open(anchor)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).lineLimit(2)
                    if let detail {
                        Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: Self.symbol(state)).foregroundStyle(Self.color(state))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func symbol(_ state: SidebarIssue.Level?) -> String {
        switch state {
        case nil: return "checkmark.circle.fill"
        case .warning?: return "exclamationmark.triangle.fill"
        case .error?: return "exclamationmark.circle.fill"
        }
    }

    private static func color(_ state: SidebarIssue.Level?) -> Color {
        switch state {
        case nil: return .green
        case .warning?: return .orange
        case .error?: return .red
        }
    }
}
