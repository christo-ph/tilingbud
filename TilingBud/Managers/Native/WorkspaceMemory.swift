// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WorkspaceMemory.swift
//  TilingBud
//
//  The workspaces of `spaces = "virtual"` kept across restarts: their order, displays and windows, and where each
//  parked window was. Machine state, not a setting: kept in Application Support, not in the configuration file (names,
//  layouts and displays of workspaces are `[[space]]` entries there, by the workspace's `stableID`).
//
//  Window IDs live as long as their window, so after TilingBud alone restarted a window is found by its ID; after its
//  app or the Mac restarted, by its app and title, the nearest frame first when several windows share them.
//

import CoreGraphics
import Foundation
import os

/// A window as the workspaces remember it
nonisolated struct WorkspaceWindow: Codable, Equatable {
    let id: Int
    let app: String
    let title: String
    /// Where it is on screen, or for a parked window where it was before
    let frame: CGRect
}

/// What is written: the workspaces and the windows they had
nonisolated struct WorkspaceState: Codable, Equatable {
    var store = WorkspaceStore()
    var windows: [WorkspaceWindow] = []

    /// The store for the windows open now: each stored window that is found again keeps its workspace and kept frame
    /// under its new ID; windows not found join no workspace here (the shown one of their display takes them)
    func restored(for current: [WorkspaceWindow]) -> WorkspaceStore {
        var store = self.store
        store.renameWindows(Self.match(stored: windows, current: current))
        return store
    }

    /// Stored window ID → window ID now
    static func match(stored: [WorkspaceWindow], current: [WorkspaceWindow]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var taken: Set<Int> = []
        // The same window while its app kept running
        for old in stored {
            guard let now = current.first(where: { $0.id == old.id && $0.app == old.app && !taken.contains($0.id) }) else { continue }
            result[old.id] = now.id
            taken.insert(now.id)
        }
        // The same app and title, nearest frame first
        for old in stored where result[old.id] == nil {
            let candidates = current.filter { !taken.contains($0.id) && $0.app == old.app && $0.title == old.title }
            guard let now = candidates.min(by: { distance($0.frame, old.frame) < distance($1.frame, old.frame) }) else { continue }
            result[old.id] = now.id
            taken.insert(now.id)
        }
        return result
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

@MainActor
final class WorkspaceMemory {

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "workspaces")

    private(set) var state: WorkspaceState
    let file: URL?
    /// Time between a change and its write: memberships change in bursts (windows opening, a switch)
    var writeDelay: Duration = .seconds(1)
    private var pendingWrite: Task<Void, Never>?

    /// - Parameter file: The file the workspaces are kept in; nil keeps them for the session (tests)
    init(file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TilingBud", isDirectory: true).appendingPathComponent("workspaces.json")) {
        self.file = file
        state = WorkspaceState()
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            state = try JSONDecoder().decode(WorkspaceState.self, from: data)
        } catch {
            Self.logger.error("workspaces not read: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Keeps a new state and writes it after `writeDelay`
    func remember(_ state: WorkspaceState) {
        guard self.state != state else { return }
        self.state = state
        guard file != nil, pendingWrite == nil else { return }
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(for: self?.writeDelay ?? .seconds(1))
            self?.pendingWrite = nil
            self?.write()
        }
    }

    /// Keeps a new state and writes it now: before windows are parked, so a crash right after finds them again
    func rememberNow(_ state: WorkspaceState) {
        self.state = state
        pendingWrite?.cancel()
        pendingWrite = nil
        write()
    }

    private func write() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
        } catch {
            Self.logger.error("workspaces not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}
