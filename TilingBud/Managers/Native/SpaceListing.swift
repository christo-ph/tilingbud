// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceListing.swift
//  TilingBud
//
//  Turns the raw managed-display-spaces data of the window server into Space
//  models. Pure logic on plain dictionaries so it can be tested with fixtures,
//  including malformed ones: the data comes from an undocumented interface.
//

import Foundation

/// A space as delivered by the window server.
nonisolated struct RawSpace: Equatable {
    /// Managed space ID (`ManagedSpaceID`, same as `id64` in observed data)
    let id: Int

    /// Window server space type: 0 = regular desktop, 4 = native full-screen space
    let type: Int

    /// Mission Control's `uuid`, stable across restarts; empty for the first desktop of a display on 26.6.2, only for
    /// the main display's first desktop on 27.0.1
    // macos-behavior: first-space-empty-uuid
    var uuid = ""
}

/// A display with its spaces as delivered by the window server.
nonisolated struct RawDisplay: Equatable {
    /// Display UUID string (`Display Identifier`)
    let identifier: String

    /// Managed space ID from the display's `Current Space` entry, if present
    let currentSpaceID: Int?

    /// Spaces in Mission Control order
    let spaces: [RawSpace]
}

/// A space together with what is needed to address it on its display.
nonisolated struct ListedSpace {
    var space: Space

    /// UUID of the display the space belongs to
    let displayIdentifier: String

    /// 1-based position among the regular desktops of its display; nil for full-screen spaces
    let displayLocalIndex: Int?
}

nonisolated enum SpaceListingError: Error, Equatable, LocalizedError {
    case unexpectedStructure(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedStructure(let detail):
            return "Unexpected space data from the window server: \(detail)"
        }
    }
}

nonisolated enum SpaceListing {

    static let regularType = 0
    static let fullscreenType = 4

    /// Parses the raw display array. Throws when the shape is not what is expected so
    /// the caller can disable the capability instead of working with garbage.
    ///
    /// Spaces of unknown types (e.g. system spaces) are left out.
    // macos-behavior: managed-display-spaces-payload
    static func parse(_ raw: [[String: Any]]) throws -> [RawDisplay] {
        guard !raw.isEmpty else {
            throw SpaceListingError.unexpectedStructure("no displays")
        }

        return try raw.map { display in
            guard let identifier = display["Display Identifier"] as? String, !identifier.isEmpty else {
                throw SpaceListingError.unexpectedStructure("display without identifier")
            }
            guard let rawSpaces = display["Spaces"] as? [[String: Any]] else {
                throw SpaceListingError.unexpectedStructure("display \(identifier) without spaces")
            }

            var spaces: [RawSpace] = []
            for entry in rawSpaces {
                guard let id = integer(entry["ManagedSpaceID"]) ?? integer(entry["id64"]) else {
                    throw SpaceListingError.unexpectedStructure("space without ID on display \(identifier)")
                }
                let type = integer(entry["type"]) ?? regularType
                if type == regularType || type == fullscreenType {
                    spaces.append(RawSpace(id: id, type: type, uuid: entry["uuid"] as? String ?? ""))
                }
            }

            let current = (display["Current Space"] as? [String: Any]).flatMap {
                integer($0["ManagedSpaceID"]) ?? integer($0["id64"])
            }
            return RawDisplay(identifier: identifier, currentSpaceID: current, spaces: spaces)
        }
    }

    /// Builds Space models.
    ///
    /// Indices: regular desktops are numbered 1... across displays in display order;
    /// full-screen spaces are numbered after all regular desktops so they never shift them.
    ///
    /// - Parameters:
    ///   - displays: Parsed displays
    ///   - activeSpaceIDs: Current space per display UUID from the dedicated window server
    ///     call; used when it matches a listed space, else the display's `Current Space` entry
    ///   - focusedDisplayIdentifier: Display with the menu bar focus; defaults to the first display
    static func build(
        displays: [RawDisplay],
        activeSpaceIDs: [String: Int],
        focusedDisplayIdentifier: String?
    ) -> [ListedSpace] {
        let focusedDisplay = focusedDisplayIdentifier ?? displays.first?.identifier
        let regularCount = displays.reduce(0) { $0 + $1.spaces.filter { $0.type == regularType }.count }

        var nextRegularIndex = 1
        var nextFullscreenIndex = regularCount + 1
        var result: [ListedSpace] = []

        for (displayOffset, display) in displays.enumerated() {
            let listedIDs = Set(display.spaces.map(\.id))
            let activeID: Int? = {
                if let id = activeSpaceIDs[display.identifier], listedIDs.contains(id) { return id }
                if let id = display.currentSpaceID, listedIDs.contains(id) { return id }
                return nil
            }()

            var localIndex = 1
            for raw in display.spaces {
                let isRegular = raw.type == regularType
                let index: Int
                if isRegular {
                    index = nextRegularIndex
                    nextRegularIndex += 1
                } else {
                    index = nextFullscreenIndex
                    nextFullscreenIndex += 1
                }
                let visible = raw.id == activeID
                result.append(ListedSpace(
                    space: Space(
                        id: raw.id,
                        index: index,
                        label: "",
                        type: isRegular ? .float : .fullscreen,
                        display: displayOffset + 1,
                        hasFocus: visible && display.identifier == focusedDisplay,
                        isVisible: visible,
                        stableID: stableID(of: raw, onDisplay: display)
                    ),
                    displayIdentifier: display.identifier,
                    displayLocalIndex: isRegular ? localIndex : nil
                ))
                if isRegular { localIndex += 1 }
            }
        }
        return result
    }

    /// The space's `uuid`, or `display:<display UUID>` for the desktop without one (the first desktop of a display);
    /// nil when a second space of the display has no `uuid` either, so no two spaces share an identifier
    static func stableID(of space: RawSpace, onDisplay display: RawDisplay) -> String? {
        if !space.uuid.isEmpty { return space.uuid }
        let withoutUUID = display.spaces.filter { $0.uuid.isEmpty }
        return withoutUUID.count == 1 ? "display:\(display.identifier)" : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return value as? Int
    }
}
