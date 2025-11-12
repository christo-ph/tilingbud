// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CapabilityTests.swift
//  TilingBudTests
//
//  Tests for capability types, error descriptions and the default
//  implementations of the optional TilingManagerProtocol operations.
//

import XCTest
@testable import TilingBud

/// Minimal backend implementing only the required protocol members.
private final class MinimalManager: TilingManagerProtocol {
    var name: String { "minimal" }
    var isAvailable: Bool { true }
    func querySnapshot() async throws -> SpaceSnapshot { SpaceSnapshot(spaces: [], windows: []) }
    func switchToSpace(index: Int) async throws {}
    func focusWindow(id: Int) async throws {}
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
}

/// Backend that moves windows but has no own "follow": the default switches to the target afterwards.
private final class MovingManager: TilingManagerProtocol {
    var moved: [(window: Int, space: Int)] = []
    var switchedTo: [Int] = []
    var name: String { "moving" }
    var isAvailable: Bool { true }
    func querySnapshot() async throws -> SpaceSnapshot {
        SpaceSnapshot(spaces: [Space(id: 30, index: 3, label: "", type: .float, display: 1, hasFocus: false, isVisible: false)], windows: [])
    }
    func switchToSpace(index: Int) async throws { switchedTo.append(index) }
    func focusWindow(id: Int) async throws {}
    func moveWindow(id: Int, toSpace spaceId: Int) async throws { moved.append((id, spaceId)) }
    func startMonitoring(onChange: @escaping () -> Void) throws {}
    func stopMonitoring() {}
}

@MainActor
final class CapabilityTests: XCTestCase {

    func testDefaultMoveFollowsTheWindowOnlyWhenAsked() async throws {
        let manager = MovingManager()
        try await manager.moveWindow(id: 7, toSpace: 30, follow: false)
        XCTAssertEqual(manager.switchedTo, [])
        try await manager.moveWindow(id: 7, toSpace: 30, follow: true)
        XCTAssertEqual(manager.moved.map(\.space), [30, 30])
        XCTAssertEqual(manager.switchedTo, [3], "switched by the target's index")
        XCTAssertTrue(manager.requirementNeeds.isEmpty)
    }

    func testCapabilityStatusAccessors() {
        XCTAssertTrue(CapabilityStatus.available().isAvailable)
        XCTAssertTrue(CapabilityStatus.available(mechanism: .switchDockSwipe).isAvailable)
        XCTAssertNil(CapabilityStatus.available().reason)

        let unavailable = CapabilityStatus.unavailable(code: .selfTestNoActiveSpace, detail: "D2")
        XCTAssertFalse(unavailable.isAvailable)
        XCTAssertEqual(unavailable.reason, "self-test.no-active-space: D2")
        XCTAssertNil(unavailable.advice, "nothing the user can do")
        XCTAssertEqual(CapabilityStatus.unavailable(code: .dragNeedsAccessibility, advice: "Needs Accessibility access").advice?.english,
                       "Needs Accessibility access")
    }

    func testCapabilityStatusSummaryNamesMechanismAndVerification() {
        XCTAssertEqual(CapabilityStatus.available(mechanism: .bordersOverlay).summary, "borders.overlay")
        XCTAssertEqual(
            CapabilityStatus.available(mechanism: .moveBridged, verification: .unverified).summary,
            "move.bridged (not yet verified)")
        XCTAssertEqual(
            CapabilityStatus.available(mechanism: .moveDrag, verification: .verified).summary,
            "move.drag (verified)")
        XCTAssertEqual(CapabilityStatus.unavailable(code: .missingSpaceList).summary, "missing.space-list")
        XCTAssertEqual(CapabilityStatus.available(mechanism: .moveDrag, verification: .verified).verification, .verified)
        XCTAssertNil(CapabilityStatus.unavailable(code: .missingSpaceList).verification)
        XCTAssertEqual(CapabilityStatus.unavailable(code: .missingSpaceList).code, .missingSpaceList)
    }

    func testEveryCapabilityHasDisplayName() {
        for capability in Capability.allCases {
            XCTAssertFalse(capability.displayName.isEmpty, "\(capability) has no display name")
        }
    }

    func testErrorDescriptions() {
        XCTAssertEqual(
            TilingManagerError.permissionDenied(.accessibility).errorDescription,
            "Accessibility permission is required"
        )
        XCTAssertEqual(TilingManagerError.windowNotFound.errorDescription, "Window not found")
        XCTAssertEqual(
            TilingManagerError.unsupported.errorDescription,
            "Not supported on this Mac"
        )
    }

    func testDefaultCapabilitiesAreEmpty() {
        XCTAssertTrue(MinimalManager().capabilities.isEmpty)
    }

    func testDefaultMoveWindowThrowsUnsupported() async {
        do {
            try await MinimalManager().moveWindow(id: 1, toSpace: 2)
            XCTFail("expected unsupported error")
        } catch let error as TilingManagerError {
            guard case .unsupported = error else { return XCTFail("wrong error \(error)") }
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}
