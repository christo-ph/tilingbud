// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppChoiceField.swift
//  TilingBud
//
//  The app of a rule in Settings: the app with its icon and a searchable list with the running apps and the apps in
//  the application folders, or a name typed in. The configuration file keeps plain app names.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Apps to choose from, with the location of each app for its icon.
struct AppCatalog {
    let urls: [String: URL]
    /// The apps running now, listed first
    var running: Set<String> = []
    /// The titles of each app's open windows, to match a part of them
    var windowTitles: [String: [String]] = [:]

    /// Names in alphabetical order
    var names: [String] { urls.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }

    static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]

    /// Running apps with a Dock icon and the apps in the application folders, by the name the rules and lists match,
    /// with the titles of the windows
    static func current(windows: [Window]) -> AppCatalog {
        var urls: [String: URL] = [:]
        for folder in folders {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for entry in entries where entry.hasSuffix(".app") {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(entry)
                urls[name(ofAppAt: url) ?? String(entry.dropLast(4))] = url
            }
        }
        var running: Set<String> = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let name = app.localizedName, let url = app.bundleURL {
                urls[name] = url
                running.insert(name)
            }
        }
        let titles = Dictionary(grouping: windows.filter { !$0.title.isEmpty }, by: \.app).mapValues { $0.map(\.title) }
        return AppCatalog(urls: urls, running: running, windowTitles: titles)
    }

    /// What the picker lists for the typed text
    struct Matches: Equatable {
        struct RunningApp: Equatable {
            let name: String
            /// The titles of its open windows that are listed under it
            let windows: [String]
        }

        var running: [RunningApp]
        var installed: [String]
        /// The typed text as a name of its own, while no app has exactly that name
        var typed: String?
    }

    /// The running apps, then the others, each in alphabetical order and without the excluded ones. A running app is
    /// found by its name or by one of its window titles; under it are all its windows, or only the ones whose title
    /// has the text when its name does not
    func matches(_ query: String, excluding excluded: [String]) -> Matches {
        let text = query.trimmingCharacters(in: .whitespaces)
        func isExcluded(_ name: String) -> Bool { excluded.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        func has(_ value: String) -> Bool { text.isEmpty || value.localizedCaseInsensitiveContains(text) }
        let candidates = names.filter { !isExcluded($0) }
        let running = candidates.filter(running.contains).compactMap { name -> Matches.RunningApp? in
            let titles = windowTitles[name] ?? []
            if has(name) { return Matches.RunningApp(name: name, windows: titles) }
            let matching = titles.filter(has)
            return matching.isEmpty ? nil : Matches.RunningApp(name: name, windows: matching)
        }
        let exact = names.contains { $0.caseInsensitiveCompare(text) == .orderedSame }
        return Matches(running: running, installed: candidates.filter { !self.running.contains($0) && has($0) },
                       typed: text.isEmpty || exact || isExcluded(text) ? nil : text)
    }

    /// The name a running app reports (and windows are listed with), which is often not the file name:
    /// "iTerm.app" runs as "iTerm2", "Visual Studio Code.app" as "Code" (checked on 26.6.2 for all running apps)
    static func name(ofAppAt url: URL) -> String? {
        guard let bundle = Bundle(url: url) else { return nil }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = (bundle.localizedInfoDictionary?[key] ?? bundle.infoDictionary?[key]) as? String, !name.isEmpty { return name }
        }
        return nil
    }

    func icon(for name: String) -> NSImage {
        if let url = urls[name] { return NSWorkspace.shared.icon(forFile: url.path) }
        if WindowRule.isPath(name) { return NSWorkspace.shared.icon(forFile: (name as NSString).expandingTildeInPath) }
        return NSWorkspace.shared.icon(for: .application)
    }
}

/// An app name with its icon.
struct AppLabel: View {
    let name: String
    let catalog: AppCatalog

    var body: some View {
        Label {
            Text(verbatim: name)
        } icon: {
            Image(nsImage: catalog.icon(for: name)).resizable().frame(width: 18, height: 18)
        }
    }
}

/// A button that opens a list of the apps to choose from, with a search field: the running apps first, then the
/// others; the arrow keys move through the list and Return takes the marked one. An app the catalog does not know
/// (outside the application folders) is chosen by typing its name. A running app lists its open windows under it: a
/// click on one takes only the windows whose title has the same part (a project, a mailbox).
struct AddAppMenu: View {
    let title: LocalizedStringKey
    let catalog: AppCatalog
    let excluded: [String]
    /// The app and, when one was chosen, the `title` pattern
    let choose: (String, String?) -> Void
    @State private var isOpen = false

    var body: some View {
        Button(title) { isOpen = true }
            .fixedSize()
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                AppPicker(catalog: catalog, excluded: excluded) { name, pattern in
                    isOpen = false
                    choose(name, pattern)
                }
            }
    }
}

struct AppPicker: View {
    let catalog: AppCatalog
    let excluded: [String]
    let choose: (String, String?) -> Void
    @State private var query = ""
    /// The marked entry, by its place in the list
    @State private var marked = 0
    @FocusState private var isSearchFocused: Bool

    private enum Choice: Hashable {
        /// Every window of the app
        case app(String)
        /// The windows of the app whose title has the part
        case window(app: String, title: String, part: String)
        case typed(String)
    }

    var body: some View {
        let found = catalog.matches(query, excluding: excluded)
        let running = found.running.flatMap { app in
            [Choice.app(app.name)] + app.windows.compactMap { title in
                SpaceOpeningRules.distinguishingPart(of: title, app: app.name).map { Choice.window(app: app.name, title: title, part: $0) }
            }
        }
        let installed = found.installed.map(Choice.app)
        let typed = found.typed.map { [Choice.typed($0)] } ?? []
        let choices = running + installed + typed
        return VStack(alignment: .leading, spacing: 0) {
            TextField("Search apps and windows", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .padding(10)
                .onSubmit { if choices.indices.contains(marked) { take(choices[marked]) } }
                .onKeyPress(.downArrow) { marked = min(marked + 1, choices.count - 1); return .handled }
                .onKeyPress(.upArrow) { marked = max(marked - 1, 0); return .handled }
                .onChange(of: query) { _, _ in marked = 0 }
            Divider()
            ScrollViewReader { scroller in
                List {
                    if !running.isEmpty {
                        Section("Running") { rows(running, in: choices) }
                    }
                    if !installed.isEmpty {
                        Section("Applications") { rows(installed, in: choices) }
                    }
                    if !typed.isEmpty {
                        Section { rows(typed, in: choices) }
                    }
                }
                .listStyle(.plain)
                .onChange(of: marked) { _, index in
                    if choices.indices.contains(index) { scroller.scrollTo(choices[index]) }
                }
            }
            Divider()
            Button("Choose Program…", action: chooseProgram)
                .buttonStyle(.link)
                .padding(10)
        }
        .frame(width: 340, height: 400)
        .onAppear { isSearchFocused = true }
    }

    private func rows(_ section: [Choice], in choices: [Choice]) -> some View {
        ForEach(section, id: \.self) { choice in
            HStack {
                switch choice {
                case .app(let name):
                    AppLabel(name: name, catalog: catalog)
                    Spacer()
                    if catalog.running.contains(name) {
                        Text("all windows").font(.caption).foregroundStyle(.secondary)
                    }
                case .window(_, let title, let part):
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle).padding(.leading, 26)
                    Spacer()
                    Text("only “\(part)”").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .typed(let name):
                    Text("Use \"\(name)\" as the app's name")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .listRowBackground(choices.firstIndex(of: choice) == marked ? Color.accentColor.opacity(0.25) : Color.clear)
            .onTapGesture { take(choice) }
            .id(choice)
        }
    }

    /// A program anywhere on the disk, an app bundle or a plain executable; its path is the rule's `app`
    private func chooseProgram() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = String(localized: "Windows of this program are matched by its path")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        choose((url.path as NSString).abbreviatingWithTildeInPath, nil)
    }

    private func take(_ choice: Choice) {
        switch choice {
        case .app(let name), .typed(let name): choose(name, nil)
        case .window(let app, _, let part): choose(app, NSRegularExpression.escapedPattern(for: part))
        }
    }
}

/// One app, chosen from the catalog (the app of a rule).
struct AppChoiceField: View {
    let title: LocalizedStringKey
    @Binding var name: String
    /// The rule's `title` pattern, set when a part of a window title is chosen with the app
    @Binding var titlePattern: String
    let catalog: AppCatalog

    var body: some View {
        LabeledContent(title) {
            HStack {
                if !name.isEmpty { AppLabel(name: name, catalog: catalog) }
                AddAppMenu(title: name.isEmpty ? "Choose" : "Change", catalog: catalog, excluded: [name]) { app, pattern in
                    name = app
                    if let pattern { titlePattern = pattern }
                }
            }
        }
    }
}
