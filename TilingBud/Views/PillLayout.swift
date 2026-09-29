// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PillLayout.swift
//  TilingBud
//
//  Where each part of the status item goes: one pill per space with its label, its icon slots and, on the
//  focused pill, the window title. A pill's width depends only on its label, its number of icon slots and the
//  options, so a change of focus or title redraws inside the same length and nothing in the menu bar moves.
//

import AppKit

struct PillLayout: Equatable {

    /// What one pill shows
    struct Input {
        let spaceIndex: Int
        let label: [SpaceLabelPart.Segment]
        /// Icons the space has (before the per-space maximum)
        let icons: Int
        /// The pill reserves the window title's area: the space its display shows
        let showsTitle: Bool
        /// The first pill of another display's group; a separator stands before it
        var startsGroup = false
    }

    struct Pill: Equatable {
        let spaceIndex: Int
        let frame: CGRect
        /// One text per label segment as drawn, with the spacing around it (empty for the layout symbol)
        let labelTexts: [String]
        /// One frame per label segment; the layout part's frame is the symbol's
        let labelFrames: [CGRect]
        /// The block at the pill's left edge, full height, behind the first `partsOnBlock` parts of the label
        let labelBlock: CGRect?
        let partsOnBlock: Int
        /// First and last pill of its display group: a segmented bar is rounded only there
        let isGroupStart: Bool
        let isGroupEnd: Bool
        /// Left edge of each icon slot
        let slotX: [CGFloat]
        /// The area reserved for the window title (focused pill, title shown)
        let titleFrame: CGRect?
    }

    let pills: [Pill]
    /// The look the pills were laid out for
    let theme: PillTheme
    /// Where the separators between display groups are drawn (x of their center)
    let separators: [CGFloat]
    /// Where the dividers between two segments of a segmented bar are drawn (x of their center)
    let dividers: [CGFloat]
    let totalLength: CGFloat
    /// The active shortcut mode's block before the pills, and its name's frame on it
    let modeBlock: CGRect?
    let modeTextFrame: CGRect?
    /// The mark of an available update before everything else, while a newer version is announced
    let updateFrame: CGRect?

    /// Room between two display groups, with the separator in its middle
    static let groupGap: CGFloat = 13
    /// Room between the mode block and the first pill
    static let modeGap: CGFloat = 6

    private static func isIcon(_ segment: SpaceLabelPart.Segment) -> Bool {
        if case .icon = segment.kind { return true }
        return false
    }

    /// Width and height of a space's own SF Symbol in its label, and the size of its emoji: an app icon's picture,
    /// without the room around it that an app icon has
    static let iconSize: CGFloat = (MenuBarLayout.iconSizeNormal * 0.85).rounded()
    private static let emojiFont = NSFont.systemFont(ofSize: iconSize - 2)

    static func font(of segment: SpaceLabelPart.Segment) -> NSFont {
        switch segment.kind {
        case .number, .layout, .fullScreen, .savedLayout: return MenuBarLayout.spaceNumberFont
        case .name: return MenuBarLayout.spaceNameFont
        case .icon: return emojiFont
        case .shortcut: return MenuBarLayout.spaceShortcutFont
        }
    }

    /// - Parameter mode: The active shortcut mode's name, drawn on a block before the pills
    /// - Parameter update: Whether the mark of an available update comes first
    /// - Parameter measure: Size of a label segment's text as drawn in its font (a parameter so tests need no fonts);
    ///   nil measures with the label fonts. Defaults are resolved in the body: a default argument is evaluated
    ///   outside the main actor, where the menu bar constants cannot be read
    @MainActor
    init(_ inputs: [Input], options: MenuBarConfig, height: CGFloat? = nil, mode: String? = nil,
         update: Bool = false, measure: ((String, SpaceLabelPart.Segment) -> CGSize)? = nil) {
        let height = height ?? MenuBarLayout.menuBarHeight
        let measure = measure ?? Self.measureSegment
        let theme = PillTheme(options)
        let compact = options.compactIcons
        let slotWidth = compact ? MenuBarLayout.iconTotalWidthCompact : MenuBarLayout.iconTotalWidth
        var x = CGFloat(options.leftMargin)
        var pills: [Pill] = []
        var separators: [CGFloat] = []
        var dividers: [CGFloat] = []

        var updateFrame: CGRect?
        if update {
            updateFrame = CGRect(x: x, y: ((height - Self.iconSize) / 2).rounded(), width: Self.iconSize, height: Self.iconSize)
            x += Self.iconSize + Self.modeGap
        }

        var modeBlock: CGRect?
        var modeTextFrame: CGRect?
        if let mode {
            let segment = SpaceLabelPart.Segment(text: mode, kind: .name)
            let font = Self.font(of: segment)
            let width = measure(mode, segment).width
            modeTextFrame = Self.textFrame(x: x + MenuBarLayout.labelBlockPadding, width: width, font: font, baseline: (height - font.capHeight) / 2)
            modeBlock = CGRect(x: x, y: 0, width: width + 2 * MenuBarLayout.labelBlockPadding, height: height)
            x += width + 2 * MenuBarLayout.labelBlockPadding + (inputs.isEmpty ? 0 : Self.modeGap)
        }

        for (position, input) in inputs.enumerated() {
            if input.startsGroup && position > 0 {
                // The pill gap was added after the previous pill; the group gap replaces it
                x += Self.groupGap - theme.pillGap
                separators.append(x - Self.groupGap / 2)
            }
            let pillX = x
            var contentX = pillX + MenuBarLayout.pillInset
            let label = Self.placeLabel(input.label, from: contentX, pillStart: pillX, height: height, theme: theme, measure: measure)
            contentX = label.end

            let slots = options.showIcons ? min(input.icons, MenuBarLayout.maxIconsPerSpace) : 0
            let reservesTitle = options.showWindowTitle && input.showsTitle

            // The title is a block of the same size on whichever pill holds it, so moving the focus keeps the length.
            // It follows the active icon (the first); with compact icons it follows all icons, since there the first
            // icon takes more room when icons follow it, which would make the width depend on the icon count.
            // Label, icons and title are one spacing apart; the title has a spacing on both sides wherever it stands,
            // so it costs the same room on every pill.
            var titleFrame: CGRect?
            func placeTitle() {
                contentX += MenuBarLayout.pillContentSpacing
                let titleFont = MenuBarLayout.windowTitleFont
                titleFrame = Self.textFrame(x: contentX, width: CGFloat(options.titleWidth), font: titleFont,
                                            baseline: (height - titleFont.capHeight) / 2)
                contentX += CGFloat(options.titleWidth) + MenuBarLayout.pillContentSpacing
            }

            var slotX: [CGFloat] = []
            if slots > 0 { contentX += MenuBarLayout.pillContentSpacing }
            for slot in 0..<slots {
                slotX.append(contentX)
                contentX += slotWidth
                if reservesTitle && !compact && slot == 0 { placeTitle() }
            }
            if compact && slots > 0 {
                // Compact slots overlap; the last icon is shown in full and ends the pill as a normal icon does
                contentX += MenuBarLayout.iconSizeMax - slotWidth
            }
            if reservesTitle && titleFrame == nil { placeTitle() }

            // A block under the whole label with no icons after it ends with its own padding, so the pill needs no inset
            // there. The title is left out of that choice: it is reserved only on the focused pill, and the length must
            // stay when the focus moves.
            let blockClosesPill = label.partsOnBlock == input.label.count && label.partsOnBlock > 0 && slots == 0
            let width = contentX + (blockClosesPill ? 0 : MenuBarLayout.pillInset) - pillX
            let isGroupEnd = position == inputs.count - 1 || inputs[position + 1].startsGroup
            let frame = CGRect(x: pillX, y: 0, width: width, height: height)
            // Over the whole pill, or up to its end when nothing follows the label
            let blockFrame = theme.labelBlock == .pill || (blockClosesPill && titleFrame == nil) ? frame : label.block
            pills.append(Pill(spaceIndex: input.spaceIndex, frame: frame,
                              labelTexts: label.texts, labelFrames: label.frames,
                              labelBlock: blockFrame,
                              partsOnBlock: label.partsOnBlock,
                              isGroupStart: position == 0 || input.startsGroup, isGroupEnd: isGroupEnd,
                              slotX: slotX, titleFrame: titleFrame))
            x += width + (position < inputs.count - 1 ? theme.pillGap : 0)
            if theme.isSegmented && !isGroupEnd { dividers.append(x - theme.pillGap / 2) }
        }

        self.pills = pills
        self.theme = theme
        self.separators = separators
        self.dividers = dividers
        self.modeBlock = modeBlock
        self.modeTextFrame = modeTextFrame
        self.updateFrame = updateFrame
        self.totalLength = x + CGFloat(options.rightMargin)
    }

    /// Where the label's segments go, from `start`: a space before each segment. The layout symbol has one size in every mode and keeps its
    /// place for `off`. The parts on the block (theme option `label_block`) start at the block's padding from the
    /// pill's left edge (`pillStart`), and the block ends one padding after the last of them. Nothing here depends on
    /// the emphasis, so the label's width only changes with its text and the options.
    private static func placeLabel(_ label: [SpaceLabelPart.Segment], from start: CGFloat, pillStart: CGFloat, height: CGFloat,
                                   theme: PillTheme, measure: (String, SpaceLabelPart.Segment) -> CGSize)
        -> (texts: [String], frames: [CGRect], block: CGRect?, partsOnBlock: Int, end: CGFloat) {
        // A block over the whole pill places the label as a block over the whole label does; the block itself is the
        // pill's frame, set once its width is known
        let partsOnBlock = theme.partsOnBlock(of: label.count)
        var x = partsOnBlock > 0 ? pillStart + MenuBarLayout.labelBlockPadding : start
        var texts: [String] = []
        var frames: [CGRect] = []
        var block: CGRect?
        // All parts stand on one baseline, which centers the capitals of the largest font among them
        // An emoji stands in the middle of the pill on its own, not on the letters' baseline
        let capHeight = label.filter { !$0.isSymbol && !Self.isIcon($0) }.map { font(of: $0).capHeight }.max() ?? 0
        let baseline = (height - capHeight) / 2
        for (position, segment) in label.enumerated() {
            // The first part on the block starts at its padding, every other part after a space
            let lead = position == 0 && partsOnBlock > 0 ? 0 : measure(" ", segment).width
            if segment.isSymbol {
                texts.append("")
                // A space's own symbol stands beside the name as large as its letters; the layout symbols stay small
                let side: CGFloat = if case .icon = segment.kind { Self.iconSize } else { LayoutSymbol.size }
                frames.append(CGRect(x: x + lead, y: (height - side) / 2, width: side, height: side))
                x += lead + side
            } else {
                let text = lead > 0 ? " " + segment.text : segment.text
                let size = measure(text, segment)
                texts.append(text)
                frames.append(Self.isIcon(segment)
                    ? textFrame(x: x, width: size.width, font: font(of: segment), baseline: (height - font(of: segment).capHeight) / 2)
                    : textFrame(x: x, width: size.width, font: font(of: segment), baseline: baseline))
                x += size.width
            }
            if position == partsOnBlock - 1 {
                x += MenuBarLayout.labelBlockPadding
                block = CGRect(x: pillStart, y: 0, width: x - pillStart, height: height)
            }
        }
        return (texts, frames, block, partsOnBlock, x)
    }

    /// A text layer's frame that puts the font's baseline at `baseline` from the bottom: a text layer draws the first
    /// baseline one ascender below its top, so the frame starts that far below the top minus the line's height (which
    /// is rounded up, and would otherwise lift each font by a different fraction of a point)
    private static func textFrame(x: CGFloat, width: CGFloat, font: NSFont, baseline: CGFloat) -> CGRect {
        let lineHeight = ceil(font.ascender - font.descender)
        return CGRect(x: x, y: baseline + font.ascender - lineHeight, width: width, height: lineHeight)
    }

    static func measureSegment(_ text: String, _ segment: SpaceLabelPart.Segment) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font(of: segment)])
    }
}
