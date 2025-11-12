// SPDX-License-Identifier: GPL-3.0-or-later
//
//  NativeCapabilities.swift
//  TilingBud
//
//  Decides which capabilities the native backend can offer, based on which
//  private symbols were resolved. Capabilities nothing evaluates
//  are reported as unavailable.
//

import Foundation
import CoreGraphics
import os

nonisolated enum NativeCapabilities {

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    /// Computes the status of every capability.
    ///
    /// - Parameter api: The resolved private functions
    /// - Returns: A status for every `Capability` case
    static func evaluate(api: SkyLightAPI) -> [Capability: CapabilityStatus] {
        var result: [Capability: CapabilityStatus] = [:]

        for capability in Capability.allCases {
            result[capability] = .unavailable(code: .notEvaluated)
        }

        if api.mainConnectionID == nil {
            result[.spaceListing] = .unavailable(code: .missingConnection)
            result[.windowSpaceMapping] = .unavailable(code: .missingConnection)
        } else {
            result[.spaceListing] = api.copyManagedDisplaySpaces != nil
                ? .available(mechanism: .spacesManagedDisplay)
                : .unavailable(code: .missingSpaceList)

            if api.copySpacesForWindows != nil {
                result[.windowSpaceMapping] = .available(mechanism: .mappingSpacesForWindows)
            } else if api.copyWindowsWithOptionsAndTags != nil {
                result[.windowSpaceMapping] = .available(mechanism: .mappingWindowsPerSpace)
            } else {
                result[.windowSpaceMapping] = .unavailable(code: .missingWindowSpaces)
            }
        }

        // Focus: window IDs to AX elements are required; the process/key-window calls add
        // cross-space focus
        if api.axUIElementGetWindow == nil {
            result[.focus] = .unavailable(code: .missingWindowID)
        } else if api.setFrontProcessWithOptions != nil, api.postEventRecordTo != nil, api.getProcessForPID != nil {
            result[.focus] = .available(mechanism: .focusFrontProcess)
        } else {
            result[.focus] = .available(mechanism: .focusAXRaise)
        }

        // Switching needs the space listing to read the result; the mechanisms themselves can only
        // be judged by trying (the switcher verifies every attempt)
        if result[.spaceListing]?.isAvailable == true {
            result[.spaceSwitching] = .available(
                mechanism: SpaceGestureEvents.requiresAugmentation() ? .switchStrategiesPayload : .switchStrategies,
                verification: .unverified)
        } else {
            result[.spaceSwitching] = .unavailable(code: .needsSpaceList)
        }

        result[.spaceManagement] = result[.spaceListing]?.isAvailable == true
            ? .available(mechanism: .spaceEditMissionControl, verification: .unverified)
            : .unavailable(code: .needsSpaceList)

        // Which strategy moves is decided by NativeManager from its strategies; here only the
        // prerequisite of all of them: the result must be verifiable
        result[.windowMove] = api.copySpacesForWindows != nil
            ? .available(mechanism: .moveStrategies, verification: .unverified)
            : .unavailable(code: .missingMoveCheck)

        result[.tiling] = api.axUIElementGetWindow != nil
            ? .available(mechanism: .tilingAXFrames)
            : .unavailable(code: .missingWindowID)

        // Window properties: "all spaces" works per application; always on top is kept by the
        // floating stacker (see NativeManager.windowPropertyStatuses)
        result[.windowProperties] = api.processAssignToAllSpaces != nil && api.processAssignToSpace != nil
            ? .available(mechanism: .propertiesProcessAssignment)
            : .unavailable(code: .missingProcessAssignment)

        // Borders and shortcuts use only public API (overlay windows, Carbon hot keys)
        result[.borders] = .available(mechanism: .bordersOverlay)
        result[.shortcuts] = .available(mechanism: .shortcutsCarbon)
        // The swipe's event tap is created when it is switched on, which reports a failure (`RowSwipe`)
        result[.rowSwipe] = .available(mechanism: .rowSwipeTap)

        return result
    }

    /// Calls the real read functions once and checks that the data is plausible, downgrading
    /// capabilities whose data is unusable even though their symbols resolved. This is what
    /// notices a macOS update that silently changed a return value.
    ///
    /// - Parameters:
    ///   - statuses: Statuses from `evaluate`, updated in place
    ///   - source: Where to read spaces and windows
    ///   - ownPid: PID of this app (its windows are ignored)
    static func applySelfTest(to statuses: inout [Capability: CapabilityStatus], source: WindowServerSource, ownPid: Int) {
        guard statuses[.spaceListing]?.isAvailable == true else { return }

        // Space listing: parses, and every display has exactly one identifiable active space
        guard let raw = source.displaySpaces() else {
            statuses[.spaceListing] = .unavailable(code: .selfTestNoData)
            statuses[.windowSpaceMapping] = .unavailable(code: .selfTestNoData)
            return
        }
        let displays: [RawDisplay]
        do {
            displays = try SpaceListing.parse(raw)
        } catch {
            statuses[.spaceListing] = .unavailable(code: .selfTestUnusable, detail: error.text.english)
            statuses[.windowSpaceMapping] = .unavailable(code: .selfTestUnusable)
            return
        }

        var activeSpaceIDs: [String: Int] = [:]
        for display in displays {
            if let id = source.currentSpace(ofDisplay: display.identifier) { activeSpaceIDs[display.identifier] = id }
        }
        let listed = SpaceListing.build(
            displays: displays, activeSpaceIDs: activeSpaceIDs,
            focusedDisplayIdentifier: source.focusedDisplayIdentifier())
        for display in displays where !listed.contains(where: { $0.displayIdentifier == display.identifier && $0.space.isVisible }) {
            statuses[.spaceListing] = .unavailable(code: .selfTestNoActiveSpace, detail: display.identifier)
            return
        }

        // Window mapping: if application windows exist, at least one must map to a known space
        guard statuses[.windowSpaceMapping]?.isAvailable == true else { return }
        let infos = source.allWindowInfos()
        let candidates = infos.filter {
            ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? Int) != ownPid
                && (($0[kCGWindowOwnerName as String] as? String)?.isEmpty == false)
        }
        guard !candidates.isEmpty else { return }
        let ids = candidates.compactMap { $0[kCGWindowNumber as String] as? Int }
        let byWindow = source.spaceIDs(forWindows: ids)
        let known = Set(listed.map { $0.space.id })
        if !byWindow.values.contains(where: { $0.contains(where: known.contains) }) {
            statuses[.windowSpaceMapping] = .unavailable(code: .selfTestNoMappedWindow)
        }
    }

    /// Writes the OS version and build, the SIP state, the version profile, the resolved private
    /// symbols and each capability's status to the log.
    static func logStatus(_ statuses: [Capability: CapabilityStatus], api: SkyLightAPI, profile: MacOSVersionProfile) {
        logger.info("macOS \(MacOSVersion.current.description, privacy: .public), SIP \(SystemIntegrity.current.description, privacy: .public), version profile \(profile.name, privacy: .public)")
        for entry in api.resolutionReport {
            logger.info("symbol \(entry.symbol, privacy: .public): \(entry.resolved ? "resolved" : "missing", privacy: .public)")
        }
        for capability in Capability.allCases {
            let status = statuses[capability] ?? .unavailable(code: .notEvaluated)
            let state = status.isAvailable ? "available" : "unavailable"
            logger.info("capability \(capability.rawValue, privacy: .public): \(state, privacy: .public) (\(status.summary, privacy: .public))")
        }
    }
}
