// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DropPreview.swift
//  TilingBud
//
//  The preview while a managed window is dragged: an overlay of TilingBud's own shows
//  the area the window would get if released here. The drag is followed only between a mouse-down on a managed window
//  and the mouse-up; nothing is placed during the drag.
//

import AppKit

/// What the overlay shows: the areas releasing changes (window server coordinates), each with what happens to it. A
/// drop fills the area the window gets and outlines what it goes beside (a swap only outlines the target); a docked
/// window marks the one area it gets; a move within the space marks the windows that change size.
nonisolated struct DropPreview: Equatable {
    struct Area: Equatable {
        enum Style: Equatable {
            /// Filled in the accent color: where the window lands, or a window that changes
            case filled
            /// Only the border: what the window goes beside, or the window it swaps with
            case outline
        }

        let frame: CGRect
        let text: String
        var style: Style = .filled
    }

    var areas: [Area]

    init(area: CGRect, text: String) {
        areas = [Area(frame: area, text: text)]
    }

    init(areas: [Area]) {
        self.areas = areas
    }

    /// The windows of `after` other than `moved` whose place differs from `before` (every window affected), each with
    /// its new frame and how it changes ("Safari gets narrower", "Safari moves", in the app's language), ordered by
    /// column, then from top to bottom. Nil when no other window changes.
    static func changes(from before: [Int: CGRect], to after: [Int: CGRect], moved: Int, apps: [Int: String]) -> DropPreview? {
        let areas = after.compactMap { id, frame -> Area? in
            guard id != moved, let old = before[id] else { return nil }
            let widthChange = frame.width - old.width, heightChange = frame.height - old.height
            let shift = max(abs(frame.minX - old.minX), abs(frame.minY - old.minY))
            guard max(abs(widthChange), abs(heightChange), shift) > LayoutManager.tolerance else { return nil }
            let app = apps[id] ?? String(localized: "Window \(id)")
            let text: String
            if max(abs(widthChange), abs(heightChange)) <= LayoutManager.tolerance {
                text = String(localized: "\(app) moves")
            } else if abs(widthChange) >= abs(heightChange) {
                text = widthChange < 0 ? String(localized: "\(app) gets narrower") : String(localized: "\(app) gets wider")
            } else {
                text = heightChange < 0 ? String(localized: "\(app) gets shorter") : String(localized: "\(app) gets taller")
            }
            return Area(frame: frame, text: text)
        }
        .sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        return areas.isEmpty ? nil : DropPreview(areas: areas)
    }
}

/// The overlay that marks the areas. A protocol so the controller can be tested without windows.
@MainActor
protocol DropPreviewOverlay: AnyObject {
    /// Shows the areas with what releasing does, or hides the overlay for nil
    func show(_ preview: DropPreview?)
}

@MainActor
final class DropPreviewController {

    private let layout: LayoutManager
    private let overlay: DropPreviewOverlay
    /// A window's frame now, from the window server
    private let currentFrame: (Int) -> CGRect?
    /// Starts following drags (a monitor for `.leftMouseDragged`) and returns what stops it
    private let followDrags: (@escaping (CGPoint) -> Void) -> () -> Void
    /// The managed window the user drags, until the button goes up: the one the press was in, or the one beside it
    /// whose edge the press grabbed, once its frame changes
    private(set) var dragged: Int?
    /// Frames at the press of the windows the press may drag
    private var startFrames: [Int: CGRect] = [:]
    private var stopFollowing: (() -> Void)?

    init(layout: LayoutManager, overlay: DropPreviewOverlay, currentFrame: @escaping (Int) -> CGRect?,
         followDrags: @escaping (@escaping (CGPoint) -> Void) -> () -> Void) {
        self.layout = layout
        self.overlay = overlay
        self.currentFrame = currentFrame
        self.followDrags = followDrags
    }

    /// Whether a drag is followed now (for tests)
    var isFollowing: Bool { stopFollowing != nil }

    /// The button went down: a press inside a managed window, or on the edge of one, may start a move or a resize.
    func mouseDown(at point: CGPoint) {
        mouseUp()
        var ids = layout.managedWindow(at: point).map { [$0] } ?? []
        ids += layout.managedWindows(near: point).filter { !ids.contains($0) }
        startFrames = Dictionary(ids.compactMap { id in currentFrame(id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
        guard let first = ids.first(where: { startFrames[$0] != nil }) else { return }
        dragged = first
        stopFollowing = followDrags { [weak self] point in self?.mouseDragged(to: point) }
    }

    /// The pointer moved with the button held: a moved window shows where it would go, a resized one its new share and
    /// the windows that make room.
    func mouseDragged(to point: CGPoint) {
        if let changed = startFrames.first(where: { id, start in currentFrame(id).map { !Self.isSame($0, start) } ?? false })?.key {
            dragged = changed
        }
        guard let dragged, let start = startFrames[dragged], let now = currentFrame(dragged) else { return }
        let resized = abs(now.width - start.width) > LayoutManager.tolerance || abs(now.height - start.height) > LayoutManager.tolerance
        let moved = abs(now.minX - start.minX) > LayoutManager.tolerance || abs(now.minY - start.minY) > LayoutManager.tolerance
        if resized {
            overlay.show(layout.resizePreview(of: dragged, frame: now))
        } else {
            overlay.show(moved ? layout.dropPreview(of: dragged, at: point, frame: now) : nil)
        }
        // Limit: the window list is read on every drag event; throttle if `sample` shows it during the live check
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= LayoutManager.tolerance && abs(a.minY - b.minY) <= LayoutManager.tolerance
            && abs(a.width - b.width) <= LayoutManager.tolerance && abs(a.height - b.height) <= LayoutManager.tolerance
    }

    /// The button went up: the preview goes away (the layout places the window on its own mouse-up).
    func mouseUp() {
        stopFollowing?()
        stopFollowing = nil
        dragged = nil
        startFrames = [:]
        overlay.show(nil)
    }
}

/// Translucent rounded areas in the accent color, each with its text in its middle on a dark label, above other
/// windows, never taking clicks. The window spans all areas.
final class DropPreviewWindow: NSWindow, DropPreviewOverlay {

    private let primaryDisplayHeight: () -> CGFloat
    private var areaViews: [DropPreviewAreaView] = []

    init(primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 }) {
        self.primaryDisplayHeight = primaryDisplayHeight
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .floating
        animationBehavior = .none
        // Shown on the space the drag happens on, never in the window switcher
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        contentView = NSView()
    }

    func show(_ preview: DropPreview?) {
        guard let preview, let union = preview.areas.map(\.frame).reduce(nil, { $0?.union($1) ?? $1 }) else {
            if isVisible { orderOut(nil) }
            return
        }
        setFrame(ControlBarController.cocoaFrame(union, primaryDisplayHeight: primaryDisplayHeight()), display: false)
        while areaViews.count < preview.areas.count {
            let view = DropPreviewAreaView()
            contentView?.addSubview(view)
            areaViews.append(view)
        }
        for (index, view) in areaViews.enumerated() {
            view.isHidden = index >= preview.areas.count
            guard index < preview.areas.count else { continue }
            let area = preview.areas[index]
            // Window server coordinates grow downwards, the view's upwards
            view.frame = CGRect(x: area.frame.minX - union.minX, y: union.maxY - area.frame.maxY,
                                width: area.frame.width, height: area.frame.height)
            view.text = area.text
            view.style = area.style
        }
        if !isVisible { orderFrontRegardless() }
    }
}

/// One marked area with its text in the middle. The text sits on a dark label of its own: on the translucent area it
/// was hard to read over window content. In a narrow area the text wraps between words, in a smaller size where a word
/// is wider than the area, instead of being cut off ("Safari gets narr…"). An outlined area without text has no label.
final class DropPreviewAreaView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let badge = NSView()

    var style: DropPreview.Area.Style = .filled {
        didSet {
            guard style != oldValue else { return }
            layer?.backgroundColor = Self.fill(for: style)
        }
    }

    private static func fill(for style: DropPreview.Area.Style) -> CGColor {
        style == .filled ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : NSColor.clear.cgColor
    }
    /// The label's padding inside the badge and the badge's distance to the area's edges
    private static let padding: CGFloat = 20, margin: CGFloat = 12
    static let largestTextSize: CGFloat = 24, smallestTextSize: CGFloat = 12
    /// The points a wrapping text field keeps free beside its text (its line fragment padding on either side, with room
    /// for rounding): a word with less room left breaks
    private static let textInset: CGFloat = 6

    var text: String {
        get { label.stringValue }
        set {
            guard label.stringValue != newValue else { return }
            label.stringValue = newValue
            badge.isHidden = newValue.isEmpty
            needsLayout = true
        }
    }

    /// The largest text size, down to `smallestTextSize`, at which every word of `text` fits into `width` with
    /// `textInset`
    static func textSize(for text: String, width: CGFloat) -> CGFloat {
        var size = largestTextSize
        while size > smallestTextSize {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            let widest = text.split(separator: " ").map { String($0).size(withAttributes: [.font: font]).width }.max() ?? 0
            if widest + textInset <= width { break }
            size -= 1
        }
        return size
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Self.fill(for: style)
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 3
        layer?.cornerRadius = 12
        badge.isHidden = true
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        badge.layer?.cornerRadius = 10
        badge.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: Self.largestTextSize, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(label)
        addSubview(badge)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: Self.padding),
            label.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -Self.padding),
            label.topAnchor.constraint(equalTo: badge.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -12),
            badge.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * Self.margin)
        ])
    }

    /// A wrapping label needs the width to wrap at before it can say its height
    override func layout() {
        let width = max(0, bounds.width - 2 * (Self.margin + Self.padding))
        if label.preferredMaxLayoutWidth != width { label.preferredMaxLayoutWidth = width }
        let size = Self.textSize(for: label.stringValue, width: width)
        if label.font?.pointSize != size { label.font = .systemFont(ofSize: size, weight: .semibold) }
        super.layout()
    }

    required init?(coder: NSCoder) { nil }
}
