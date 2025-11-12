// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowMover.swift
//  TilingBud
//
//  Moves windows to another space. The window server has one operation for this that works
//  for a normal process: an Objective-C operation object ("bridged move") handed to an
//  internal C++ function that is not exported and is found through the symbol table. The
//  older move functions no longer work on current macOS versions.
//

import Foundation

/// Requests moves. A protocol so the native backend can be tested without moving real windows.
nonisolated protocol WindowMoving {
    /// Whether the system offers the move operation
    var isSupported: Bool { get }

    /// Asks the window server to move the windows to the space. The operation runs
    /// asynchronously, so success is verified by asking where the windows are afterwards.
    ///
    /// - Returns: False if the request could not even be issued
    func requestMove(windowIDs: [Int], toSpaceID spaceID: Int) -> Bool
}

nonisolated struct SystemWindowMover: WindowMoving {
    let api: SkyLightAPI

    var isSupported: Bool { api.supportsBridgedMove }

    func requestMove(windowIDs: [Int], toSpaceID spaceID: Int) -> Bool {
        api.performBridgedMove(windowIDs: windowIDs, toSpaceID: spaceID)
    }
}
