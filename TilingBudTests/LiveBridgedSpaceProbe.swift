// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveBridgedSpaceProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_BRIDGED=read): tries SkyLight's bridged space operations from this process.
//  yabai uses only the window move of this family; "read" only asks the window server and changes nothing. Moving a
//  space to another display is the live test TILINGBUD_LIVE_SPACE_TO_DISPLAY in SpaceEditingTests.swift.
//

import XCTest
import ObjectiveC
@testable import TilingBud

@MainActor
final class LiveBridgedSpaceProbe: XCTestCase {

    private typealias PerformSynchronous = @convention(c) (UnsafeRawPointer) -> Unmanaged<AnyObject>?
    private typealias InitWithIdentifier = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias PlainInit = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias UInt64Getter = @convention(c) (AnyObject, Selector) -> UInt64

    private static let synchronousPerformSymbol =
        "__ZL54_SLSPerformSynchronousBridgedWindowManagementOperationP46SLSSynchronousBridgedWindowManagementOperation"

    private func implementation<T>(_ object: AnyObject, _ selectorName: String, as type: T.Type) -> T? {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(object_getClass(object), selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    /// A new, initialized operation of the class, or nil when the class or initializer is missing
    private func operation(_ className: String, displayIdentifier: String?) -> AnyObject? {
        guard let operationClass = NSClassFromString(className) as? NSObject.Type else { return nil }
        let allocated = operationClass.perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
        if let displayIdentifier {
            let initializer = implementation(allocated, "initWithDisplayIdentifier:", as: InitWithIdentifier.self)
            return initializer?(allocated, NSSelectorFromString("initWithDisplayIdentifier:"), displayIdentifier as NSString)?.takeRetainedValue()
        }
        let initializer = implementation(allocated, "init", as: PlainInit.self)
        return initializer?(allocated, NSSelectorFromString("init"))?.takeRetainedValue()
    }

    /// The UInt64 property of a result object, e.g. `spaceID`
    private func value(_ result: AnyObject?, _ property: String) -> String {
        guard let result else { return "no result" }
        guard let getter = implementation(result, property, as: UInt64Getter.self) else {
            return "\(NSStringFromClass(type(of: result))) without \(property)"
        }
        return "\(getter(result, NSSelectorFromString(property)))"
    }

    func testReadTheCurrentSpaceThroughTheBridge() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_BRIDGED"] == "read",
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_BRIDGED=read (reads only)")
        let snapshot = try await NativeManager().querySnapshot()
        let shown = try XCTUnwrap(snapshot.spaces.first { $0.isVisible && $0.display == 1 })
        let display = try XCTUnwrap(shown.displayIdentifier)
        let perform = MachOSymbols.address(ofSymbol: Self.synchronousPerformSymbol, inImageWithSuffix: "/SkyLight")
            .map { unsafeBitCast($0, to: PerformSynchronous.self) }

        var lines = ["main display \(display): shown space \(shown.id) (SLSManagedDisplayGetCurrentSpace)",
                     "synchronous perform function: \(perform == nil ? "not found" : "found")"]
        let reads: [(className: String, display: String?, property: String)] = [
            ("SLSBridgedManagedDisplayGetCurrentSpaceOperation", display, "spaceID"),
            ("SLSBridgedGetSpaceManagementModeOperation", nil, "spaceManagementMode"),
        ]
        for read in reads {
            guard let operation = operation(read.className, displayIdentifier: read.display) else {
                lines.append("\(read.className): cannot be created"); continue
            }
            let bridged = perform?(UnsafeRawPointer(Unmanaged.passUnretained(operation).toOpaque()))?.takeUnretainedValue()
            let fallback = implementation(operation, "invokeFallback", as: ObjectGetter.self)?(operation, NSSelectorFromString("invokeFallback"))?
                .takeUnretainedValue()
            lines.append("\(read.className): through the bridge \(read.property) = \(value(bridged, read.property)), "
                         + "fallback in this process \(read.property) = \(value(fallback, read.property))")
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_bridged_read.txt")
    }
}
