// SPDX-License-Identifier: GPL-3.0-or-later
//
//  MenuBarStatusView.swift
//  TilingBud
//
//  Simple menu bar view with minimal layer hierarchy
//

import Cocoa
import os
import ObjectiveC

// The pills are drawn with layers, not with NSTextField / NSImageView subviews: on macOS 27 every subview
// inside a status item makes AppKit re-render the item's snapshots ("replicants") endlessly (the app sat at
// ~100 % CPU), while layers cost nothing at rest.

// macos-behavior: status-item-no-subviews
/// Text drawn by a text layer.
private final class StatusLabel {
    let backing = CATextLayer()
    var layer: CALayer? { backing }

    /// The color as asked for (may be dynamic); the layer holds it resolved for the current appearance.
    var textColor: NSColor

    init(text: String, font: NSFont, color: NSColor, alignment: CATextLayerAlignmentMode = .left, truncates: Bool = false) {
        textColor = color
        backing.string = text
        backing.font = font
        backing.fontSize = font.pointSize
        backing.alignmentMode = alignment
        backing.truncationMode = truncates ? .end : .none
        backing.isWrapped = false
        backing.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        backing.actions = StatusLabel.staticActions
    }

    var stringValue: String {
        get { (backing.string as? String) ?? "" }
        set { if newValue != stringValue { backing.string = newValue } }
    }

    var frame: NSRect {
        get { backing.frame }
        set { if backing.frame != newValue { backing.frame = newValue } }
    }

    static let staticActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "string": NSNull(), "foregroundColor": NSNull()]

    func applyColor(_ resolved: CGColor) { backing.foregroundColor = resolved }
    func removeFromSuperview() { backing.removeFromSuperlayer() }
}

/// An app icon drawn by a layer, with an optional window count badge.
private final class StatusIcon {
    let backing = CALayer()
    private let badge = CATextLayer()
    var layer: CALayer? { backing }

    init(frame: NSRect) {
        backing.frame = frame
        backing.contentsGravity = .resizeAspect
        backing.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        backing.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(), "zPosition": NSNull()]

        badge.font = NSFont.systemFont(ofSize: 8, weight: .bold)
        badge.fontSize = 8
        badge.foregroundColor = NSColor.white.cgColor
        badge.alignmentMode = .center
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        badge.cornerRadius = 4
        badge.contentsScale = backing.contentsScale
        badge.isHidden = true
        backing.addSublayer(badge)
    }

    var image: NSImage? {
        didSet { backing.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    }

    var frame: NSRect {
        get { backing.frame }
        set { if backing.frame != newValue { backing.frame = newValue } }
    }

    var alphaValue: CGFloat {
        get { CGFloat(backing.opacity) }
        set { backing.opacity = Float(newValue) }
    }

    /// Shows the number of windows the icon stands for; hides the badge for a single window.
    func setBadge(count: Int) {
        guard count > 1 else {
            badge.isHidden = true
            return
        }
        let text = "\(count)"
        let width = max(8, CGFloat(text.count) * 5 + 4)
        badge.string = text
        badge.frame = CGRect(x: backing.bounds.width - width, y: 0, width: width, height: 9)
        badge.isHidden = false
    }

    func removeFromSuperview() { backing.removeFromSuperlayer() }
}

class MenuBarStatusView: NSView {
    var spaces: [Space] = []
    /// The windows of each space in its order (`SpaceWindowList`), by space ID: the icons and the hover list
    var spaceWindows: [Int: [Window]] = [:]
    /// The focused window, whose title the focused pill shows
    var focusedWindow: Window?
    /// The app icon of a window (the Settings preview gives its sample windows the icons of real apps)
    var icon: (Window) -> NSImage = { AppIcons.shared.icon(for: $0) }
    /// The title of the front window of each shown space without the focus (the other displays), by space ID
    var shownWindowTitles: [Int: String] = [:]
    /// Runs a command as a shortcut runs it: a click on a pill switches to its space, a click on a window row focuses it
    var run: (Command) -> Void = { _ in }
    /// The context menu of a window row
    var windowMenu: WindowMenu?
    weak var contextMenuRef: NSMenu?

    // Reusable view components - no pill containers
    private var labels: [Int: [StatusLabel]] = [:]         // keyed by space index, one per label segment
    private var backgrounds: [Int: CALayer] = [:]          // keyed by space index
    private var iconContainers: [Int: [StatusIcon]] = [:]  // keyed by space index, array of icons
    private var titleLabels: [Int: StatusLabel] = [:]      // keyed by space index
    private var layoutSymbols: [Int: [CAShapeLayer]] = [:]   // keyed by space index, one per symbol of its label
    private var labelBlocks: [Int: CALayer] = [:]           // keyed by space index, inside the pill's background
    private var separatorLayers: [CALayer] = []             // between display groups
    private var dividerLayers: [CALayer] = []               // between the segments of a segmented bar
    private var modeBlock: CALayer?                         // the active shortcut mode, before the pills
    private var modeLabel: StatusLabel?
    private var updateMark: CALayer?                        // an available update, before the pills

    /// Off for a drawing only (the Settings preview): no hover highlight, no window list under the pointer, no clicks
    var isInteractive = true {
        didSet { updateTrackingAreas() }
    }

    /// The layout mode of a space, for the label part `layout`
    var layoutMode: (Space) -> LayoutMode = { _ in .off }

    /// What to show (`[menu_bar]` of the configuration); set before `updateSpaces`
    var options = MenuBarConfig()

    /// The active shortcut mode's name, drawn on a block before the pills; set before `updateSpaces`
    var modeName: String?

    /// Whether the mark of an available update comes first; set before `updateSpaces`
    var showsUpdate = false

    /// A click on the update mark
    var onUpdateClick: () -> Void = {}

    /// The shortcuts that switch to a space, by its number or its name, for the labels
    var switchShortcuts = SpaceSwitchShortcuts()


    // Hover tooltip
    private var trackingArea: NSTrackingArea?
    private var hoverPanel: NSPanel?
    private var hoverTimer: Timer?
    private var hoveredSpaceIndex: Int? = nil  // Track which space is being hovered
    private var currentPanelSpaceId: Int? = nil  // Track which space panel is showing

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        // Add single click gesture for entire view
        let clickGesture = NSClickGestureRecognizer(target: self, action: #selector(handleSpaceClick(_:)))
        addGestureRecognizer(clickGesture)

        // Enable tracking for hover
        setupTrackingArea()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    /// Vibrancy blends the menu bar material into everything drawn here once the item is at
    /// rest, which washes out the app icons ("milky"). The item draws its own translucent pills,
    /// so it opts out and shows its colors as they are.
    // macos-behavior: status-item-no-vibrancy
    override var allowsVibrancy: Bool {
        return false
    }

    /// Draws the pills for the current spaces and options. Nothing here animates: Core Animation would otherwise fade
    /// layers in and out (0.25 s) when a view gets other spaces, and blend the pill colors on a focus change.
    func updateSpaces(totalWidth: CGFloat? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Update frame FIRST if totalWidth was provided
        if let totalWidth = totalWidth {
            frame = NSRect(x: 0, y: 0, width: totalWidth, height: 22)
        }

        // Remove components for spaces that no longer exist or are not shown
        let currentSpaceIndices = Set(shownSpaces.map { $0.index })
        for index in labels.keys {
            if !currentSpaceIndices.contains(index) {
                labels[index]?.forEach { $0.removeFromSuperview() }
                labels.removeValue(forKey: index)
                backgrounds[index]?.removeFromSuperlayer()
                backgrounds.removeValue(forKey: index)
                labelBlocks.removeValue(forKey: index)
                iconContainers[index]?.forEach { $0.removeFromSuperview() }
                iconContainers.removeValue(forKey: index)
                titleLabels[index]?.removeFromSuperview()
                titleLabels.removeValue(forKey: index)
                layoutSymbols[index]?.forEach { $0.removeFromSuperlayer() }
                layoutSymbols.removeValue(forKey: index)
            }
        }

        let height = bounds.height
        let layout = makeLayout()

        separatorLayers.forEach { $0.removeFromSuperlayer() }
        separatorLayers = layout.separators.map { x in
            let separator = CALayer()
            separator.frame = CGRect(x: x - 0.5, y: height * 0.25, width: 1, height: height * 0.5)
            separator.backgroundColor = resolvedCGColor(NSColor.tertiaryLabelColor)
            layer?.addSublayer(separator)
            return separator
        }
        dividerLayers.forEach { $0.removeFromSuperlayer() }
        dividerLayers = layout.dividers.map { x in
            let divider = CALayer()
            divider.frame = backingAlignedRect(CGRect(x: x - 0.5, y: 0, width: 1, height: height), options: .alignAllEdgesNearest)
            let gray = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? layout.theme.dividerGray : 1 - layout.theme.dividerGray
            divider.backgroundColor = CGColor(gray: gray, alpha: 1)
            layer?.addSublayer(divider)
            return divider
        }
        drawMode(layout)
        drawUpdateMark(layout)
        let highlightActive = options.highlightActiveIcon
        let compactIconView = options.compactIcons

        for (space, pill) in zip(shownSpaces, layout.pills) {
            let isFocused = space.hasFocus
            let icons = displayedIcons(of: space)

            let emphasis = PillEmphasis(space: space, isHovered: hoveredSpaceIndex == space.index)
            drawBackground(of: pill, space: space, emphasis: emphasis, theme: layout.theme)

            // Space label - one layer per segment, reused while the number of segments stays
            let segments = label(of: space)
            var segmentLabels = labels[space.index] ?? []
            if segmentLabels.count != segments.count {
                segmentLabels.forEach { $0.removeFromSuperview() }
                segmentLabels = segments.indices.map { _ in
                    let label = StatusLabel(text: "", font: MenuBarLayout.spaceNameFont, color: NSColor.labelColor)
                    layer?.addSublayer(label.backing)
                    return label
                }
                labels[space.index] = segmentLabels
            }
            var symbolCount = 0
            for (position, segment) in segments.enumerated() {
                let label = segmentLabels[position]
                if segment.isSymbol {
                    label.stringValue = ""
                    drawSymbol(segment.kind, number: symbolCount, in: pill.labelFrames[position], of: space,
                               color: contentColor(onBlock: isOnBlock(position, of: segments.count, theme: layout.theme), emphasis: emphasis, theme: layout.theme))
                    symbolCount += 1
                    continue
                }
                let font = PillLayout.font(of: segment)
                label.backing.font = font
                label.backing.fontSize = font.pointSize
                label.stringValue = pill.labelTexts[position]
                label.frame = backingAlignedRect(pill.labelFrames[position], options: .alignAllEdgesNearest)
                let alpha = segment.kind == .shortcut ? layout.theme.shortcutAlpha : 1
                label.applyColor(contentColor(onBlock: isOnBlock(position, of: segments.count, theme: layout.theme), emphasis: emphasis,
                                              theme: layout.theme, times: alpha))
            }

            if let symbols = layoutSymbols[space.index], symbols.count > symbolCount {
                symbols[symbolCount...].forEach { $0.removeFromSuperlayer() }
                layoutSymbols[space.index] = Array(symbols.prefix(symbolCount))
            }

            // The title fills the reserved area of the focused pill; any other state removes it, also turning the option off
            if let titleFrame = pill.titleFrame,
               let title = space.hasFocus ? focusedWindow.map(SpaceEntries.title) : shownWindowTitles[space.id] {
                let titleLabel: StatusLabel
                if let existing = titleLabels[space.index] {
                    titleLabel = existing
                    titleLabel.stringValue = title
                } else {
                    titleLabel = StatusLabel(text: title, font: MenuBarLayout.windowTitleFont, color: NSColor.labelColor, truncates: true)
                    layer?.addSublayer(titleLabel.backing)
                    titleLabels[space.index] = titleLabel
                }
                titleLabel.frame = backingAlignedRect(titleFrame, options: .alignAllEdgesNearest)
                titleLabel.applyColor(contentColor(onBlock: layout.theme.labelBlock == .pill, emphasis: emphasis, theme: layout.theme))
            } else if let titleLabel = titleLabels.removeValue(forKey: space.index) {
                titleLabel.removeFromSuperview()
            }

            // App icons - reuse or create, one per slot
            var existingIcons = iconContainers[space.index] ?? []
            if existingIcons.count > pill.slotX.count {
                existingIcons[pill.slotX.count...].forEach { $0.removeFromSuperview() }
                existingIcons = Array(existingIcons.prefix(pill.slotX.count))
            }
            for (slot, slotX) in pill.slotX.enumerated() {
                let entry = icons[slot]
                let isHighlighted = highlightActive && isFocused && entry.holdsFocus
                // Centered in the slot, so a highlighted (larger) icon does not shift anything
                let iconSize: CGFloat = isHighlighted ? MenuBarLayout.iconSizeHighlighted : MenuBarLayout.iconSizeNormal
                let iconFrame = NSRect(x: slotX + (MenuBarLayout.iconSizeMax - iconSize) / 2, y: (height - iconSize) / 2,
                                       width: iconSize, height: iconSize)

                let iconView: StatusIcon
                if slot < existingIcons.count {
                    iconView = existingIcons[slot]
                    iconView.frame = iconFrame
                } else {
                    iconView = StatusIcon(frame: iconFrame)
                    layer?.addSublayer(iconView.backing)
                    existingIcons.append(iconView)
                }
                iconView.image = icon(entry.window)
                iconView.setBadge(count: entry.count)
                iconView.alphaValue = isHighlighted ? MenuBarLayout.iconAlphaHighlighted : MenuBarLayout.iconAlphaNormal
                // Compact icons overlap: earlier ones in front, the highlighted one in front of all
                iconView.layer?.zPosition = isHighlighted ? 100 : (compactIconView ? -CGFloat(slot) : 0)
            }
            iconContainers[space.index] = existingIcons
        }
        applyBackingScale()
    }

    /// The label of a space from `[menu_bar] label`: its name (the backend's label, which holds the configured
    /// name), its number, its switch shortcut and its layout mode
    private func label(of space: Space, parts: [SpaceLabelPart]? = nil) -> [SpaceLabelPart.Segment] {
        SpaceLabelPart.segments(parts ?? options.label, name: space.label, number: space.labelNumber, shortcut: switchShortcuts.combo(for: space),
                                layout: layoutMode(space), isFullScreen: space.type == .fullscreen, icon: space.icon,
                                keepsSavedLayout: space.savedLayout != nil)
    }

    /// The pill's fill from the theme, without an outline; a segmented bar is rounded only at its ends. The label block is a sublayer of the fill, so the fill's corners clip it and it always lies below the label.
    private func drawBackground(of pill: PillLayout.Pill, space: Space, emphasis: PillEmphasis, theme: PillTheme) {
        let background: CALayer
        if let existing = backgrounds[space.index] {
            background = existing
        } else {
            background = CALayer()
            background.masksToBounds = true
            // Below everything drawn on the pill: compact icons use negative z positions to overlap, and an opaque fill
            // above them hid them (whole-pill block)
            background.zPosition = Self.backgroundZPosition
            background.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "cornerRadius": NSNull()]
            layer?.addSublayer(background)
            backgrounds[space.index] = background
        }
        background.frame = pill.frame
        background.cornerRadius = theme.cornerRadius
        background.maskedCorners = Self.roundedCorners(of: pill, theme: theme)
        background.backgroundColor = labelColor(times: theme.fillAlpha(emphasis))

        guard let blockFrame = pill.labelBlock else {
            labelBlocks.removeValue(forKey: space.index)?.removeFromSuperlayer()
            return
        }
        let block: CALayer
        if let existing = labelBlocks[space.index] {
            block = existing
        } else {
            block = CALayer()
            block.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
            background.addSublayer(block)
            labelBlocks[space.index] = block
        }
        block.frame = blockFrame.offsetBy(dx: -pill.frame.minX, dy: -pill.frame.minY)
        let ownColor = theme.blockColor.nsColor.map(resolvedCGColor)
        let fill = theme.hasSolidBlock(emphasis) ? ownColor ?? resolvedCGColor(NSColor.textBackgroundColor) : ownColor ?? labelColor(times: 1)
        block.backgroundColor = fill.copy(alpha: fill.alpha * theme.blockAlpha(emphasis)) ?? fill
    }

    static let backgroundZPosition: CGFloat = -1000

    /// The mode's block in the accent color with its name in white; removed when no mode is on
    private func drawMode(_ layout: PillLayout) {
        guard let blockFrame = layout.modeBlock, let textFrame = layout.modeTextFrame, let modeName else {
            modeBlock?.removeFromSuperlayer()
            modeBlock = nil
            modeLabel?.removeFromSuperview()
            modeLabel = nil
            return
        }
        let block = modeBlock ?? CALayer()
        if modeBlock == nil {
            block.zPosition = Self.backgroundZPosition
            layer?.addSublayer(block)
            modeBlock = block
        }
        block.frame = blockFrame
        block.cornerRadius = layout.theme.cornerRadius
        block.backgroundColor = resolvedCGColor(NSColor.controlAccentColor)
        let label = modeLabel ?? StatusLabel(text: "", font: MenuBarLayout.spaceNameFont, color: .white)
        if modeLabel == nil {
            layer?.addSublayer(label.backing)
            modeLabel = label
        }
        label.stringValue = modeName
        label.frame = backingAlignedRect(textFrame, options: .alignAllEdgesNearest)
        label.applyColor(CGColor(gray: 1, alpha: 1))
    }

    /// The mark of an available update in orange
    private func drawUpdateMark(_ layout: PillLayout) {
        updateMark = drawSymbol(updateMark, named: "arrow.up.circle.fill", color: .systemOrange, in: layout.updateFrame)
    }

    /// An SF Symbol cutting the color out of a filled square, as a space's own symbol is drawn; removed without a frame
    private func drawSymbol(_ existing: CALayer?, named name: String, color: NSColor, in frame: CGRect?) -> CALayer? {
        guard let frame else {
            existing?.removeFromSuperlayer()
            return nil
        }
        let symbol = existing ?? CALayer()
        if existing == nil {
            let mask = CALayer()
            mask.contentsGravity = .resizeAspect
            mask.contents = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            symbol.mask = mask
            layer?.addSublayer(symbol)
        }
        symbol.frame = backingAlignedRect(frame, options: .alignAllEdgesNearest)
        symbol.mask?.frame = CGRect(origin: .zero, size: frame.size)
        symbol.mask?.contentsScale = window?.backingScaleFactor ?? 2
        symbol.backgroundColor = resolvedCGColor(color)
        return symbol
    }

    /// Every corner of a separate pill; in a segmented bar only the outer corners of its first and last pill
    static func roundedCorners(of pill: PillLayout.Pill, theme: PillTheme) -> CACornerMask {
        guard theme.isSegmented else {
            return [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        }
        var corners: CACornerMask = []
        if pill.isGroupStart { corners.formUnion([.layerMinXMinYCorner, .layerMinXMaxYCorner]) }
        if pill.isGroupEnd { corners.formUnion([.layerMaxXMinYCorner, .layerMaxXMaxYCorner]) }
        return corners
    }

    /// A symbol of a space's label in the label's color (the `number`th symbol of the label): its layout mode, its
    /// saved layout, full screen or its own SF Symbol; layout `off` leaves the place empty
    private func drawSymbol(_ kind: SpaceLabelPart.Segment.Kind, number: Int, in frame: NSRect, of space: Space, color: CGColor) {
        var symbols = layoutSymbols[space.index] ?? []
        let symbol: CAShapeLayer
        if number < symbols.count {
            symbol = symbols[number]
        } else {
            symbol = CAShapeLayer()
            symbol.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "fillColor": NSNull(),
                              "backgroundColor": NSNull(), "contents": NSNull()]
            layer?.addSublayer(symbol)
            symbols.append(symbol)
            layoutSymbols[space.index] = symbols
        }
        symbol.frame = frame
        let box = CGRect(origin: .zero, size: frame.size)
        symbol.mask = nil
        symbol.backgroundColor = nil
        switch kind {
        case .layout(let mode): symbol.path = LayoutSymbol.path(for: mode, in: box)
        case .fullScreen: symbol.path = LayoutSymbol.fullScreenPath(in: box)
        case .savedLayout: symbol.path = LayoutSymbol.savedLayoutPath(in: box)
        case .icon(let icon):
            // The symbol's shape cuts the label's color out of a filled square
            symbol.path = nil
            let mask = CALayer()
            mask.frame = box
            mask.contentsGravity = .resizeAspect
            mask.contentsScale = window?.backingScaleFactor ?? 2
            mask.contents = icon.image(size: frame.height)
            symbol.mask = mask
            symbol.backgroundColor = color
        case .number, .name, .shortcut: symbol.path = nil
        }
        symbol.fillColor = color
    }

    /// The icons of a space as shown, in the space's order (`SpaceEntries`)
    private func displayedIcons(of space: Space) -> [WindowEntry] {
        SpaceEntries.entries(spaceWindows[space.id] ?? [], grouping: options.iconGrouping, includesSticky: options.showStickyWindows)
    }

    /// Frames of every pill for the current spaces, icons and options
    /// The layout with the view's options, or with others (e.g. a shrink step) to learn their length
    func makeLayout(options: MenuBarConfig? = nil) -> PillLayout {
        let options = options ?? self.options
        let shown = shownSpaces
        return PillLayout(shown.enumerated().map { position, space in
            PillLayout.Input(spaceIndex: space.index, label: label(of: space, parts: options.label), icons: displayedIcons(of: space).count,
                             showsTitle: space.isVisible, startsGroup: position > 0 && shown[position - 1].display != space.display)
        }, options: options, height: bounds.height > 0 ? bounds.height : MenuBarLayout.menuBarHeight, mode: modeName,
                          update: showsUpdate)
    }

    /// The display this view is drawn on (its UUID), for `displays = "own"`; nil where it is not known
    var displayIdentifier: String?

    /// The spaces the pills show: every display's with `displays = "all"`; with `own` those of the display this view
    /// is on; with `active`, and with `own` while the view's display is not known, those of the display with the
    /// focused space. With `show = "current"` only the shown space of each of them.
    var shownSpaces: [Space] {
        let sorted = spaces.sorted { $0.index < $1.index }.filter { options.show != .current || $0.isVisible }
        switch options.displays {
        case .all:
            return sorted
        case .own where displayIdentifier != nil && sorted.contains(where: { $0.displayIdentifier == displayIdentifier }):
            return sorted.filter { $0.displayIdentifier == displayIdentifier }
        case .own, .active:
            guard let active = spaces.first(where: \.hasFocus)?.display ?? sorted.first?.display else { return sorted }
            return sorted.filter { $0.display == active }
        }
    }

    /// The color resolved for the item's current appearance (dynamic colors such as labelColor follow the menu bar).
    /// The menu bar's label color (as the other menu bar items draw) with its own alpha scaled: the theme's alphas are
    /// fractions of it, so even an "opaque" fill is as white as the other items' symbols, not whiter
    private func labelColor(times factor: CGFloat) -> CGColor {
        let color = resolvedCGColor(NSColor.labelColor)
        return color.copy(alpha: color.alpha * factor) ?? color
    }

    /// Whether the label part at `position` stands on the block
    private func isOnBlock(_ position: Int, of partCount: Int, theme: PillTheme) -> Bool {
        position < theme.partsOnBlock(of: partCount)
    }

    /// The label color, or black or white on a solid block of a color of its own, whichever reads better there
    private func contentColor(onBlock: Bool, emphasis: PillEmphasis, theme: PillTheme, times factor: CGFloat = 1) -> CGColor {
        guard onBlock, theme.hasSolidBlock(emphasis), let block = theme.blockColor.nsColor else { return labelColor(times: factor) }
        let color = MenuBarConfig.BlockColor.textColor(on: resolvedCGColor(block))
        return color.copy(alpha: factor) ?? color
    }

    private func resolvedCGColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }

    /// Text and symbols are rendered at the pixel density of the display the view is on, not of the main display,
    /// so they are as sharp as the other menu bar items on every display
    private func applyBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        func apply(_ layer: CALayer) {
            if layer.contentsScale != scale { layer.contentsScale = scale }
            layer.sublayers?.forEach(apply)
        }
        layer?.sublayers?.forEach(apply)
    }

    /// The view moved to a display with another pixel density
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSpaces()
    }

    /// The menu bar changed between light and dark: every color is resolved again (text, fills, badges, symbols).
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSpaces()
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: NSView.noIntrinsicMetric, height: 22)
    }

    /// Where the pointer is, in this view's coordinates.
    ///
    /// The click position that AppKit reports for a status item is the center of the item on
    /// current macOS versions (the menu bar forwards the click as a click on the item as a
    /// whole), so it cannot tell the pills apart. The pointer's own position can.
    // macos-behavior: status-item-click-center
    /// Where the view is shown on screen when its window cannot tell: a copy of the item on another menu bar, which
    /// Control Center places itself. Nil: the window's frame is right.
    var shownFrame: NSRect?

    /// A rectangle of the view in screen coordinates
    private func screenRect(of rect: NSRect) -> NSRect? {
        if let shownFrame { return rect.offsetBy(dx: shownFrame.minX, dy: shownFrame.minY) }
        guard let window else { return nil }
        return window.convertToScreen(convert(rect, to: nil))
    }

    private func pointerLocationInView(fallback: NSPoint) -> NSPoint {
        let pointer = NSEvent.mouseLocation
        if let shownFrame { return NSPoint(x: pointer.x - shownFrame.minX, y: pointer.y - shownFrame.minY) }
        guard let window else { return fallback }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return convert(inWindow, from: nil)
    }

    @objc private func handleSpaceClick(_ gesture: NSClickGestureRecognizer) {
        guard isInteractive else { return }
        let location = pointerLocationInView(fallback: gesture.location(in: self))
        let layout = makeLayout()
        if let updateFrame = layout.updateFrame, updateFrame.insetBy(dx: -4, dy: -4).contains(location) {
            onUpdateClick()
            return
        }

        // Find which space was clicked based on background layers
        for (index, background) in backgrounds {
            if background.frame.contains(location) {
                // Visual feedback on background layer
                let originalAlpha = background.opacity

                CATransaction.begin()
                CATransaction.setAnimationDuration(0.1)
                background.opacity = 0.7
                CATransaction.setCompletionBlock {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.1)
                    background.opacity = originalAlpha
                    CATransaction.commit()
                }
                CATransaction.commit()

                switchToSpace(index: index)
                return
            }
        }
    }

    /// Switches to the space as `space --focus` does; the store shows the switch at once (`SpaceStore.showSwitch`)
    private func switchToSpace(index: Int) {
        guard let space = spaces.first(where: { $0.index == index }) else { return }
        run(.focusSpace(.index(space.number), display: .number(space.display)))
    }

    // MARK: - Tracking Area for Hover

    private func setupTrackingArea() {
        guard isInteractive else { return }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        setupTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) {
        pointerMoved()
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved()
    }

    override func mouseExited(with event: NSEvent) {
        pointerExited()
    }

    /// The pointer moved over the view: marks the pill under it and shows its window list. Called by the view's own
    /// mouse events and, for a copy of the item on another menu bar (which gets no mouse events), by `StatusItemCopies`.
    func pointerMoved() {
        guard isInteractive else { return }
        let location = pointerLocationInView(fallback: .zero)
        updateHoverState(at: location)
        showHoverPanel(at: location)
    }

    /// The pointer left the view
    func pointerExited() {
        // Clear hover state
        if hoveredSpaceIndex != nil {
            hoveredSpaceIndex = nil
            // Defer updateSpaces to avoid layout recursion
            DispatchQueue.main.async { [weak self] in
                self?.updateSpaces()
            }
        }

        // Use a small delay to allow mouse to move to panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            self.checkAndHidePanel()
        }
    }

    private func checkAndHidePanel() {
        guard let panel = hoverPanel else { return }

        let mouseLocation = NSEvent.mouseLocation

        // Check if mouse is over the panel
        if panel.frame.contains(mouseLocation) {
            // Mouse is over panel, start monitoring for when it leaves
            startPanelMouseMonitoring()
        } else {
            // Mouse is not over panel, hide it
            hideHoverPanel()
        }
    }

    private var panelMouseMonitor: Any?

    private func startPanelMouseMonitoring() {
        // Stop any existing monitor
        stopPanelMouseMonitoring()

        // Add global mouse moved monitor to detect when mouse leaves panel
        panelMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            guard let self = self, let panel = self.hoverPanel else { return }

            let mouseLocation = NSEvent.mouseLocation

            // Check if mouse is still over panel
            let overPanel = panel.frame.contains(mouseLocation)

            // Check if mouse is over menu bar (convert screen to window coords)
            var overMenuBar = false
            if let window = self.window {
                let windowFrame = window.frame
                let menuBarFrameInScreen = NSRect(
                    x: windowFrame.origin.x + self.frame.origin.x,
                    y: windowFrame.origin.y + self.frame.origin.y,
                    width: self.frame.width,
                    height: self.frame.height
                )
                overMenuBar = menuBarFrameInScreen.contains(mouseLocation)
            }

            if !overPanel && !overMenuBar {
                // Mouse left both panel and menu bar - hide panel
                DispatchQueue.main.async {
                    self.hideHoverPanel()
                }
            }
        }
    }

    private func stopPanelMouseMonitoring() {
        if let monitor = panelMouseMonitor {
            NSEvent.removeMonitor(monitor)
            panelMouseMonitor = nil
        }
    }

    private func updateHoverState(at location: NSPoint) {
        // Find which space is being hovered
        var newHoveredIndex: Int? = nil
        for (index, background) in backgrounds {
            if background.frame.contains(location) {
                newHoveredIndex = index
                break
            }
        }

        // Only update if hover state changed
        if newHoveredIndex != hoveredSpaceIndex {
            hoveredSpaceIndex = newHoveredIndex
            updateSpaces()  // Redraw with new hover state
        }
    }

    private func showHoverPanel(at location: NSPoint) {
        // Find which space is being hovered
        for (index, background) in backgrounds {
            if background.frame.contains(location) {
                if let space = spaces.first(where: { $0.index == index }) {
                    let windows = spaceWindows[space.id] ?? []
                    createHoverPanel(for: space, windows: windows, at: background.frame)
                }
                return
            }
        }
    }

    private func createHoverPanel(for space: Space, windows: [Window], at rect: CGRect) {
        // Skip if we're already showing a panel for this space
        if currentPanelSpaceId == space.id, hoverPanel != nil {
            return
        }

        hideHoverPanel()

        // Get max width from settings
        let maxWidth = CGFloat(options.hoverPanelWidth)

        // Create panel with modern glass effect
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: maxWidth, height: 200),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered,
                           defer: false)

        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        // Create content view with visual effect (glass morphism)
        let visualEffect = NSVisualEffectView(frame: panel.contentView!.bounds)
        visualEffect.autoresizingMask = [.width, .height]
        visualEffect.material = .hudWindow
        visualEffect.state = .active
        visualEffect.blendingMode = .behindWindow
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 12
        visualEffect.layer?.masksToBounds = true

        panel.contentView = visualEffect

        // Build content - fill width with proper padding
        let stackView = NSStackView()
        stackView.orientation = .vertical
        stackView.spacing = 6
        stackView.alignment = .leading  // Left-align content within each row
        stackView.distribution = .fill  // Fill available width
        stackView.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        // Header
        let header = NSTextField(labelWithString: String(localized: "Space \(space.labelNumber)"))
        header.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        header.textColor = .labelColor
        header.alignment = .left
        stackView.addArrangedSubview(header)

        if let savedLayout = space.savedLayout {
            let layoutLabel = NSTextField(labelWithString: String(localized: "Saved layout: \(savedLayout)"))
            layoutLabel.font = NSFont.systemFont(ofSize: 12)
            layoutLabel.textColor = .secondaryLabelColor
            layoutLabel.alignment = .left
            stackView.addArrangedSubview(layoutLabel)
        }

        if windows.isEmpty {
            let emptyLabel = NSTextField(labelWithString: String(localized: "No windows"))
            emptyLabel.font = NSFont.systemFont(ofSize: 12)
            emptyLabel.textColor = .secondaryLabelColor
            emptyLabel.alignment = .left
            stackView.addArrangedSubview(emptyLabel)
        } else {
            for (i, window) in windows.enumerated() {
                if i >= 10 { // Limit to 10 windows
                    let moreLabel = NSTextField(labelWithString: String(localized: "… and \(windows.count - 10) more"))
                    moreLabel.font = NSFont.systemFont(ofSize: 11)
                    moreLabel.textColor = .tertiaryLabelColor
                    moreLabel.alignment = .left
                    stackView.addArrangedSubview(moreLabel)
                    break
                }

                let icon = icon(window)
                let wrapper = WindowListRow(icon: icon, app: window.app, title: window.title, width: maxWidth - 32)

                // Set click handler
                wrapper.menuProvider = { [weak self] in self?.windowMenuKeepingPanel(for: window) }
                wrapper.onClick = { [weak self] in
                    self?.focusWindow(window)
                    self?.hideHoverPanel()
                }

                stackView.addArrangedSubview(wrapper)
            }
        }

        visualEffect.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            stackView.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth)
        ])

        // Calculate size - always use maxWidth for consistent panel size
        // Use fittingSize without forcing layout to avoid recursion warning
        let fittingSize = stackView.fittingSize
        let panelSize = NSSize(width: maxWidth,  // Always use full maxWidth from settings
                               height: min(max(fittingSize.height, 100), 500))

        // Position panel below the space pill, left-aligned with pill
        if let pillRectInScreen = screenRect(of: rect) {
            let panelOrigin = NSPoint(
                x: pillRectInScreen.minX,  // Left-align with pill
                y: pillRectInScreen.minY - panelSize.height - 8
            )

            panel.setFrame(NSRect(origin: panelOrigin, size: panelSize), display: true)
        }

        panel.orderFront(nil)
        hoverPanel = panel
        currentPanelSpaceId = space.id  // Track which space this panel is for
    }

    private func focusWindow(_ window: Window) {
        // TilingBud's own windows (Settings) are not known to the backend; macOS shows their space on activation
        if window.pid == Int(ProcessInfo.processInfo.processIdentifier), let own = NSApp.window(withWindowNumber: window.id) {
            own.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        run(.focusWindow(.id(window.id)))
    }

    /// While a window row's menu is open the panel stays: its submenus reach past the panel, and closing the panel
    /// removed the row and with it the menu
    private var isShowingWindowMenu = false

    private func windowMenuKeepingPanel(for window: Window) -> NSMenu? {
        guard let menu = windowMenu?.menu(for: window) else { return nil }
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        tokens.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isShowingWindowMenu = true }
        })
        tokens.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: menu, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                tokens.forEach(center.removeObserver)
                self?.isShowingWindowMenu = false
                self?.checkAndHidePanel()
            }
        })
        return menu
    }

    private func hideHoverPanel() {
        guard !isShowingWindowMenu else { return }
        stopPanelMouseMonitoring()
        hoverPanel?.orderOut(nil)
        hoverPanel = nil
        currentPanelSpaceId = nil  // Clear space tracking
    }

}
