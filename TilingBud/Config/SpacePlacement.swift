// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpacePlacement.swift
//  TilingBud
//
//  Where spaces with a preferred display belong (`[[space]] display`): on the first of their displays that is
//  connected, else on the main display. macOS gathers every space on the remaining display when one is unplugged and
//  gives a newly connected display an empty space of its own; this works out which spaces TilingBud moves back to
//  their display and which of those empty spaces it removes afterwards. When a display goes away macOS drops its
//  first space and puts that space's windows on the main display's first space; this also works out which of those
//  get a stand-in space on the main display until their display returns. It only plans; `SpacePlacer` carries it out.
//

import Foundation

nonisolated enum SpacePlacement {

    struct Move: Equatable {
        let spaceID: Int
        /// UUID of the display the space goes to
        let display: String
    }

    struct Plan: Equatable {
        var moves: [Move] = []
        /// The space macOS created on a newly connected display, once a preferred space arrived there: the display's
        /// only space before, without windows and without an entry
        var removals: [Int] = []

        var isEmpty: Bool { moves.isEmpty && removals.isEmpty }
    }

    /// The display a list of preferred displays names: the first connected match ("main" or a display's name, case
    /// ignored), else the main display. `displays` is main first.
    static func display(for preferred: [String], in displays: [DisplayFacts]) -> DisplayFacts? {
        for name in preferred {
            if name.caseInsensitiveCompare("main") == .orderedSame, let main = displays.first { return main }
            if let match = displays.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return match }
        }
        return displays.first
    }

    /// The windows on a space, without windows on all spaces (they stay where they are)
    static func windows(on space: Space, in windows: [Window]) -> [Int] {
        windows.filter { $0.space == space.id && !$0.isSticky }.map(\.id)
    }

    /// - Parameters:
    ///   - windows: The snapshot's windows
    ///   - displays: The connected displays, main display first
    static func plan(entries: [SpaceEntry], spaces: [Space], windows: [Window], displays: [DisplayFacts]) -> Plan {
        let regular = spaces.filter { $0.type != .fullscreen && $0.displayIdentifier != nil }
        var countOnDisplay = Dictionary(grouping: regular, by: { $0.displayIdentifier!.uppercased() }).mapValues(\.count)
        var plan = Plan()
        var receiving: Set<String> = []

        for entry in entries where !entry.displays.isEmpty {
            guard let space = regular.first(where: { $0.stableID == entry.id }), let current = space.displayIdentifier,
                  let target = display(for: entry.displays, in: displays) else { continue }
            let from = current.uppercased(), to = target.uuid.uppercased()
            // A display keeps at least one space: macOS refuses to take its last one
            guard from != to, countOnDisplay[from, default: 0] > 1 else { continue }
            plan.moves.append(Move(spaceID: space.id, display: target.uuid))
            countOnDisplay[from, default: 0] -= 1
            countOnDisplay[to, default: 0] += 1
            receiving.insert(to)
        }

        let named = Set(entries.map(\.id))
        let mainDisplay = displays.first?.uuid.uppercased()
        for display in receiving where display != mainDisplay {
            let before = regular.filter { $0.displayIdentifier!.uppercased() == display }
            guard before.count == 1, let fresh = before.first, Self.windows(on: fresh, in: windows).isEmpty,
                  !(fresh.stableID.map(named.contains) ?? false) else { continue }
            plan.removals.append(fresh.id)
        }
        return plan
    }

    // MARK: - Stand-ins for a dropped first space

    /// The first desktop of a display other than the main one, as last seen while that display was connected
    struct FirstSpace: Equatable, Codable {
        let stableID: String?
        let windows: [Int]
        /// The identifiers of the display's other desktops, which macOS appends to the main display's
        var followers: [String] = []
    }

    /// The first desktop of every display but the main one, by display UUID (upper case), without windows on all
    /// spaces (they stay where they are)
    static func firstSpaces(of spaces: [Space], windows: [Window], mainDisplay: String?) -> [String: FirstSpace] {
        var result: [String: FirstSpace] = [:]
        for space in spaces where space.type != .fullscreen {
            guard let display = space.displayIdentifier?.uppercased(), display != mainDisplay?.uppercased() else { continue }
            guard let first = result[display] else {
                result[display] = FirstSpace(stableID: space.stableID, windows: Self.windows(on: space, in: windows))
                continue
            }
            if let follower = space.stableID {
                result[display] = FirstSpace(stableID: first.stableID, windows: first.windows, followers: first.followers + [follower])
            }
        }
        return result
    }

    /// The displays that went away whose first desktop needs a stand-in, with the windows it had that are still
    /// there: macOS dropped the space (its identifier is listed nowhere) and the windows went to the main display
    // macos-behavior: collapsed-first-space
    static func standInsNeeded(firstSpaces: [String: FirstSpace], standIns: Set<String>, spaces: [Space],
                               windows: [Window]) -> [String: FirstSpace] {
        let present = Set(spaces.compactMap { $0.displayIdentifier?.uppercased() })
        let identifiers = Set(spaces.compactMap(\.stableID))
        let open = Set(windows.map(\.id))
        var result: [String: FirstSpace] = [:]
        for (display, first) in firstSpaces where !present.contains(display) && !standIns.contains(display) {
            guard !(first.stableID.map(identifiers.contains) ?? false) else { continue }
            let remaining = first.windows.filter(open.contains)
            if !remaining.isEmpty { result[display] = FirstSpace(stableID: first.stableID, windows: remaining, followers: first.followers) }
        }
        return result
    }

    /// Where a stand-in goes among the main display's desktops: before the first of its display's other desktops, as
    /// the dropped space stood before them; nil leaves it where macOS added it (at the end, or already before them)
    static func standInPosition(for dropped: FirstSpace, standIn: Int, spaces: [Space]) -> Int? {
        guard let follower = spaces.first(where: { $0.display == 1 && $0.stableID.map(dropped.followers.contains) == true })?.displayPosition,
              let current = spaces.first(where: { $0.id == standIn })?.displayPosition, current > follower else { return nil }
        return follower
    }

    /// What happens to a stand-in once its display is back
    struct Release: Equatable {
        /// Windows of the dropped space still on the stand-in, sent to the space macOS re-created
        var sendBack: [Int] = []
        /// The re-created space; nil when macOS has not brought it back
        var target: Int?
        /// Whether the stand-in holds nothing else and is removed
        var removesStandIn = false
    }

    /// macOS re-creates the dropped space with its identifier and takes its windows back (measured, also
    /// from another space); windows it left on the stand-in go back by TilingBud, and a window the user put there
    /// meanwhile keeps the stand-in; windows on all spaces do not count
    static func release(standIn: Space?, dropped: FirstSpace, spaces: [Space], windows: [Window]) -> Release {
        guard let standIn else { return Release() }
        let target = dropped.stableID.flatMap { id in spaces.first { $0.stableID == id && $0.id != standIn.id } }?.id
        let onStandIn = Self.windows(on: standIn, in: windows)
        let ours = onStandIn.filter(dropped.windows.contains)
        let others = onStandIn.filter { !dropped.windows.contains($0) }
        return Release(sendBack: target == nil ? [] : ours, target: target,
                       removesStandIn: others.isEmpty && (target != nil || ours.isEmpty))
    }
}
