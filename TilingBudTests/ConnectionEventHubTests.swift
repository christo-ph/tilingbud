// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ConnectionEventHubTests.swift
//  TilingBudTests
//
//  Tests for the window server event hub with fake SkyLight functions: which events are
//  registered, which windows are watched, and that a window event reaches the window handler
//  with the window ID from its payload.
//

import XCTest
@testable import TilingBud

private typealias Callback = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void

// C function pointers cannot capture, so the fakes keep their state in globals
private nonisolated(unsafe) var fakeCallback: Callback?
private nonisolated(unsafe) var fakeRegisteredEvents: [UInt32] = []
private nonisolated(unsafe) var fakeRequestedWindows: [UInt32]?

private let fakeMainConnection: SkyLightAPI.MainConnectionID = { 7 }
private let fakeRegister: SkyLightAPI.RegisterConnectionNotifyProc = { _, callback, event, _ in
    fakeCallback = callback
    fakeRegisteredEvents.append(event)
    return 0
}
private let fakeRequest: SkyLightAPI.RequestNotificationsForWindows = { _, ids, count in
    fakeRequestedWindows = Array(UnsafeBufferPointer(start: ids, count: Int(count)))
    return 0
}

private let fakeAPI = SkyLightAPI(lookup: { name in
    switch name {
    case "SLSMainConnectionID": return unsafeBitCast(fakeMainConnection, to: UnsafeMutableRawPointer.self)
    case "SLSRegisterConnectionNotifyProc": return unsafeBitCast(fakeRegister, to: UnsafeMutableRawPointer.self)
    case "SLSRequestNotificationsForWindows": return unsafeBitCast(fakeRequest, to: UnsafeMutableRawPointer.self)
    default: return nil
    }
})

@MainActor
final class ConnectionEventHubTests: XCTestCase {

    private let hub = ConnectionEventHub.shared

    override func tearDown() {
        hub.setWindowHandler(nil)
        hub.setHandler(nil)
        super.tearDown()
    }

    func testWatchingWindowsRegistersTheWindowEventsAndRequestsTheList() {
        XCTAssertTrue(hub.watchWindows([42, 43], api: fakeAPI))
        XCTAssertEqual(fakeRequestedWindows, [42, 43])
        XCTAssertTrue(hub.watchWindows([], api: fakeAPI), "an empty list stops the events")
        XCTAssertEqual(fakeRequestedWindows, [])
        let registered = hub.register(api: fakeAPI, events: [])
        XCTAssertTrue(Set(ConnectionEventHub.windowEvents).isSubset(of: registered))
    }

    func testWatchingNeedsTheRequestFunction() {
        XCTAssertFalse(hub.watchWindows([42], api: SkyLightAPI(lookup: { _ in nil })))
    }

    func testAWindowEventReachesTheWindowHandlerButNotTheRefreshHandler() async throws {
        XCTAssertTrue(hub.watchWindows([42], api: fakeAPI))
        let callback = try XCTUnwrap(fakeCallback)

        let received = expectation(description: "window event with its window")
        hub.setWindowHandler { windowID in
            XCTAssertEqual(windowID, 42)
            received.fulfill()
        }
        let refreshed = expectation(description: "a move does not refresh the spaces")
        refreshed.isInverted = true
        hub.setHandler { refreshed.fulfill() }

        var windowID: UInt32 = 42
        callback(806, &windowID, MemoryLayout<UInt32>.size, nil, 7)
        await fulfillment(of: [received, refreshed], timeout: 0.3)
    }

    func testAnEventWithoutPayloadIsNotAWindowEvent() async throws {
        XCTAssertTrue(hub.watchWindows([42], api: fakeAPI))
        let callback = try XCTUnwrap(fakeCallback)
        let received = expectation(description: "no window without a payload")
        received.isInverted = true
        hub.setWindowHandler { _ in received.fulfill() }

        callback(806, nil, 0, nil, 7)
        await fulfillment(of: [received], timeout: 0.3)
    }
}

final class ConnectionEventPayloadTests: XCTestCase {

    private func payload(_ event: UInt32, _ bytes: [UInt8]) -> ConnectionEventPayload {
        bytes.withUnsafeBytes { ConnectionEventPayload(event: event, bytes: $0) }
    }

    func testWindowCreatedCarriesTheSpaceThenTheWindow() {
        // space 0x0102 (64-bit), window 0x0A0B (32-bit)
        let bytes: [UInt8] = [0x02, 0x01, 0, 0, 0, 0, 0, 0, 0x0B, 0x0A, 0, 0]
        XCTAssertTrue(payload(1325, bytes).has(spaceID: 0x0102, windowID: 0x0A0B))
        XCTAssertTrue(payload(1326, bytes).has(spaceID: 0x0102, windowID: 0x0A0B))
    }

    func testAWindowEventStartsWithTheWindow() {
        XCTAssertTrue(payload(806, [0x0B, 0x0A, 0, 0]).has(spaceID: nil, windowID: 0x0A0B))
    }

    func testAShortPayloadGivesNoIDs() {
        XCTAssertTrue(payload(1325, [0x02, 0x01, 0, 0]).has(spaceID: nil, windowID: nil))
        XCTAssertTrue(payload(804, []).has(spaceID: nil, windowID: nil))
    }

    func testOtherEventsCarryNoIDs() {
        XCTAssertTrue(payload(1327, [1, 0, 0, 0, 0, 0, 0, 0]).has(spaceID: nil, windowID: nil))
    }
}

private extension ConnectionEventPayload {
    func has(spaceID: UInt64?, windowID: Int?) -> Bool { self.spaceID == spaceID && self.windowID == windowID }
}
