// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
import AppKit
import ApplicationServices
@testable import TilingBud

/// Opt in: opens Mission Control, dumps the Accessibility tree of the processes that show it, and closes it.
@MainActor
final class LiveMissionControlProbe: XCTestCase {

    private func describe(_ element: AXUIElement, depth: Int, maxDepth: Int, into lines: inout [String]) {
        func attr(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            if let text = value as? String { return text }
            if let number = value as? NSNumber { return number.stringValue }
            return nil
        }
        let role = attr(kAXRoleAttribute) ?? "-"
        let pairs: [(String, String?)] = [("sub", attr(kAXSubroleAttribute)), ("title", attr(kAXTitleAttribute)), ("desc", attr(kAXDescriptionAttribute)),
                                          ("id", attr(kAXIdentifierAttribute)), ("label", attr("AXLabel"))]
        let parts = pairs.compactMap { pair in pair.1.map { "\(pair.0)=\($0)" } }
        lines.append(String(repeating: "  ", count: depth) + role + " " + parts.joined(separator: " "))
        guard depth < maxDepth else { return }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success, let list = children as? [AXUIElement] {
            for child in list.prefix(40) { describe(child, depth: depth + 1, maxDepth: maxDepth, into: &lines) }
        }
    }

    /// Finds the first element with the given identifier, searching depth first.
    private func find(id: String, in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value) == .success, (value as? String) == id { return element }
        guard depth < 8 else { return nil }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success, let list = children as? [AXUIElement] else { return nil }
        for child in list { if let found = find(id: id, in: child, depth: depth + 1) { return found } }
        return nil
    }

    private func frame(of element: AXUIElement) -> CGRect {
        var position: CFTypeRef?, size: CFTypeRef?
        var point = CGPoint.zero, extent = CGSize.zero
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success, let position {
            AXValueGetValue(position as! AXValue, .cgPoint, &point)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success, let size {
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        }
        return CGRect(origin: point, size: extent)
    }

    private func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return (names as? [String]) ?? []
    }

    func testListActionsOfMissionControlButtons() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MC"] == "1", "opt in")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let open = Process(); open.executableURL = URL(fileURLWithPath: "/usr/bin/open"); open.arguments = ["-a", "Mission Control"]
        try open.run(); open.waitUntilExit()
        try await Task.sleep(for: .seconds(2))
        defer { for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) } }

        // The spaces bar belongs to the Dock on 26 and to WindowManager on 27; one list per display
        let owners = NSWorkspace.shared.runningApplications.filter { ["com.apple.WindowManager", "com.apple.dock"].contains($0.bundleIdentifier ?? "") }
        var lines: [String] = []
        for owner in owners {
            let root = AXUIElementCreateApplication(owner.processIdentifier)
            let adds = MissionControlEditor.findAll(id: "mc.spaces.add", in: root)
            let lists = MissionControlEditor.findAll(id: "mc.spaces.list", in: root)
            lines.append("\(owner.bundleIdentifier ?? "?"): \(adds.count) add buttons, \(lists.count) lists")
            for (listIndex, list) in lists.enumerated() {
                lines.append("list \(listIndex + 1) frame \(frame(of: list)) actions \(actions(of: list))")
                var children: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &children)
                for (index, child) in ((children as? [AXUIElement]) ?? []).enumerated() {
                    lines.append("  desktop \(index + 1) frame \(frame(of: child)) actions \(actions(of: child))")
                }
            }
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_mc_actions.txt")
        try await Task.sleep(for: .seconds(1))
    }

    func testDumpMissionControlTree() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_MC"] == "1", "opt in")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let open = Process(); open.executableURL = URL(fileURLWithPath: "/usr/bin/open"); open.arguments = ["-a", "Mission Control"]
        try open.run(); open.waitUntilExit()
        try await Task.sleep(for: .seconds(2))

        var lines: [String] = []
        for app in NSWorkspace.shared.runningApplications where ["WindowManager", "Dock", "Mission Control"].contains(app.localizedName ?? "") || (app.bundleIdentifier ?? "").contains("WindowManager") {
            lines.append("=== \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "-")) pid \(app.processIdentifier)")
            describe(AXUIElementCreateApplication(app.processIdentifier), depth: 0, maxDepth: 7, into: &lines)
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_mc_tree.txt")

        // Close Mission Control again (Escape)
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }
        try await Task.sleep(for: .seconds(1))
    }
    // MARK: - Spike: move a desktop to another display

    private func post(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Moves the pointer over a spaces bar with real move events, which makes it show its thumbnails
    private func hover(_ point: CGPoint) async throws {
        for offset in stride(from: 30.0, through: 0, by: -3) {
            post(.mouseMoved, at: CGPoint(x: point.x, y: point.y + offset))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(800))
    }

    /// Drags a desktop from one display's spaces bar onto another's, in small steps as a hand would
    private func drag(from start: CGPoint, to end: CGPoint) async throws {
        CGWarpMouseCursorPosition(start)
        try await Task.sleep(for: .milliseconds(300))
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

    /// Spaces per display from the window server: display UUID -> space IDs
    private func spacesPerDisplay() -> [String: [Int]] {
        let api = SkyLightAPI.system
        guard let connection = api.mainConnectionID?(), let copy = api.copyManagedDisplaySpaces,
              let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return [:] }
        var result: [String: [Int]] = [:]
        for display in displays {
            let id = display["Display Identifier"] as? String ?? "?"
            result[id] = (display["Spaces"] as? [[String: Any]] ?? []).compactMap { ($0["id64"] as? Int) ?? ($0["ManagedSpaceID"] as? Int) }
        }
        return result
    }

    /// Opt in (TILINGBUD_LIVE_MC_DRAG=1): drags desktop TILINGBUD_LIVE_MC_DRAG_INDEX (1-based, default the last) of
    /// spaces bar TILINGBUD_LIVE_MC_DRAG_FROM (default 1, the main display) onto bar TILINGBUD_LIVE_MC_DRAG_TARGET, bars
    /// numbered as the probe above lists them, and reports the window server's spaces per display before and after.
    func testDragADesktopToAnotherDisplay() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["TILINGBUD_LIVE_MC_DRAG"] == "1", "opt in")
        try XCTSkipUnless(AXIsProcessTrusted(), "no Accessibility access")
        let from = Int(environment["TILINGBUD_LIVE_MC_DRAG_FROM"] ?? "1") ?? 1
        let targetList = Int(environment["TILINGBUD_LIVE_MC_DRAG_TARGET"] ?? "3") ?? 3
        let index = environment["TILINGBUD_LIVE_MC_DRAG_INDEX"].flatMap(Int.init)
        var report = ["before: \(spacesPerDisplay())"]

        let open = Process(); open.executableURL = URL(fileURLWithPath: "/usr/bin/open"); open.arguments = ["-a", "Mission Control"]
        try open.run(); open.waitUntilExit()
        try await Task.sleep(for: .seconds(1.5))
        defer { for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) } }
        guard let dock = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else { return XCTFail("no Dock") }
        let lists = MissionControlEditor.findAll(id: "mc.spaces.list", in: AXUIElementCreateApplication(dock.processIdentifier))
        guard lists.indices.contains(from - 1), lists.indices.contains(targetList - 1) else { return XCTFail("lists: \(lists.count)") }
        func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

        // Hovering a bar shows its thumbnails; the drag starts on one of them and ends on the other display's bar
        try await hover(center(frame(of: lists[from - 1])))
        var children: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(lists[from - 1], kAXChildrenAttribute as CFString, &children)
        let desktops = (children as? [AXUIElement]) ?? []
        guard let desktop = index.map({ desktops.indices.contains($0 - 1) ? desktops[$0 - 1] : nil }) ?? desktops.last else {
            return XCTFail("no desktop \(index ?? -1) of \(desktops.count)")
        }
        // Where it is let go decides its position: just after the target bar's last desktop makes it the last one
        var targetChildren: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(lists[targetList - 1], kAXChildrenAttribute as CFString, &targetChildren)
        let lastFrame = ((targetChildren as? [AXUIElement]) ?? []).last.map(frame(of:))
        let targetBar = frame(of: lists[targetList - 1])
        let drop = lastFrame.map { CGPoint(x: $0.maxX + 40, y: $0.midY) } ?? center(targetBar)
        report.append("drag \(frame(of: desktop)) -> \(drop) on bar \(targetBar)")
        try await drag(from: center(frame(of: desktop)), to: drop)
        try await Task.sleep(for: .seconds(1))
        report.append("after: \(spacesPerDisplay())")
        try LiveReport.write(report.joined(separator: "\n"), to: "/tmp/tilingbud_mc_drag.txt")
    }
}

/// Opt in: tries to order an own overlay window directly above another app's window.
@MainActor
final class LiveOverlayOrderProbe: XCTestCase {
    func testOrderOverlayAboveForeignWindow() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_OVERLAY"] == "1", "opt in")
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let ownPid = Int(ProcessInfo.processInfo.processIdentifier)
        let candidates = info.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? Int) != ownPid }
        // A window that has other windows in front of it, so "directly above" differs from "topmost"
        let index = try XCTUnwrap(candidates.indices.dropFirst().first, "needs at least two windows")
        let target = candidates[index]
        let targetID = try XCTUnwrap(target[kCGWindowNumber as String] as? Int)
        let targetBounds = CGRect(dictionaryRepresentation: target[kCGWindowBounds as String] as! CFDictionary)!

        let overlay = NSWindow(contentRect: NSRect(x: targetBounds.minX, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = NSColor.red.withAlphaComponent(0.01)
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        overlay.hasShadow = false
        overlay.collectionBehavior = [.canJoinAllSpaces, .stationary]
        overlay.level = .normal
        overlay.orderFront(nil)
        overlay.order(.above, relativeTo: targetID)
        try await Task.sleep(for: .milliseconds(400))
        defer { overlay.close() }

        let after = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let ids = after.compactMap { $0[kCGWindowNumber as String] as? Int }
        let overlayIndex = ids.firstIndex(of: overlay.windowNumber)
        let targetIndex = ids.firstIndex(of: targetID)
        let text = "target \(target[kCGWindowOwnerName as String] ?? "?") id \(targetID) at \(targetIndex.map(String.init) ?? "-"); overlay id \(overlay.windowNumber) at \(overlayIndex.map(String.init) ?? "-") (directly above = target index - 1)"
        try LiveReport.write(text, to: "/tmp/tilingbud_overlay_order.txt")
    }
}
