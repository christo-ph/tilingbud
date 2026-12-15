// SPDX-License-Identifier: GPL-3.0-or-later
//
//  NativeQueryTests.swift
//  TilingBudTests
//
//  Tests for space listing, window-to-space mapping and the NativeManager queries:
//  fixtures shaped like the real window server data (including malformed ones),
//  plus live checks against the running system.
//

import XCTest
@testable import TilingBud

// MARK: - Fixtures

private func rawSpace(_ id: Int, type: Int = 0) -> [String: Any] {
    ["ManagedSpaceID": id, "id64": id, "type": type, "uuid": "uuid-\(id)"]
}

private func rawDisplay(_ uuid: String, current: Int, spaces: [[String: Any]]) -> [String: Any] {
    ["Display Identifier": uuid, "Current Space": rawSpace(current), "Spaces": spaces]
}

private func windowInfo(
    id: Int, pid: Int, app: String, onScreen: Bool = true, layer: Int = 0,
    alpha: Double = 1, width: Double = 300, height: Double = 200
) -> [String: Any] {
    [
        kCGWindowAlpha as String: alpha,
        kCGWindowNumber as String: id,
        kCGWindowOwnerPID as String: pid,
        kCGWindowOwnerName as String: app,
        kCGWindowLayer as String: layer,
        kCGWindowIsOnscreen as String: onScreen,
        kCGWindowBounds as String: ["X": 10, "Y": 20, "Width": width, "Height": height]
    ]
}

/// Window server fixture.
private struct FakeSource: WindowServerSource {
    var spaces: [[String: Any]]? = nil
    var current: [String: Int] = [:]
    var focusedDisplay: String? = nil
    var windowSpaces: [Int: [Int]] = [:]
    var windows: [[String: Any]] = []
    var frontPid: Int? = nil
    var backgroundPids: Set<Int> = []

    func displaySpaces() -> [[String: Any]]? { spaces }
    func currentSpace(ofDisplay identifier: String) -> Int? { current[identifier] }
    func focusedDisplayIdentifier() -> String? { focusedDisplay }
    func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { windowSpaces.filter { ids.contains($0.key) } }
    func allWindowInfos() -> [[String: Any]] { windows }
    func onScreenWindowInfos() -> [[String: Any]] { windows.filter { ($0[kCGWindowIsOnscreen as String] as? Bool) == true } }
    func frontmostPid() -> Int? { frontPid }
    func isRegularApplication(pid: Int) -> Bool { !backgroundPids.contains(pid) }
}

// MARK: - SpaceListing

final class SpaceListingTests: XCTestCase {

    func testParsesSingleDisplay() throws {
        let raw = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4), rawSpace(5)])]
        let displays = try SpaceListing.parse(raw)
        XCTAssertEqual(displays.count, 1)
        XCTAssertEqual(displays[0].identifier, "D1")
        XCTAssertEqual(displays[0].currentSpaceID, 1)
        XCTAssertEqual(displays[0].spaces.map(\.id), [1, 4, 5])
    }

    /// The first desktop of a display reports an empty `uuid` (26.6.2); it is identified by its display
    func testStableIDIsTheUUIDOrTheDisplayForTheDesktopWithoutOne() throws {
        var first = rawSpace(1)
        first["uuid"] = ""
        let displays = try SpaceListing.parse([
            rawDisplay("D1", current: 1, spaces: [first, rawSpace(4)]),
            rawDisplay("D2", current: 7, spaces: [rawSpace(7)]),
        ])
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        XCTAssertEqual(listed.map(\.space.stableID), ["display:D1", "uuid-4", "uuid-7"])
    }

    func testTwoSpacesWithoutUUIDGetNoStableID() throws {
        var first = rawSpace(1), second = rawSpace(2)
        first["uuid"] = ""
        second.removeValue(forKey: "uuid")
        let displays = try SpaceListing.parse([rawDisplay("D1", current: 1, spaces: [first, second, rawSpace(3)])])
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        XCTAssertEqual(listed.map(\.space.stableID), [nil, nil, "uuid-3"], "never two spaces with one identifier")
    }

    func testBuildIndicesForThreeSpacesOnOneDisplay() throws {
        let displays = try SpaceListing.parse([rawDisplay("D1", current: 4, spaces: [rawSpace(1), rawSpace(4), rawSpace(5)])])
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        XCTAssertEqual(listed.map(\.space.index), [1, 2, 3])
        XCTAssertEqual(listed.map(\.space.id), [1, 4, 5])
        XCTAssertEqual(listed.map(\.space.isVisible), [false, true, false])
        XCTAssertEqual(listed.map(\.space.hasFocus), [false, true, false])
    }

    func testMultipleDisplaysKeepDisplayAndIndices() throws {
        let raw = [
            rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(2)]),
            rawDisplay("D2", current: 7, spaces: [rawSpace(7), rawSpace(8)])
        ]
        let listed = SpaceListing.build(
            displays: try SpaceListing.parse(raw), activeSpaceIDs: [:], focusedDisplayIdentifier: "D2")
        XCTAssertEqual(listed.map(\.space.display), [1, 1, 2, 2])
        XCTAssertEqual(listed.map(\.space.index), [1, 2, 3, 4])
        XCTAssertEqual(listed.map(\.displayLocalIndex), [1, 2, 1, 2])
        // One visible space per display, focus only on the focused display
        XCTAssertEqual(listed.map(\.space.isVisible), [true, false, true, false])
        XCTAssertEqual(listed.map(\.space.hasFocus), [false, false, true, false])
    }

    func testFullscreenSpacesDoNotShiftRegularIndices() throws {
        let raw = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(30, type: 4), rawSpace(2)])]
        let listed = SpaceListing.build(
            displays: try SpaceListing.parse(raw), activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
        let byID = Dictionary(uniqueKeysWithValues: listed.map { ($0.space.id, $0) })
        XCTAssertEqual(byID[1]?.space.index, 1)
        XCTAssertEqual(byID[2]?.space.index, 2)
        XCTAssertEqual(byID[30]?.space.index, 3)
        XCTAssertEqual(byID[30]?.space.type, .fullscreen)
        XCTAssertNil(byID[30]?.displayLocalIndex)
        XCTAssertEqual(byID[2]?.displayLocalIndex, 2)
    }

    func testUnknownSpaceTypesAreIgnored() throws {
        let raw = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(99, type: 2)])]
        XCTAssertEqual(try SpaceListing.parse(raw)[0].spaces.map(\.id), [1])
    }

    func testDedicatedActiveSpaceCallWinsWhenItMatches() throws {
        let displays = try SpaceListing.parse([rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])])
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: ["D1": 4], focusedDisplayIdentifier: nil)
        XCTAssertEqual(listed.map(\.space.isVisible), [false, true])
    }

    func testUnknownActiveIDFallsBackToCurrentSpaceEntry() throws {
        let displays = try SpaceListing.parse([rawDisplay("D1", current: 4, spaces: [rawSpace(1), rawSpace(4)])])
        // The dedicated call returns an ID that is not listed (seen with the old call on macOS 27)
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: ["D1": 999], focusedDisplayIdentifier: nil)
        XCTAssertEqual(listed.map(\.space.isVisible), [false, true])
    }

    func testMalformedDataThrows() {
        XCTAssertThrowsError(try SpaceListing.parse([]))
        XCTAssertThrowsError(try SpaceListing.parse([["Spaces": []]]))
        XCTAssertThrowsError(try SpaceListing.parse([["Display Identifier": "D1"]]))
        XCTAssertThrowsError(try SpaceListing.parse([["Display Identifier": "D1", "Spaces": [["type": 0]]]]))
    }
}

// MARK: - WindowMapping

final class WindowMappingTests: XCTestCase {

    private func listed() throws -> [ListedSpace] {
        // IDs differ from indices on purpose (real machines have gaps): IDs 1, 4, 9 -> indices 1, 2, 3
        let displays = try SpaceListing.parse([rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4), rawSpace(9)])])
        return SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
    }

    func testWindowOnBackgroundSpaceIsAssignedToThatSpace() throws {
        let windows = WindowMapping.buildWindows(
            infos: [windowInfo(id: 10, pid: 100, app: "Safari", onScreen: false)],
            spaces: try listed(), spaceIDsForWindow: { _ in [4] }, frontmostPid: nil, ownPid: 1)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].space, 4, "Window.space is the stable managed space ID")
        XCTAssertFalse(windows[0].isSticky)
        XCTAssertFalse(windows[0].isVisible)
    }

    func testWindowOnAllSpacesIsSticky() throws {
        let windows = WindowMapping.buildWindows(
            infos: [windowInfo(id: 10, pid: 100, app: "Widget")],
            spaces: try listed(), spaceIDsForWindow: { _ in [1, 4, 9] }, frontmostPid: nil, ownPid: 1)
        XCTAssertTrue(windows[0].isSticky)
        XCTAssertEqual(windows[0].space, 1, "sticky windows are assigned to the visible space")
    }

    func testWindowsLeftOutOfWindowCyclingAreDropped() throws {
        // Safari keeps its address bar suggestions as a hidden window of the app, without a title
        let windows = WindowMapping.buildWindows(
            infos: [windowInfo(id: 10, pid: 100, app: "Safari"), windowInfo(id: 11, pid: 100, app: "Safari")],
            spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: nil, ownPid: 1,
            isHelperWindow: { id, _ in id == 11 })
        XCTAssertEqual(windows.map(\.id), [10])
    }

    func testWindowsWithoutSpaceOrOnOtherLayersOrOwnAreDropped() throws {
        let infos = [
            windowInfo(id: 1, pid: 100, app: "A"),                       // no space
            windowInfo(id: 2, pid: 100, app: "B", layer: 25),            // menu-like layer
            windowInfo(id: 3, pid: 1, app: "TilingBud"),                 // own window
            windowInfo(id: 4, pid: 100, app: "Kept")
        ]
        let windows = WindowMapping.buildWindows(
            infos: infos, spaces: try listed(),
            spaceIDsForWindow: { $0 == 1 ? [] : [1] }, frontmostPid: nil, ownPid: 1)
        XCTAssertEqual(windows.map(\.id), [4])
    }

    func testWindowOnUnknownSpaceIsDropped() throws {
        let windows = WindowMapping.buildWindows(
            infos: [windowInfo(id: 1, pid: 100, app: "A")],
            spaces: try listed(), spaceIDsForWindow: { _ in [999] }, frontmostPid: nil, ownPid: 9)
        XCTAssertTrue(windows.isEmpty)
    }

    func testOnlyFirstOnScreenWindowOfFrontmostAppHasFocus() throws {
        let infos = [
            windowInfo(id: 1, pid: 200, app: "Other"),
            windowInfo(id: 2, pid: 100, app: "Front", onScreen: false),
            windowInfo(id: 3, pid: 100, app: "Front"),
            windowInfo(id: 4, pid: 100, app: "Front")
        ]
        let windows = WindowMapping.buildWindows(
            infos: infos, spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: 100, ownPid: 9)
        XCTAssertEqual(windows.filter(\.hasFocus).map(\.id), [3])

        let byAccessibility = WindowMapping.buildWindows(
            infos: infos, spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: 100, focusedWindowID: 4, ownPid: 9)
        XCTAssertEqual(byAccessibility.filter(\.hasFocus).map(\.id), [4], "the app's key window, also behind another of its windows")
        let unknown = WindowMapping.buildWindows(
            infos: infos, spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: 100, focusedWindowID: 1, ownPid: 9)
        XCTAssertEqual(unknown.filter(\.hasFocus).map(\.id), [3], "a window of another app falls back to the order")
    }

    func testHelperWindowsAreDropped() throws {
        let infos = [
            windowInfo(id: 1, pid: 100, app: "Safari", alpha: 0),            // invisible helper
            windowInfo(id: 2, pid: 100, app: "Safari", width: 583, height: 20), // thin strip
            windowInfo(id: 3, pid: 300, app: "CursorUIViewService"),         // background service
            windowInfo(id: 4, pid: 100, app: "Safari")                       // real window
        ]
        let windows = WindowMapping.buildWindows(
            infos: infos, spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: nil, ownPid: 9,
            isRegularApp: { $0 != 300 })
        XCTAssertEqual(windows.map(\.id), [4])
    }

    func testFrameIsTakenFromBounds() throws {
        let windows = WindowMapping.buildWindows(
            infos: [windowInfo(id: 1, pid: 100, app: "A")],
            spaces: try listed(), spaceIDsForWindow: { _ in [1] }, frontmostPid: nil, ownPid: 9)
        XCTAssertEqual(windows[0].frame.x, 10)
        XCTAssertEqual(windows[0].frame.h, 200)
    }
}

// MARK: - NativeManager queries

@MainActor
final class NativeManagerQueryTests: XCTestCase {

    private func manager(_ source: FakeSource, api: SkyLightAPI = .system) -> NativeManager {
        NativeManager(api: api, source: source)
    }

    func testReportsRealSpacesAndWindowsPerSpace() async throws {
        var source = FakeSource()
        source.spaces = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])]
        source.current = ["D1": 1]
        source.windows = [windowInfo(id: 10, pid: 100, app: "Safari"), windowInfo(id: 11, pid: 101, app: "Xcode", onScreen: false)]
        source.windowSpaces = [10: [1], 11: [4]]
        let manager = manager(source)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        let snapshot = try await manager.querySnapshot()
        XCTAssertEqual(snapshot.spaces.map(\.id), [1, 4])
        XCTAssertEqual(snapshot.windows(forSpace: 1).map(\.id), [10])
        XCTAssertEqual(snapshot.windows(forSpace: 4).map(\.id), [11])

        let onSpace4 = try await manager.querySnapshot().windows(forSpace: 4)
        XCTAssertEqual(onSpace4.map(\.app), ["Xcode"])
        let onIndexAsID = try await manager.querySnapshot().windows(forSpace: 2)
        XCTAssertTrue(onIndexAsID.isEmpty, "the position must not be accepted as an ID")
    }

    func testSnapshotReadsWindowServerOncePerCall() async throws {
        final class CountingSource: WindowServerSource {
            var inner = FakeSource()
            var displayReads = 0
            func displaySpaces() -> [[String: Any]]? { displayReads += 1; return inner.displaySpaces() }
            func currentSpace(ofDisplay identifier: String) -> Int? { inner.currentSpace(ofDisplay: identifier) }
            func focusedDisplayIdentifier() -> String? { inner.focusedDisplayIdentifier() }
            func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { inner.spaceIDs(forWindows: ids) }
            func allWindowInfos() -> [[String: Any]] { inner.allWindowInfos() }
            func onScreenWindowInfos() -> [[String: Any]] { inner.onScreenWindowInfos() }
            func frontmostPid() -> Int? { inner.frontmostPid() }
            func isRegularApplication(pid: Int) -> Bool { inner.isRegularApplication(pid: pid) }
        }
        let source = CountingSource()
        source.inner.spaces = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])]
        source.inner.windows = [windowInfo(id: 10, pid: 100, app: "Safari")]
        source.inner.windowSpaces = [10: [1]]
        let manager = NativeManager(api: .system, source: source)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        let readsAtStart = source.displayReads   // the launch self-test reads once

        let snapshot = try await manager.querySnapshot()
        XCTAssertEqual(source.displayReads - readsAtStart, 1, "spaces and windows come from a single read")
        XCTAssertEqual(snapshot.spaces.map(\.id), [1, 4])
        XCTAssertEqual(snapshot.windows.map(\.id), [10])
    }

    func testWindowMappingIsTestedAgainWhenNoWindowWasOnASpaceAtLaunch() async throws {
        final class LateMappingSource: WindowServerSource {
            var inner = FakeSource()
            func displaySpaces() -> [[String: Any]]? { inner.displaySpaces() }
            func currentSpace(ofDisplay identifier: String) -> Int? { inner.currentSpace(ofDisplay: identifier) }
            func focusedDisplayIdentifier() -> String? { inner.focusedDisplayIdentifier() }
            func spaceIDs(forWindows ids: [Int]) -> [Int: [Int]] { inner.spaceIDs(forWindows: ids) }
            func allWindowInfos() -> [[String: Any]] { inner.allWindowInfos() }
            func onScreenWindowInfos() -> [[String: Any]] { inner.onScreenWindowInfos() }
            func frontmostPid() -> Int? { inner.frontmostPid() }
            func isRegularApplication(pid: Int) -> Bool { inner.isRegularApplication(pid: pid) }
        }
        let source = LateMappingSource()
        source.inner.spaces = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])]
        source.inner.windows = [windowInfo(id: 10, pid: 100, app: "Safari")]
        source.inner.windowSpaces = [:]   // just after login: no window on a space yet
        let manager = NativeManager(api: .system, source: source)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")
        XCTAssertEqual(manager.capabilities[.windowSpaceMapping]?.code, .selfTestNoMappedWindow)

        source.inner.windowSpaces = [10: [1]]
        let snapshot = try await manager.querySnapshot()
        XCTAssertTrue(manager.capabilities[.windowSpaceMapping]?.isAvailable ?? false)
        XCTAssertEqual(snapshot.spaces.first.map { snapshot.windows(forSpace: $0.id).map(\.id) }, [10])
    }

    func testStickyWindowIsIncludedForEverySpace() async throws {
        var source = FakeSource()
        source.spaces = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])]
        source.windows = [windowInfo(id: 10, pid: 100, app: "Widget")]
        source.windowSpaces = [10: [1, 4]]
        let manager = manager(source)
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        let onSpace4 = try await manager.querySnapshot().windows(forSpace: 4)
        XCTAssertEqual(onSpace4.map(\.id), [10])
    }

    func testFallsBackToPseudoSpaceWhenSymbolsMissing() async throws {
        var source = FakeSource()
        source.windows = [windowInfo(id: 10, pid: 100, app: "Safari")]
        let manager = manager(source, api: SkyLightAPI(lookup: { _ in nil }))

        XCTAssertFalse(manager.capabilities[.spaceListing]?.isAvailable ?? true)
        let snapshot = try await manager.querySnapshot()
        XCTAssertEqual(snapshot.spaces.count, 1)
        XCTAssertEqual(snapshot.windows(forSpace: snapshot.spaces[0].id).map(\.id), [10])
        let windows = try await manager.querySnapshot().windows
        XCTAssertEqual(windows.map(\.id), [10])
    }

    func testMalformedSpaceDataDisablesListingAndFallsBack() async throws {
        var source = FakeSource()
        source.spaces = [["unexpected": "shape"]]
        source.windows = [windowInfo(id: 10, pid: 100, app: "Safari")]
        let manager = manager(source)

        let spaces = try await manager.querySnapshot().spaces
        XCTAssertEqual(spaces.count, 1)
        XCTAssertFalse(manager.capabilities[.spaceListing]?.isAvailable ?? true)
        XCTAssertNotNil(manager.capabilities[.spaceListing]?.reason)
    }

    // MARK: Live system

    func testLiveSystemReportsConsistentSpaces() async throws {
        let manager = NativeManager()
        try XCTSkipIf(manager.capabilities[.spaceListing]?.isAvailable != true, "space listing unavailable")

        let spaces = try await manager.querySnapshot().spaces
        XCTAssertFalse(spaces.isEmpty)
        XCTAssertEqual(Set(spaces.map(\.id)).count, spaces.count, "space IDs must be unique")
        XCTAssertEqual(Set(spaces.map(\.index)).count, spaces.count, "indices must be unique")

        let displays = Set(spaces.map(\.display))
        for display in displays {
            let visible = spaces.filter { $0.display == display && $0.isVisible }
            XCTAssertEqual(visible.count, 1, "display \(display) must have exactly one visible space")
        }
        XCTAssertEqual(spaces.filter(\.hasFocus).count, 1, "exactly one focused space")

        let windows = try await manager.querySnapshot().windows
        let spaceIDs = Set(spaces.map(\.id))
        for window in windows {
            XCTAssertTrue(spaceIDs.contains(window.space), "window \(window.id) is on an unknown space")
        }
    }

    func testLivePerSpaceQueryAgreesWithPerWindowQuery() throws {
        let api = SkyLightAPI.system
        try XCTSkipIf(api.copyWindowsWithOptionsAndTags == nil || api.copySpacesForWindows == nil, "queries unavailable")
        let source = SystemWindowServer(api: api)
        let displays = try SpaceListing.parse(try XCTUnwrap(source.displaySpaces()))
        let listed = SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)

        let infos = source.allWindowInfos()
        let ids = infos.compactMap { $0[kCGWindowNumber as String] as? Int }
        let byWindow = source.spaceIDs(forWindows: ids)
        let windows = WindowMapping.buildWindows(
            infos: infos, spaces: listed,
            spaceIDsForWindow: { byWindow[$0] ?? [] }, frontmostPid: nil, ownPid: 0)
        for window in windows where !window.isSticky {
            let spaceID = window.space
            XCTAssertTrue(
                source.windowIDs(inSpace: spaceID).contains(window.id),
                "window \(window.id) (\(window.app)) is missing from the per-space query of space \(spaceID)")
        }
    }

    func testLiveFallbackMappingMatchesPerWindowMapping() throws {
        let full = SkyLightAPI.system
        try XCTSkipIf(full.copySpacesForWindows == nil || full.copyWindowsWithOptionsAndTags == nil, "queries unavailable")

        let handle = dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY)
        let hidden: Set<String> = ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"]
        let reduced = SkyLightAPI(lookup: { name in
            if hidden.contains(name) { return nil }
            return dlsym(handle, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        })
        XCTAssertNil(reduced.copySpacesForWindows)

        let fullSource = SystemWindowServer(api: full)
        let fallbackSource = SystemWindowServer(api: reduced)
        let infos = fullSource.allWindowInfos()
        let ids = infos.compactMap { info -> Int? in
            (info[kCGWindowLayer as String] as? Int) == 0 ? info[kCGWindowNumber as String] as? Int : nil
        }
        // The user may move windows while this runs: only windows whose placement did not change during the
        // measurement count (per-window before and after must agree)
        let perWindow = fullSource.spaceIDs(forWindows: ids)
        let inverted = fallbackSource.spaceIDs(forWindows: ids)
        let afterwards = fullSource.spaceIDs(forWindows: ids)
        // Windows on several spaces (overlays of the running app, "all spaces" windows) cannot be found by the
        // per-space query, which is a known limit of the fallback; compare windows that live on one space
        for (id, spaces) in perWindow where spaces.count == 1 && Set(afterwards[id] ?? []) == Set(spaces) {
            XCTAssertEqual(Set(inverted[id] ?? []), Set(spaces), "window \(id) differs between the two query styles")
        }
    }

    func testLiveWindowsOnBackgroundSpacesAreListedUnderThatSpace() async throws {
        let manager = NativeManager()
        try XCTSkipIf(manager.capabilities[.windowSpaceMapping]?.isAvailable != true, "window mapping unavailable")

        let spaces = try await manager.querySnapshot().spaces
        let hiddenSpaces = spaces.filter { !$0.isVisible }
        let onBackgroundSpace = try await hiddenSpaces.asyncFlatMap { try await manager.querySnapshot().windows(forSpace: $0.id) }
            .filter { !$0.isSticky }
        try XCTSkipIf(onBackgroundSpace.isEmpty, "no window on a background space on this machine right now")

        for window in onBackgroundSpace {
            let space = try XCTUnwrap(spaces.first { $0.id == window.space })
            XCTAssertFalse(space.isVisible)
            XCTAssertNotNil(space, "window \(window.id) is on a listed space")
        }
    }
}

private extension Array {
    func asyncFlatMap<T>(_ transform: (Element) async throws -> [T]) async rethrows -> [T] {
        var result: [T] = []
        for element in self { result += try await transform(element) }
        return result
    }
}

// MARK: - Self-test

final class SelfTestTests: XCTestCase {

    private func statuses() -> [Capability: CapabilityStatus] {
        var result: [Capability: CapabilityStatus] = [:]
        for capability in Capability.allCases { result[capability] = .unavailable(code: .notEvaluated) }
        result[.spaceListing] = .available()
        result[.windowSpaceMapping] = .available()
        return result
    }

    private func plausible() -> FakeSource {
        var source = FakeSource()
        source.spaces = [rawDisplay("D1", current: 1, spaces: [rawSpace(1), rawSpace(4)])]
        source.windows = [windowInfo(id: 10, pid: 100, app: "Safari")]
        source.windowSpaces = [10: [1]]
        return source
    }

    func testPlausibleDataKeepsCapabilitiesAvailable() {
        var result = statuses()
        NativeCapabilities.applySelfTest(to: &result, source: plausible(), ownPid: 1)
        XCTAssertTrue(result[.spaceListing]?.isAvailable ?? false)
        XCTAssertTrue(result[.windowSpaceMapping]?.isAvailable ?? false)
    }

    func testNoWindowsAtAllIsStillPlausible() {
        var source = plausible()
        source.windows = []
        var result = statuses()
        NativeCapabilities.applySelfTest(to: &result, source: source, ownPid: 1)
        XCTAssertTrue(result[.windowSpaceMapping]?.isAvailable ?? false)
    }

    func testUnparseableSpaceDataDisablesListingAndMapping() {
        var source = plausible()
        source.spaces = [["unexpected": "shape"]]
        var result = statuses()
        NativeCapabilities.applySelfTest(to: &result, source: source, ownPid: 1)
        XCTAssertFalse(result[.spaceListing]?.isAvailable ?? true)
        XCTAssertFalse(result[.windowSpaceMapping]?.isAvailable ?? true)
        XCTAssertTrue(result[.spaceListing]?.reason?.contains("self-test") ?? false)
    }

    func testNoActiveSpaceIdentifiedDisablesListing() {
        var source = plausible()
        // Current space entry names a space that is not listed and the dedicated call knows nothing
        source.spaces = [rawDisplay("D1", current: 999, spaces: [rawSpace(1), rawSpace(4)])]
        var result = statuses()
        NativeCapabilities.applySelfTest(to: &result, source: source, ownPid: 1)
        XCTAssertFalse(result[.spaceListing]?.isAvailable ?? true)
    }

    func testWindowsThatMapToNoKnownSpaceDisableMapping() {
        var source = plausible()
        source.windowSpaces = [10: [999]]
        var result = statuses()
        NativeCapabilities.applySelfTest(to: &result, source: source, ownPid: 1)
        XCTAssertTrue(result[.spaceListing]?.isAvailable ?? false)
        XCTAssertFalse(result[.windowSpaceMapping]?.isAvailable ?? true)
    }

    func testLiveSystemPassesSelfTest() throws {
        // The self-test maps a window of another app to its space; a fresh VM or a login without apps has none
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        try XCTSkipUnless(windows.contains { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? Int) != ownPid },
                          "no window of another app on screen")
        let api = SkyLightAPI.system
        var result = NativeCapabilities.evaluate(api: api)
        NativeCapabilities.applySelfTest(
            to: &result, source: SystemWindowServer(api: api), ownPid: Int(ProcessInfo.processInfo.processIdentifier))
        XCTAssertTrue(result[.spaceListing]?.isAvailable ?? false, result[.spaceListing]?.reason ?? "")
        XCTAssertTrue(result[.windowSpaceMapping]?.isAvailable ?? false, result[.windowSpaceMapping]?.reason ?? "")
    }
}

// MARK: - Titles

final class WindowTitleTests: XCTestCase {

    func testCacheStoresReportsChangesAndPrunes() {
        let cache = WindowTitleCache()
        XCTAssertTrue(cache.update([1: "One", 2: "Two"]))
        XCTAssertFalse(cache.update([1: "One"]), "same title is no change")
        XCTAssertTrue(cache.update([1: "Uno"]))
        XCTAssertEqual(cache.title(for: 1), "Uno")
        XCTAssertEqual(cache.missing(from: [1, 2, 3]), [3])

        cache.prune(keeping: [2])
        XCTAssertNil(cache.title(for: 1))
        XCTAssertEqual(cache.title(for: 2), "Two")
    }

    func testEmptyTitleFallsBackToAppName() {
        let window = Window(
            id: 1, pid: 1, app: "Safari", title: "", space: 1,
            frame: Window.WindowFrame(x: 0, y: 0, w: 1, h: 1), hasFocus: false, state: .shown, isSticky: false)
        XCTAssertEqual(WindowDisplay.title(of: window), "Safari")
        XCTAssertEqual(WindowDisplay.title(of: window.withTitle("Home")), "Home")
    }

    /// Read-only: titles of windows on the current space come through Accessibility.
    func testLiveAccessibilityTitlesForCurrentSpaceWindows() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_AX"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_AX=1: the result depends on the shown space and the load")
        try XCTSkipUnless(AXIsProcessTrusted(), "the test process has no Accessibility access")
        let api = SkyLightAPI.system
        let pids = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map { Int($0.processIdentifier) })
        var titles = AXTitleReader.readListedTitles(pids: pids, api: api)
        for _ in 0..<3 where titles.isEmpty {
            Thread.sleep(forTimeInterval: 0.3)   // apps can be slow to answer for a moment
            titles = AXTitleReader.readListedTitles(pids: pids, api: api)
        }
        try XCTSkipIf(titles.isEmpty && NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.isEmpty, "no apps")
        try LiveReport.write("titles read via Accessibility: \(titles.count)", to: "/tmp/tilingbud_ax_titles.txt")
        XCTAssertFalse(titles.isEmpty, "at least one titled window must be visible through Accessibility")
    }
}

final class MinimizedHeuristicTests: XCTestCase {

    private func listed() throws -> [ListedSpace] {
        let displays = try SpaceListing.parse([
            ["Display Identifier": "D1", "Current Space": ["ManagedSpaceID": 1, "id64": 1, "type": 0],
             "Spaces": [["ManagedSpaceID": 1, "id64": 1, "type": 0], ["ManagedSpaceID": 4, "id64": 4, "type": 0]]]
        ])
        return SpaceListing.build(displays: displays, activeSpaceIDs: [:], focusedDisplayIdentifier: nil)
    }

    private func info(_ id: Int, onScreen: Bool) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: 100, kCGWindowOwnerName as String: "App",
         kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: onScreen,
         kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 300, "Height": 200]]
    }

    func testOffScreenWindowOnShownSpaceIsMinimizedButOneOnAnotherSpaceIsNot() throws {
        let windows = WindowMapping.buildWindows(
            infos: [info(1, onScreen: true), info(2, onScreen: false), info(3, onScreen: false)],
            spaces: try listed(),
            spaceIDsForWindow: { [1: [1], 2: [1], 3: [4]][$0] ?? [] },
            frontmostPid: nil, ownPid: 9)
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        XCTAssertFalse(byID[1]!.isMinimized)
        XCTAssertTrue(byID[2]!.isMinimized, "on the shown space but not on screen")
        XCTAssertFalse(byID[3]!.isMinimized, "on a space that is not shown, so not on screen anyway")
        XCTAssertEqual(windows.map(\.state), [.shown, .minimized, .otherSpace])
    }

    func testASheetInFrontLeavesTheFocusOnItsAppsWindow() throws {
        var front = info(1, onScreen: true)
        front[kCGWindowOwnerPID as String] = 100
        let windows = WindowMapping.buildWindows(
            infos: [info(7, onScreen: true), front], spaces: try listed(), spaceIDsForWindow: { _ in [1] },
            frontmostPid: 100, focusedWindowID: 7, ownPid: 9, isHelperWindow: { id, _ in id == 7 })
        XCTAssertEqual(windows.map(\.id), [1], "the sheet is not a window of its own")
        XCTAssertEqual(windows.first?.hasFocus, true)
    }

    /// A reminder floating above the app's other windows took the focus: the app's parked main window counted as
    /// focused and its workspace came
    func testAKeyWindowOnAnotherLevelLeavesTheAppsListedWindowsWithoutTheFocus() throws {
        var reminder = info(7, onScreen: true)
        reminder[kCGWindowLayer as String] = Int(CGWindowLevelForKey(.floatingWindow))
        let windows = WindowMapping.buildWindows(
            infos: [reminder, info(1, onScreen: true)], spaces: try listed(), spaceIDsForWindow: { _ in [1] },
            frontmostPid: 100, focusedWindowID: 7, ownPid: 9)
        XCTAssertEqual(windows.map(\.id), [1], "a window floating above the others is not listed")
        XCTAssertEqual(windows.first?.hasFocus, false, "the focus is in the floating window")
    }

    func testAWindowOfAHiddenAppIsHiddenWithItNotMinimized() throws {
        let windows = WindowMapping.buildWindows(
            infos: [info(2, onScreen: false)], spaces: try listed(), spaceIDsForWindow: { _ in [1] },
            frontmostPid: nil, ownPid: 9, isHiddenApp: { $0 == 100 })
        XCTAssertEqual(windows.map(\.state), [.appHidden])
    }
}

// MARK: - Titles of windows on other spaces

final class OtherSpaceTitleLookupTests: XCTestCase {

    private func window(_ id: Int, space: Int) -> Window {
        Window(id: id, pid: id, app: "App", title: "", space: space, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
               hasFocus: false, state: .shown, isSticky: false)
    }

    func testLooksUpNothingWhereTheMenuBarShowsNoTitles() {
        let lookups = NativeManager.otherSpaceTitleLookups(
            in: [window(1, space: 2), window(2, space: 3)], visibleSpaceIDs: [1], limit: 3,
            hasTitle: { _ in false }, showsTitles: { _ in false })
        XCTAssertTrue(lookups.isEmpty)
    }

    func testLooksUpUntitledWindowsOnOtherSpacesOfDisplaysShowingTitles() {
        let lookups = NativeManager.otherSpaceTitleLookups(
            in: [window(1, space: 1), window(2, space: 2), window(3, space: 2), window(4, space: 3), window(5, space: 2)],
            visibleSpaceIDs: [1], limit: 2,
            hasTitle: { $0 == 3 }, showsTitles: { $0 == 2 })
        XCTAssertEqual(lookups.map(\.id), [2, 5])
    }
}
