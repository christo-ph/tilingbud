// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import AppKit
@testable import TilingBud

/// One real desktop on the Mac's main display, with windows whose frames the fake frame control changes
private final class Desk: WindowServerSource, @unchecked Sendable {
    let display: String
    private let lock = NSLock()
    private var frames: [Int: CGRect]
    let pids: [Int: Int]

    init(display: String, frames: [Int: CGRect]) {
        self.display = display
        self.frames = frames
        pids = Dictionary(uniqueKeysWithValues: frames.keys.map { ($0, $0 + 1000) })
    }

    func frame(_ id: Int) -> CGRect? { lock.withLock { frames[id] } }
    func setFrame(_ id: Int, _ frame: CGRect) { lock.withLock { frames[id] = frame } }

    func displaySpaces() -> [[String: Any]]? {
        [["Display Identifier": display, "Current Space": ["ManagedSpaceID": 1, "id64": 1, "type": 0],
          "Spaces": [["ManagedSpaceID": 1, "id64": 1, "type": 0, "uuid": "desk-1"]]]]
    }
    func currentSpace(ofDisplay identifier: String) -> Int? { 1 }
    func focusedDisplayIdentifier() -> String? { display }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { Dictionary(uniqueKeysWithValues: ids.map { ($0, [1]) }) }
    func allWindowInfos() -> [[String: Any]] {
        lock.withLock { frames }.sorted { $0.key < $1.key }.map { id, frame in
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pids[id]!, kCGWindowOwnerName as String: "App\(id)",
             kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowIsOnscreen as String: true,
             kCGWindowBounds as String: ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height]]
        }
    }
    func onScreenWindowInfos() -> [[String: Any]] { allWindowInfos() }
    func frontmostPid() -> Int? { nil }
    func isRegularApplication(pid: Int) -> Bool { true }
}

private final class DeskControl: WindowFrameControl, @unchecked Sendable {
    let id: Int
    let desk: Desk
    init(id: Int, desk: Desk) { self.id = id; self.desk = desk }
    var attributes: WindowAttributes {
        WindowAttributes(role: "AXWindow", subrole: "AXStandardWindow", isMinimized: false, isFullScreen: false)
    }
    func currentFrame() -> CGRect? { desk.frame(id) }
    func setSize(_ size: CGSize) { if let frame = desk.frame(id) { desk.setFrame(id, CGRect(origin: frame.origin, size: size)) } }
    func setPosition(_ position: CGPoint) { if let frame = desk.frame(id) { desk.setFrame(id, CGRect(origin: position, size: frame.size)) } }
    func suppressAnimations() -> (() -> Void)? { nil }
}

private final class NoFocus: WindowFocusing {
    func focus(_ request: FocusRequest) throws {}
}

@MainActor
final class WorkspaceSwitchTests: XCTestCase {

    func testSwitchingParksTheWindowsOfTheOneThatGoesAndBringsBackThoseOfTheOneThatComes() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let display = try XCTUnwrap(ScreenGeometry.displayIdentifier(of: screen))
        let edges = try XCTUnwrap(ScreenGeometry.edges(forDisplayIdentifier: display))
        let original: [Int: CGRect] = [
            10: CGRect(x: 0, y: 40, width: 800, height: 600),
            11: CGRect(x: 100, y: 80, width: 700, height: 500),
            12: CGRect(x: 200, y: 120, width: 600, height: 400)
        ]
        let desk = Desk(display: display, frames: original)
        let manager = NativeManager(
            source: desk, focuser: NoFocus(),
            permissions: PermissionMonitor(system: PermissionMonitor.System(
                isAccessibilityGranted: { true }, isScreenRecordingGranted: { false }, probeAccessibility: { .working },
                promptForAccessibility: {}, promptForScreenRecording: {}, resetAccessibilityEntry: { true })),
            frameControl: { id, _ in DeskControl(id: id, desk: desk) })
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        func parked(_ id: Int) -> Bool { VirtualWorkspaces.isParked(desk.frame(id)!, edges: edges) }
        func settle() async throws {
            // What the store does after every change: read, and let the reads' follow-up work run
            for _ in 0..<5 { _ = try await manager.querySnapshot(); try await Task.sleep(for: .milliseconds(60)) }
        }

        try await settle()
        let second = try await manager.createSpace(onDisplay: nil)
        _ = try await manager.createSpace(onDisplay: nil)
        try await manager.moveWindow(id: 11, toSpace: second)
        try await settle()
        XCTAssertTrue(parked(11), "moved to a workspace that is not shown")
        XCTAssertFalse(parked(10))

        try await manager.switchToSpace(index: 2)
        try await settle()
        XCTAssertEqual(desk.frame(11), original[11], "back where it was")
        XCTAssertTrue(parked(10) && parked(12), "workspace 1 went")

        try await manager.switchToSpace(index: 3)
        try await settle()
        XCTAssertTrue(parked(10) && parked(11) && parked(12), "workspace 3 is empty")

        try await manager.switchToSpace(index: 1)
        try await settle()
        XCTAssertEqual(desk.frame(10), original[10])
        XCTAssertEqual(desk.frame(12), original[12])
        XCTAssertTrue(parked(11))

        // A window of the shown workspace left at the parking place without its frame comes back by itself
        desk.setFrame(12, VirtualWorkspaces.parkingFrame(for: original[12]!, edges: edges))
        try await settle()
        XCTAssertFalse(parked(12))

        await manager.revealAllWorkspaces()
        XCTAssertEqual(desk.frame(11), original[11], "quitting brings every window back")
    }
}
