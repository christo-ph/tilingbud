// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveStatusItemReplicantProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_LIVE_STATUS_ITEM_REPLICANT=1): shows one extra status item for 30 s whose delegate
//  answers AppKit's private `createReplicantViewOfStatusItem:`, to see whether the copies ("replicants") macOS shows
//  on the other menu bars can carry an own view that knows its display. Each view shows its item's display and a counter
//  that is redrawn every second. With `=click` the item stays 60 s and every click on a view is reported. With `=width`
//  the copies on the second display get their own length (60 pt from second 3, the item 170 pt from second 10, the copies
//  60 pt again from second 16). Report: /tmp/tilingbud_status_replicants.txt; the menu bar strips (top-left
//  coordinates, one "x,y,w,h" per line) are written to /tmp/tilingbud_menu_bar_strips.txt for captures from outside.
//

import XCTest
import AppKit
@testable import TilingBud

/// Draws the display of its status item (the replicant's `_displayIdentifier`) and a counter.
private final class DisplayNameView: NSView {
    let role: String
    weak var item: NSStatusItem?
    var counter = 0
    private let label = CATextLayer()
    private(set) var screenNames: [String] = []
    private(set) var drawCount = 0

    init(role: String, item: NSStatusItem?) {
        self.role = role
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: 160, height: 22))
        wantsLayer = true
        layer?.cornerRadius = 4
        label.fontSize = 13
        label.foregroundColor = NSColor.white.cgColor
        label.contentsScale = 2
        label.frame = bounds.insetBy(dx: 4, dy: 3)
        layer?.addSublayer(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        drawCount += 1
        let identifier = ownItem.flatMap { $0.value(forKey: "_displayIdentifier") as? String }
        let screen = NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return false }
            return CFUUIDCreateString(nil, uuid) as String == identifier
        }
        let name = screen?.localizedName ?? "?"
        let color = screen == nil ? NSColor.systemGray : screen == NSScreen.screens.first ? NSColor.systemBlue : NSColor.systemOrange
        layer?.backgroundColor = color.cgColor
        label.frame = bounds.insetBy(dx: 4, dy: 3)
        label.string = "\(name.split(separator: " ").first ?? "?") \(Int(window?.frame.width ?? bounds.width)) pt #\(counter)"
    }

    /// The status item (original or replicant) whose window holds this view; the item passed to
    /// `createReplicantViewOfStatusItem:` is the original.
    var ownItem: NSObject? {
        guard let window, window.responds(to: NSSelectorFromString("statusItem")) else { return nil }
        return window.value(forKey: "statusItem") as? NSObject
    }

    /// Where the window server shows this view's window (top-left coordinates); AppKit's frame of a replicant window
    /// is not updated because another process positions it.
    var windowServerBounds: CGRect? {
        guard let number = window?.windowNumber, let windowID = CGWindowID(exactly: number), windowID > 0,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    /// Clicks of all views, in order: which view, its display, AppKit's position and the pointer.
    nonisolated(unsafe) static var clicks: [String] = []

    override func mouseDown(with event: NSEvent) {
        let inView = convert(event.locationInWindow, from: nil)
        let display = ownItem.flatMap { $0.value(forKey: "_displayIdentifier") as? String }?.prefix(4) ?? "-"
        Self.clicks.append("\(role) display \(display) at \(Date().timeIntervalSince1970): locationInWindow \(event.locationInWindow), in view \(inView), "
                           + "view width \(bounds.width), pointer \(NSEvent.mouseLocation), window frame \(window?.frame ?? .zero)")
        counter += 1000
        needsDisplay = true
    }

    var windowServerDescription: String {
        guard let number = window?.windowNumber else { return "no window" }
        guard let windowID = CGWindowID(exactly: number) else { return "window number \(number) is no window server ID" }
        let onScreen = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?
            .first?[kCGWindowIsOnscreen as String] as? Bool ?? false
        return "window \(number) bounds \(windowServerBounds.map { "\($0)" } ?? "-") on screen \(onScreen)"
    }

    private var moveObserver: NSObjectProtocol?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        moveObserver = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let display = self.ownItem.flatMap { $0.value(forKey: "_displayIdentifier") as? String }?.prefix(4) ?? "-"
                    Self.clicks.append("\(self.role) window moved to \(window.frame), display \(display), at \(Date().timeIntervalSince1970)")
                    self.needsDisplay = true
                    self.displayIfNeeded()
                }
            }
        }
        screenNames.append(window?.screen?.localizedName ?? "-")
        needsDisplay = true
    }
}

/// Answers the optional `NSStatusItemDelegate` method AppKit asks in `-[NSStatusItem _customReplicantView]`.
private final class ReplicantDelegate: NSObject {
    private(set) var createdViews: [DisplayNameView] = []

    @objc(createReplicantViewOfStatusItem:)
    func createReplicantView(of item: NSStatusItem) -> NSView {
        let view = DisplayNameView(role: "copy \(createdViews.count + 1)", item: item)
        createdViews.append(view)
        return view
    }
}

@MainActor
final class LiveStatusItemReplicantProbe: XCTestCase {

    private typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?

    private func privateObject(_ object: AnyObject, _ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(object_getClass(object), selector) else { return nil }
        let getter = unsafeBitCast(method_getImplementation(method), to: ObjectGetter.self)
        return getter(object, selector)?.takeUnretainedValue()
    }

    private func replicants(of item: NSStatusItem) -> [NSStatusItem] {
        guard let ivar = class_getInstanceVariable(NSStatusItem.self, "_replicants"),
              let set = object_getIvar(item, ivar) as? NSSet else { return [] }
        return set.allObjects.compactMap { $0 as? NSStatusItem }
    }

    private func describe(_ item: NSStatusItem, _ title: String) -> String {
        let view = privateObject(item, "view") ?? item.button
        let window = (view as? NSView)?.window
        let drawn = (view as? DisplayNameView).map { ", own view drawn \($0.drawCount)x" } ?? ""
        let scene = (item as NSObject).value(forKey: "_variantScene") as AnyObject?
        let settings = scene.flatMap { privateObject($0, "hostSettings") ?? privateObject($0, "settings") }
        let sceneText = "\n      variant scene \(scene.map { "\($0)" } ?? "nil")\n      settings \(settings.map { "\($0)" } ?? "nil")"
        return "\(title): display \(privateObject(item, "_displayIdentifier").map { "\($0)" } ?? "nil"), "
            + "window screen \(window?.screen?.localizedName ?? "-"), window frame \(window.map { "\($0.frame)" } ?? "-"), "
            + "view \(view.map { NSStringFromClass(type(of: $0)) } ?? "nil")\(drawn)\(sceneText)"
    }

    /// The second display's copies, with their windows
    private func secondDisplayCopyWindows(of item: NSStatusItem) -> [NSWindow] {
        let secondDisplay = NSScreen.screens.dropFirst().first.flatMap(DisplayFacts.init(screen:))?.uuid ?? ""
        return replicants(of: item).compactMap { copy in
            guard (copy.value(forKey: "_displayIdentifier") as? String)?.caseInsensitiveCompare(secondDisplay) == .orderedSame else { return nil }
            return copy.value(forKey: "_window") as? NSWindow
        }
    }

    /// How long Control Center takes to show a copy that grew, per way of asking it (`=grow`)
    private func measureGrowth(of item: NSStatusItem, primary: NSView) async throws {
        item.length = 400
        primary.setFrameSize(NSSize(width: 400, height: 22))
        try await Task.sleep(for: .seconds(3))
        let windows = secondDisplayCopyWindows(of: item)
        try XCTSkipIf(windows.isEmpty, "no copy on the second display")
        var lines = ["copies on the second display: \(windows.count)"]
        let variants = ["A copy only", "B nudge after", "C nudge after + flush", "D nudge before"]
        for round in 1...3 {
            for variant in variants {
                windows.forEach { _ = StatusItemPrivateAPI.setOwnLength(80, ofCopyWindow: $0) }
                item.length = 401
                try await Task.sleep(for: .milliseconds(100))
                item.length = 400
                try await Task.sleep(for: .milliseconds(900))
                let narrow = windows.map { Int($0.frame.width) }
                let start = Date()
                if variant.hasPrefix("D") { item.length = 401 }
                windows.forEach { _ = StatusItemPrivateAPI.setOwnLength(400, ofCopyWindow: $0) }
                if variant.hasPrefix("B") || variant.hasPrefix("C") { item.length = 401 }
                if variant.hasPrefix("C") { CATransaction.flush() }
                var shownAfter: Int?
                for _ in 0..<150 {
                    if windows.allSatisfy({ $0.frame.width >= 416 }) { shownAfter = Int(Date().timeIntervalSince(start) * 1000); break }
                    try await Task.sleep(for: .milliseconds(5))
                }
                item.length = 400
                lines.append("round \(round) \(variant): narrow \(narrow) → wide after \(shownAfter.map { "\($0) ms" } ?? "no change in 750 ms")")
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_status_replicants.txt")
    }

    func testReplicantsCarryAnOwnViewPerDisplay() async throws {
        try XCTSkipUnless(["1", "click", "width", "grow"].contains(ProcessInfo.processInfo.environment["TILINGBUD_LIVE_STATUS_ITEM_REPLICANT"]),
                          "opt in with TEST_RUNNER_TILINGBUD_LIVE_STATUS_ITEM_REPLICANT=1: shows a status item for 30 s")
        try XCTSkipUnless(NSScreen.screens.count >= 2, "needs two displays")
        let delegate = ReplicantDelegate()
        let item = NSStatusBar.system.statusItem(withLength: 160)
        item.perform(NSSelectorFromString("setDelegate:"), with: delegate)
        let primary = DisplayNameView(role: "item", item: item)
        let mainHeight = NSScreen.screens[0].frame.height
        let strips = NSScreen.screens.map { "\(Int($0.frame.minX)),\(Int(mainHeight - $0.frame.maxY)),\(Int($0.frame.width)),34" }
        try strips.joined(separator: "\n").write(toFile: "/tmp/tilingbud_menu_bar_strips.txt", atomically: true, encoding: .utf8)
        item.perform(NSSelectorFromString("setView:"), with: primary)

        var lines = ["screens: \(NSScreen.screens.map(\.localizedName).joined(separator: ", "))",
                     "delegate: \(privateObject(item, "delegate").map { "\($0)" } ?? "nil")"]
        let mode = ProcessInfo.processInfo.environment["TILINGBUD_LIVE_STATUS_ITEM_REPLICANT"]
        if mode == "grow" {
            try await measureGrowth(of: item, primary: primary)
            NSStatusBar.system.removeStatusItem(item)
            return
        }
        let clickMode = mode == "click"
        let secondDisplay = NSScreen.screens.dropFirst().first.flatMap(DisplayFacts.init(screen:))?.uuid
        for second in 1...(clickMode ? 60 : 30) {
            if mode == "width" {
                if second == 1 {
                    item.length = 400
                    primary.setFrameSize(NSSize(width: 400, height: 22))
                }
                let narrow = (5..<15).contains(second) || second >= 20
                if second == 15 { item.length = 401 }
                if second == 16 { item.length = 400 }
                var lengths: [String] = []
                for replicant in replicants(of: item) {
                    let display = replicant.value(forKey: "_displayIdentifier") as? String
                    guard display?.caseInsensitiveCompare(secondDisplay ?? "") == .orderedSame,
                          let window = replicant.value(forKey: "_window") as? NSWindow else { continue }
                    _ = StatusItemPrivateAPI.setOwnLength(narrow ? 80 : 400, ofCopyWindow: window)
                    lengths.append("\(window.frame.width)")
                }
                try await Task.sleep(for: .seconds(1))
                lines.append("second \(second): item \(item.length), second display copies before \(lengths.joined(separator: ", ")), set \(narrow ? 80 : 400)")
            } else {
                try await Task.sleep(for: .seconds(1))
            }
            for view in [primary] + delegate.createdViews {
                view.counter = second
                view.needsDisplay = true
            }
            guard second == 2 || second == 12 else { continue }
            try await Task.sleep(for: .milliseconds(200))
            lines.append("after \(second) s:")
            lines.append("  " + describe(item, "item") + ", own view drawn \(primary.drawCount)x")
            for (index, replicant) in replicants(of: item).enumerated() {
                lines.append("  " + describe(replicant, "replicant \(index + 1)"))
            }
            lines.append("  created own views: " + delegate.createdViews
                .map { "\($0.role): \($0.windowServerDescription), drawn \($0.drawCount)x" }.joined(separator: "\n    "))
            lines.append("  item: \(primary.windowServerDescription)")
        }
        lines.append("clicks:")
        lines += DisplayNameView.clicks.map { "  " + $0 }
        try LiveReport.write(lines.joined(separator: "\n"), to: "/tmp/tilingbud_status_replicants.txt")
        NSStatusBar.system.removeStatusItem(item)
    }
}
