// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SkyLight.swift
//  TilingBud
//
//  Runtime bindings to private SkyLight (window server) functions.
//
//  None of these symbols are documented or guaranteed to exist. Every function is
//  resolved with dlsym at runtime and exposed as an optional, so a missing symbol
//  disables the capabilities that depend on it instead of preventing launch.
//  Older CGS* names are tried as aliases of the SLS* names.
//

import Foundation
import ApplicationServices

/// Resolved private functions. A `nil` member means the symbol was not found.
nonisolated struct SkyLightAPI {

    // MARK: - Function signatures

    /// Connection ID to the window server for this process
    typealias MainConnectionID = @convention(c) () -> Int32

    /// Array of dictionaries, one per display, describing its spaces (+1 retained)
    typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// Space ID currently shown on the display with the given UUID
    typealias ManagedDisplayGetCurrentSpace = @convention(c) (Int32, CFString) -> UInt64

    /// UUID string of the display that currently has the menu bar focus (+1 retained)
    typealias CopyActiveMenuBarDisplayIdentifier = @convention(c) (Int32) -> Unmanaged<CFString>?

    /// Space IDs each of the given window IDs is on (+1 retained)
    typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    /// Window IDs on the given spaces (+1 retained)
    typealias CopyWindowsWithOptionsAndTags = @convention(c) (
        Int32, UInt32, CFArray, Int32,
        UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>
    ) -> Unmanaged<CFArray>?

    /// Registers a callback for window server events on a connection
    typealias RegisterConnectionNotifyProc = @convention(c) (
        Int32, @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void,
        UInt32, UnsafeMutableRawPointer?
    ) -> Int32

    /// Performs an asynchronous bridged window-management operation object
    /// (a non-exported C++ function, found through the Mach-O symbol table)
    typealias PerformAsyncBridgedOperation = @convention(c) (UnsafeRawPointer) -> Void

    /// Fronts a process and one of its windows; the mode flags choose which windows come forward
    typealias SetFrontProcessWithOptions = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32

    /// Posts a raw event record to a process (used to make a window the key window)
    typealias PostEventRecordTo = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32

    /// Sets the front process of a single space
    typealias SpaceSetFrontPSN = @convention(c) (Int32, UInt64, ProcessSerialNumber) -> Int32

    /// Process serial number of a process ID (Carbon, deprecated but still present)
    typealias GetProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32

    /// Accessibility element from a raw token; reaches windows on other spaces
    typealias AXUIElementCreateWithRemoteToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    /// Makes all windows of a process appear on every space
    typealias ProcessAssignToAllSpaces = @convention(c) (Int32, Int32) -> Int32

    /// Puts all windows of a process on one space again
    typealias ProcessAssignToSpace = @convention(c) (Int32, Int32, UInt64) -> Int32

    /// Window ID of an accessibility element (in ApplicationServices, but private)
    typealias AXUIElementGetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError

    /// Query for the window server's properties of the given window IDs (+1 retained)
    typealias WindowQueryWindows = @convention(c) (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?

    /// Iterator over the windows of a query (+1 retained)
    typealias WindowQueryResultCopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?

    /// Moves the iterator to the next window; false when there is none
    typealias WindowIteratorAdvance = @convention(c) (CFTypeRef) -> Bool

    /// Corner radii of the iterator's window in points (+1 retained)
    typealias WindowIteratorGetCornerRadii = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?

    /// Tag or attribute bits of the iterator's window
    typealias WindowIteratorGetBits = @convention(c) (CFTypeRef) -> UInt64

    /// ID of the window the iterator's window is attached to, 0 for a top-level window
    typealias WindowIteratorGetParentID = @convention(c) (CFTypeRef) -> UInt32

    /// Asks for move, resize, order and visibility events of the listed windows (replaces the list)
    typealias RequestNotificationsForWindows = @convention(c) (Int32, UnsafePointer<UInt32>, Int32) -> Int32

    /// Frame of a window in global coordinates (origin top left). Unlike the public window list it
    /// leaves out the offset of a running space transition.
    typealias GetWindowBounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32

    /// Moves a window of this process: the point is its top left corner in window server coordinates (origin at the
    /// top left of the primary display)
    typealias MoveWindow = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> Int32

    /// Moves windows to a space; works for the calling process's own windows
    typealias MoveWindowsToManagedSpace = @convention(c) (Int32, CFArray, UInt64) -> Int32

    /// A system shortcut as the window server has it registered: character, virtual key code and
    /// modifier bits (buffers are 32 bit wide, the function writes into their low bytes)
    typealias GetSymbolicHotKeyValue = @convention(c) (Int32, UnsafeMutablePointer<UInt32>,
                                                       UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32

    /// Whether a system shortcut is enabled
    typealias IsSymbolicHotKeyEnabled = @convention(c) (Int32) -> Bool

    /// Responsiveness flags macOS keeps for an app (connection, process, seconds since it last answered, flags)
    typealias EventAppUnresponsiveStatus = @convention(c) (Int32, UnsafePointer<ProcessSerialNumber>,
                                                           UnsafeMutablePointer<Double>?, UnsafeMutablePointer<UInt32>) -> Int32

    // MARK: - Resolved functions

    let mainConnectionID: MainConnectionID?
    let copyManagedDisplaySpaces: CopyManagedDisplaySpaces?
    let managedDisplayGetCurrentSpace: ManagedDisplayGetCurrentSpace?
    let copyActiveMenuBarDisplayIdentifier: CopyActiveMenuBarDisplayIdentifier?
    let copySpacesForWindows: CopySpacesForWindows?
    let copyWindowsWithOptionsAndTags: CopyWindowsWithOptionsAndTags?
    let registerConnectionNotifyProc: RegisterConnectionNotifyProc?
    let axUIElementGetWindow: AXUIElementGetWindow?
    let processAssignToAllSpaces: ProcessAssignToAllSpaces?
    let processAssignToSpace: ProcessAssignToSpace?
    let setFrontProcessWithOptions: SetFrontProcessWithOptions?
    let postEventRecordTo: PostEventRecordTo?
    let spaceSetFrontPSN: SpaceSetFrontPSN?
    let getProcessForPID: GetProcessForPID?
    let axUIElementCreateWithRemoteToken: AXUIElementCreateWithRemoteToken?
    let performAsyncBridgedOperation: PerformAsyncBridgedOperation?
    let windowQueryWindows: WindowQueryWindows?
    let windowQueryResultCopyWindows: WindowQueryResultCopyWindows?
    let windowIteratorAdvance: WindowIteratorAdvance?
    let windowIteratorGetCornerRadii: WindowIteratorGetCornerRadii?
    let windowIteratorGetTags: WindowIteratorGetBits?
    let windowIteratorGetAttributes: WindowIteratorGetBits?
    let windowIteratorGetParentID: WindowIteratorGetParentID?
    let requestNotificationsForWindows: RequestNotificationsForWindows?
    let moveWindowsToManagedSpace: MoveWindowsToManagedSpace?
    let getWindowBounds: GetWindowBounds?
    let moveWindow: MoveWindow?
    let getSymbolicHotKeyValue: GetSymbolicHotKeyValue?
    let isSymbolicHotKeyEnabled: IsSymbolicHotKeyEnabled?
    let eventAppUnresponsiveStatus: EventAppUnresponsiveStatus?

    /// Mangled name of the non-exported function in SkyLight's symbol table
    static let bridgedPerformSymbol =
        "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation"

    // MARK: - Resolution

    /// Resolves each symbol with the given lookup. Tests inject a lookup that
    /// hides symbols to exercise the degradation paths.
    ///
    /// - Parameters:
    ///   - lookup: Returns the address for an exported symbol name, or nil if missing
    ///   - localLookup: Returns the address for a non-exported symbol name, or nil if missing
    // macos-behavior: skylight-symbols
    init(lookup: (String) -> UnsafeMutableRawPointer?, localLookup: (String) -> UnsafeMutableRawPointer? = { _ in nil }) {
        func resolve<T>(_ names: [String], as type: T.Type) -> T? {
            for name in names {
                if let address = lookup(name) {
                    return unsafeBitCast(address, to: type)
                }
            }
            return nil
        }

        mainConnectionID = resolve(["SLSMainConnectionID", "CGSMainConnectionID"], as: MainConnectionID.self)
        copyManagedDisplaySpaces = resolve(
            ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], as: CopyManagedDisplaySpaces.self)
        managedDisplayGetCurrentSpace = resolve(
            ["SLSManagedDisplayGetCurrentSpace", "CGSManagedDisplayGetCurrentSpace"],
            as: ManagedDisplayGetCurrentSpace.self)
        copyActiveMenuBarDisplayIdentifier = resolve(
            ["SLSCopyActiveMenuBarDisplayIdentifier", "CGSCopyActiveMenuBarDisplayIdentifier"],
            as: CopyActiveMenuBarDisplayIdentifier.self)
        copySpacesForWindows = resolve(
            ["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"], as: CopySpacesForWindows.self)
        copyWindowsWithOptionsAndTags = resolve(
            ["SLSCopyWindowsWithOptionsAndTags", "CGSCopyWindowsWithOptionsAndTags"],
            as: CopyWindowsWithOptionsAndTags.self)
        registerConnectionNotifyProc = resolve(
            ["SLSRegisterConnectionNotifyProc", "CGSRegisterConnectionNotifyProc"],
            as: RegisterConnectionNotifyProc.self)
        axUIElementGetWindow = resolve(["_AXUIElementGetWindow"], as: AXUIElementGetWindow.self)
        processAssignToAllSpaces = resolve(
            ["SLSProcessAssignToAllSpaces", "CGSProcessAssignToAllSpaces"], as: ProcessAssignToAllSpaces.self)
        processAssignToSpace = resolve(
            ["SLSProcessAssignToSpace", "CGSProcessAssignToSpace"], as: ProcessAssignToSpace.self)
        setFrontProcessWithOptions = resolve(["_SLPSSetFrontProcessWithOptions"], as: SetFrontProcessWithOptions.self)
        postEventRecordTo = resolve(["SLPSPostEventRecordTo"], as: PostEventRecordTo.self)
        spaceSetFrontPSN = resolve(["SLSSpaceSetFrontPSN", "CGSSpaceSetFrontPSN"], as: SpaceSetFrontPSN.self)
        getProcessForPID = resolve(["GetProcessForPID"], as: GetProcessForPID.self)
        axUIElementCreateWithRemoteToken = resolve(
            ["_AXUIElementCreateWithRemoteToken"], as: AXUIElementCreateWithRemoteToken.self)
        windowQueryWindows = resolve(["SLSWindowQueryWindows"], as: WindowQueryWindows.self)
        windowQueryResultCopyWindows = resolve(["SLSWindowQueryResultCopyWindows"], as: WindowQueryResultCopyWindows.self)
        windowIteratorAdvance = resolve(["SLSWindowIteratorAdvance"], as: WindowIteratorAdvance.self)
        windowIteratorGetCornerRadii = resolve(["SLSWindowIteratorGetCornerRadii"], as: WindowIteratorGetCornerRadii.self)
        windowIteratorGetTags = resolve(["SLSWindowIteratorGetTags"], as: WindowIteratorGetBits.self)
        windowIteratorGetAttributes = resolve(["SLSWindowIteratorGetAttributes"], as: WindowIteratorGetBits.self)
        windowIteratorGetParentID = resolve(["SLSWindowIteratorGetParentID"], as: WindowIteratorGetParentID.self)
        requestNotificationsForWindows = resolve(
            ["SLSRequestNotificationsForWindows", "CGSRequestNotificationsForWindows"], as: RequestNotificationsForWindows.self)
        moveWindowsToManagedSpace = resolve(
            ["SLSMoveWindowsToManagedSpace", "CGSMoveWindowsToManagedSpace"], as: MoveWindowsToManagedSpace.self)
        getWindowBounds = resolve(["SLSGetWindowBounds", "CGSGetWindowBounds"], as: GetWindowBounds.self)
        moveWindow = resolve(["SLSMoveWindow", "CGSMoveWindow"], as: MoveWindow.self)
        getSymbolicHotKeyValue = resolve(
            ["SLSGetSymbolicHotKeyValue", "CGSGetSymbolicHotKeyValue"], as: GetSymbolicHotKeyValue.self)
        isSymbolicHotKeyEnabled = resolve(
            ["SLSIsSymbolicHotKeyEnabled", "CGSIsSymbolicHotKeyEnabled"], as: IsSymbolicHotKeyEnabled.self)
        eventAppUnresponsiveStatus = resolve(
            ["SLSEventAppUnresponsiveStatus", "CGSEventAppUnresponsiveStatus"], as: EventAppUnresponsiveStatus.self)

        if let address = localLookup(Self.bridgedPerformSymbol) {
            performAsyncBridgedOperation = unsafeBitCast(address, to: PerformAsyncBridgedOperation.self)
        } else {
            performAsyncBridgedOperation = nil
        }
    }

    /// Names of all symbols with whether they were resolved, for logging and diagnostics.
    var resolutionReport: [(symbol: String, resolved: Bool)] {
        [
            ("SLSMainConnectionID", mainConnectionID != nil),
            ("SLSCopyManagedDisplaySpaces", copyManagedDisplaySpaces != nil),
            ("SLSManagedDisplayGetCurrentSpace", managedDisplayGetCurrentSpace != nil),
            ("SLSCopyActiveMenuBarDisplayIdentifier", copyActiveMenuBarDisplayIdentifier != nil),
            ("SLSCopySpacesForWindows", copySpacesForWindows != nil),
            ("SLSCopyWindowsWithOptionsAndTags", copyWindowsWithOptionsAndTags != nil),
            ("SLSRegisterConnectionNotifyProc", registerConnectionNotifyProc != nil),
            ("_AXUIElementGetWindow", axUIElementGetWindow != nil),
            ("SLSProcessAssignToAllSpaces", processAssignToAllSpaces != nil),
            ("SLSProcessAssignToSpace", processAssignToSpace != nil),
            ("_SLPSSetFrontProcessWithOptions", setFrontProcessWithOptions != nil),
            ("SLPSPostEventRecordTo", postEventRecordTo != nil),
            ("SLSSpaceSetFrontPSN", spaceSetFrontPSN != nil),
            ("GetProcessForPID", getProcessForPID != nil),
            ("_AXUIElementCreateWithRemoteToken", axUIElementCreateWithRemoteToken != nil),
            ("SLSPerformAsynchronousBridgedWindowManagementOperation (local)", performAsyncBridgedOperation != nil),
            ("SLSWindowQueryWindows", windowQueryWindows != nil),
            ("SLSWindowQueryResultCopyWindows", windowQueryResultCopyWindows != nil),
            ("SLSWindowIteratorAdvance", windowIteratorAdvance != nil),
            ("SLSWindowIteratorGetCornerRadii", windowIteratorGetCornerRadii != nil),
            ("SLSWindowIteratorGetTags", windowIteratorGetTags != nil),
            ("SLSWindowIteratorGetAttributes", windowIteratorGetAttributes != nil),
            ("SLSWindowIteratorGetParentID", windowIteratorGetParentID != nil),
            ("SLSRequestNotificationsForWindows", requestNotificationsForWindows != nil),
            ("SLSMoveWindowsToManagedSpace", moveWindowsToManagedSpace != nil),
            ("SLSGetWindowBounds", getWindowBounds != nil),
            ("SLSMoveWindow", moveWindow != nil),
            ("SLSGetSymbolicHotKeyValue", getSymbolicHotKeyValue != nil),
            ("SLSIsSymbolicHotKeyEnabled", isSymbolicHotKeyEnabled != nil),
            ("SLSEventAppUnresponsiveStatus", eventAppUnresponsiveStatus != nil)
        ]
    }

    /// `_SLPSSetFrontProcessWithOptions` mode: the switch counts as user initiated, as a click would
    // macos-behavior: set-front-user-generated-mode
    static let frontUserGenerated: UInt32 = 0x200

    /// Path of the SkyLight framework binary.
    static let frameworkPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

    /// Bindings resolved from the running system. SkyLight is loaded explicitly
    /// because the app does not link against it.
    static let system: SkyLightAPI = {
        let handle = dlopen(frameworkPath, RTLD_LAZY)
        // RTLD_DEFAULT covers symbols that live outside SkyLight (e.g. _AXUIElementGetWindow)
        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)
        return SkyLightAPI(
            lookup: { name in
                if let handle, let address = dlsym(handle, name) { return address }
                return dlsym(defaultHandle, name)
            },
            localLookup: { name in
                MachOSymbols.address(ofSymbol: name, inImageWithSuffix: "/SkyLight")
            }
        )
    }()
}

nonisolated extension SkyLightAPI {
    /// The flag macOS sets for an app it shows as not responding (beach ball)
    // macos-behavior: app-unresponsive-flag
    static let appNotRespondingFlag: UInt32 = 0x2

    /// Whether macOS considers the app not responding; nil when it cannot be asked
    func isAppNotResponding(pid: Int) -> Bool? {
        guard let connection = mainConnectionID?(), connection != 0, let status = eventAppUnresponsiveStatus,
              let processForPID = getProcessForPID else { return nil }
        var psn = ProcessSerialNumber()
        guard processForPID(pid_t(pid), &psn) == 0 else { return nil }
        var flags: UInt32 = 0
        guard status(connection, &psn, nil, &flags) == 0 else { return nil }
        return flags & Self.appNotRespondingFlag != 0
    }

    /// Assigns every window of a process to a space (`SLSProcessAssignToSpace`); space 0 releases the assignment and
    /// leaves the windows where they are. The window server's result code (0 on success), nil if the function or the
    /// connection is missing.
    func assignProcess(pid: Int, toSpace spaceID: Int) -> Int32? {
        guard let connection = mainConnectionID?(), connection != 0, let assign = processAssignToSpace else { return nil }
        return assign(connection, Int32(pid), UInt64(spaceID))
    }

    /// Puts windows of this process on a space; `SLSMoveWindowsToManagedSpace` moves only the calling
    /// process's own windows. Does nothing if the function is missing.
    func moveOwnWindows(_ windowNumbers: [Int], toSpace spaceID: Int) {
        guard let connection = mainConnectionID?(), let move = moveWindowsToManagedSpace else { return }
        _ = move(connection, windowNumbers as CFArray, UInt64(spaceID))
    }
}

// MARK: - Bridged window move

// macos-behavior: bridged-window-move
extension SkyLightAPI {
    /// The window server's operation class for moving windows of any process to a space
    static let bridgedMoveOperationClass = "SLSBridgedMoveWindowsToManagedSpaceOperation"

    private typealias Allocate = @convention(c) (AnyClass, Selector) -> UnsafeRawPointer?
    private typealias InitWithWindows = @convention(c) (UnsafeRawPointer, Selector, CFArray, UInt64) -> Unmanaged<AnyObject>?

    /// `objc_msgSend` cannot be called from Swift directly; it is looked up by name
    private static let messageSender: UnsafeMutableRawPointer? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")

    /// Whether the bridged move operation and the non-exported function that performs it are there
    var supportsBridgedMove: Bool {
        performAsyncBridgedOperation != nil && NSClassFromString(Self.bridgedMoveOperationClass) != nil
            && Self.messageSender != nil
    }

    /// Hands a bridged move of the windows to the window server. The operation runs asynchronously, so the caller
    /// verifies where the windows are afterwards; false if the request could not be issued.
    func performBridgedMove(windowIDs: [Int], toSpaceID spaceID: Int) -> Bool {
        guard let perform = performAsyncBridgedOperation,
              let operationClass = NSClassFromString(Self.bridgedMoveOperationClass),
              let sender = Self.messageSender,
              !windowIDs.isEmpty else {
            return false
        }

        // The operation takes the window IDs as an array of 32 bit numbers
        let numbers = windowIDs.map { NSNumber(value: Int32(truncatingIfNeeded: $0)) }
        let initializer = NSSelectorFromString("initWithWindows:spaceID:")
        guard operationClass.instancesRespond(to: initializer),
              // alloc and init are sent by hand: alloc returns an owned object that init consumes
              let allocated = unsafeBitCast(sender, to: Allocate.self)(operationClass, NSSelectorFromString("alloc")),
              let operation = unsafeBitCast(sender, to: InitWithWindows.self)(
                  allocated, initializer, numbers as CFArray, UInt64(spaceID))?.takeRetainedValue() else {
            return false
        }

        perform(UnsafeRawPointer(Unmanaged.passUnretained(operation).toOpaque()))
        return true
    }
}

// MARK: - Bridged space move

// macos-behavior: bridged-space-move
extension SkyLightAPI {
    /// The window server's operation class for moving a space to another display
    static let bridgedSpaceMoveOperationClass = "SLSBridgedMoveManagedSpaceToDisplayIndexOperation"

    private typealias InitWithSpace = @convention(c) (UnsafeRawPointer, Selector, UInt64, NSString, UInt32) -> Unmanaged<AnyObject>?

    /// Hands a bridged move of a space to the window server: the space goes to the display at `index` among its spaces,
    /// with its identifier and windows. The operation runs asynchronously, so the caller verifies where the space is
    /// afterwards; false if the request could not be issued.
    func performBridgedSpaceMove(spaceID: Int, toDisplay identifier: String, index: Int) -> Bool {
        guard let perform = performAsyncBridgedOperation,
              let operationClass = NSClassFromString(Self.bridgedSpaceMoveOperationClass),
              let sender = Self.messageSender else {
            return false
        }
        let initializer = NSSelectorFromString("initWithSpaceID:displayIdentifier:index:")
        guard operationClass.instancesRespond(to: initializer),
              // alloc and init are sent by hand: alloc returns an owned object that init consumes
              let allocated = unsafeBitCast(sender, to: Allocate.self)(operationClass, NSSelectorFromString("alloc")),
              let operation = unsafeBitCast(sender, to: InitWithSpace.self)(
                  allocated, initializer, UInt64(spaceID), identifier as NSString, UInt32(index))?.takeRetainedValue() else {
            return false
        }
        perform(UnsafeRawPointer(Unmanaged.passUnretained(operation).toOpaque()))
        return true
    }
}
