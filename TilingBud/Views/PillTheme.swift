// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PillTheme.swift
//  TilingBud
//
//  The look of the pills: `[menu_bar] theme` with its options `segmented` and `label_block`. Colors are alphas of the
//  label color, so the pills follow the menu bar's appearance; no theme draws an outline.
//

import AppKit

/// How much a pill stands out: the focused space most, then the space its display shows (every display's menu bar
/// marks it, also without the focus), then a pill under the pointer
enum PillEmphasis: Equatable, CaseIterable {
    case focused, shown, hovered, normal

    init(space: Space, isHovered: Bool) {
        if space.hasFocus { self = .focused }
        else if space.isVisible { self = .shown }
        else if isHovered { self = .hovered }
        else { self = .normal }
    }
}

/// Every value that decides how a pill looks. Nothing here depends on the emphasis in a way that changes a width, so
/// focus, shown space and hover never move the menu bar.
struct PillTheme: Equatable {
    let cornerRadius: CGFloat
    /// The pills of a display group are segments of one bar: a divider between two, corners only at the bar's ends
    let isSegmented: Bool
    /// Which parts of the label stand on a block at the pill's left edge
    let labelBlock: MenuBarConfig.LabelBlock
    /// The block's color where it is solid
    let blockColor: MenuBarConfig.BlockColor

    /// Room between two pills; in a segmented bar it holds the divider
    var pillGap: CGFloat { isSegmented ? 1 : 4 }

    /// The divider between two segments is opaque, so the menu bar does not show through the bar: a gray this light on
    /// a dark menu bar, and the same distance from white on a light one
    let dividerGray: CGFloat = 0.42

    /// The shortcut part is drawn weaker than the rest of the label
    let shortcutAlpha: CGFloat = 0.55


    init(_ options: MenuBarConfig) {
        switch options.theme {
        case .soft: cornerRadius = 6
        case .square: cornerRadius = 1.5
        case .rounded: cornerRadius = MenuBarLayout.menuBarHeight / 2
        }
        isSegmented = options.segmented
        labelBlock = options.labelBlock
        blockColor = options.blockColor
    }

    /// The pill's fill, as alpha of the label color
    func fillAlpha(_ emphasis: PillEmphasis) -> CGFloat {
        switch emphasis {
        case .focused: return 0.28
        case .shown: return 0.18
        case .hovered: return 0.13
        case .normal: return 0.08
        }
    }

    /// How many of a label's parts stand on the block
    func partsOnBlock(of partCount: Int) -> Int {
        switch labelBlock {
        case .none: return 0
        case .first: return min(1, partCount)
        case .label, .pill: return partCount
        }
    }

    /// The block's alpha on top of the pill's fill: opaque on the focused space, a little weaker on the space a display
    /// without the focus shows (both solid, see `hasSolidBlock`), a tint of the label color on the others
    func blockAlpha(_ emphasis: PillEmphasis) -> CGFloat {
        if emphasis == .focused { return 1 }
        if emphasis == .shown { return 0.65 }
        // A block over the whole pill is only seen on the focused pill; the others keep the pill's own fill
        return labelBlock == .pill ? 0 : 0.16
    }

    /// The block is solid in the text background color, which follows the menu bar's look: light with dark parts in
    /// the light look, dark with white parts in the dark look
    func hasSolidBlock(_ emphasis: PillEmphasis) -> Bool {
        emphasis == .focused || emphasis == .shown
    }
}

extension MenuBarConfig.BlockColor {
    /// The block's color; nil while it follows the look (the text background color)
    var nsColor: NSColor? {
        switch self {
        case .auto: return nil
        case .accent: return .controlAccentColor
        case .custom(let color): return color.nsColor
        }
    }

    /// Black or white for text on a block of `color`, whichever reads better
    static func textColor(on color: CGColor) -> CGColor {
        let components = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? []
        guard components.count >= 3 else { return CGColor(gray: 0, alpha: 1) }
        let luminance = 0.2126 * components[0] + 0.7152 * components[1] + 0.0722 * components[2]
        return CGColor(gray: luminance > 0.6 ? 0 : 1, alpha: 1)
    }
}
