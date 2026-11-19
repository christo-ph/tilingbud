// SPDX-License-Identifier: GPL-3.0-or-later
//
//  UnlistedWindows.swift
//  TilingBud
//
//  Why a window the window server knows is not one of TilingBud's windows, from the checks of
//  `WindowMapping.buildWindows` in their order, for `query --window` and the Apps page's "Windows left out".
//

import Foundation
import CoreGraphics

/// The one check that leaves a window out
nonisolated enum UnlistedReason: Equatable {
    /// Not on a listed level (`WindowMapping.listedLevels`)
    case level(Int)
    case transparent
    case small
    case notRegularApp
    /// A sheet, or a window that belongs to another window of its app (it has a parent)
    case attached
    /// Not a window of its own by its window server tags: a panel, popover or hidden helper window
    case helperTags
    case noSpace

    /// Whether "Arrange" in Settings, or a rule with `list = true`, lists such a window anyway
    var canBeArranged: Bool {
        switch self {
        case .level, .helperTags: return true
        case .attached, .transparent, .small, .notRegularApp, .noSpace: return false
        }
    }

    var text: LocalizedStringResource {
        switch self {
        case .level(let level) where level < 0:
            return "It lies on window level \(level), below the normal windows; its app put it there."
        case .level(let level):
            return "It lies on window level \(level), above the normal windows, as panels, menus and notices do; its app put it there."
        case .transparent: return "It is fully transparent."
        case .small: return "It is smaller than \(Int(WindowMapping.minimumSide)) points, as helper windows are."
        case .notRegularApp: return "Its app is no regular application (a background service or agent)."
        case .attached: return "It is a sheet, or it belongs to another window of its app."
        case .helperTags: return "macOS marks it as no window of its own: a panel, popover or helper window."
        case .noSpace: return "It is on no space TilingBud knows."
        }
    }

    /// The reasons that `WindowMapping` can tell from a window's entry alone: its level, transparency and size
    static func fromEntry(_ info: [String: Any]) -> UnlistedReason? {
        if let level = info[kCGWindowLayer as String] as? Int, !WindowMapping.listedLevels.contains(level) { return .level(level) }
        if ((info[kCGWindowAlpha as String] as? Double) ?? 1) <= 0.01 { return .transparent }
        if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: boundsDict),
           bounds.width < WindowMapping.minimumSide || bounds.height < WindowMapping.minimumSide {
            return .small
        }
        return nil
    }
}

/// A window of a regular app that TilingBud does not list, as the Apps page shows it
nonisolated struct UnlistedWindow: Equatable, Identifiable {
    let id: Int
    let pid: Int
    let app: String
    let title: String
    /// Managed space ID
    let space: Int
    let reason: UnlistedReason
}
