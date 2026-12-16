// SPDX-License-Identifier: GPL-3.0-or-later
//
//  RuledOutProbes.swift
//  TilingBudTests
//
//  Opt-in probes (TEST_RUNNER_TILINGBUD_LIVE_PROBE_<NAME>=1, run by `just live`) that repeat the measured paths of the
//  "Ruled out" and "Leads" tables in docs/macos-compatibility.md on the running system. A ruled-out
//  feature passes while every path stays without effect and fails when one works, asking to re-evaluate the feature;
//  a lead passes while its path works, and a feature ruled out from a version on is a lead on earlier versions. Each
//  probe restores what it changed, reads the state back and writes one line per path to
//  /tmp/tilingbud_probe_<name>.txt. The private calls here are probe-only: the app does not make them.
//

import XCTest
import AppKit
import ObjectiveC
import ScreenCaptureKit
@testable import TilingBud

/// What a probe found out
enum ProbeOutcome: Equatable {
    /// Every measured path of a ruled-out feature is still without effect
    case stillImpossible
    /// A path of a ruled-out feature now has the wanted effect
    case worksNow(path: String)
    /// The path of a lead still works
    case stillWorks
    /// The path of a lead stopped working
    case stoppedWorking(path: String)
    /// The probe could not decide (missing display, window or permission)
    case undecided(reason: String)

    /// How the test reports the outcome
    enum Judgement: Equatable {
        case pass
        case fail(String)
        case skip(String)
    }

    func judgement(feature: String, build: String) -> Judgement {
        switch self {
        case .stillImpossible, .stillWorks:
            return .pass
        case .worksNow(let path):
            return .fail("\(feature): \(path) works on \(build), re-evaluate the feature")
        case .stoppedWorking(let path):
            return .fail("\(feature): \(path) stopped working on \(build), update the lead")
        case .undecided(let reason):
            return .skip(reason)
        }
    }

    /// The outcome of a ruled-out feature from the result of each path (true: the path had the wanted effect)
    static func ruledOut(_ paths: [(name: String, worked: Bool)]) -> ProbeOutcome {
        paths.first(where: \.worked).map { .worksNow(path: $0.name) } ?? .stillImpossible
    }

    /// The outcome of a feature ruled out from `version` on: on an earlier version its paths are still a lead there
    static func ruledOut(_ paths: [(name: String, worked: Bool)], from version: MacOSVersion,
                         on running: MacOSVersion = .current) -> ProbeOutcome {
        guard running < version else { return ruledOut(paths) }
        return paths.first(where: { !$0.worked }).map { .stoppedWorking(path: $0.name) } ?? .stillWorks
    }
}

/// Runs the outcome mapping without touching the desktop
final class ProbeOutcomeTests: XCTestCase {
    func testOutcomesMapToPassFailAndSkip() {
        let build = "27.0.1 (26A434)"
        XCTAssertEqual(ProbeOutcome.stillImpossible.judgement(feature: "always on top", build: build), .pass)
        XCTAssertEqual(ProbeOutcome.stillWorks.judgement(feature: "lead", build: build), .pass)
        XCTAssertEqual(ProbeOutcome.worksNow(path: "window level call").judgement(feature: "always on top", build: build),
                       .fail("always on top: window level call works on 27.0.1 (26A434), re-evaluate the feature"))
        XCTAssertEqual(ProbeOutcome.stoppedWorking(path: "add to space").judgement(feature: "on all spaces", build: build),
                       .fail("on all spaces: add to space stopped working on 27.0.1 (26A434), update the lead"))
        XCTAssertEqual(ProbeOutcome.undecided(reason: "needs a second display").judgement(feature: "x", build: build),
                       .skip("needs a second display"))
    }

    func testTheFirstWorkingPathDecidesARuledOutFeature() {
        XCTAssertEqual(ProbeOutcome.ruledOut([("a", false), ("b", false)]), .stillImpossible)
        XCTAssertEqual(ProbeOutcome.ruledOut([("a", false), ("b", true), ("c", true)]), .worksNow(path: "b"))
    }

    /// Ruled out from 27.3 on: on 27.2.1 the bridge still removed a desktop, which is no reason to re-evaluate
    func testAFeatureRuledOutFromAVersionIsALeadBeforeIt() {
        let ruledOutFrom = MacOSVersion(major: 27, minor: 3)
        let before = MacOSVersion(major: 27, minor: 2, patch: 1)
        XCTAssertEqual(ProbeOutcome.ruledOut([("bridge", true)], from: ruledOutFrom, on: before), .stillWorks)
        XCTAssertEqual(ProbeOutcome.ruledOut([("bridge", false)], from: ruledOutFrom, on: before), .stoppedWorking(path: "bridge"))
        XCTAssertEqual(ProbeOutcome.ruledOut([("bridge", false)], from: ruledOutFrom, on: ruledOutFrom), .stillImpossible)
        XCTAssertEqual(ProbeOutcome.ruledOut([("bridge", true)], from: ruledOutFrom, on: ruledOutFrom), .worksNow(path: "bridge"))
    }
}

@MainActor
final class RuledOutProbes: XCTestCase {

    // MARK: - Harness

    private var lines: [String] = []

    /// From this version on WindowManager rejects the bridged operations of other apps; before it they are leads
    private static let bridgeRuledOut = MacOSVersion(major: 27, minor: 3)

    /// Runs one probe behind its opt-in variable (`TILINGBUD_LIVE_PROBE_<NAME>`, named in full so `just live-tests`
    /// finds it), writes its report to /tmp/tilingbud_probe_<name>.txt and turns the outcome into pass, failure or skip
    private func probe(_ variable: String, feature: String, _ body: () async throws -> ProbeOutcome) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[variable] == "1", "opt in with TEST_RUNNER_\(variable)=1")
        lines = []
        let outcome = try await body()
        lines.append("outcome: \(outcome)")
        let name = variable.replacingOccurrences(of: "TILINGBUD_LIVE_PROBE_", with: "").lowercased()
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_probe_\(name).txt")
        switch outcome.judgement(feature: feature, build: MacOSVersion.current.description) {
        case .pass: break
        case .fail(let message): XCTFail(message)
        case .skip(let reason): throw XCTSkip(reason)
        }
    }

    // MARK: - Window server access (probe-only private calls)

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetWindowLevel = @convention(c) (Int32, UInt32, Int32) -> Int32
    private typealias GetWindowLevel = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias OrderWindow = @convention(c) (Int32, UInt32, Int32, UInt32) -> Int32
    private typealias SetUniversalOwner = @convention(c) (Int32) -> Int32
    private typealias WindowsAndSpaces = @convention(c) (Int32, CFArray, CFArray) -> Void
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let skyLight = dlopen(SkyLightAPI.frameworkPath, RTLD_LAZY)

    private func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let skyLight = Self.skyLight, let address = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(address, to: type)
    }

    private var connection: Int32? { function("SLSMainConnectionID", as: MainConnection.self)?() }

    /// The newest instance of an app (the one `just live` started), so the user's own windows stay untouched
    private func newestInstance(of app: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications
            .filter { $0.localizedName == app }
            .max { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
    }

    /// The largest normal on-screen window of a process
    private func window(ofProcess pid: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            .max { area($0) < area($1) }
            .flatMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }

    private func area(_ info: [String: Any]) -> Double {
        let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
    }

    private func listed(_ window: CGWindowID) -> [String: Any]? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first
    }

    /// The window's layer as the public window list reports it
    private func listedLayer(_ window: CGWindowID) -> Int? { listed(window)?[kCGWindowLayer as String] as? Int }

    private func listedOrigin(_ window: CGWindowID) -> CGPoint? {
        guard let bounds = listed(window)?[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return CGPoint(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0)
    }

    /// Whether the window is the frontmost normal window on screen
    private func isFrontmost(_ window: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let front = list.first { $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? pid_t != ownPid }
        return front?[kCGWindowNumber as String] as? CGWindowID == window
    }

    /// The window of the newest Activity Monitor instance, behind the frontmost window of another app
    private func foreignWindowBehindAnother() async -> (window: CGWindowID, app: NSRunningApplication)? {
        guard let app = newestInstance(of: "Activity Monitor"), let window = self.window(ofProcess: app.processIdentifier) else { return nil }
        if isFrontmost(window), let other = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier != app.processIdentifier && $0.activationPolicy == .regular && self.window(ofProcess: $0.processIdentifier) != nil
        }) {
            other.activate()
            try? await Task.sleep(for: .milliseconds(500))
        }
        return isFrontmost(window) ? nil : (window, app)
    }

    // MARK: - Bridged window proxy (`SLSWMBridgedWindow`)

    private typealias PlainInit = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias InitWithWindow = @convention(c) (AnyObject, Selector, UInt32) -> Unmanaged<AnyObject>?
    private typealias IntegerSetter = @convention(c) (AnyObject, Selector, Int) -> Void
    /// `orderWindow:relativeToID:relativeTo:orderGroup:`, argument types read on 27.0.1: int, unsigned int, object, BOOL
    private typealias OrderProxy = @convention(c) (AnyObject, Selector, Int32, UInt32, AnyObject?, Bool) -> Void
    private typealias ObjectAndInteger = @convention(c) (AnyObject, Selector, AnyObject, Int) -> Void
    private typealias ObjectArgument = @convention(c) (AnyObject, Selector, AnyObject) -> Void

    /// The Objective-C type encoding of a method's arguments (after self and _cmd), or nil when it is missing
    private func argumentTypes(_ object: AnyObject, _ selectorName: String) -> [String]? {
        guard let method = class_getInstanceMethod(object_getClass(object), NSSelectorFromString(selectorName)) else { return nil }
        let count = method_getNumberOfArguments(method)
        return (2..<count).map { index in
            guard let type = method_copyArgumentType(method, index) else { return "?" }
            defer { free(type) }
            return String(cString: type)
        }
    }

    /// Integer types the probes pass in a register; anything else (structs, floats) is not called
    private static let integerTypes: Set<String> = ["c", "C", "s", "S", "i", "I", "l", "L", "q", "Q", "B"]

    private func implementation<T>(_ object: AnyObject, _ selectorName: String, as type: T.Type) -> T? {
        guard let method = class_getInstanceMethod(object_getClass(object), NSSelectorFromString(selectorName)) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: type)
    }

    /// A proxy for a window, or nil with the reason in the report
    private func bridgedWindow(_ window: CGWindowID) -> AnyObject? {
        guard let proxyClass = NSClassFromString("SLSWMBridgedWindow") as? NSObject.Type else {
            lines.append("SLSWMBridgedWindow: class missing"); return nil
        }
        let allocated = proxyClass.perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
        guard let types = argumentTypes(allocated, "initWithWindowID:"), types.count == 1, Self.integerTypes.contains(types[0]),
              let initializer = implementation(allocated, "initWithWindowID:", as: InitWithWindow.self) else {
            lines.append("SLSWMBridgedWindow initWithWindowID:: missing or unexpected argument types \(argumentTypes(allocated, "initWithWindowID:") ?? [])")
            return nil
        }
        return initializer(allocated, NSSelectorFromString("initWithWindowID:"), window)?.takeRetainedValue()
    }

    /// Calls an integer-only selector of the proxy after checking its argument types
    private func callIntegers(_ proxy: AnyObject, _ selectorName: String, _ arguments: [Int]) -> Bool {
        guard let types = argumentTypes(proxy, selectorName), types.count == arguments.count,
              types.allSatisfy(Self.integerTypes.contains) else {
            lines.append("\(selectorName): missing or unexpected argument types \(argumentTypes(proxy, selectorName) ?? [])")
            return false
        }
        let selector = NSSelectorFromString(selectorName)
        guard arguments.count == 1 else { return false }
        implementation(proxy, selectorName, as: IntegerSetter.self)?(proxy, selector, arguments[0])
        return true
    }

    /// Orders the proxy's window above (1) or below (-1) all others (relative to no window), after checking the
    /// argument types
    private func orderAbove(_ proxy: AnyObject, mode: Int32 = 1) -> Bool {
        let selectorName = "orderWindow:relativeToID:relativeTo:orderGroup:"
        guard let types = argumentTypes(proxy, selectorName), types.count == 4,
              Self.integerTypes.contains(types[0]), Self.integerTypes.contains(types[1]), types[2] == "@", types[3] == "B",
              let order = implementation(proxy, selectorName, as: OrderProxy.self) else {
            lines.append("\(selectorName): missing or unexpected argument types \(argumentTypes(proxy, selectorName) ?? [])")
            return false
        }
        order(proxy, NSSelectorFromString(selectorName), mode, 0, nil, false)
        return true
    }

    // MARK: - Bridged window-management operations (`SLSBridged…Operation`)

    private typealias PerformSynchronous = @convention(c) (UnsafeRawPointer) -> Unmanaged<AnyObject>?
    private typealias InitWithSpace = @convention(c) (AnyObject, Selector, UInt64) -> Unmanaged<AnyObject>?
    private typealias InitWithDisplayAndSpace = @convention(c) (AnyObject, Selector, NSString, UInt64) -> Unmanaged<AnyObject>?
    private typealias InitWithWindowsAndSpaces = @convention(c) (AnyObject, Selector, NSArray, NSArray) -> Unmanaged<AnyObject>?
    private typealias InitWithOptionsAndValues = @convention(c) (AnyObject, Selector, UInt32, NSDictionary) -> Unmanaged<AnyObject>?
    private typealias UInt64Getter = @convention(c) (AnyObject, Selector) -> UInt64

    private static let synchronousPerformSymbol =
        "__ZL54_SLSPerformSynchronousBridgedWindowManagementOperationP46SLSSynchronousBridgedWindowManagementOperation"

    /// An allocated operation of the class and the implementation of its initializer, or nil with the reason in the report
    private func bridgedOperation<T>(_ className: String, _ initializer: String, as type: T.Type) -> (AnyObject, T)? {
        guard let operationClass = NSClassFromString(className) as? NSObject.Type else {
            lines.append("\(className): class missing"); return nil
        }
        let allocated = operationClass.perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
        guard let implementation = implementation(allocated, initializer, as: type) else {
            lines.append("\(className) \(initializer): missing"); return nil
        }
        return (allocated, implementation)
    }

    /// Hands an initialized operation to the window server, which runs it asynchronously
    private func performAsynchronously(_ operation: AnyObject?) -> Bool {
        guard let operation, let perform = SkyLightAPI.system.performAsyncBridgedOperation else { return false }
        perform(UnsafeRawPointer(Unmanaged.passUnretained(operation).toOpaque()))
        return true
    }

    /// Runs an initialized operation and returns its result object
    private func performSynchronously(_ operation: AnyObject?) -> AnyObject? {
        guard let operation,
              let address = MachOSymbols.address(ofSymbol: Self.synchronousPerformSymbol, inImageWithSuffix: "/SkyLight") else { return nil }
        let perform = unsafeBitCast(address, to: PerformSynchronous.self)
        return perform(UnsafeRawPointer(Unmanaged.passUnretained(operation).toOpaque()))?.takeUnretainedValue()
    }

    /// Removes a space through the bridge (asynchronous)
    private func destroySpaceThroughTheBridge(_ id: Int) -> Bool {
        guard let (allocated, initialize) = bridgedOperation("SLSBridgedSpaceDestroyOperation", "initWithSpaceID:", as: InitWithSpace.self) else {
            return false
        }
        return performAsynchronously(initialize(allocated, NSSelectorFromString("initWithSpaceID:"), UInt64(id))?.takeRetainedValue())
    }

    /// Shows a space on its display through the bridge (asynchronous)
    private func showSpaceThroughTheBridge(_ id: Int, onDisplay display: String) -> Bool {
        let initializer = "initWithDisplayIdentifier:spaceID:"
        guard let (allocated, initialize) = bridgedOperation("SLSBridgedManagedDisplaySetCurrentSpaceOperation", initializer,
                                                            as: InitWithDisplayAndSpace.self) else { return false }
        return performAsynchronously(initialize(allocated, NSSelectorFromString(initializer), display as NSString, UInt64(id))?.takeRetainedValue())
    }

    /// Adds (or removes) windows to (from) spaces through the bridge (asynchronous)
    private func changeSpacesThroughTheBridge(_ className: String, windows: [CGWindowID], spaces: [Int]) -> Bool {
        let initializer = "initWithWindows:spaces:"
        guard let (allocated, initialize) = bridgedOperation(className, initializer, as: InitWithWindowsAndSpaces.self) else { return false }
        let operation = initialize(allocated, NSSelectorFromString(initializer), windows.map { NSNumber(value: Int32($0)) } as NSArray,
                                   spaces.map { NSNumber(value: UInt64($0)) } as NSArray)?.takeRetainedValue()
        return performAsynchronously(operation)
    }

    // MARK: - Probes of ruled-out features

    /// Always on top of another app's window: each path raises the level or order of Activity Monitor's window while
    /// another app's window is in front; the public window list decides, the level is set back afterwards
    func testAlwaysOnTopOfAnotherAppsWindow() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_ALWAYS_ON_TOP", feature: "always on top of another app's window") {
            guard let connection else { return .undecided(reason: "SLSMainConnectionID missing") }
            guard let window = await foreignWindowBehindAnother()?.window else {
                return .undecided(reason: "no Activity Monitor window behind another app's window (just live starts one)")
            }
            let levelBefore = listedLayer(window) ?? 0
            var paths: [(name: String, worked: Bool)] = []
            defer {
                _ = function("SLSSetWindowLevel", as: SetWindowLevel.self)?(connection, window, Int32(levelBefore))
            }

            if let setLevel = function("SLSSetWindowLevel", as: SetWindowLevel.self) {
                let result = setLevel(connection, window, 3)
                var readBack: Int32 = 0
                _ = function("SLSGetWindowLevel", as: GetWindowLevel.self)?(connection, window, &readBack)
                let worked = (listedLayer(window) ?? 0) != levelBefore
                lines.append("SLSSetWindowLevel 3: result \(result), SLSGetWindowLevel \(readBack), window list layer \(listedLayer(window) ?? -1)")
                paths.append(("window level call", worked))
            } else { lines.append("SLSSetWindowLevel: missing") }

            if let order = function("SLSOrderWindow", as: OrderWindow.self) {
                let result = order(connection, window, 1, 0)
                try? await Task.sleep(for: .milliseconds(200))
                lines.append("SLSOrderWindow above: result \(result), frontmost afterwards \(isFrontmost(window))")
                paths.append(("window order call", isFrontmost(window)))
            } else { lines.append("SLSOrderWindow: missing") }

            if let proxy = bridgedWindow(window) {
                if callIntegers(proxy, "setWindowLevel:", [3]) {
                    try? await Task.sleep(for: .milliseconds(200))
                    lines.append("SLSWMBridgedWindow setWindowLevel: 3: window list layer \(listedLayer(window) ?? -1)")
                    paths.append(("bridged window proxy level", (listedLayer(window) ?? 0) != levelBefore))
                }
                if orderAbove(proxy) {
                    try? await Task.sleep(for: .milliseconds(200))
                    lines.append("SLSWMBridgedWindow orderWindow: above: frontmost afterwards \(isFrontmost(window))")
                    paths.append(("bridged window proxy order", isFrontmost(window)))
                }
            }

            if let universalOwner = function("SLSSetUniversalOwner", as: SetUniversalOwner.self) {
                let result = universalOwner(connection)
                lines.append("SLSSetUniversalOwner: result \(result)")
                paths.append(("universal owner role", result == 0))
            } else { lines.append("SLSSetUniversalOwner: missing") }

            return ProbeOutcome.ruledOut(paths)
        }
        if let app = newestInstance(of: "Activity Monitor"), let probed = self.window(ofProcess: app.processIdentifier) {
            XCTAssertEqual(listedLayer(probed), 0, "the probe left Activity Monitor's window at another level")
        }
    }

    /// Space switch without the slide: a swipe jump there and back while a window of the shown space is sampled; the
    /// switch counts as instant only when both directions show no position in between
    func testSpaceSwitchWithoutSlide() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_INSTANT_SWITCH", feature: "space switch without the slide") {
            let manager = NativeManager()
            let driver = SystemSpaceSwitchDriver()
            let snapshot = try await manager.querySnapshot()
            guard let origin = snapshot.spaces.first(where: { $0.isVisible && $0.display == 1 }) else {
                return .undecided(reason: "no shown space on the main display")
            }
            let spaces = snapshot.regularSpaces(onDisplay: 1)
            guard let from = spaces.firstIndex(where: { $0.id == origin.id }) else { return .undecided(reason: "shown space is not a desktop") }
            let offset = spaces.indices.contains(from + 3) ? 3 : (from >= 3 ? -3 : (spaces.indices.contains(from + 1) ? 1 : -1))
            guard spaces.indices.contains(from + offset) else { return .undecided(reason: "needs a second desktop") }

            var instantRuns = 0
            for (direction, goal) in [(offset > 0 ? SwipeDirection.right : .left, spaces[from + offset]),
                                      (offset > 0 ? SwipeDirection.left : .right, origin)] {
                let sampled = try await manager.querySnapshot().windows.first { !$0.isSticky && $0.space != goal.id && !$0.isMinimized }
                let start = Date()
                _ = await driver.postSwipe(direction: direction, steps: abs(offset), invertDirection: false)
                var positions: [CGFloat] = []
                var shownAfter: Double?
                while Date().timeIntervalSince(start) < 1.5 {
                    if let sampled, let origin = listedOrigin(CGWindowID(sampled.id)) { positions.append(origin.x) }
                    if shownAfter == nil, try await manager.querySnapshot().spaces.first(where: { $0.isVisible && $0.display == 1 })?.id == goal.id {
                        shownAfter = Date().timeIntervalSince(start)
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
                let between = positions.filter { abs($0 - (positions.first ?? 0)) > 1 && abs($0 - (positions.last ?? 0)) > 1 }
                lines.append("to space \(goal.index): shown after \(shownAfter.map { String(format: "%.3f s", $0) } ?? "-"), "
                             + "\(between.count) positions in between")
                if shownAfter != nil, between.isEmpty, sampled != nil { instantRuns += 1 }
            }
            return instantRuns == 2 ? .worksNow(path: "Dock swipe without slide") : .stillImpossible
        }
    }

    /// Creating a desktop without Mission Control: `SLSBridgedSpaceCreateOperation` (options 1, no values) run
    /// synchronously; the space it returns counts only when it is listed as a desktop. Removed again through the bridge
    func testCreatingADesktopWithoutMissionControl() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_SPACE_CREATE", feature: "creating a desktop without Mission Control") {
            let manager = NativeManager()
            let before = try await manager.querySnapshot().spaces.map(\.id)
            guard let (allocated, initialize) = bridgedOperation("SLSBridgedSpaceCreateOperation", "initWithOptions:values:",
                                                                as: InitWithOptionsAndValues.self) else {
                return .undecided(reason: "SLSBridgedSpaceCreateOperation missing")
            }
            let result = performSynchronously(initialize(allocated, NSSelectorFromString("initWithOptions:values:"), 1, [:] as NSDictionary)?
                .takeRetainedValue())
            guard let result, let getter = implementation(result, "spaceID", as: UInt64Getter.self) else {
                return .undecided(reason: "no result with a space ID")
            }
            let created = Int(getter(result, NSSelectorFromString("spaceID")))
            try await Task.sleep(for: .seconds(1))
            let listed = try await manager.querySnapshot().spaces.contains { $0.id == created }
            lines.append("desktops before \(before.count); created space \(created), listed as a desktop: \(listed)")
            if created != 0 {
                _ = destroySpaceThroughTheBridge(created)
                try await Task.sleep(for: .seconds(1))
            }
            return ProbeOutcome.ruledOut([("bridged space create", listed)])
        }
    }

    /// Embedding another app's window: Activity Monitor's window as child of an own window through the bridged proxy;
    /// moving the parent by 80 pt shows whether the child follows
    func testEmbeddingAnotherAppsWindow() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_EMBED_WINDOW", feature: "embedding another app's window") {
            guard let app = newestInstance(of: "Activity Monitor"), let child = self.window(ofProcess: app.processIdentifier),
                  let childBefore = listedOrigin(child) else {
                return .undecided(reason: "no Activity Monitor window (just live starts one)")
            }
            let parent = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            parent.orderFront(nil)
            defer { parent.close() }
            try? await Task.sleep(for: .milliseconds(300))

            guard let parentProxy = bridgedWindow(CGWindowID(parent.windowNumber)), let childProxy = bridgedWindow(child) else {
                return .undecided(reason: "SLSWMBridgedWindow cannot be built")
            }
            guard let types = argumentTypes(parentProxy, "addChildWindow:ordered:"), types.count == 2, types[0] == "@",
                  Self.integerTypes.contains(types[1]),
                  let addChild = implementation(parentProxy, "addChildWindow:ordered:", as: ObjectAndInteger.self) else {
                lines.append("addChildWindow:ordered:: missing or unexpected argument types \(argumentTypes(parentProxy, "addChildWindow:ordered:") ?? [])")
                return .undecided(reason: "addChildWindow:ordered: has an unexpected signature")
            }
            addChild(parentProxy, NSSelectorFromString("addChildWindow:ordered:"), childProxy, 1)
            defer {
                implementation(parentProxy, "removeChildWindow:", as: ObjectArgument.self)?(parentProxy, NSSelectorFromString("removeChildWindow:"), childProxy)
            }
            parent.setFrameOrigin(NSPoint(x: parent.frame.origin.x + 80, y: parent.frame.origin.y))
            try? await Task.sleep(for: .milliseconds(400))
            let childAfter = listedOrigin(child) ?? childBefore
            let followed = abs(childAfter.x - childBefore.x - 80) < 3
            lines.append("parent moved 80 pt: child x \(Int(childBefore.x)) -> \(Int(childAfter.x))")
            if followed {
                parent.setFrameOrigin(NSPoint(x: parent.frame.origin.x - 80, y: parent.frame.origin.y))
                try? await Task.sleep(for: .milliseconds(400))
            }
            return ProbeOutcome.ruledOut([("bridged proxy addChildWindow:ordered:", followed)])
        }
    }

    // MARK: - Probes of leads and of former leads

    /// "On all spaces" per window (ruled out: the call adds another app's window only to a space this process
    /// created, not to a desktop): Activity Monitor's window is added to a second desktop with `SLSAddWindowsToSpaces`,
    /// read with `SLSCopySpacesForWindows` and removed again
    func testAddingAnotherAppsWindowToADesktop() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_WINDOW_ALL_SPACES", feature: "on all spaces per window") {
            guard let connection, let add = function("SLSAddWindowsToSpaces", as: WindowsAndSpaces.self),
                  let remove = function("SLSRemoveWindowsFromSpaces", as: WindowsAndSpaces.self),
                  let copySpaces = function("SLSCopySpacesForWindows", as: CopySpacesForWindows.self) else {
                return .undecided(reason: "SLSAddWindowsToSpaces, SLSRemoveWindowsFromSpaces or SLSCopySpacesForWindows missing")
            }
            guard let app = newestInstance(of: "Activity Monitor"), let window = self.window(ofProcess: app.processIdentifier) else {
                return .undecided(reason: "no Activity Monitor window (just live starts one)")
            }
            let windows = [NSNumber(value: window)] as CFArray
            func spaces() -> Set<Int> { Set((copySpaces(connection, 7, windows)?.takeRetainedValue() as? [Int]) ?? []) }

            let before = spaces()
            let snapshot = try await NativeManager().querySnapshot()
            guard let target = snapshot.spaces.first(where: { $0.type != .fullscreen && !before.contains($0.id) }) else {
                return .undecided(reason: "needs a second desktop")
            }
            let targets = [NSNumber(value: target.id)] as CFArray
            add(connection, windows, targets)
            let added = spaces()
            remove(connection, windows, targets)
            let restored = spaces()
            lines.append("spaces before \(before.sorted()), after adding \(target.id): \(added.sorted()), after removing: \(restored.sorted())")

            _ = changeSpacesThroughTheBridge("SLSBridgedAddWindowsToSpacesOperation", windows: [window], spaces: [target.id])
            try await Task.sleep(for: .seconds(1))
            let addedThroughTheBridge = spaces()
            _ = changeSpacesThroughTheBridge("SLSBridgedRemoveWindowsFromSpacesOperation", windows: [window], spaces: [target.id])
            try await Task.sleep(for: .seconds(1))
            let restoredThroughTheBridge = spaces()
            lines.append("bridged: after adding \(target.id): \(addedThroughTheBridge.sorted()), after removing: \(restoredThroughTheBridge.sorted())")
            XCTAssertEqual(restored, before, "the probe left Activity Monitor's window on space \(target.id)")
            XCTAssertEqual(restoredThroughTheBridge, before, "the probe left Activity Monitor's window on space \(target.id)")
            return ProbeOutcome.ruledOut([("SLSAddWindowsToSpaces to a desktop", added == before.union([target.id])),
                                          ("bridged add windows to spaces", addedThroughTheBridge == before.union([target.id]))])
        }
    }

    /// Reordering desktops without Mission Control: the bridged space move puts a hidden desktop of the main display one
    /// position later on the same display and back. A lead until 27.3 (26C5056a), where it had no effect: ruled out
    /// since, the probe fails when it works again there
    func testReorderingDesktopsThroughTheBridge() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_SPACE_REORDER", feature: "reordering desktops through the bridge") {
            let manager = NativeManager()
            let desktops = try await manager.querySnapshot().regularSpaces(onDisplay: 1)
            guard let from = desktops.indices.dropLast().first(where: { !desktops[$0].isVisible }),
                  let display = desktops[from].displayIdentifier else {
                return .undecided(reason: "needs a hidden desktop that is not the last one on the main display")
            }
            let space = desktops[from].id
            _ = SkyLightAPI.system.performBridgedSpaceMove(spaceID: space, toDisplay: display, index: from + 1)
            try await Task.sleep(for: .seconds(1))
            let moved = try await manager.querySnapshot().regularSpaces(onDisplay: 1).map { $0.id }
            _ = SkyLightAPI.system.performBridgedSpaceMove(spaceID: space, toDisplay: display, index: from)
            try await Task.sleep(for: .seconds(1))
            let restored = try await manager.querySnapshot().regularSpaces(onDisplay: 1).map { $0.id }
            lines.append("order \(desktops.map(\.id)); space \(space) to position \(from + 2): \(moved); back: \(restored)")
            XCTAssertEqual(restored, desktops.map(\.id), "the probe left the desktops in another order")
            return .ruledOut([("bridged space move on the same display", moved.firstIndex(of: space) == from + 1)], from: Self.bridgeRuledOut)
        }
    }

    /// Switching spaces through the bridge (a fallback should the Dock swipe stop working): the main display shows its
    /// next desktop through `SLSBridgedManagedDisplaySetCurrentSpaceOperation` and the former one again. A lead until
    /// 27.3 (26C5056a), where the next desktop was not shown: ruled out since, the probe fails when it works again there
    func testSwitchingSpacesThroughTheBridge() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_BRIDGED_SWITCH", feature: "switching spaces through the bridge") {
            let manager = NativeManager()
            let desktops = try await manager.querySnapshot().regularSpaces(onDisplay: 1)
            guard let from = desktops.firstIndex(where: \.isVisible), let display = desktops[from].displayIdentifier, desktops.count > 1 else {
                return .undecided(reason: "needs two desktops on the main display")
            }
            let target = desktops[from + 1 < desktops.count ? from + 1 : from - 1]
            var shown: [Bool] = []
            for goal in [target, desktops[from]] {
                _ = showSpaceThroughTheBridge(goal.id, onDisplay: display)
                let start = Date()
                var arrived = false
                while !arrived, Date().timeIntervalSince(start) < 1.5 {
                    try await Task.sleep(for: .milliseconds(20))
                    arrived = try await manager.querySnapshot().regularSpaces(onDisplay: 1).first(where: { $0.isVisible })?.id == goal.id
                }
                lines.append("to space \(goal.index): \(arrived ? String(format: "shown after %.3f s", Date().timeIntervalSince(start)) : "not shown")")
                shown.append(arrived)
            }
            return .ruledOut([("bridged set current space", shown.first == true)], from: Self.bridgeRuledOut)
        }
    }

    /// Removing a desktop without Mission Control: a desktop added through Mission Control (the app's way) is removed
    /// with `SLSBridgedSpaceDestroyOperation`; Mission Control removes it if the bridge did not. A lead until 27.3
    /// (26C5056a), where the desktop stayed: ruled out since, the probe fails when it works again there
    func testRemovingADesktopThroughTheBridge() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_SPACE_DESTROY", feature: "removing a desktop through the bridge") {
            guard AXIsProcessTrusted() else { return .undecided(reason: "no Accessibility access (adding the desktop needs Mission Control)") }
            // A Mission Control failure kept in the test host's standard defaults would switch space editing off in the app
            let suite = "TilingBudProbeSpaceDestroy-\(UUID().uuidString)"
            guard let failures = UserDefaults(suiteName: suite) else { return .undecided(reason: "no defaults suite") }
            defer { failures.removePersistentDomain(forName: suite) }
            let manager = NativeManager(spaceEditingRecord: failures)
            let added = try await manager.createSpace(onDisplay: nil)
            _ = destroySpaceThroughTheBridge(added)
            try await Task.sleep(for: .seconds(1.5))
            let removed = try await !manager.querySnapshot().spaces.contains { $0.id == added }
            lines.append("desktop \(added) added through Mission Control, removed through the bridge: \(removed)")
            if !removed { try await manager.destroySpace(id: added) }
            return .ruledOut([("bridged space destroy", removed)], from: Self.bridgeRuledOut)
        }
    }
}

// MARK: - Probes of window server behavior (positions in one transaction, update freeze, window IDs, events)

/// Events the window server sent to this process while the events probe ran
private let probeEventsLock = NSLock()
nonisolated(unsafe) private var probeEvents: [(event: UInt32, bytes: [UInt8])] = []

private let probeEventCallback: @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void = {
    event, data, length, _, _ in
    let bytes = data.map { Array(UnsafeRawBufferPointer(start: $0, count: max(0, length))) } ?? []
    probeEventsLock.withLock { probeEvents.append((event, bytes)) }
}

extension RuledOutProbes {

    private typealias TransactionCreate = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private typealias TransactionMoveWindow = @convention(c) (CFTypeRef, UInt32, CGPoint) -> Void
    private typealias TransactionCommit = @convention(c) (CFTypeRef, Int32) -> Void
    private typealias MoveWindow = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> Int32
    private typealias UpdateSwitch = @convention(c) (Int32) -> Int32
    private typealias RegisterNotify = @convention(c) (Int32, @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void,
                                                       UInt32, UnsafeMutableRawPointer?) -> Int32

    /// Waits up to `timeout` for the window server to list the window at the origin
    private func waitForOrigin(_ window: CGWindowID, _ origin: CGPoint, timeout: Duration = .milliseconds(250)) async -> Duration? {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < timeout {
            if let now = listedOrigin(window), abs(now.x - origin.x) < 1, abs(now.y - origin.y) < 1 { return ContinuousClock.now - start }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    private func axWindow(_ window: CGWindowID, pid: pid_t) -> AXUIElement? {
        AXWindowAccess.element(forWindowID: Int(window), pid: Int(pid), api: .system)
    }

    private func setAXPosition(_ element: AXUIElement, _ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) }
    }

    func testMovingAnotherAppsWindowInATransaction() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_TRANSACTION_MOVE", feature: "moving other apps' windows in one transaction") {
            guard let connection, let create = function("SLSTransactionCreate", as: TransactionCreate.self),
                  let move = function("SLSTransactionMoveWindowWithGroup", as: TransactionMoveWindow.self),
                  let commit = function("SLSTransactionCommit", as: TransactionCommit.self) else {
                return .undecided(reason: "SLSTransactionCreate, SLSTransactionMoveWindowWithGroup or SLSTransactionCommit missing")
            }
            guard let app = newestInstance(of: "Activity Monitor"), let window = self.window(ofProcess: app.processIdentifier),
                  let start = listedOrigin(window), let element = axWindow(window, pid: app.processIdentifier) else {
                return .undecided(reason: "no Activity Monitor window (just live starts one)")
            }
            defer { setAXPosition(element, start) }
            let target = CGPoint(x: start.x + 40, y: start.y + 40)
            guard let transaction = create(connection)?.takeRetainedValue() else { return .undecided(reason: "SLSTransactionCreate returned nothing") }
            move(transaction, window, target)
            commit(transaction, 0)
            let took = await waitForOrigin(window, target)
            let axPosition = AXWindowAccess.point(kAXPositionAttribute, of: element)
            lines.append("transaction: window \(took.map { "at the target after \($0.formatted(.units(allowed: [.milliseconds])))" } ?? "not at the target within 250 ms"); Accessibility then reports \(axPosition.map { "\(Int($0.x)), \(Int($0.y))" } ?? "nothing") (target \(Int(target.x)), \(Int(target.y)))")
            if took != nil, let back = create(connection)?.takeRetainedValue() {
                move(back, window, start)
                commit(back, 0)
                _ = await waitForOrigin(window, start)
            }
            var plainMoved = false
            if let plainMove = function("SLSMoveWindow", as: MoveWindow.self) {
                var point = target
                let error = plainMove(connection, window, &point)
                plainMoved = await waitForOrigin(window, target) != nil
                lines.append("SLSMoveWindow without a transaction: error \(error), \(plainMoved ? "moved" : "no effect")")
            }
            return ProbeOutcome.ruledOut([("SLSTransactionMoveWindowWithGroup in a committed transaction", took != nil),
                                          ("SLSMoveWindow", plainMoved)])
        }
    }

    /// Bytes of a screen region, nil without Screen Recording; without the grant it does not capture, since capturing
    /// asks the user (macOS shows it as TilingBud asking to bypass the window picker)
    private func capture(_ rect: CGRect) async -> [UInt8]? {
        guard CGPreflightScreenCaptureAccess(), let image = try? await SCScreenshotManager.captureImage(in: rect),
              let data = image.dataProvider?.data as Data? else { return nil }
        return [UInt8](data)
    }

    /// Share of bytes that differ between two captures of the same region
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return Double(zip(a, b).filter { $0 != $1 }.count) / Double(a.count)
    }

    func testFreezingScreenUpdatesHoldsOtherAppsWindowsBack() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_UPDATE_FREEZE", feature: "holding back other apps' redraws") {
            guard let connection, let disable = function("SLSDisableUpdate", as: UpdateSwitch.self),
                  let reenable = function("SLSReenableUpdate", as: UpdateSwitch.self) else {
                return .undecided(reason: "SLSDisableUpdate or SLSReenableUpdate missing")
            }
            let windows = ["Activity Monitor", "Font Book"].compactMap { name -> (AXUIElement, CGPoint, CGRect)? in
                guard let app = newestInstance(of: name), let window = self.window(ofProcess: app.processIdentifier),
                      let element = axWindow(window, pid: app.processIdentifier),
                      let bounds = listed(window)?[kCGWindowBounds as String] as? [String: Double] else { return nil }
                let frame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
                return (element, frame.origin, frame)
            }
            guard windows.count == 2 else { return .undecided(reason: "needs windows of Activity Monitor and Font Book (just live starts them)") }
            let region = windows.map { $0.2.offsetBy(dx: 60, dy: 0).union($0.2) }.reduce(windows[0].2) { $0.union($1) }
            defer { for (element, origin, _) in windows { setAXPosition(element, origin) } }
            guard let before = await capture(region) else { return .undecided(reason: "the test host needs Screen Recording for the captures") }

            let disabled = disable(connection)
            var frozen: [UInt8]?
            do {
                defer { _ = reenable(connection) }
                for (element, origin, _) in windows { setAXPosition(element, CGPoint(x: origin.x + 60, y: origin.y)) }
                try? await Task.sleep(for: .milliseconds(150))
                frozen = await capture(region)
            }
            try? await Task.sleep(for: .milliseconds(150))
            let after = await capture(region)
            let heldBack = frozen.map { difference(before, $0) } ?? 1
            let shownAfter = after.map { difference(before, $0) } ?? 0
            lines.append("SLSDisableUpdate returned \(disabled); changed bytes while frozen \(String(format: "%.3f", heldBack)), after re-enabling \(String(format: "%.3f", shownAfter))")
            return ProbeOutcome.ruledOut([("SLSDisableUpdate on this process's connection", heldBack < 0.01 && shownAfter > 0.01)])
        }
    }

    /// Runs a measurement of a recorded behavior behind its opt-in variable and writes its report; fails when the
    /// behavior differs from the record
    private func measure(_ variable: String, report: String, _ body: () async throws -> String?) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment[variable] == "1", "opt in with TEST_RUNNER_\(variable)=1")
        lines = []
        let differs = try await body()
        if let differs { lines.append("differs from the record: \(differs)") }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_\(report).txt")
        if let differs { XCTFail("\(differs) on \(MacOSVersion.current.description), update docs/macos-compatibility.md") }
    }

    func testWindowIDOfAnAccessibilityElementAsksTheApp() async throws {
        try await measure("TILINGBUD_LIVE_AX_WINDOW_ID", report: "ax_window_id") {
            guard let getWindow = SkyLightAPI.system.axUIElementGetWindow else { throw XCTSkip("_AXUIElementGetWindow missing") }
            guard let app = newestInstance(of: "Activity Monitor"), let window = self.window(ofProcess: app.processIdentifier),
                  let element = axWindow(window, pid: app.processIdentifier) else {
                throw XCTSkip("no Activity Monitor window (just live starts one)")
            }
            AXUIElementSetMessagingTimeout(element, 0.5)
            func time(_ count: Int) -> (Duration, Bool) {
                var id: UInt32 = 0, correct = true
                let start = ContinuousClock.now
                for _ in 0..<count { correct = correct && getWindow(element, &id) == .success && id == window }
                return (ContinuousClock.now - start, correct)
            }
            let (idle, idleCorrect) = time(1000)
            let pid = app.processIdentifier
            kill(pid, SIGSTOP)
            defer { kill(pid, SIGCONT) }
            let (stopped, stoppedCorrect) = time(1000)
            lines.append("1000 calls, app idle: \(idle.formatted(.units(allowed: [.milliseconds]))) (IDs correct: \(idleCorrect)); app stopped: \(stopped.formatted(.units(allowed: [.milliseconds]))) (IDs correct: \(stoppedCorrect))")
            // Recorded: the call is a message to the app, so a stopped app makes it wait for the timeout and fail
            return stoppedCorrect ? "_AXUIElementGetWindow answered for a stopped app" : nil
        }
    }

    func testWindowServerEventsOfAnotherAppsWindow() async throws {
        try await measure("TILINGBUD_LIVE_WINDOW_EVENTS", report: "window_events") {
            guard let connection, let register = function("SLSRegisterConnectionNotifyProc", as: RegisterNotify.self) else {
                throw XCTSkip("SLSRegisterConnectionNotifyProc missing")
            }
            let events: [UInt32] = [1322, 1325, 1326, 1327, 1328]
            for event in events { lines.append("register \(event): \(register(connection, probeEventCallback, event, nil))") }
            probeEventsLock.withLock { probeEvents.removeAll() }

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud-events-probe")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("first.txt"), renamed = folder.appendingPathComponent("second.txt")
            try "events probe".write(to: file, atomically: true, encoding: .utf8)

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = false
            guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"),
                  let app = try? await NSWorkspace.shared.open([file], withApplicationAt: textEdit, configuration: configuration) else {
                throw XCTSkip("TextEdit could not be opened")
            }
            defer { if !app.isTerminated { app.forceTerminate() } }
            var window: CGWindowID?
            for _ in 0..<50 where window == nil {
                try? await Task.sleep(for: .milliseconds(100))
                window = self.window(ofProcess: app.processIdentifier)
            }
            guard let window else { throw XCTSkip("TextEdit showed no window") }
            lines.append("TextEdit window \(window) opened")
            try? await Task.sleep(for: .milliseconds(500))
            try FileManager.default.moveItem(at: file, to: renamed)
            try? await Task.sleep(for: .seconds(2))
            lines.append("file renamed (title change)")
            app.terminate()
            try? await Task.sleep(for: .seconds(2))
            lines.append("TextEdit quit")

            let received = probeEventsLock.withLock { probeEvents }
            for (event, bytes) in received {
                let payload = bytes.withUnsafeBytes { ConnectionEventPayload(event: event, bytes: $0) }
                lines.append("event \(event), \(bytes.count) bytes, space \(payload.spaceID.map(String.init) ?? "-"), window \(payload.windowID.map(String.init) ?? "-")\(payload.windowID == Int(window) ? " (the TextEdit window)" : "")")
            }
            // Recorded: 1325 when the window was created and 1326 when it was destroyed, both with the space and then the
            // window ID; 1322 not observed for the title change
            func arrived(_ event: UInt32) -> Bool {
                received.contains { $0.event == event && $0.bytes.withUnsafeBytes { ConnectionEventPayload(event: event, bytes: $0) }.windowID == Int(window) }
            }
            if !arrived(1325) { return "event 1325 did not arrive for the new window" }
            if !arrived(1326) { return "event 1326 did not arrive for the closed window" }
            return nil
        }
    }

    // MARK: - Measurements and the ruled-out raise and lower

    /// A new TextEdit instance with an empty document, so the user's own windows stay untouched
    private func openTextEdit(_ name: String) async throws -> (app: NSRunningApplication, window: CGWindowID) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tilingbud-probe-\(name).txt")
        try name.write(to: file, atomically: true, encoding: .utf8)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"),
              let app = try? await NSWorkspace.shared.open([file], withApplicationAt: textEdit, configuration: configuration) else {
            throw XCTSkip("TextEdit could not be opened")
        }
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            if let window = self.window(ofProcess: app.processIdentifier) { return (app, window) }
        }
        app.forceTerminate()
        throw XCTSkip("TextEdit showed no window")
    }

    private func frontmostPid() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// Two TextEdit instances, `front` frontmost and active, `back` behind it
    private func twoTextEditWindows() async throws -> (back: (app: NSRunningApplication, window: CGWindowID),
                                                        front: (app: NSRunningApplication, window: CGWindowID)) {
        let back = try await openTextEdit("back")
        let front = try await openTextEdit("front")
        ActivationHandoff.activate(front.app)
        try? await Task.sleep(for: .milliseconds(600))
        return (back, front)
    }

    /// Focus without raise: the back window made key through the window server, without `AXRaise`; does it get
    /// the focus and stay behind?
    func testFocusWithoutRaise() async throws {
        try await measure("TILINGBUD_LIVE_FOCUS_WITHOUT_RAISE", report: "focus_without_raise") {
            let api = SkyLightAPI.system
            guard let front = api.setFrontProcessWithOptions, let getPSN = api.getProcessForPID, let post = api.postEventRecordTo else {
                throw XCTSkip("front process calls missing")
            }
            let (back, ahead) = try await twoTextEditWindows()
            defer { back.app.forceTerminate(); ahead.app.forceTerminate() }
            lines.append("before: front app is the front window's \(frontmostPid() == ahead.app.processIdentifier), back window frontmost \(isFrontmost(back.window))")
            for (name, options, window) in [("front process with window, user generated", SkyLightAPI.frontUserGenerated, back.window),
                                            ("front process without windows", UInt32(0x400), CGWindowID(0))] {
                ActivationHandoff.activate(ahead.app)
                try? await Task.sleep(for: .milliseconds(600))
                var psn = ProcessSerialNumber()
                guard getPSN(back.app.processIdentifier, &psn) == 0 else { continue }
                _ = front(&psn, window, options)
                var record = KeyWindowEventRecord.bytes(windowID: back.window)
                _ = post(&psn, &record)
                try? await Task.sleep(for: .milliseconds(600))
                let focused = frontmostPid() == back.app.processIdentifier
                lines.append("\(name) + key-window record: back app active \(focused), back window frontmost \(isFrontmost(back.window))")
            }
            return nil
        }
    }

    /// Raise without focus: each path brings the back window forward while the front app is to keep the focus
    func testRaiseWithoutFocus() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_RAISE_WITHOUT_FOCUS", feature: "raising a window without focusing it") {
            var paths: [(name: String, worked: Bool)] = []
            let (back, ahead) = try await twoTextEditWindows()
            defer { back.app.forceTerminate(); ahead.app.forceTerminate() }
            guard let element = axWindow(back.window, pid: back.app.processIdentifier) else { throw XCTSkip("no Accessibility element") }

            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            try? await Task.sleep(for: .milliseconds(500))
            lines.append("AXRaise alone: back window frontmost \(isFrontmost(back.window)), focus kept \(frontmostPid() == ahead.app.processIdentifier)")
            paths.append(("AXRaise alone", isFrontmost(back.window) && frontmostPid() == ahead.app.processIdentifier))

            ActivationHandoff.activate(ahead.app)
            try? await Task.sleep(for: .milliseconds(600))
            ActivationHandoff.activate(back.app)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            try? await Task.sleep(for: .milliseconds(300))
            ActivationHandoff.activate(ahead.app)
            try? await Task.sleep(for: .milliseconds(600))
            lines.append("front its app, AXRaise, front the focused app: back window frontmost \(isFrontmost(back.window)), focus kept \(frontmostPid() == ahead.app.processIdentifier)")
            paths.append(("front its app, AXRaise, front the focused app", isFrontmost(back.window) && frontmostPid() == ahead.app.processIdentifier))

            if let proxy = bridgedWindow(back.window) {
                ActivationHandoff.activate(ahead.app)
                try? await Task.sleep(for: .milliseconds(600))
                if orderAbove(proxy) {
                    try? await Task.sleep(for: .milliseconds(300))
                    lines.append("bridged proxy order above: back window frontmost \(isFrontmost(back.window)), focus kept \(frontmostPid() == ahead.app.processIdentifier)")
                    paths.append(("bridged window proxy order", isFrontmost(back.window) && frontmostPid() == ahead.app.processIdentifier))
                }
            }
            return ProbeOutcome.ruledOut(paths)
        }
    }

    /// Lower: each path sends the front window behind the others of its space
    func testLowerWindow() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_LOWER_WINDOW", feature: "sending a window behind the others") {
            var paths: [(name: String, worked: Bool)] = []
            let (back, ahead) = try await twoTextEditWindows()
            defer { back.app.forceTerminate(); ahead.app.forceTerminate() }
            lines.append("before: front window frontmost \(isFrontmost(ahead.window))")
            // Not in front to begin with, every path would seem to work (a full run took this for a change)
            guard isFrontmost(ahead.window) else { return ProbeOutcome.undecided(reason: "the front TextEdit window was not in front before the probe") }
            if let connection, let order = function("SLSOrderWindow", as: OrderWindow.self) {
                let result = order(connection, ahead.window, -1, 0)
                try? await Task.sleep(for: .milliseconds(300))
                lines.append("SLSOrderWindow below: result \(result), front window still frontmost \(isFrontmost(ahead.window))")
                paths.append(("window order call", !isFrontmost(ahead.window)))
            }
            if let proxy = bridgedWindow(ahead.window), orderAbove(proxy, mode: -1) {
                try? await Task.sleep(for: .milliseconds(300))
                lines.append("bridged proxy order below: front window still frontmost \(isFrontmost(ahead.window))")
                paths.append(("bridged window proxy order", !isFrontmost(ahead.window)))
            }
            if let element = axWindow(back.window, pid: back.app.processIdentifier) {
                ActivationHandoff.activate(back.app)
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                try? await Task.sleep(for: .milliseconds(300))
                ActivationHandoff.activate(ahead.app)
                try? await Task.sleep(for: .milliseconds(600))
                lines.append("raising the window below instead (front its app, AXRaise, front the focused app): front window still frontmost \(isFrontmost(ahead.window))")
                paths.append(("raising the window below instead", !isFrontmost(ahead.window)))
            }
            return ProbeOutcome.ruledOut(paths)
        }
    }

    /// Windows the Dock and WindowManager show, as a sign that Mission Control, App Exposé or Show Desktop is on
    private func systemOverlayWindows() -> Int {
        let owners = Set(NSWorkspace.shared.runningApplications
            .filter { ["com.apple.dock", "com.apple.WindowManager"].contains($0.bundleIdentifier ?? "") }.map(\.processIdentifier))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { owners.contains($0[kCGWindowOwnerPID as String] as? pid_t ?? 0) }.count
    }

    private func missionControlListShown() -> Bool {
        NSWorkspace.shared.runningApplications
            .filter { ["com.apple.dock", "com.apple.WindowManager"].contains($0.bundleIdentifier ?? "") }
            .contains { !MissionControlEditor.findAll(id: "mc.spaces.list", in: AXUIElementCreateApplication($0.processIdentifier)).isEmpty }
    }

    private func post(_ shortcut: SymbolicHotKeys.Shortcut) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: down)
            event?.flags = CGEventFlags(rawValue: shortcut.modifiers)
            event?.post(tap: .cghidEventTap)
        }
    }

    private func pressEscape() {
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }
    }

    /// Mission Control, App Exposé and Show Desktop: through the symbolic hot keys 32, 33, 36 and through
    /// Mission Control.app with its argument
    func testMissionControlExposeAndShowDesktop() async throws {
        try await measure("TILINGBUD_LIVE_MISSION_CONTROL_MODES", report: "mission_control_modes") {
            let (back, ahead) = try await twoTextEditWindows()
            defer { back.app.forceTerminate(); ahead.app.forceTerminate() }
            let settings = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
            let defaults: [Int: SymbolicHotKeys.Shortcut] = [32: .init(keyCode: 126, modifiers: 0x840000),
                                                             33: .init(keyCode: 125, modifiers: 0x840000),
                                                             36: .init(keyCode: 103, modifiers: 0x800000)]
            let baseline = systemOverlayWindows()
            let originBefore = listedOrigin(ahead.window)
            lines.append("baseline: \(baseline) Dock/WindowManager windows on screen, front window at \(originBefore.map { "\($0)" } ?? "-")")

            @MainActor func observe(_ name: String) async {
                try? await Task.sleep(for: .milliseconds(1500))
                let origin = listedOrigin(ahead.window)
                lines.append("\(name): Dock/WindowManager windows \(systemOverlayWindows()), Mission Control list \(missionControlListShown()), front window at \(origin.map { "\($0)" } ?? "-") (moved \(origin != originBefore))")
            }

            for id in [32, 33, 36] {
                let entry = settings[String(id)] as? [String: Any]
                let enabled = (entry?["enabled"] as? NSNumber)?.boolValue
                let parameters = (entry?["value"] as? [String: Any])?["parameters"] as? [Any]
                let stored = parameters.flatMap { values -> SymbolicHotKeys.Shortcut? in
                    guard values.count >= 3, let key = (values[1] as? NSNumber)?.intValue, key >= 0, key < 65535,
                          let modifiers = (values[2] as? NSNumber)?.uint64Value else { return nil }
                    return .init(keyCode: key, modifiers: modifiers)
                }
                let shortcut = stored ?? defaults[id]!
                lines.append("hot key \(id): entry \(entry == nil ? "missing" : "present"), enabled \(enabled.map { "\($0)" } ?? "-"), key \(shortcut.keyCode) flags 0x\(String(shortcut.modifiers, radix: 16))")
                ActivationHandoff.activate(ahead.app)
                try? await Task.sleep(for: .milliseconds(500))
                post(shortcut)
                await observe("hot key \(id) posted")
                if id == 36 { post(shortcut) } else { pressEscape() }
                try? await Task.sleep(for: .milliseconds(1200))
            }

            for (name, arguments) in [("Mission Control.app", [String]()), ("Mission Control.app 1", ["1"]), ("Mission Control.app 2", ["2"])] {
                ActivationHandoff.activate(ahead.app)
                try? await Task.sleep(for: .milliseconds(500))
                func openMissionControl() throws {
                    let open = Process()
                    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    open.arguments = ["-a", "Mission Control"] + (arguments.isEmpty ? [] : ["--args"] + arguments)
                    try open.run(); open.waitUntilExit()
                }
                try openMissionControl()
                await observe(name)
                if arguments == ["1"] { try openMissionControl() } else { pressEscape() }
                try? await Task.sleep(for: .milliseconds(1200))
            }
            lines.append("end: Dock/WindowManager windows \(systemOverlayWindows()), Mission Control list \(missionControlListShown())")
            return nil
        }
    }

    /// Native full screen: `AXFullScreen` set on a TextEdit window and back
    func testAXFullScreen() async throws {
        try await measure("TILINGBUD_LIVE_AX_FULL_SCREEN", report: "ax_full_screen") {
            let edit = try await openTextEdit("fullscreen")
            defer { edit.app.forceTerminate() }
            guard let element = axWindow(edit.window, pid: edit.app.processIdentifier) else { throw XCTSkip("no Accessibility element") }
            @MainActor func readFullScreen() -> Bool? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value) == .success else { return nil }
                return (value as? NSNumber)?.boolValue
            }
            @MainActor func spaces() -> String {
                guard let connection, let copy = function("SLSCopySpacesForWindows", as: CopySpacesForWindows.self),
                      let list = copy(connection, 7, [edit.window] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return "-" }
                return list.map(\.stringValue).joined(separator: ",")
            }
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(element, "AXFullScreen" as CFString, &settable)
            let screen = NSScreen.main?.frame.size ?? .zero
            @MainActor func size() -> String {
                guard let bounds = listed(edit.window)?[kCGWindowBounds as String] as? [String: Double] else { return "-" }
                return "\(Int(bounds["Width"] ?? 0))x\(Int(bounds["Height"] ?? 0))"
            }
            lines.append("before: AXFullScreen \(readFullScreen().map { "\($0)" } ?? "-"), settable \(settable.boolValue), space \(spaces()), size \(size()), screen \(Int(screen.width))x\(Int(screen.height))")
            let on = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .seconds(3))
            lines.append("set true: result \(on.rawValue), AXFullScreen \(readFullScreen().map { "\($0)" } ?? "-"), space \(spaces()), size \(size())")
            let off = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanFalse)
            try? await Task.sleep(for: .seconds(3))
            lines.append("set false: result \(off.rawValue), AXFullScreen \(readFullScreen().map { "\($0)" } ?? "-"), space \(spaces()), size \(size())")
            return nil
        }
    }

    // MARK: - Swallowed shortcuts

    /// Counts the presses of one key a tap sees; with `drop` set it swallows them (an active tap, as skhd's)
    private final class KeyTapProbe {
        let keyCode: Int64
        let drop: Bool
        var seen = 0
        private var port: CFMachPort?
        private var source: CFRunLoopSource?

        /// Nil when macOS refuses the tap (Input Monitoring for listening, Accessibility for an active tap)
        init?(keyCode: Int64, location: CGEventTapLocation, drop: Bool) {
            self.keyCode = keyCode
            self.drop = drop
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
            guard let port = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: drop ? .defaultTap : .listenOnly,
                                               eventsOfInterest: mask, callback: { _, type, event, info in
                guard let info, type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<KeyTapProbe>.fromOpaque(info).takeUnretainedValue()
                guard event.getIntegerValueField(.keyboardEventKeycode) == tap.keyCode else { return Unmanaged.passUnretained(event) }
                if type == .keyDown { tap.seen += 1 }
                return tap.drop ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
            self.port = port
            source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        func stop() {
            if let port { CGEvent.tapEnable(tap: port, enable: false) }
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            port = nil
            source = nil
        }
    }

    /// Finding swallowed shortcuts by observation: a listen-only tap at the HID location sees a press that an active
    /// session tap of another program then drops. F19 with Control-Option, which nothing else binds, is posted at the
    /// HID location once without and once with a dropping session tap. That a dropped press leaves the hot key silent
    /// is measured with real presses (`keyboard-tap-before-hot-keys`); a test host receives no hot key presses.
    func testAHIDTapSeesAPressASessionTapSwallows() async throws {
        try await probe("TILINGBUD_LIVE_PROBE_SWALLOWED_SHORTCUT", feature: "finding swallowed shortcuts by observation") {
            guard CGPreflightListenEventAccess() else { return .undecided(reason: "needs Input Monitoring for the test host") }
            guard AXIsProcessTrusted() else { return .undecided(reason: "needs Accessibility for the dropping tap") }
            let keyCode: CGKeyCode = 80   // kVK_F19
            guard let listener = KeyTapProbe(keyCode: Int64(keyCode), location: .cghidEventTap, drop: false) else {
                return .undecided(reason: "the listen-only HID tap could not be created")
            }
            defer { listener.stop() }

            /// How many presses the HID tap saw
            func press() async throws -> Int {
                let before = listener.seen
                let source = CGEventSource(stateID: .hidSystemState)
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown)
                    event?.flags = [.maskControl, .maskAlternate]
                    event?.post(tap: .cghidEventTap)
                }
                try await Task.sleep(for: .milliseconds(300))
                return listener.seen - before
            }

            let free = try await press()
            guard let dropper = KeyTapProbe(keyCode: Int64(keyCode), location: .cgSessionEventTap, drop: true) else {
                return .undecided(reason: "the dropping session tap could not be created")
            }
            let swallowed = try await press()
            dropper.stop()
            lines.append("without a dropping tap: HID tap saw \(free)")
            lines.append("with a dropping session tap: HID tap saw \(swallowed), session tap saw and dropped \(dropper.seen)")
            return free == 1 && swallowed == 1 && dropper.seen == 1
                ? .stillWorks : .stoppedWorking(path: "a listen-only HID tap seeing a press a session tap drops")
        }
    }
}
