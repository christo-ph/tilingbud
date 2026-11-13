// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutMenu.swift
//  TilingBud
//
//  The layout of a space as one menu, the same wherever it opens: "Layout of This Space" in the menu bar item's menu,
//  "Layout of Space N" in the window menu, the control bar's Layout and Presets buttons and `space --layout-choose`.
//  On top the modes side by side, each with a preview of the space's windows and the current one marked; saving or
//  resetting the mode; the saved layouts one below the other with the sketch of their variant for the display (grey
//  without one), which of several variants that is, and the active one checked; then saving, stopping, editing and the
//  layout settings. A click or Return chooses, as in any menu. The entries come from `SpaceLayoutChoices`.
//

import AppKit
import SwiftUI

@MainActor
enum LayoutMenu {

    /// How the sketches look: the shape of the space's display and the apps' icons
    nonisolated struct Look {
        /// Width to height of the space's display
        var screenRatio: CGFloat = 16 / 10
        var icon: ((String) -> NSImage)?

        fileprivate var ratio: CGFloat { max(min(screenRatio, 4), 0.5) }
        /// A saved layout's sketch beside its name: 120 points wide, lower on a wide display, at most 60 high on a tall one
        fileprivate var sketchSize: CGSize { CGSize(width: min(120, 60 * ratio), height: min(60, 120 / ratio)) }
        /// A mode's preview: 64 points wide, as high as the display's shape gives
        fileprivate var tileSize: CGSize { CGSize(width: 64, height: max(min(64 / ratio, 64), 24)) }
    }

    /// - Parameters:
    ///   - shortcut: the keys the user bound to a command, shown at its entry
    ///   - choose: runs the chosen entry
    static func make(_ choices: SpaceLayoutChoices, look: Look = Look(), shortcut: (Command) -> KeyCombo?,
                     choose: @escaping (SpaceLayoutChoices.Choice) -> Void) -> NSMenu {
        let menu = NSMenu()
        @discardableResult
        func add(_ title: String, _ choice: SpaceLayoutChoices.Choice) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(Handler.invoke), keyEquivalent: "")
            let handler = Handler { choose(choice) }
            item.target = handler
            // The target is weak: the item keeps its handler
            item.representedObject = handler
            if case .run(let command) = choice, let combo = shortcut(command) {
                item.keyEquivalent = combo.menuKey
                item.keyEquivalentModifierMask = combo.menuModifiers
            }
            menu.addItem(item)
            return item
        }
        func add(_ action: SpaceLayoutChoices.Action) { add(action.title, choices.choice(for: action)) }

        let tiles = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        tiles.view = ModeTilesView(modes: choices.modes, look: look) { mode in choose(.run(choices.command(for: mode))) }
        menu.addItem(tiles)
        choices.modeActions.forEach(add)
        if !choices.saved.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Saved Layouts")))
            for saved in choices.saved {
                let item = add(saved.name, .run(choices.command(for: saved)))
                item.view = SavedLayoutRowView(saved: saved, look: look)
                if saved.plan == nil {
                    // No action: the menu passes it over and it cannot be chosen
                    item.action = nil
                    item.toolTip = String(localized: "No variant for this display")
                }
            }
        }
        menu.addItem(.separator())
        choices.actions.forEach(add)
        return menu
    }

    /// Where the menu's own titles start, from the menu's edge
    fileprivate static let textInset: CGFloat = 14

    /// Closure holder used as target of menu items
    private final class Handler: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func invoke() { run() }
    }
}

// MARK: - Views of menu entries

/// A saved layout as a menu entry: its name with the check mark, and the sketch of its variant at the trailing edge, drawn highlighted while the
/// menu highlights the entry (mouse or arrows); a click chooses it as Return does
private final class SavedLayoutRowView: NSView {

    init(saved: SpaceLayoutChoices.Saved, look: LayoutMenu.Look) {
        let hosting = NSHostingView(rootView: SavedLayoutRow(saved: saved, look: look))
        super.init(frame: CGRect(origin: .zero, size: hosting.fittingSize))
        // The menu widens the entry to its own width, so the sketch reaches the trailing edge
        autoresizingMask = [.width]
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(saved.name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The clicks are the entry's, not the sketch's
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let item = enclosingMenuItem, item.isHighlighted, item.isEnabled else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, item.isEnabled, let menu = item.menu else { return }
        let index = menu.index(of: item)
        menu.cancelTracking()
        menu.performActionForItem(at: index)
    }
}

private struct SavedLayoutRow: View {
    let saved: SpaceLayoutChoices.Saved
    let look: LayoutMenu.Look

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: saved.name).fontWeight(saved.isActive ? .semibold : .regular).lineLimit(1)
                    if saved.isActive { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                }
                if let variant = saved.variant {
                    Text(verbatim: variant).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            PlanSketch(plan: saved.plan ?? LayoutPlan(mode: .bsp), icon: look.icon)
                .frame(width: look.sketchSize.width, height: look.sketchSize.height)
        }
        .opacity(saved.plan == nil ? 0.4 : 1)
        // The inset of the menu's own titles, so the name lines up with "Save Layout…"
        .padding(.horizontal, LayoutMenu.textInset)
        .padding(.vertical, 4)
    }
}

/// The modes side by side as one menu entry, each with a preview of the space's windows and the current one marked;
/// the tile under the mouse stands out and a click chooses it
private final class ModeTilesView: NSView {
    private let modes: [SpaceLayoutChoices.Mode]
    private let look: LayoutMenu.Look
    private let choose: (LayoutMode) -> Void
    private let hosting: NSHostingView<ModeTiles>
    private var hovered: Int? {
        didSet { if hovered != oldValue { hosting.rootView = ModeTiles(modes: modes, look: look, hovered: hovered) } }
    }

    init(modes: [SpaceLayoutChoices.Mode], look: LayoutMenu.Look, choose: @escaping (LayoutMode) -> Void) {
        self.modes = modes
        self.look = look
        self.choose = choose
        hosting = NSHostingView(rootView: ModeTiles(modes: modes, look: look, hovered: nil))
        super.init(frame: CGRect(origin: .zero, size: hosting.fittingSize))
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    /// The tile at a point of the view: the tiles share its width inside the margins
    func tile(at point: NSPoint) -> Int? {
        let inner = bounds.insetBy(dx: ModeTiles.margin, dy: 0)
        guard inner.contains(point), !modes.isEmpty else { return nil }
        return min(Int((point.x - inner.minX) / (inner.width / CGFloat(modes.count))), modes.count - 1)
    }

    override func mouseMoved(with event: NSEvent) { hovered = tile(at: convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func mouseUp(with event: NSEvent) {
        guard let index = tile(at: convert(event.locationInWindow, from: nil)) else { return }
        enclosingMenuItem?.menu?.cancelTracking()
        choose(modes[index].mode)
    }
}

private struct ModeTiles: View {
    /// The tiles' inner edge lines up with the menu's titles
    static let margin: CGFloat = LayoutMenu.textInset - 3

    let modes: [SpaceLayoutChoices.Mode]
    let look: LayoutMenu.Look
    let hovered: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(modes.enumerated()), id: \.offset) { index, mode in
                tile(mode, isHovered: index == hovered)
            }
        }
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 6)
    }

    private func tile(_ mode: SpaceLayoutChoices.Mode, isHovered: Bool) -> some View {
        VStack(spacing: 3) {
            Group {
                if mode.mode == .off || mode.preview?.orderedPlaces.isEmpty != false {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3]))
                        .overlay { Image(nsImage: LayoutSymbol.image(for: mode.mode, size: 14)).foregroundStyle(.secondary) }
                } else if let preview = mode.preview {
                    PlanSketch(plan: preview, icon: look.icon)
                }
            }
            .frame(width: look.tileSize.width, height: look.tileSize.height)
            HStack(spacing: 2) {
                if mode.isCurrent { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                Text(verbatim: mode.mode.shortName).font(.caption).fontWeight(mode.isCurrent ? .semibold : .regular).lineLimit(1)
            }
        }
        .padding(3)
        .background(background(isCurrent: mode.isCurrent, isHovered: isHovered), in: RoundedRectangle(cornerRadius: 6))
    }

    private func background(isCurrent: Bool, isHovered: Bool) -> Color {
        if isHovered { return Color.accentColor.opacity(0.35) }
        return isCurrent ? Color.accentColor.opacity(0.18) : .clear
    }
}
