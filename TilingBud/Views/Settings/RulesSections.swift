// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RulesSections.swift
//  TilingBud
//
//  Lists, adds, changes and removes window rules. Rules live in the configuration file; this view edits
//  that file, so a rule added here appears there and applies without restarting.
//

import SwiftUI

struct RulesSections: View {
    @ObservedObject private var configuration = ConfigStore.shared
    /// Carries a new rule to fill in from the window menu
    @ObservedObject var navigation: SettingsNavigation
    /// Applies the rules: what they did shows below them; nil before it runs (tests)
    var engine: RuleEngine?
    /// The open windows, whose titles the app list offers
    var windows: [Window] = []
    /// The spaces a rule can send windows to
    var spaces: [Space] = []

    @State private var newRule = RuleDraft()
    @State private var message: String?
    /// Line of the rule whose editor is open
    @State private var editing: Int?
    /// The rule waiting for the user to confirm its removal
    @State private var pendingRemoval: WindowRule?
    @State private var catalog = AppCatalog(urls: [:])

    private var statuses: [WindowProperty: CapabilityStatus] { engine?.propertyStatuses ?? [:] }

    var body: some View {
        addSection
        existingSection
            .settingsAnchor(.rules)
            .confirmationDialog(pendingRemoval.map { String(localized: "Remove the rule for \(RuleText(rule: $0).title)?") } ?? "",
                                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
                Button("Remove Rule", role: .destructive) {
                    if let rule = pendingRemoval { configuration.removeArrayTable("rule", atLine: rule.line) }
                    pendingRemoval = nil
                }
            } message: {
                Text(verbatim: pendingRemoval.map { RuleText(rule: $0).explanation } ?? "")
            }
            .onAppear {
                catalog = AppCatalog.current(windows: windows)
                takeRuleDraft()
            }
            .onChange(of: navigation.ruleDraft) { takeRuleDraft() }
        if let engine { RuleReportsSection(engine: engine) }
    }

    // MARK: - Sections

    private var existingSection: some View {
        Section {
            if configuration.config.rules.isEmpty {
                Text("No rules yet. A rule tells TilingBud what to do with the windows of an app, for example \"Slack opens on space 3\".")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(WindowRule.listOrder(configuration.config.rules), id: \.line) { rule in
                ruleRow(rule)
            }
            SettingToggle(title: "Also at launch", explanation: "Apply the rules to the windows that are open when TilingBud starts",
                          isOn: Binding(
                              get: { configuration.config.applyRulesAtLaunch },
                              set: { configuration.setValue(.bool($0), forKey: "apply_rules_at_launch") }),
                          reset: configuration.reset("apply_rules_at_launch", value: configuration.config.applyRulesAtLaunch,
                                                     default: AppConfig().applyRulesAtLaunch))
            Button("Apply Rules to Open Windows Now") {
                Task { await engine?.applyNow() }
            }
            .disabled(configuration.config.rules.isEmpty)
        } header: {
            Text("Your Rules")
        } footer: {
            Text("Rules act on windows when they appear. Later rules override earlier ones.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// The rule's app with its icon, what the rule does under it, and buttons to change or remove it.
    private func ruleRow(_ rule: WindowRule) -> some View {
        let text = RuleText(rule: rule)
        return HStack(spacing: 10) {
            Image(nsImage: catalog.icon(for: rule.app ?? ""))
                .resizable()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: text.title)
                Text(verbatim: text.explanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                editing = rule.line
            } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Change this rule")
                .popover(isPresented: Binding(get: { editing == rule.line }, set: { if !$0 { editing = nil } }),
                         arrowEdge: .trailing) {
                    RuleEditSheet(rule: rule, statuses: statuses, catalog: catalog, spaces: spaces) { entries in
                        configuration.replaceArrayTable("rule", atLine: rule.line, entries: entries)
                        editing = nil
                    } cancel: {
                        editing = nil
                    }
                }
            Button(role: .destructive) {
                pendingRemoval = rule
            } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Remove this rule")
        }
    }

    private var addSection: some View {
        Section {
            RuleFields(draft: $newRule, statuses: statuses, catalog: catalog, spaces: spaces)
            // The options follow once the app is chosen
            if !newRule.app.isEmpty {
                if let message { Text(message).font(.caption).foregroundColor(.orange) }
                HStack {
                    Button("Discard") { newRule = RuleDraft() }
                    Spacer()
                    Button("Add Rule") { add() }.keyboardShortcut(.defaultAction)
                }
            }
        } header: {
            Text("New Rule")
        } footer: {
            Text("\"Assign to all spaces\" applies to every window of the app.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// Fills the new rule from the window menu's "Rule for <app>…"; nothing is written until the user adds it
    private func takeRuleDraft() {
        guard let draft = navigation.ruleDraft else { return }
        newRule = draft
        message = nil
        navigation.ruleDraft = nil
    }

    private func add() {
        switch newRule.entries() {
        case .failure(let error):
            message = error.message
        case .success(let entries):
            configuration.appendArrayTable("rule", entries: entries)
            message = nil
            newRule = RuleDraft()
        }
    }
}

extension WindowRule {
    /// The order of the list under Apps, so an app's rules stand together: the apps in alphabetical order, each with
    /// its rules in the file's order (later ones override earlier ones); rules without an app come last
    static func listOrder(_ rules: [WindowRule]) -> [WindowRule] {
        rules.enumerated().sorted { first, second in
            switch (first.element.app, second.element.app) {
            case let (one?, other?):
                let order = one.localizedCaseInsensitiveCompare(other)
                return order == .orderedSame ? first.offset < second.offset : order == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return first.offset < second.offset
            }
        }.map(\.element)
    }
}

/// A rule in words for its row: the app (or what else it matches) and what it does.
struct RuleText {
    let title: String
    let explanation: String

    init(rule: WindowRule) {
        title = rule.app ?? rule.bundle ?? rule.titlePattern.map { String(localized: "Windows titled /\($0)/") } ?? String(localized: "Any window")
        var parts: [String] = []
        if rule.app != nil || rule.bundle != nil, let pattern = rule.titlePattern { parts.append(String(localized: "titled /\(pattern)/")) }
        if let space = rule.space { parts.append(String(localized: "opens on space \(space.text)", comment: "a space number or name")) }
        switch rule.dock {
        case .left: parts.append(String(localized: "docked to the left edge"))
        case .right: parts.append(String(localized: "docked to the right edge"))
        case .top: parts.append(String(localized: "docked to the top edge"))
        case .bottom: parts.append(String(localized: "docked to the bottom edge"))
        case nil:
            if let floating = rule.floating {
                parts.append(floating ? String(localized: "outside the layout (floating)") : String(localized: "always in the layout"))
            }
        }
        if let allSpaces = rule.allSpaces { parts.append(allSpaces ? String(localized: "assigned to all spaces") : String(localized: "on one space")) }
        if let alwaysOnTop = rule.alwaysOnTop { parts.append(alwaysOnTop ? String(localized: "always on top") : String(localized: "not on top")) }
        if let border = rule.border { parts.append(border ? String(localized: "with border") : String(localized: "no border")) }
        explanation = parts.joined(separator: " · ")
    }
}

/// The fields of a rule, for a new rule and for changing one.
struct RuleFields: View {
    @Binding var draft: RuleDraft
    let statuses: [WindowProperty: CapabilityStatus]
    let catalog: AppCatalog
    /// The spaces the rule can send windows to
    var spaces: [Space] = []

    var body: some View {
        AppChoiceField(title: "App", name: $draft.app, titlePattern: $draft.title, catalog: catalog)
        if !draft.app.isEmpty { options }
    }

    /// What the rule does with the app's windows, shown once the app is chosen
    @ViewBuilder
    private var options: some View {
        TextField("Window title matches (optional, regular expression)", text: $draft.title)
        TextField("Role (optional, e.g. AXWindow)", text: $draft.role)
        TextField("Subrole (optional, e.g. AXDialog)", text: $draft.subrole)
        TextField("Except apps (optional, comma separated)", text: $draft.exceptApps)
        TextField("Except title (optional, regular expression)", text: $draft.exceptTitle)
        let choices = RuleSpaceChoice.choices(spaces: spaces, config: ConfigStore.shared.config)
        Toggle("Open on space", isOn: Binding(get: { draft.moveToSpace }, set: { on in
            draft.moveToSpace = on
            if on, !choices.contains(where: { draft.sends(to: $0.entries) }), let first = choices.first { draft.send(to: first.entries) }
        }))
        if draft.moveToSpace { spacePicker(choices) }
        // A docked window and a window on all spaces float by themselves: one frame cannot have a place in the layout
        // of every space
        let floatsAnyway = draft.dock != nil || draft.allSpaces
        SettingToggle(title: "Outside the layout (floating)",
                      explanation: draft.allSpaces ? "On all spaces its windows always float"
                                                   : "Its windows float freely; the other windows are arranged without them",
                      isOn: Binding(get: { draft.floatChoice == .floating || floatsAnyway },
                                    set: { draft.floatChoice = $0 ? .floating : .unchanged }))
            .disabled(floatsAnyway)
        // `float = false` is written in the file; a rule that has it can turn it off here
        if draft.floatChoice == .tiled && !floatsAnyway {
            SettingToggle(title: "Always in the layout",
                          explanation: "Arranged even where TilingBud would let its windows float",
                          isOn: Binding(get: { draft.floatChoice == .tiled }, set: { draft.floatChoice = $0 ? .tiled : .unchanged }))
        }
        Toggle("Dock to an edge", isOn: Binding(
            get: { draft.dock != nil },
            set: { draft.dock = $0 ? .right : nil }))
        if let dock = draft.dock {
            LabeledContent("Edge") {
                ScreenEdgePicker(title: "Edge", edge: Binding(get: { dock }, set: { draft.dock = $0 }))
            }
        }
        propertyToggle("Assign to all spaces", isOn: $draft.allSpaces, property: .onAllSpaces)
        // macOS keeps only TilingBud's own windows on top (`docs/macos-compatibility.md`, "Ruled out")
        if draft.app.caseInsensitiveCompare("TilingBud") == .orderedSame || draft.alwaysOnTop {
            propertyToggle("Always on top", isOn: $draft.alwaysOnTop, property: .alwaysOnTop)
        }
        Toggle("No border", isOn: $draft.noBorder)
    }

    private static let keptChoice = "kept"

    /// The spaces now and the names of absent ones; a space the rule names that is in neither stays as it is
    private func spacePicker(_ choices: [RuleSpaceChoice]) -> some View {
        let selected = choices.first { draft.sends(to: $0.entries) }?.id ?? Self.keptChoice
        return Picker("Space", selection: Binding(get: { selected }, set: { id in
            if let choice = choices.first(where: { $0.id == id }) { draft.send(to: choice.entries) }
        })) {
            if selected == Self.keptChoice { Text(verbatim: keptTitle).tag(Self.keptChoice) }
            ForEach(choices, id: \.id) { choice in Text(verbatim: title(of: choice)).tag(choice.id) }
        }
    }

    private func title(of choice: RuleSpaceChoice) -> String {
        guard let space = choice.space else { return String(localized: "\(choice.name ?? "") (not there)") }
        let display = displayName(of: space)
        if let name = choice.name { return "\(space.index) · \(name) (\(display))" }
        return String(localized: "\(space.index) · no name (\(display)), better give it one")
    }

    private var keptTitle: String {
        if !draft.spaceName.isEmpty { return String(localized: "\(draft.spaceName) (not there)") }
        return String(localized: "Space \(draft.spaceNumber) on display \(draft.display?.text ?? "1") (not there)")
    }

    private func displayName(of space: Space) -> String {
        DisplayFacts.of(space, in: DisplayFacts.connected())?.name
            ?? String(localized: "display \(space.display)")
    }

    private func propertyToggle(_ name: LocalizedStringKey, isOn: Binding<Bool>, property: WindowProperty) -> some View {
        let status = statuses[property]
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(name, isOn: isOn)
            if let status, !status.isAvailable {
                (status.advice.map { Text($0) } ?? Text("Not available on this version of macOS"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

/// Changes an existing rule; saving replaces its entry in the file at the same place.
struct RuleEditSheet: View {
    let statuses: [WindowProperty: CapabilityStatus]
    let catalog: AppCatalog
    let spaces: [Space]
    let save: ([(key: String, value: TOMLValue)]) -> Void
    let cancel: () -> Void
    @State private var draft: RuleDraft
    @State private var message: String?

    init(rule: WindowRule, statuses: [WindowProperty: CapabilityStatus], catalog: AppCatalog, spaces: [Space] = [],
         save: @escaping ([(key: String, value: TOMLValue)]) -> Void, cancel: @escaping () -> Void) {
        self.statuses = statuses
        self.catalog = catalog
        self.spaces = spaces
        self.save = save
        self.cancel = cancel
        _draft = State(initialValue: RuleDraft(rule: rule))
    }

    var body: some View {
        Form {
            RuleFields(draft: $draft, statuses: statuses, catalog: catalog, spaces: spaces)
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
        .frame(width: 380)
    }
}

/// What the rules did, newest first; it updates while the page is shown
private struct RuleReportsSection: View {
    @ObservedObject var engine: RuleEngine

    var body: some View {
        if !engine.reports.isEmpty {
            Section {
                ForEach(engine.reports.suffix(10).reversed()) { report in
                    Text(report.text)
                        .font(.caption)
                        .foregroundColor(report.isProblem ? .orange : .secondary)
                }
            } header: {
                Text("What Rules Did")
            }
        }
    }
}
