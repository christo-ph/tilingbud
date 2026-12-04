// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ShortcutInterception.swift
//  TilingBud
//
//  Which programs can keep TilingBud's shortcuts from firing right now, and for a running skhd which of
//  its bindings take which shortcut. Settings reads it every few seconds while the Shortcuts page is
//  shown; ShortcutController logs it when it registers the shortcuts.
//

import Foundation

/// The programs intercepting key presses and, when skhd is one of them, its bindings.
nonisolated struct ShortcutInterception: Equatable {
    var interceptors: [KeyboardInterceptor] = []
    /// skhd's configuration file; nil when skhd is not intercepting or its file was not found
    var skhdFile: String?
    /// skhd's bindings; nil when skhd is not intercepting or its file could not be read
    var skhdBindings: [SkhdBinding]?

    static let none = ShortcutInterception()

    /// skhd intercepts key presses, but its bindings could not be read
    var skhdUnreadable: Bool { skhd != nil && skhdBindings == nil }

    /// The intercepting skhd, if any
    var skhd: KeyboardInterceptor? { interceptors.first(where: Self.isSkhd) }

    static func isSkhd(_ interceptor: KeyboardInterceptor) -> Bool {
        interceptor.name == "skhd" || interceptor.path.map { ($0 as NSString).lastPathComponent == "skhd" } == true
    }

    /// The skhd binding that drops presses of the combination
    func skhdBinding(taking combo: KeyCombo) -> SkhdBinding? {
        skhdBindings?.first { $0.takes(combo) }
    }

    /// How many of the shortcuts skhd takes; 0 while skhd is not intercepting or its file could not be read
    func skhdTakenCount(of shortcuts: [ShortcutBinding]) -> Int {
        shortcuts.filter { skhdBinding(taking: $0.combo) != nil }.count
    }

    /// The file name shown with a line ("skhdrc")
    var skhdFileName: String { skhdFile.map { ($0 as NSString).lastPathComponent } ?? "skhdrc" }
}

/// Reads the current interception; keeps skhd's bindings until the file's modification date changes.
nonisolated final class ShortcutInterceptionReader: @unchecked Sendable {

    static let shared = ShortcutInterceptionReader()

    private let lock = NSLock()
    private var cached: (path: String, modified: Date, bindings: [SkhdBinding])?

    func read() -> ShortcutInterception {
        let interceptors = KeyboardInterceptors.current()
        var result = ShortcutInterception(interceptors: interceptors)
        guard let skhd = interceptors.first(where: ShortcutInterception.isSkhd) else { return result }
        let arguments = KeyboardInterceptors.processArguments(of: skhd.pid)?.arguments ?? []
        guard let path = SkhdConfig.configPath(arguments: arguments, environment: ProcessInfo.processInfo.environment,
                                               home: FileManager.default.homeDirectoryForCurrentUser.path) else { return result }
        result.skhdFile = path
        result.skhdBindings = bindings(at: path)
        return result
    }

    private func bindings(at path: String) -> [SkhdBinding]? {
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.path == path, cached.modified == modified { return cached.bindings }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let bindings = SkhdConfig.parse(text)
        cached = (path, modified, bindings)
        return bindings
    }
}
