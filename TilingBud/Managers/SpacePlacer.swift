// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpacePlacer.swift
//  TilingBud
//
//  Carries out `SpacePlacement`: moves spaces with a preferred display (`[[space]] display`) there and removes the
//  empty space macOS gave a newly connected display once a preferred space arrived; gives the first space of a display
//  that went away a stand-in on the main display until the display returns. Runs at launch, after displays change and
//  after the preferred displays in the configuration change. Adding and removing spaces goes through Mission Control,
//  which shows while it works.
//

import Combine
import Foundation
import os

@MainActor
final class SpacePlacer {

    private let manager: TilingManagerProtocol
    private let store: SpaceStore
    private let entries: () -> [SpaceEntry]
    /// Whether the first space of a display that goes away gets a stand-in (`stand_in_first_spaces`)
    private let standsIn: () -> Bool
    private let readDisplays: () -> [DisplayFacts]
    private var isPlacing = false
    /// The first space of each display but the main one, as last seen while the display was connected, by display UUID
    private var firstSpaces: [String: SpacePlacement.FirstSpace] = [:] { didSet { if firstSpaces != oldValue { save() } } }
    /// The stand-ins on the main display for the first space of a display that went away, by display UUID
    private var standIns: [String: StandIn] = [:] { didSet { if standIns != oldValue { save() } } }
    struct StandIn: Equatable, Codable {
        /// The stand-in's own identifier, which stays with it across a restart of the Mac (space IDs start again)
        let space: String
        let dropped: SpacePlacement.FirstSpace
    }
    /// Keeps the first spaces and stand-ins across launches: a display can go away before TilingBud starts, and a
    /// stand-in made before a restart still has to be named and removed
    private let memory: UserDefaults
    private static let memoryKey = "spacePlacement"
    private struct Memory: Codable {
        var firstSpaces: [String: SpacePlacement.FirstSpace]
        var standIns: [String: StandIn]
    }
    /// Displays away whose stand-in was tried, so a refused one is not asked again on every change before they return
    private var triedDisplays: Set<String> = []
    private var snapshotSubscription: AnyCancellable?
    /// The preferred displays of the `[[space]]` entries at the last placement, by space identifier
    private var placedDisplays: [String: [String]]?
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "placement")

    /// The configuration changed: the spaces are placed again when a preferred display changed
    func configurationChanged() {
        let preferred = Dictionary(entries().map { ($0.id, $0.displays) }, uniquingKeysWith: { first, _ in first })
        guard preferred != placedDisplays else { return }
        placedDisplays = preferred
        Task { await placeSpaces() }
    }

    /// - Parameters:
    ///   - entries: The `[[space]]` entries of the configuration
    ///   - standsIn: Whether the first space of a display that goes away gets a stand-in
    ///   - readDisplays: The connected displays, main display first; nil reads them from the screens
    ///   - memory: Where the first spaces and stand-ins are kept across launches
    init(manager: TilingManagerProtocol, store: SpaceStore, entries: @escaping () -> [SpaceEntry],
         standsIn: @escaping () -> Bool = { true }, readDisplays: (() -> [DisplayFacts])? = nil, memory: UserDefaults = .standard) {
        self.manager = manager
        self.store = store
        self.entries = entries
        self.standsIn = standsIn
        self.readDisplays = readDisplays ?? { DisplayFacts.connected() }
        self.memory = memory
        if let data = memory.data(forKey: Self.memoryKey), let kept = try? JSONDecoder().decode(Memory.self, from: data) {
            firstSpaces = kept.firstSpaces
            standIns = kept.standIns
            triedDisplays = Set(kept.standIns.keys)
            for (_, standIn) in kept.standIns { manager.lendIdentity(standIn.dropped.stableID, toSpace: standIn.space) }
        }
        snapshotSubscription = store.$snapshot.filter { !$0.isPrediction }.sink { [weak self] snapshot in
            self?.remember(snapshot)
        }
    }

    /// Windows of a display's first space that macOS put on the main display while their stand-in does not exist yet:
    /// the layout leaves them where they are instead of arranging them among the main display's windows
    var heldWindows: Set<Int> {
        let present = Set(store.snapshot.spaces.compactMap { $0.displayIdentifier?.uppercased() })
        guard standsIn() else { return [] }
        return Set(firstSpaces.filter { !present.contains($0.key) && standIns[$0.key] == nil }.values.flatMap(\.windows))
    }

    /// Keeps the first spaces up to date and adds a missing stand-in at once, also when the display change itself went
    /// unnoticed (a display gone over night)
    private func remember(_ snapshot: SpaceSnapshot) {
        // A stand-in the user removed is gone
        if !snapshot.spaces.isEmpty { standIns = standIns.filter { Self.space(of: $0.value, in: snapshot.spaces) != nil } }
        let mainDisplay = snapshot.spaces.first { $0.display == 1 }?.displayIdentifier
        firstSpaces.merge(SpacePlacement.firstSpaces(of: snapshot.spaces, windows: snapshot.windows, mainDisplay: mainDisplay)) { _, seen in seen }
        if standsIn(), !SpacePlacement.standInsNeeded(firstSpaces: firstSpaces, standIns: triedDisplays, spaces: snapshot.spaces,
                                                       windows: snapshot.windows).isEmpty {
            Task {
                try? await Task.sleep(for: Self.displayChangeSettling)
                await placeSpaces()
            }
        }
    }

    /// The stand-in among the spaces: listed with the identifier it stands in for, or with its own when it lends none
    private static func space(of standIn: StandIn, in spaces: [Space]) -> Space? {
        spaces.first { $0.isStandIn && $0.stableID == standIn.dropped.stableID } ?? spaces.first { $0.stableID == standIn.space }
    }

    /// Right after a display went away Mission Control shows no spaces bar (refused twice within 1.6 s of the removal),
    /// and macOS takes seconds to gather the spaces
    // macos-behavior: collapsed-first-space
    private static let displayChangeSettling: Duration = .seconds(5)

    /// Moves every space with a preferred display where it belongs. A second call while one runs is dropped: the
    /// running one reads the spaces afresh.
    func placeSpaces() async {
        guard !isPlacing else { return }
        isPlacing = true
        defer { isPlacing = false }

        await store.refresh(force: true)
        await releaseStandIns()
        await addStandIns()
        let plan = SpacePlacement.plan(entries: entries(), spaces: store.snapshot.spaces, windows: store.snapshot.windows,
                                       displays: readDisplays())
        guard !plan.isEmpty else { return }
        for move in plan.moves {
            do {
                try await manager.moveSpace(id: move.spaceID, toDisplay: move.display)
                Self.logger.info("space \(move.spaceID, privacy: .public) moved to its display \(move.display, privacy: .public)")
            } catch {
                Self.logger.error("space \(move.spaceID, privacy: .public) not moved to \(move.display, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        for spaceID in plan.removals {
            do {
                try await manager.destroySpace(id: spaceID)
                Self.logger.info("empty space \(spaceID, privacy: .public) of a newly connected display removed")
            } catch {
                Self.logger.error("empty space \(spaceID, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
            }
        }
        await store.refresh(force: true)
    }

    // MARK: - Stand-ins

    /// A stand-in for every first space macOS dropped with its display: a new space on the main display that carries
    /// the dropped space's identifier (name, layout, rules by name) and its windows
    private func addStandIns() async {
        guard standsIn() else { return }
        let needed = SpacePlacement.standInsNeeded(firstSpaces: firstSpaces, standIns: triedDisplays, spaces: store.snapshot.spaces,
                                                   windows: store.snapshot.windows)
        for (display, dropped) in needed {
            triedDisplays.insert(display)
            do {
                let standIn = try await manager.createSpace(onDisplay: 1)
                await store.refresh(force: true)
                guard let own = store.snapshot.spaces.first(where: { $0.id == standIn })?.stableID else {
                    Self.logger.error("stand-in \(standIn, privacy: .public) for display \(display, privacy: .public) has no identifier of its own")
                    continue
                }
                standIns[display] = StandIn(space: own, dropped: dropped)
                manager.lendIdentity(dropped.stableID, toSpace: own)
                await store.refresh(force: true)
                if let position = SpacePlacement.standInPosition(for: dropped, standIn: standIn, spaces: store.snapshot.spaces) {
                    do {
                        try await manager.moveSpace(id: standIn, toPosition: position)
                    } catch {
                        Self.logger.error("stand-in \(standIn, privacy: .public) stays last: \(error.localizedDescription, privacy: .public)")
                    }
                }
                for window in dropped.windows {
                    try? await manager.moveWindow(id: window, toSpace: standIn, follow: false)
                }
                Self.logger.info("space \(standIn, privacy: .public) stands in for the first space of display \(display, privacy: .public) with \(dropped.windows.count, privacy: .public) windows")
            } catch {
                // The windows stay on the main display's first space, left alone by the layout; the next snapshot
                // tries again (Mission Control refuses while the screen is locked)
                triedDisplays.remove(display)
                Self.logger.error("no stand-in for the first space of display \(display, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        if !needed.isEmpty { await store.refresh(force: true) }
    }

    /// Stand-ins whose display is back give the identifier back, send windows macOS left on them to the re-created
    /// space and are removed when nothing else is on them
    private func releaseStandIns() async {
        let present = Set(store.snapshot.spaces.compactMap { $0.displayIdentifier?.uppercased() })
        triedDisplays.subtract(present)
        let returned = standIns.filter { present.contains($0.key) }
        guard !returned.isEmpty else { return }
        for (display, standIn) in returned {
            standIns[display] = nil
            manager.lendIdentity(nil, toSpace: standIn.space)
        }
        await store.refresh(force: true)
        for (display, standIn) in returned {
            let spaces = store.snapshot.spaces
            let released = spaces.first { $0.stableID == standIn.space }
            let release = SpacePlacement.release(standIn: released, dropped: standIn.dropped, spaces: spaces,
                                                 windows: store.snapshot.windows)
            if let target = release.target {
                for window in release.sendBack { try? await manager.moveWindow(id: window, toSpace: target, follow: false) }
            }
            guard release.removesStandIn, let released else {
                Self.logger.info("stand-in for display \(display, privacy: .public) kept: it holds other windows")
                continue
            }
            do {
                try await manager.destroySpace(id: released.id)
                Self.logger.info("stand-in \(released.id, privacy: .public) removed: display \(display, privacy: .public) is back")
            } catch {
                Self.logger.error("stand-in \(released.id, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
            }
        }
        await store.refresh(force: true)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Memory(firstSpaces: firstSpaces, standIns: standIns)) else { return }
        memory.set(data, forKey: Self.memoryKey)
    }
}
