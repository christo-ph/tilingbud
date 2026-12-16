// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveDesktops.swift
//  TilingBudTests
//
//  Desktops the opt-in live tests need. A Mac set up with TilingBud's workspaces has one desktop per display, so a test
//  that moves or focuses a window across desktops adds the second one itself.
//

import Foundation
@testable import TilingBud

enum LiveDesktops {

    /// Runs `body` with at least two desktops on the focused display: when it has one, a desktop is added through
    /// Mission Control before and removed afterwards, also when `body` throws
    static func withSecondDesktop<Result>(_ body: () async throws -> Result) async throws -> Result {
        let manager = NativeManager()
        let snapshot = try await manager.querySnapshot()
        guard let display = snapshot.spaces.first(where: \.hasFocus)?.display,
              snapshot.spaces.filter({ $0.display == display && $0.type != .fullscreen }).count < 2 else {
            return try await body()
        }
        let added = try await manager.createSpace(onDisplay: display)
        do {
            let result = try await body()
            try await manager.destroySpace(id: added)
            return result
        } catch {
            try? await manager.destroySpace(id: added)
            throw error
        }
    }
}
