// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LivePillRenderProbe.swift
//  TilingBudTests
//
//  Opt in (TEST_RUNNER_TILINGBUD_RENDER_PILLS=1): draws example pills with the menu bar options of the configuration
//  file into /tmp/tilingbud_pills.png (four times enlarged, dark menu bar), to look at the drawing without a screen
//  capture. Reads the file, writes nothing else and touches no window.
//

import XCTest
import AppKit
@testable import TilingBud

@MainActor
final class LivePillRenderProbe: XCTestCase {

    func testRenderPillsWithTheFilesOptions() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TILINGBUD_RENDER_PILLS"] == "1",
                          "opt in with TEST_RUNNER_TILINGBUD_RENDER_PILLS=1")
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/TilingBud/config.toml")
        let options = AppConfig.from(TOMLLite.parse(try String(contentsOf: file, encoding: .utf8))).config.menuBar

        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 0, height: MenuBarLayout.menuBarHeight))
        view.isInteractive = false
        view.appearance = NSAppearance(named: .darkAqua)
        view.options = options
        let apps = ["/System/Applications/Mail.app", "/System/Applications/Calendar.app", "/System/Applications/Notes.app"]
        var windowID = 0
        for number in 1...3 {
            let windows = apps.prefix(number == 1 ? 3 : number).map { path -> Window in
                windowID += 1
                return Window(id: windowID, pid: windowID, app: path, title: path, space: number, frame: Window.WindowFrame(x: 0, y: 0, w: 800, h: 600),
                              hasFocus: number == 1 && windowID == 1, state: number == 1 ? .shown : .otherSpace, isSticky: false)
            }
            view.spaces.append(Space(id: number, index: number, label: "Dev", type: .float, display: 1,
                                     hasFocus: number == 1, isVisible: number == 1))
            view.spaceWindows[number] = windows
        }
        view.icon = { NSWorkspace.shared.icon(forFile: $0.app) }
        view.focusedWindow = view.spaceWindows[1]?.first?.withTitle("Inbox")
        let layout = view.makeLayout()
        view.updateSpaces(totalWidth: layout.totalLength)

        let scale: CGFloat = 4
        let size = CGSize(width: layout.totalLength * scale, height: MenuBarLayout.menuBarHeight * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.12, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.scaleBy(x: scale, y: scale)
        view.layer?.render(in: context)
        let image = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: "/tmp/tilingbud_pills.png"))
        let frames = layout.pills.map { "pill \($0.spaceIndex): \(NSStringFromRect($0.frame)) slots \($0.slotX) block \($0.labelBlock.map(NSStringFromRect) ?? "-")" }
        try LiveReport.write(frames.joined(separator: "\n"), to: "/tmp/tilingbud_pills.txt")
    }
}
