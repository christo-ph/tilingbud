// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ArrangementMemory.swift
//  TilingBud
//
//  The last arrangement of every managed space, kept across restarts: a plan per space
//  and display, so a space gets its arrangement for the display it is on back at launch and after a display change.
//  Machine state, not a setting: kept in Application Support, not in the configuration file.
//

import Foundation
import os

@MainActor
final class ArrangementMemory {

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")

    /// Plans by `key(space:display:)`
    private(set) var plans: [String: LayoutPlan] = [:]
    let file: URL?
    /// Time between a change and its write: arrangements change in bursts (a drag, windows opening)
    var writeDelay: Duration = .seconds(1)
    private var pendingWrite: Task<Void, Never>?

    /// - Parameter file: The file the plans are kept in; nil keeps them for the session (tests)
    init(file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TilingBud", isDirectory: true).appendingPathComponent("arrangements.json")) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            plans = try JSONDecoder().decode([String: SavedLayout].self, from: data).compactMapValues { layout in
                layout.variants.first.map { variant in
                    var plan = variant.plan
                    plan.floatsOthers = layout.floatsOthers
                    return plan
                }
            }
        } catch {
            Self.logger.error("arrangements not read: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The key of a space on a display: its stable identifier, the display's name and shape
    static func key(space stableID: String, display: DisplayFacts) -> String {
        "\(stableID)|\(display.name)|\(display.shape.rawValue)"
    }

    func plan(for key: String) -> LayoutPlan? { plans[key] }

    func remember(_ plan: LayoutPlan, for key: String) {
        guard plans[key] != plan else { return }
        plans[key] = plan
        scheduleWrite()
    }

    private func scheduleWrite() {
        guard file != nil, pendingWrite == nil else { return }
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(for: self?.writeDelay ?? .seconds(1))
            self?.pendingWrite = nil
            self?.write()
        }
    }

    func write() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stored = plans.mapValues { SavedLayout(variants: [SavedLayout.Variant(plan: $0)], floatsOthers: $0.floatsOthers) }
            try JSONEncoder().encode(stored).write(to: file, options: .atomic)
            Self.logger.info("arrangements written: \(stored.count, privacy: .public) spaces and displays")
        } catch {
            Self.logger.error("arrangements not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}
