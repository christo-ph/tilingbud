// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowFocuser.swift
//  TilingBud
//
//  Brings a window of another application to the front and makes it the key window,
//  including windows on other spaces. Public APIs alone cannot do this across apps:
//  activating an app is only a request, and no public call moves key focus.
//
//  Sequence (as used by other window switchers):
//   1. front the process together with the target window (for a window on another space
//      this makes macOS switch to that space)
//   2. make the window key with a synthetic mouse-down aimed far outside the window, so
//      nothing inside the window is clicked and no resize edge is touched
//   3. raise the window within its app through Accessibility
//   4. only for other spaces: restore the front process of the space the user came from
//

import Foundation
import ApplicationServices
import AppKit
import os

/// What to focus and where the user currently is.
nonisolated struct FocusRequest: Equatable {
    let windowID: Int
    let pid: Int
    /// True if the window is on a space that is not currently shown
    let onOtherSpace: Bool
    /// Space currently shown to the user (for restoring its front process)
    let originSpaceID: Int?
    /// Application that was frontmost before the focus change
    let originFrontPid: Int?
}

/// Performs the focus. A protocol so the native backend can be tested without moving
/// real windows.
nonisolated protocol WindowFocusing {
    /// - Throws: `TilingManagerError.windowNotFound` if the window cannot be reached
    func focus(_ request: FocusRequest) throws
    /// Makes a window of the shown space the key window of its app, which comes to the front, without raising the
    /// window above the others (`focus_follows_mouse = "autofocus"`)
    /// - Returns: False when the calls for it are missing
    func focusWithoutRaise(windowID: Int, pid: Int) -> Bool
    /// Puts a window in front of its app's other windows without activating the app or raising it above other apps'
    /// windows: the app opens links, files and new tabs into it
    func raiseWithinItsApp(windowID: Int, pid: Int)
}

nonisolated extension WindowFocusing {
    func focusWithoutRaise(windowID: Int, pid: Int) -> Bool { false }
}

nonisolated struct SystemWindowFocuser: WindowFocusing {
    let api: SkyLightAPI

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "focus")

    func focus(_ request: FocusRequest) throws {
        let windowID = UInt32(truncatingIfNeeded: request.windowID)
        let pid = pid_t(request.pid)

        // A window that was minimized has to be restored before it can come forward
        let element = AXWindowAccess.element(forWindowID: request.windowID, pid: request.pid, api: api)
        if let element, AXWindowAccess.isMinimized(element) {
            AXWindowAccess.setMinimized(false, on: element)
        }
        // A window of a hidden app (Cmd-H) stays hidden when its process is only fronted
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden {
            app.unhide()
        }
        // A window its app put below the normal windows stays behind them when fronted; the app brings it up when it
        // is reopened, as a click on its Dock icon does
        if SystemWindowServer.level(of: request.windowID) == WindowMapping.belowNormalLevel {
            reopen(pid: pid)
        }

        guard let front = api.setFrontProcessWithOptions, let getPSN = api.getProcessForPID else {
            // Without the private calls only the current space can be handled
            try focusWithPublicAPIs(element: element, pid: pid)
            return
        }

        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == 0 else { throw TilingManagerError.windowNotFound }

        if let element { AXWindowAccess.raiseAsMain(element) }
        _ = front(&psn, windowID, SkyLightAPI.frontUserGenerated)
        makeKeyWindow(psn: &psn, windowID: windowID)
        if let element {
            // Once more after fronting, as yabai does: before it the raise orders the window only among its own app's
            // windows, and fronting with the window leaves it behind the window in front (a window on another space
            // is only raised there now)
            // macos-behavior: raise-after-front
            AXWindowAccess.raise(element)
        } else {
            // The app is in front, but without its Accessibility element the window is not raised
            Self.logger.info("window \(request.windowID, privacy: .public) of pid \(request.pid, privacy: .public): no Accessibility element, not raised")
        }

        if request.onOtherSpace {
            restoreOriginSpace(request, getPSN: getPSN)
        }
    }

    func raiseWithinItsApp(windowID: Int, pid: Int) {
        // An app that is not active orders the window only among its own windows (`raise-after-front`)
        guard let element = AXWindowAccess.element(forWindowID: windowID, pid: pid, api: api) else { return }
        AXWindowAccess.raise(element)
    }

    func focusWithoutRaise(windowID: Int, pid: Int) -> Bool {
        guard let front = api.setFrontProcessWithOptions, let getPSN = api.getProcessForPID, api.postEventRecordTo != nil else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid_t(pid), &psn) == 0 else { return false }
        // Fronting the process with the window as user generated, without `AXRaise`, leaves the window where it is
        // macos-behavior: focus-without-raise
        _ = front(&psn, UInt32(truncatingIfNeeded: windowID), SkyLightAPI.frontUserGenerated)
        makeKeyWindow(psn: &psn, windowID: UInt32(truncatingIfNeeded: windowID))
        return true
    }

    // MARK: - Steps

    /// Opens the running app again, which sends it the reopen event of a Dock click
    private func reopen(pid: pid_t) {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { Self.logger.info("reopening pid \(pid, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
        }
        Self.logger.info("pid \(pid, privacy: .public): window below the normal level, app reopened")
    }

    private func makeKeyWindow(psn: inout ProcessSerialNumber, windowID: UInt32) {
        guard let post = api.postEventRecordTo else { return }
        var record = KeyWindowEventRecord.bytes(windowID: windowID)
        _ = post(&psn, &record)
    }

    /// Fronting a window on another space also sets the global front process, which would leave
    /// the space the user came from with the wrong front app; put its previous front app back.
    private func restoreOriginSpace(_ request: FocusRequest, getPSN: SkyLightAPI.GetProcessForPID) {
        guard let setFront = api.spaceSetFrontPSN,
              let connection = api.mainConnectionID?(),
              let originSpace = request.originSpaceID,
              let originPid = request.originFrontPid,
              originPid != request.pid else {
            return
        }
        var originPSN = ProcessSerialNumber()
        guard getPSN(pid_t(originPid), &originPSN) == 0 else { return }
        _ = setFront(connection, UInt64(originSpace), originPSN)
    }

    private func focusWithPublicAPIs(element: AXUIElement?, pid: pid_t) throws {
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw TilingManagerError.windowNotFound }
        if let element { AXWindowAccess.raiseAsMain(element) }
        DispatchQueue.main.async { ActivationHandoff.activate(app) }
    }
}

/// Cooperative activation (macOS 14 and later): an app that is not active cannot activate another
/// one, and a menu bar app like TilingBud is rarely active. It activates itself, hands the
/// activation over and activates the target from itself (Vorssaint's `ActivationHandoff`).
@MainActor
enum ActivationHandoff {
    static func activate(_ app: NSRunningApplication) {
        NSApp.activate()
        NSApp.yieldActivation(to: app)
        if !app.activate(from: .current, options: []) {
            app.activate()
        }
    }
}

/// Layout of the raw event record used to make a window the key window.
///
/// Offsets are the ones used by yabai and Hammerspoon for this record. The point is placed
/// far beyond the bottom-right of any window: NaN or (0, 0) can land on real controls, and a
/// point next to the window frame lies in its resize edge, which macOS 27 acts on.
// macos-behavior: key-window-event-record
nonisolated enum KeyWindowEventRecord {
    /// The window server reads slightly past the 0xf8 byte record, so the buffer is larger
    static let bufferSize = 0x100
    static let recordLength: UInt8 = 0xf8
    static let lengthOffset = 0x04
    static let eventTypeOffset = 0x08
    static let leftMouseDown: UInt8 = 0x01
    static let windowLocationOffset = 0x20
    static let unknownFlagOffset = 0x3a
    static let unknownFlagValue: UInt8 = 0x10
    static let windowIDOffset = 0x3c
    static let offContentPoint = CGPoint(x: 300_000, y: 300_000)

    /// Bytes of a left-mouse-down aimed at the given window.
    static func bytes(windowID: UInt32) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: bufferSize)
        bytes[lengthOffset] = recordLength
        bytes[unknownFlagOffset] = unknownFlagValue
        bytes[eventTypeOffset] = leftMouseDown

        var wid = windowID
        var point = offContentPoint
        withUnsafeBytes(of: &wid) { bytes.replaceSubrange(windowIDOffset..<windowIDOffset + 4, with: $0) }
        withUnsafeBytes(of: &point) {
            bytes.replaceSubrange(windowLocationOffset..<windowLocationOffset + MemoryLayout<CGPoint>.size, with: $0)
        }
        return bytes
    }
}
