// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowServerProperties.swift
//  TilingBud
//
//  What the window server knows about a window beyond the public window list: its corner radius
//  and whether it is a document window. Read through the private window query (the same one
//  JankyBorders uses); no Accessibility and no screen capture needed.
//

import Foundation

nonisolated struct WindowServerProperties: Equatable {

    /// Corner radius in points, nil if the window server reports none
    let cornerRadius: Double?

    /// A top-level document window or modal dialog, not a popover, sheet, menu or other helper window
    let isDocumentWindow: Bool

    // Tag bits of the window server (as used by JankyBorders)
    // macos-behavior: window-server-tag-bits
    static let documentTag: UInt64 = 1 << 0
    static let floatingTag: UInt64 = 1 << 1
    static let attachedTag: UInt64 = 1 << 7
    static let ignoresCycleTag: UInt64 = 1 << 18
    static let modalTag: UInt64 = 1 << 31
    static let visibleTag: UInt64 = 1 << 58
    /// Set while the window is minimized into the Dock; an app's window ordered out for later has it not
    static let minimizedTag: UInt64 = 1 << 60
    /// Attribute bit set for windows that are ordered in
    static let orderedInAttribute: UInt64 = 1 << 1

    /// A window of its own, shown or not: without a parent, not attached (sheet), not left out of window cycling
    /// (panels, popovers, the hidden helper windows apps keep for later such as Safari's and Chrome's address bar
    /// suggestions), and a document window or a floating modal dialog. `ignoringCycle` lets a window left out of
    /// cycling count: an app that puts its window below the normal ones leaves it out of cycling too (Claude).
    static func isTopLevel(tags: UInt64, parentID: UInt32, ignoringCycle: Bool = false) -> Bool {
        guard parentID == 0, tags & attachedTag == 0, ignoringCycle || tags & ignoresCycleTag == 0 else { return false }
        return tags & documentTag != 0 || (tags & floatingTag != 0 && tags & modalTag != 0)
    }

    /// A sheet or another window that belongs to a window of its app: it has a parent or the attached tag. Neither
    /// "Arrange" nor a rule with `list = true` takes it in
    static func isAttached(tags: UInt64, parentID: UInt32) -> Bool {
        parentID != 0 || tags & attachedTag != 0
    }

    /// Whether the window is a sheet or belongs to another window (`isAttached`); nil when it cannot be read
    // macos-behavior: window-server-tag-bits
    static func isAttached(windowID: Int, api: SkyLightAPI) -> Bool? {
        guard let connection = api.mainConnectionID?(),
              let query = api.windowQueryWindows, let copyWindows = api.windowQueryResultCopyWindows,
              let advance = api.windowIteratorAdvance, let getTags = api.windowIteratorGetTags,
              let getParent = api.windowIteratorGetParentID,
              let result = query(connection, [windowID] as CFArray, 0)?.takeRetainedValue(),
              let iterator = copyWindows(result)?.takeRetainedValue(),
              advance(iterator) else {
            return nil
        }
        return isAttached(tags: getTags(iterator), parentID: getParent(iterator))
    }

    /// A window of its own (`isTopLevel`) that is visible
    static func isDocumentWindow(tags: UInt64, attributes: UInt64, parentID: UInt32) -> Bool {
        isTopLevel(tags: tags, parentID: parentID) && (attributes & orderedInAttribute != 0 || tags & visibleTag != 0)
    }

    /// Whether the window is a window of its own (`isTopLevel`), whichever space it is on and also while minimized or
    /// hidden; nil when it cannot be read
    // macos-behavior: window-server-tag-bits
    static func isTopLevel(windowID: Int, ignoringCycle: Bool = false, api: SkyLightAPI) -> Bool? {
        guard let connection = api.mainConnectionID?(),
              let query = api.windowQueryWindows, let copyWindows = api.windowQueryResultCopyWindows,
              let advance = api.windowIteratorAdvance, let getTags = api.windowIteratorGetTags,
              let getParent = api.windowIteratorGetParentID,
              let result = query(connection, [windowID] as CFArray, 0)?.takeRetainedValue(),
              let iterator = copyWindows(result)?.takeRetainedValue(),
              advance(iterator) else {
            return nil
        }
        return isTopLevel(tags: getTags(iterator), parentID: getParent(iterator), ignoringCycle: ignoringCycle)
    }

    /// Whether the app keeps the window ordered out for later: neither ordered in (as a window on another space is)
    /// nor minimized into the Dock (Keychain Access keeps one of 260 × 346 pt); nil when it cannot be read
    // macos-behavior: ordered-out-for-later
    static func isKeptOrderedOut(windowID: Int, api: SkyLightAPI) -> Bool? {
        guard let connection = api.mainConnectionID?(),
              let query = api.windowQueryWindows, let copyWindows = api.windowQueryResultCopyWindows,
              let advance = api.windowIteratorAdvance, let getTags = api.windowIteratorGetTags,
              let getAttributes = api.windowIteratorGetAttributes,
              let result = query(connection, [windowID] as CFArray, 0)?.takeRetainedValue(),
              let iterator = copyWindows(result)?.takeRetainedValue(),
              advance(iterator) else {
            return nil
        }
        return getAttributes(iterator) & orderedInAttribute == 0 && getTags(iterator) & minimizedTag == 0
    }

    /// Whether the window is ordered in, whichever space it is on; nil when it cannot be read. A window that hides while
    /// its app is not active (`hidesOnDeactivate`) is ordered out then, the app's other windows stay ordered in.
    // macos-behavior: ordered-out-while-app-inactive
    static func isOrderedIn(windowID: Int, api: SkyLightAPI) -> Bool? {
        guard let connection = api.mainConnectionID?(),
              let query = api.windowQueryWindows, let copyWindows = api.windowQueryResultCopyWindows,
              let advance = api.windowIteratorAdvance, let getAttributes = api.windowIteratorGetAttributes,
              let result = query(connection, [windowID] as CFArray, 0)?.takeRetainedValue(),
              let iterator = copyWindows(result)?.takeRetainedValue(),
              advance(iterator) else {
            return nil
        }
        return getAttributes(iterator) & orderedInAttribute != 0
    }

    /// Reads the properties of one window; nil if the query functions are missing or the window is unknown.
    static func read(windowID: Int, api: SkyLightAPI) -> WindowServerProperties? {
        guard let connection = api.mainConnectionID?(),
              let query = api.windowQueryWindows, let copyWindows = api.windowQueryResultCopyWindows,
              let advance = api.windowIteratorAdvance, let getTags = api.windowIteratorGetTags,
              let getAttributes = api.windowIteratorGetAttributes, let getParent = api.windowIteratorGetParentID,
              let result = query(connection, [windowID] as CFArray, 0)?.takeRetainedValue(),
              let iterator = copyWindows(result)?.takeRetainedValue(),
              advance(iterator) else {
            return nil
        }
        let radii = api.windowIteratorGetCornerRadii?(iterator)?.takeRetainedValue() as? [NSNumber]
        return WindowServerProperties(
            cornerRadius: radii?.first.map(\.doubleValue),
            isDocumentWindow: isDocumentWindow(tags: getTags(iterator), attributes: getAttributes(iterator),
                                               parentID: getParent(iterator)))
    }
}
