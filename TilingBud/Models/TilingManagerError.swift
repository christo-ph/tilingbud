// SPDX-License-Identifier: GPL-3.0-or-later
//
//  TilingManagerError.swift
//  TilingBud
//
//  Errors of the operations on windows and spaces.
//

import Foundation

/// An error whose text is localizable: `errorDescription` is in the app's language (menu, Settings, alerts), and
/// `englishDescription` in English for the command line tool and the log.
protocol LocalizedTextError: LocalizedError {
    var text: LocalizedStringResource { get }
}

extension LocalizedTextError {
    var errorDescription: String? { String(localized: text) }
}

extension Error {
    /// The error's text as a resource, so it can be part of another localized text
    var text: LocalizedStringResource { (self as? LocalizedTextError)?.text ?? .verbatim(localizedDescription) }

    /// The error's text in English, whatever language the app runs in
    var englishDescription: String { text.english }
}

/// Errors that can occur during tiling manager operations
internal enum TilingManagerError: LocalizedTextError {
    /// The operation is not available on this Mac
    case unsupported

    /// A required system permission has not been granted
    case permissionDenied(Permission)

    /// No window with the requested identifier exists (anymore)
    case windowNotFound

    /// The operation did not finish in time
    case timedOut

    /// The target of the operation (space, display) does not exist or cannot be used
    case invalidTarget(LocalizedStringResource)

    /// The system accepted the request but the effect did not happen
    case operationFailed(LocalizedStringResource)

    var text: LocalizedStringResource {
        switch self {
        case .unsupported:
            return "Not supported on this Mac"
        case .permissionDenied(let permission):
            return "\(permission.displayNameText) permission is required"
        case .windowNotFound:
            return "Window not found"
        case .timedOut:
            return "The operation timed out"
        case .invalidTarget(let reason), .operationFailed(let reason):
            return reason
        }
    }
}
