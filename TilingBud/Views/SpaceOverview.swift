// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceOverview.swift
//  TilingBud
//
//  The overview of a space (`space --overview`): every window of the space as a box to
//  scale where its layout puts it, a `scroll` row at its full length with the part the screen shows marked. A click or
//  Return focuses the window (the row scrolls to it), the arrow keys move the choice, Escape closes it.
//

import AppKit
import SwiftUI

/// The boxes of the overview, scaled to fit; pure, so it is tested without windows
nonisolated struct SpaceOverview: Equatable {
    struct Box: Equatable {
        let id: Int
        let frame: CGRect
        let app: String
        let title: String
    }

    /// In reading order: by column, then from top to bottom
    let boxes: [Box]
    /// The part of the row the screen shows
    let inView: CGRect
    let size: CGSize

    /// - Parameters:
    ///   - frames: where the layout puts each window (window server coordinates)
    ///   - inView: the space's area on its screen
    ///   - names: app and title per window
    ///   - fitting: the largest size the overview may take
    init(frames: [Int: CGRect], inView: CGRect, names: [Int: (app: String, title: String)], fitting: CGSize) {
        let bounds = frames.values.reduce(inView) { $0.union($1) }
        let scale = bounds.width > 0 && bounds.height > 0
            ? min(fitting.width / bounds.width, fitting.height / bounds.height) : 0
        func scaled(_ rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX - bounds.minX) * scale, y: (rect.minY - bounds.minY) * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }
        boxes = frames.map { id, frame in
            Box(id: id, frame: scaled(frame), app: names[id]?.app ?? "", title: names[id]?.title ?? "")
        }
        .sorted { ($0.frame.minX, $0.frame.minY, $0.id) < ($1.frame.minX, $1.frame.minY, $1.id) }
        self.inView = scaled(inView)
        size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }

    /// The window `step` boxes on from `id` in reading order, kept at the ends; the first one without a choice
    func box(after id: Int?, step: Int) -> Int? {
        guard !boxes.isEmpty else { return nil }
        guard let index = boxes.firstIndex(where: { $0.id == id }) else { return boxes.first?.id }
        return boxes[min(max(index + step, 0), boxes.count - 1)].id
    }
}

struct SpaceOverviewView: View {
    let title: String
    /// The boxes scaled to fit the room the panel gives them
    let overview: (CGSize) -> SpaceOverview
    /// The room for the boxes when the panel opens
    let fitting: CGSize
    let icon: (Int) -> NSImage
    let choose: (Int) -> Void
    let close: () -> Void
    @State var selected: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            GeometryReader { room in
                boxes(overview(room.size))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 240, idealWidth: initial.size.width, minHeight: 120, idealHeight: initial.size.height)
            Text("Click or ← → and Return: go to the window · Escape: close")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // The title stands in the hidden title bar's row: the boxes keep the room the panel was sized for, without a
        // band above them
        .ignoresSafeArea(edges: .top)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { selected = initial.box(after: selected, step: -1); return .handled }
        .onKeyPress(.rightArrow) { selected = initial.box(after: selected, step: 1); return .handled }
        .onKeyPress(.return) {
            if let selected { choose(selected) }
            return .handled
        }
        .onKeyPress(.escape) { close(); return .handled }
    }

    /// The reading order does not depend on the scale
    private var initial: SpaceOverview { overview(fitting) }

    private func boxes(_ overview: SpaceOverview) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(overview.boxes, id: \.id) { box in
                boxView(box)
                    .frame(width: max(box.frame.width - 4, 1), height: max(box.frame.height - 4, 1))
                    .offset(x: box.frame.minX + 2, y: box.frame.minY + 2)
            }
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .frame(width: overview.inView.width, height: overview.inView.height)
                .offset(x: overview.inView.minX, y: overview.inView.minY)
                .allowsHitTesting(false)
        }
        .frame(width: overview.size.width, height: overview.size.height, alignment: .topLeading)
    }

    private func boxView(_ box: SpaceOverview.Box) -> some View {
        let isSelected = box.id == selected
        return VStack(spacing: 4) {
            Image(nsImage: icon(box.id)).resizable().frame(width: 28, height: 28)
            Text(box.app).font(.caption).fontWeight(.medium).lineLimit(1)
            if !box.title.isEmpty {
                Text(box.title).font(.caption2).foregroundColor(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.15)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: isSelected ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { choose(box.id) }
        .onHover { if $0 { selected = box.id } }
    }
}

/// Shows one overview at a time over the display under the pointer; it closes when it loses the focus
@MainActor
final class SpaceOverviewPanel {

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var panel: NSPanel?
    private var resignObserver: NSObjectProtocol?

    func show(title: String, overview: @escaping (CGSize) -> SpaceOverview, fitting: CGSize, focused: Int?,
              icon: @escaping (Int) -> NSImage, choose: @escaping (Int) -> Void) {
        close()
        let view = SpaceOverviewView(title: title, overview: overview, fitting: fitting, icon: icon,
                                     choose: { [weak self] id in self?.close(); choose(id) },
                                     close: { [weak self] in self?.close() },
                                     selected: focused)
        let panel = Panel(contentViewController: NSHostingController(rootView: view))
        panel.styleMask = [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel]
        // Resizable by its edges; Escape closes it, so it shows none of the title bar's buttons
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        // Sized to its content first: the frame before that is not the one shown, and centering it put the panel off center
        panel.placeInTheMiddle()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
