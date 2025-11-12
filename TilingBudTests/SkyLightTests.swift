// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SkyLightTests.swift
//  TilingBudTests
//
//  Tests for runtime resolution of private SkyLight symbols and the resulting
//  capability statuses, including degradation when symbols are missing.
//

import XCTest
@testable import TilingBud

final class SkyLightTests: XCTestCase {

    private let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)

    /// Lookup on the real system that hides the given symbol names.
    private func systemLookup(hiding hidden: Set<String>) -> (String) -> UnsafeMutableRawPointer? {
        let handle = dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY)
        let defaultHandle = self.defaultHandle
        return { name in
            if hidden.contains(name) { return nil }
            if let handle, let address = dlsym(handle, name) { return address }
            return dlsym(defaultHandle, name)
        }
    }

    func testAllSymbolsMissingDisablesDependentCapabilities() {
        let api = SkyLightAPI(lookup: { _ in nil })
        XCTAssertNil(api.mainConnectionID)
        XCTAssertNil(api.copyManagedDisplaySpaces)

        let statuses = NativeCapabilities.evaluate(api: api)
        XCTAssertFalse(statuses[.spaceListing]?.isAvailable ?? true)
        XCTAssertFalse(statuses[.windowSpaceMapping]?.isAvailable ?? true)
        XCTAssertNotNil(statuses[.spaceListing]?.reason)
    }

    func testEveryCapabilityHasAStatus() {
        let statuses = NativeCapabilities.evaluate(api: SkyLightAPI(lookup: { _ in nil }))
        for capability in Capability.allCases {
            XCTAssertNotNil(statuses[capability], "\(capability) has no status")
        }
    }

    func testHiddenSpaceListingSymbolOnlyDisablesSpaceListing() throws {
        let hidden: Set<String> = ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"]
        let api = SkyLightAPI(lookup: systemLookup(hiding: hidden))
        try XCTSkipIf(api.mainConnectionID == nil, "SkyLight not available on this system")

        let statuses = NativeCapabilities.evaluate(api: api)
        XCTAssertFalse(statuses[.spaceListing]?.isAvailable ?? true)
        XCTAssertTrue(statuses[.windowSpaceMapping]?.isAvailable ?? false)
    }

    func testAppResponsivenessIsUnknownWithoutTheFunction() {
        XCTAssertNil(SkyLightAPI(lookup: { _ in nil }).isAppNotResponding(pid: Int(getpid())))
    }

    func testTheRunningTestHostIsNotShownAsNotResponding() throws {
        let api = SkyLightAPI(lookup: systemLookup(hiding: []))
        try XCTSkipIf(api.eventAppUnresponsiveStatus == nil, "SLSEventAppUnresponsiveStatus not available on this system")
        XCTAssertEqual(api.isAppNotResponding(pid: Int(getpid())), false)
    }

    func testCGSAliasIsUsedWhenSLSNameIsMissing() throws {
        let api = SkyLightAPI(lookup: systemLookup(hiding: ["SLSMainConnectionID"]))
        try XCTSkipIf(api.mainConnectionID == nil, "CGS alias not exported on this system")
        XCTAssertNotNil(api.mainConnectionID)
    }

    func testSystemResolvesReadPathSymbolsAndConnects() throws {
        let api = SkyLightAPI.system
        let connect = try XCTUnwrap(api.mainConnectionID, "connection function missing on this macOS")
        XCTAssertNotNil(api.copyManagedDisplaySpaces)
        XCTAssertNotNil(api.managedDisplayGetCurrentSpace)
        XCTAssertNotNil(api.copySpacesForWindows)
        XCTAssertNotNil(api.axUIElementGetWindow)
        XCTAssertGreaterThan(connect(), 0)
    }
}

final class MachOSymbolsTests: XCTestCase {

    func testFindsExportedSymbolAtSameAddressAsDlsym() throws {
        _ = dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY)
        let handle = try XCTUnwrap(dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY))
        let expected = try XCTUnwrap(dlsym(handle, "SLSMainConnectionID"))
        // Symbol table entries carry the leading underscore of C symbols
        let found = MachOSymbols.address(ofSymbol: "_SLSMainConnectionID", inImageWithSuffix: "/SkyLight")
        XCTAssertEqual(found, expected)
    }

    func testUnknownSymbolReturnsNil() {
        XCTAssertNil(MachOSymbols.address(ofSymbol: "_definitely_not_a_symbol", inImageWithSuffix: "/SkyLight"))
    }

    func testUnknownImageReturnsNil() {
        XCTAssertNil(MachOSymbols.address(ofSymbol: "_SLSMainConnectionID", inImageWithSuffix: "/NoSuchImage"))
    }

    func testSystemResolvesNonExportedBridgedPerformFunction() throws {
        let api = SkyLightAPI.system
        XCTAssertNotNil(
            api.performAsyncBridgedOperation,
            "bridged-move perform function not found in SkyLight on this macOS build")
    }

    func testBridgedMoveOperationClassExists() {
        XCTAssertNotNil(NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"))
    }
}
