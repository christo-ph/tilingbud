// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MissionControlEditor.swift
//  TilingBud
//
//  Creates and removes spaces by operating Mission Control through Accessibility. The window
//  server offers no such call to a normal process (a directly created space is not attached to
//  any display), but Mission Control's own "add desktop" button and the "remove desktop" action
//  of each desktop are exposed to Accessibility: on macOS 27 by com.apple.WindowManager, before by
//  the Dock (see `missionControlOwners`).
//

import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import os

/// What the native backend needs to edit spaces; a protocol so the logic can be tested. Displays are given by their
/// UUID; a position counts every space of the display in Mission Control's order, full-screen spaces included.
@MainActor
protocol SpaceEditing {
    /// Adds a desktop on the display.
    func addSpace(onDisplay display: String) async throws
    /// Removes the desktop at this 1-based position on that display.
    func removeSpace(atPosition position: Int, onDisplay display: String) async throws
    /// Moves the desktop at this 1-based position on a display to the end of another display's desktops.
    func moveSpace(atPosition position: Int, onDisplay display: String, toDisplay target: String) async throws
}

@MainActor
struct MissionControlEditor: SpaceEditing {

    /// Processes that draw Mission Control, looked in in this order: `com.apple.WindowManager` on macOS 27 (measured),
    /// the Dock before (it drew Mission Control up to macOS 26; Hammerspoon's `hs.spaces` uses its tree)
    static let missionControlOwners = ["com.apple.WindowManager", "com.apple.dock"]
    static let addButtonID = "mc.spaces.add"
    static let listID = "mc.spaces.list"
    static let removeAction = "AXRemoveDesktop"

    /// How long to wait for Mission Control to show its spaces bar
    var openTimeout: Duration = .seconds(4)

    /// Effects on the desktop, replaced in tests
    var isMissionControlOpen: @MainActor () -> Bool = MissionControlState.isOpenNow
    var showMissionControl: @MainActor () throws -> Void = MissionControlEditor.openMissionControl
    var hideMissionControl: @MainActor () -> Void = MissionControlEditor.closeMissionControl
    var findSpacesBarRoot: @MainActor () -> AXUIElement? = MissionControlEditor.spacesBarRoot

    func addSpace(onDisplay display: String) async throws {
        try await withMissionControl { root in
            guard let button = Self.element(Self.addButtonID, onDisplay: display, in: root) else {
                throw TilingManagerError.invalidTarget("Mission Control shows no spaces bar on display \(display)")
            }
            guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                throw TilingManagerError.operationFailed("Mission Control did not accept the add-space press")
            }
        }
    }

    func removeSpace(atPosition position: Int, onDisplay display: String) async throws {
        try await withMissionControl { root in
            guard let bar = Self.element(Self.listID, onDisplay: display, in: root) else {
                throw TilingManagerError.invalidTarget("Mission Control shows no spaces bar on display \(display)")
            }
            let desktops = Self.children(of: bar)
            guard desktops.indices.contains(position - 1) else {
                throw TilingManagerError.invalidTarget("Mission Control shows \(desktops.count) spaces on the display, no space \(position)")
            }
            guard AXUIElementPerformAction(desktops[position - 1], Self.removeAction as CFString) == .success else {
                throw TilingManagerError.operationFailed("Mission Control did not accept removing space \(position)")
            }
        }
    }

    /// Mission Control offers no action to move a desktop, but a desktop dragged onto another display's spaces bar goes
    /// there and keeps its identity; where it is let go decides its position. The bar shows its thumbnails only
    /// while the pointer moves over it (26.6.2, SIP on, 2026-09-29).
    // macos-behavior: mission-control-desktop-drag
    func moveSpace(atPosition position: Int, onDisplay display: String, toDisplay targetDisplay: String) async throws {
        try await withMissionControl { root in
            guard let source = Self.element(Self.listID, onDisplay: display, in: root),
                  let target = Self.element(Self.listID, onDisplay: targetDisplay, in: root) else {
                throw TilingManagerError.invalidTarget("Mission Control shows no spaces bar on display \(display) or \(targetDisplay)")
            }
            let sourceBar = Self.frame(of: source)
            try await Self.hover(CGPoint(x: sourceBar.midX, y: sourceBar.midY))
            let desktops = Self.children(of: source)
            guard desktops.indices.contains(position - 1) else {
                throw TilingManagerError.invalidTarget("Mission Control shows \(desktops.count) spaces on the display, no space \(position)")
            }
            let desktop = Self.frame(of: desktops[position - 1])
            // Let go just after the target's last desktop, so the moved one becomes its last
            let targetBar = Self.frame(of: target)
            let drop = Self.children(of: target).last.map { Self.frame(of: $0) }.map { CGPoint(x: $0.maxX + 40, y: $0.midY) }
                ?? CGPoint(x: targetBar.midX, y: targetBar.midY)
            try await Self.drag(from: CGPoint(x: desktop.midX, y: desktop.midY), to: drop)
        }
    }

    // MARK: - Pointer

    private static func post(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Moves the pointer onto a spaces bar with move events (a warp alone does not open the bar)
    private static func hover(_ point: CGPoint) async throws {
        for offset in stride(from: 30.0, through: 0, by: -3) {
            post(.mouseMoved, at: CGPoint(x: point.x, y: point.y + offset))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(800))
    }

    /// Drags in small steps, as a hand would
    private static func drag(from start: CGPoint, to end: CGPoint) async throws {
        post(.leftMouseDown, at: start)
        try await Task.sleep(for: .milliseconds(300))
        let steps = 40
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(400))
        post(.leftMouseUp, at: end)
        try await Task.sleep(for: .milliseconds(800))
    }

    // MARK: - Mission Control session

    /// Runs `work` while Mission Control is open. Mission Control is closed afterwards only if it
    /// was opened here. Which process shows the spaces bar is looked up while it is shown: on 26.6.2
    /// `com.apple.WindowManager` was not running (2026-09-29). Whether it is open comes from the window list: on
    /// 27.0.1 WindowManager keeps the spaces bar in its Accessibility tree after Mission Control closed, with the
    /// desktops of the last time it was open (2026-10-01). The window list still shows Mission Control for a moment
    /// after Escape closed it, so an edit right after another one finds it "open", sees it close and opens it again
    /// (27.0.1, 2026-10-02: the removal right after an addition waited for a spaces bar that never came).
    // macos-behavior: mission-control-space-editing
    private func withMissionControl(_ work: (AXUIElement) async throws -> Void) async throws {
        var openedHere = false
        if !isMissionControlOpen() {
            try showMissionControl()
            openedHere = true
        }
        defer { if openedHere { hideMissionControl() } }

        let deadline = ContinuousClock.now.advanced(by: openTimeout)
        var root = isMissionControlOpen() ? findSpacesBarRoot() : nil
        while root == nil {
            if !openedHere && !isMissionControlOpen() {
                try showMissionControl()
                openedHere = true
            }
            if ContinuousClock.now >= deadline {
                throw TilingManagerError.operationFailed(
                    "no spaces bar in Mission Control's Accessibility tree (looked in \(Self.missionControlOwners.joined(separator: ", ")))")
            }
            try? await Task.sleep(for: .milliseconds(100))
            root = isMissionControlOpen() ? findSpacesBarRoot() : nil
        }
        if let root { try await work(root) }
        try? await Task.sleep(for: .milliseconds(400))   // let Mission Control finish before it is closed
    }

    /// The Accessibility root of the process showing Mission Control's spaces bar, while the bar is shown
    private static func spacesBarRoot() -> AXUIElement? {
        for owner in missionControlOwners {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == owner }) else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 2)
            if !findAll(id: addButtonID, in: root).isEmpty {
                logger.info("Mission Control's spaces bar found in \(owner, privacy: .public) on macOS \(MacOSVersion.current.description, privacy: .public)")
                return root
            }
        }
        return nil
    }

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "capabilities")

    private static func openMissionControl() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Mission Control"]
        try process.run()
        process.waitUntilExit()
    }

    /// Closes Mission Control with Escape.
    private static func closeMissionControl() {
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Accessibility search

    static let displayGroupID = "mc.display"

    /// The element (spaces bar, add button) shown on a display, looked up inside the `mc.display` group that covers the
    /// display. The order in the tree is no display order: on 27.0.1 with two displays the first bar was not the one of
    /// the window server's first display (2026-10-01); and the add button can report a position off its display: x 7840
    /// on a wide main display right after a second display was disconnected (2026-10-26), so only the group's frame counts.
    /// A tree without such groups is matched by the element's own position.
    // macos-behavior: mission-control-bar-order
    private static func element(_ id: String, onDisplay display: String, in root: AXUIElement) -> AXUIElement? {
        guard let bounds = SystemSpaceSwitchDriver.bounds(ofDisplay: display) else { return nil }
        func isOnDisplay(_ element: AXUIElement) -> Bool {
            let frame = frame(of: element)
            return bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        let groups = findAll(id: displayGroupID, in: root)
        if groups.isEmpty { return findAll(id: id, in: root).first(where: isOnDisplay) }
        return groups.first(where: isOnDisplay).flatMap { findAll(id: id, in: $0).first }
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var children: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        return (children as? [AXUIElement]) ?? []
    }

    /// Position and size of an element in global coordinates (origin top left)
    private static func frame(of element: AXUIElement) -> CGRect {
        var position: CFTypeRef?, size: CFTypeRef?
        var origin = CGPoint.zero, extent = CGSize.zero
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
           let position, CFGetTypeID(position) == AXValueGetTypeID() {
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
           let size, CFGetTypeID(size) == AXValueGetTypeID() {
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        }
        return CGRect(origin: origin, size: extent)
    }

    /// All elements with the identifier, in tree order (one per display for the spaces bar).
    static func findAll(id: String, in element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        var found: [AXUIElement] = []
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value) == .success, (value as? String) == id {
            found.append(element)
        }
        guard depth < 8 else { return found }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success, let list = children as? [AXUIElement] {
            for child in list { found.append(contentsOf: findAll(id: id, in: child, depth: depth + 1)) }
        }
        return found
    }
}
