// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutStore.swift
//  TilingBud
//
//  The saved layouts: one JSON file per layout in `layouts/` next to the configuration file, named
//  after the layout. Read at launch and again whenever a file is added, changed or removed (polled like the
//  configuration file); a file that cannot be read is reported by its name and the other layouts stay usable.
//

import Foundation
import Combine
import os

@MainActor
final class LayoutStore: ObservableObject {

    static let shared = LayoutStore()

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "config")

    /// A layout file that cannot be read
    struct Problem: Equatable {
        let file: String
        let message: String
    }

    /// The layouts by name
    @Published private(set) var layouts: [String: SavedLayout] = [:]
    @Published private(set) var problems: [Problem] = []

    let directory: URL
    private var watcher: DirectoryWatcher?
    private var lastSignature: [String: Date] = [:]

    /// - Parameter directory: The `layouts` folder; tests use a temporary one
    init(directory: URL = ConfigLocation.directory().appendingPathComponent("layouts", isDirectory: true)) {
        self.directory = directory
    }

    /// Reads the layouts and watches the configuration folder, which holds the `layouts` folder even before it exists
    func start() {
        reload()
        watcher = DirectoryWatcher(directory: directory.deletingLastPathComponent()) { [weak self] in self?.reloadIfChanged() }
        watcher?.start()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    func url(ofLayout name: String) -> URL { directory.appendingPathComponent("\(name).json") }

    // MARK: - Reading

    /// The layout files with the time each was changed
    private func signature() -> [String: Date] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return Dictionary(files.filter { $0.pathExtension == "json" }.map { file in
            (file.lastPathComponent, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }, uniquingKeysWith: { first, _ in first })
    }

    func reloadIfChanged() {
        if signature() != lastSignature { reload() }
    }

    func reload() {
        lastSignature = signature()
        var read: [String: SavedLayout] = [:]
        var found: [Problem] = []
        for file in lastSignature.keys.sorted() {
            do {
                let data = try Data(contentsOf: directory.appendingPathComponent(file))
                read[String(file.dropLast(".json".count))] = try JSONDecoder().decode(SavedLayout.self, from: data)
            } catch {
                found.append(Problem(file: file, message: Self.describe(error)))
            }
        }
        if read != layouts { layouts = read }
        if found != problems { problems = found }
        Self.logger.info("layouts: \(read.count, privacy: .public) read, \(found.count, privacy: .public) not readable")
    }

    /// The decoder's message with the place in the file it refers to
    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        let (context, what): (DecodingError.Context, String) = switch error {
        case .dataCorrupted(let context): (context, "")
        case .keyNotFound(let key, let context): (context, "\(key.stringValue) is missing")
        case .typeMismatch(_, let context), .valueNotFound(_, let context): (context, "")
        @unknown default: (DecodingError.Context(codingPath: [], debugDescription: error.localizedDescription), "")
        }
        let path = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        let message = what.isEmpty ? (context.underlyingError?.localizedDescription ?? context.debugDescription) : what
        return path.isEmpty ? message : "\(path): \(message)"
    }

    // MARK: - Writing

    func save(_ layout: SavedLayout, named name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(layout).write(to: url(ofLayout: name), options: .atomic)
        reload()
    }

    /// Saves a space's arrangement as the variant for its display, with the layout's choices; the other variants of
    /// the layout stay
    func save(_ plan: LayoutPlan, as name: String, for display: DisplayFacts, in setup: [DisplayFacts],
              opensApps: Bool, floatsOthers: Bool, opensAtLaunch: Bool = false) throws {
        var layout = (layouts[name] ?? SavedLayout(variants: [])).saving(plan, for: display, in: setup)
        layout.opensApps = opensApps
        layout.floatsOthers = floatsOthers
        layout.opensAtLaunch = opensAtLaunch
        try save(layout, named: name)
    }

    func rename(_ name: String, to newName: String) throws {
        try FileManager.default.moveItem(at: url(ofLayout: name), to: url(ofLayout: newName))
        reload()
    }

    func remove(named name: String) throws {
        try FileManager.default.removeItem(at: url(ofLayout: name))
        reload()
    }
}
