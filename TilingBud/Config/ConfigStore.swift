// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConfigStore.swift
//  TilingBud
//
//  Owns the configuration: finds and creates the file, parses it, applies it, notices when it
//  changes on disk, and writes changes made in Settings back into the same file. It is the only
//  place the configuration lives; Settings edit the file through it.
//

import Foundation
import AppKit
import Combine
import os

nonisolated enum ConfigLocation {
    static let folderName = "TilingBud"
    static let fileName = "config.toml"

    /// `$XDG_CONFIG_HOME/TilingBud` if that variable is set, otherwise `~/.config/TilingBud`.
    static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent(folderName, isDirectory: true)
        }
        return home.appendingPathComponent(".config", isDirectory: true).appendingPathComponent(folderName, isDirectory: true)
    }
}

@MainActor
final class ConfigStore: ObservableObject {

    static let shared = ConfigStore()

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "config")

    /// The configuration currently in effect.
    @Published private(set) var config = AppConfig() {
        didSet { revision += 1 }
    }
    /// Counts the changes of `config`, so values worked out from it (`DisplayConfigurations`) know they are old
    private(set) var revision = 0

    /// Problems found in the file at the last reload, each with its line.
    @Published private(set) var issues: [ConfigIssue] = []

    /// When the file was last read successfully, and how that went.
    @Published private(set) var lastReload: Date?
    @Published private(set) var lastReloadOutcome = ReloadOutcome.notLoaded
    /// How the last read went, in English (command replies, log)
    var lastReloadSummary: String { lastReloadOutcome.summary }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(ConfigLocation.fileName) }
    /// Copies of the file saved before it was replaced as a whole
    var backups: ConfigBackups { ConfigBackups(directory: directory.appendingPathComponent("backups", isDirectory: true)) }
    /// The copies, newest first; read again after every change
    @Published private(set) var backupList: [ConfigBackups.Backup] = []

    /// Text of the file as last read.
    private(set) var text = ""
    /// The file as last parsed; display profiles are applied to it, so the text is parsed once per change
    private(set) var document = TOMLDocument()

    /// Sent after a reload that changed the configuration, once everything is stored (`config`, `issues`, `document`):
    /// `@Published` sends before it stores, so
    /// everything that reads more than the one value it is given waits for this
    let didReload = PassthroughSubject<Void, Never>()

    private var watcher: DirectoryWatcher?
    private var lastSignature: FileSignature?

    /// - Parameters:
    ///   - directory: Folder of the configuration; tests use a temporary one
    init(directory: URL = ConfigLocation.directory()) {
        self.directory = directory
    }

    // MARK: - Lifecycle

    /// Creates the default file if there is none, reads it and starts watching it.
    func start() {
        createDefaultFileIfNeeded()
        reload()
        backupList = backups.list()
        watcher = DirectoryWatcher(directory: directory) { [weak self] in self?.reloadIfChangedOnDisk() }
        watcher?.start()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// True when this launch wrote the default file; the setup assistant opens then as well
    private(set) var createdTheFile = false

    private func createDefaultFileIfNeeded() {
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ConfigDefaults.fileContents().write(to: fileURL, atomically: true, encoding: .utf8)
            createdTheFile = true
            Self.logger.info("created default configuration at \(self.fileURL.path, privacy: .public)")
        } catch {
            Self.logger.error("cannot create the configuration file: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Reading

    /// Signature that changes whenever the file is edited or replaced.
    private struct FileSignature: Equatable {
        let modified: Date
        let size: Int
        let inode: UInt64
    }

    private func signature() -> FileSignature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return FileSignature(modified: modified, size: size, inode: inode)
    }

    private func reloadIfChangedOnDisk() {
        let current = signature()
        guard current != lastSignature else { return }
        reload()
    }

    /// Reads the file and applies it.
    ///
    /// Invalid or unknown entries are reported and the rest applies. If the file cannot be
    /// read at all, or nothing in it can be parsed, the previous configuration stays active.
    /// Whether an app named in a shortcut (`app --open`) is installed
    var isAppInstalled: (String) -> Bool = { AppLauncher().find($0) != nil }
    /// The saved layouts, to check the names the file gives them; nil while they are not known (tests)
    var savedLayouts: (() -> [String: SavedLayout])?

    func reload() {
        lastSignature = signature()

        guard let data = try? Data(contentsOf: fileURL), let newText = String(data: data, encoding: .utf8) else {
            issues = [ConfigIssue(line: nil, message: "The file cannot be read as text; the previous settings stay active")]
            lastReloadOutcome = .unreadable
            return
        }
        text = newText

        let document = TOMLLite.parse(newText)
        let hasUsableContent = document.tables.contains { !$0.entries.isEmpty || $0.name != "" }
        let isBlank = newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !document.issues.isEmpty && !hasUsableContent && !isBlank {
            issues = document.issues + [ConfigIssue(line: nil, message: "Nothing in the file could be parsed; the previous settings stay active")]
            lastReloadOutcome = .unparseable
            return
        }

        self.document = document
        let result = AppConfig.from(document)
        let changed = result.config != config
        if changed { config = result.config }
        let shown = resolvedSettingsConfig()
        if shown != settingsConfig { settingsConfig = shown }
        issues = result.issues + result.config.unknownAppIssues(isInstalled: isAppInstalled)
            + (savedLayouts.map { result.config.layoutIssues(layouts: $0()) } ?? [])
        lastReload = Date()
        lastReloadOutcome = .applied(problems: issues.count)
        Self.logger.info("configuration \(self.lastReloadSummary, privacy: .public)")
        if changed { didReload.send() }
    }

    // MARK: - Writing

    /// Changes one value in the file, keeping comments and everything else, and applies it. While Settings edit one
    /// display, a value a display profile may set goes into that display's own profile instead.
    func setValue(_ value: TOMLValue, forKey key: String, inTable table: String = "") {
        if let display = displayEditing(key, inTable: table) {
            setOwnProfileValue(value, forKey: "\(table).\(key)", of: display)
            return
        }
        setFileValue(value, forKey: key, inTable: table)
    }

    /// Changes one value of the file itself, also while Settings edit one display (a command)
    func setFileValue(_ value: TOMLValue, forKey key: String, inTable table: String = "") {
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        let updated = ConfigWriter.setting(key, to: value, inTable: table, of: text)
        write(updated)
    }

    /// Changes a value as it applies on one display (a command on the focused space): in the last display profile that
    /// sets it there, which wins, else in the file
    func setValue(_ value: TOMLValue, forKey key: String, inTable table: String, on display: DisplayFacts, in setup: [DisplayFacts]) {
        let full = "\(table).\(key)"
        guard let winning = config.displayProfiles.last(where: {
            $0.condition.holds(for: display, in: setup) && $0.overrides.contains { $0.key == full }
        }) else { return setFileValue(value, forKey: key, inTable: table) }
        setValue(value, forKey: full, inArrayTable: "display_profile", atLine: winning.line)
    }

    /// Removes an entry from the file, so its default applies again. While Settings edit one display, a value of its
    /// own profile goes, so the value of all displays applies there again.
    func removeValue(forKey key: String, inTable table: String = "") {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        if let display = displayEditing(key, inTable: table) {
            // From the last profile up, so the lines of the ones above stay where they are
            let profiles = ownProfiles(of: display.display).sorted { $0.line > $1.line }
            write(profiles.reduce(text) { ConfigWriter.removing("\(table).\(key)", inArrayTable: "display_profile", atLine: $1.line, of: $0) })
            return
        }
        write(ConfigWriter.removing(key, inTable: table, of: text))
    }

    // MARK: - Settings for one display

    /// A display Settings edit, with the displays connected with it
    struct SettingsDisplay: Equatable {
        var display: DisplayFacts
        var setup: [DisplayFacts]
    }

    /// The display Settings edit; nil edits the values of all displays
    @Published var settingsDisplay: SettingsDisplay? {
        didSet { settingsConfig = resolvedSettingsConfig() }
    }

    /// The values Settings show: the file's, or those on the edited display
    @Published private(set) var settingsConfig = AppConfig()

    private func resolvedSettingsConfig() -> AppConfig {
        guard let settingsDisplay else { return config }
        return resolved(for: settingsDisplay.display, in: settingsDisplay.setup).config
    }

    /// The configuration on a display while `setup` is connected, and the names of the profiles that apply
    func resolved(for display: DisplayFacts, in setup: [DisplayFacts]) -> (config: AppConfig, applied: [String]) {
        ProfileResolver.effective(document, profiles: config.displayProfiles, for: display, in: setup)
    }

    /// The profiles whose only condition is the display's name: its own values. Settings write into the last.
    func ownProfiles(of display: DisplayFacts) -> [DisplayProfile] {
        config.displayProfiles.filter { $0.condition == DisplayCondition(display: display.name) }
    }

    func ownProfile(of display: DisplayFacts) -> DisplayProfile? { ownProfiles(of: display).last }

    /// Displays with values of their own that are not connected now, in file order; Settings edit them by name.
    /// Limit: only the name is known, so profiles with other conditions are worked out as for an external
    /// display of no size; remember the facts of seen displays if that shows wrong values
    func absentDisplays(besides connected: [DisplayFacts]) -> [DisplayFacts] {
        var names: [String] = []
        for profile in config.displayProfiles {
            guard let name = profile.condition.display, profile.condition == DisplayCondition(display: name),
                  !connected.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
            names.append(name)
        }
        return names.map { DisplayFacts(name: $0, kind: .external, uuid: "absent:\($0)", usableSize: .zero, pixelWidth: 0, scale: 1, diagonal: nil) }
    }

    /// Whether the edited display's own profile sets `key` (`tiling.inner_gap`); nil while Settings edit all displays
    /// or a profile cannot set the key
    func editedDisplaySets(_ key: String) -> Bool? {
        guard let settingsDisplay, DisplayProfile.isOverridable(key) else { return nil }
        return ownProfiles(of: settingsDisplay.display).contains { $0.overrides.contains { $0.key == key } }
    }

    /// The edited display when the key is one a profile may set
    private func displayEditing(_ key: String, inTable table: String) -> SettingsDisplay? {
        guard let settingsDisplay, !table.isEmpty, DisplayProfile.isOverridable("\(table).\(key)") else { return nil }
        return settingsDisplay
    }

    private func setOwnProfileValue(_ value: TOMLValue, forKey key: String, of display: SettingsDisplay) {
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        if let profile = ownProfile(of: display.display) {
            setValue(value, forKey: key, inArrayTable: "display_profile", atLine: profile.line)
        } else {
            appendArrayTable("display_profile", entries: [
                (key: "name", value: .string(display.display.name)),
                (key: "when.display", value: .string(display.display.name)),
                (key: key, value: value),
            ])
        }
    }

    /// Sets one of a space's own settings (`name`, `layout`) in its `[[space]]` entry, found by the space's
    /// identifier; a space without an identifier keeps no settings.
    func setSpaceValue(_ value: TOMLValue, forKey key: String, of space: Space) {
        guard let id = space.stableID else { return }
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.setting(key, to: value, inArrayTable: "space", where: "id", is: id,
                                   headerComment: "space \(space.index)", of: text))
    }

    /// Names a space and changes every reference to its earlier name (rules, shortcuts, display profiles) in the
    /// same write, so they keep naming this space.
    func renameSpace(_ space: Space, to name: String) {
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        var updated = text
        if let old = config.name(of: space) {
            updated = ConfigWriter.renamingSpaceReferences(from: old, to: name, config: config, of: updated)
        }
        guard let id = space.stableID else { return }
        updated = ConfigWriter.setting("name", to: .string(name), inArrayTable: "space", where: "id", is: id,
                                       headerComment: "space \(space.index)", of: updated)
        write(updated)
    }

    /// Removes one of a space's own settings so the default applies; an entry left with only its id goes too.
    func removeSpaceValue(forKey key: String, of space: Space) {
        guard let id = space.stableID else { return }
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.removing(key, inArrayTable: "space", where: "id", is: id, of: text))
    }

    /// Points every `layout_preset` and `slot` that names a saved layout at its new name, in one write
    func renameLayoutPresetReferences(from old: String, to new: String) {
        edit { text in
            var updated = text
            for entry in config.spaceEntries where entry.layoutPreset == old {
                updated = ConfigWriter.setting("layout_preset", to: .string(new), inArrayTable: "space", where: "id", is: entry.id, of: updated)
            }
            for rule in config.rules {
                guard let slot = rule.slot, slot.layout == old else { continue }
                let place: String
                switch slot.place {
                case .number(let number): place = "\(number)"
                case .app(let app): place = app
                }
                updated = ConfigWriter.setting("slot", to: .string("\(new).\(place)"), inArrayTable: "rule", atLine: rule.line, of: updated)
            }
            return updated
        }
    }

    /// Removes every `layout_preset` and `slot` that names a saved layout, in one write
    func removeLayoutPresetReferences(to name: String) {
        edit { text in
            var updated = text
            // From the last rule up, so the lines of the ones above stay where they are
            for rule in config.rules.sorted(by: { $0.line > $1.line }) where rule.slot?.layout == name {
                updated = ConfigWriter.removing("slot", inArrayTable: "rule", atLine: rule.line, of: updated)
            }
            for entry in config.spaceEntries where entry.layoutPreset == name {
                updated = ConfigWriter.removing("layout_preset", inArrayTable: "space", where: "id", is: entry.id, of: updated)
            }
            return updated
        }
    }

    /// Rewrites the file's text with a function of it (an edit no single key covers, such as an app's rule)
    func edit(_ change: (String) -> String) {
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        let changed = change(text)
        if changed != text { write(changed) }
    }

    // MARK: - Defaults and backups

    /// The file TilingBud creates, which restoring the defaults writes
    var defaultText: String { ConfigDefaults.fileContents() }

    /// What restoring the defaults would discard of the file as it is now
    var differencesFromDefaults: ConfigDifferences {
        ConfigDifferences.between(currentText(), defaults: defaultText)
    }

    /// Saves a copy of the file, then writes the default file. Nothing is written when the copy cannot be saved.
    func restoreDefaults() throws {
        try backups.save(currentText(), occasion: .defaults)
        Self.logger.info("configuration restored to the defaults; the previous file is in backups")
        write(defaultText)
        backupList = backups.list()
    }

    /// Saves a copy of the file, then writes the backup's text
    func restore(_ backup: ConfigBackups.Backup) throws {
        let saved = try String(contentsOf: backup.url, encoding: .utf8)
        try backups.save(currentText(), occasion: .restore)
        Self.logger.info("configuration restored from \(backup.url.lastPathComponent, privacy: .public)")
        write(saved)
        backupList = backups.list()
    }

    private func currentText() -> String {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        return text
    }

    /// Removes the `[[space]]` entry with the given identifier.
    func removeSpaceEntry(id: String) {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.removingArrayTable("space", where: "id", is: id, from: text))
    }

    /// Adds a `[[name]]` entry (for example a window rule) to the file.
    func appendArrayTable(_ name: String, entries: [(key: String, value: TOMLValue)]) {
        createDefaultFileIfNeeded()
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.appendingArrayTable(name, entries: entries, to: text))
    }

    /// Removes the `[[name]]` entry whose header is on the given line.
    /// Replaces the entries of the `[[name]]` entry whose header is on the given line (a changed rule).
    func replaceArrayTable(_ name: String, atLine line: Int, entries: [(key: String, value: TOMLValue)]) {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.replacingArrayTable(name, atLine: line, entries: entries, in: text))
    }

    /// Sets one value of the `[[name]]` entry whose header is on the given line (a renamed display profile).
    func setValue(_ value: TOMLValue, forKey key: String, inArrayTable name: String, atLine line: Int) {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.setting(key, to: value, inArrayTable: name, atLine: line, of: text))
    }

    func removeArrayTable(_ name: String, atLine line: Int) {
        if text.isEmpty { text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" }
        write(ConfigWriter.removingArrayTable(name, atLine: line, from: text))
    }

    private func write(_ newText: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try newText.write(to: fileURL, atomically: true, encoding: .utf8)
            reload()
        } catch {
            issues = [ConfigIssue(line: nil, message: "The change could not be saved: \(error.text)")]
        }
    }

    // MARK: - Finder

    func openFolder() {
        createDefaultFileIfNeeded()
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }
}

/// How the configuration file was last read
enum ReloadOutcome: Equatable {
    case notLoaded
    /// The file could not be read as text; the previous settings stay
    case unreadable
    /// Nothing in the file could be parsed; the previous settings stay
    case unparseable
    case applied(problems: Int)

    /// In English, for command replies and the log
    var summary: String {
        switch self {
        case .notLoaded: return "not loaded yet"
        case .unreadable: return "not read: file unreadable, previous settings kept"
        case .unparseable: return "not applied: file unparseable, previous settings kept"
        case .applied(let problems): return problems == 0 ? "applied" : "applied with \(problems) problem\(problems == 1 ? "" : "s")"
        }
    }

    /// In the app's language, for Settings
    var localizedSummary: String {
        switch self {
        case .notLoaded: return String(localized: "not loaded yet")
        case .unreadable: return String(localized: "not read: file unreadable, previous settings kept")
        case .unparseable: return String(localized: "not applied: file unparseable, previous settings kept")
        case .applied(let problems): return problems == 0 ? String(localized: "applied") : String(localized: "applied with \(problems) problems")
        }
    }
}
