// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarModel.swift
//  TilingBud
//
//  What the control bar of a space shows: a pure function of the snapshot, the layout's
//  state, the covered windows and the settings. It decides whether the space has a bar at all, which sections it
//  has and what they mark; `ControlBarController` only puts models on screen.
//

import CoreGraphics
import CoreText
import Foundation

/// One window of an app icon that stands for several (`icon_grouping = "per_app"`).
nonisolated struct ControlBarWindow: Equatable {
    let windowID: Int
    /// The window's own title, empty when it has none
    let title: String
    /// A floating window that joined the icon of its app's arranged windows
    var isFloating = false
}

/// One window icon of the bar, or one app icon that stands for several windows of the app.
nonisolated struct ControlBarItem: Equatable {
    /// The window a click focuses: the app's focused window, else its first
    let windowID: Int
    /// Process whose app icon is shown
    let pid: Int
    /// "App: title" of one window; the app's name for an icon of several windows
    let title: String
    /// Why TilingBud cannot handle the window (its app refuses Accessibility); nil for a window it can
    var warning: String?
    /// Why the app refuses Accessibility, which decides what its menu offers; nil for a window TilingBud can handle
    var refusal: AccessibilityRefusal?
    /// The windows an app icon stands for, in the bar's order; empty for an icon of one window
    var group: [ControlBarWindow] = []
    /// The window of `group` that has the focus
    var focusedWindowID: Int?
    /// Every window of the icon is minimized or its app hidden (Cmd-H): the icon is faint and a click shows it again
    var isPutAway = false

    /// Every window the icon stands for
    var windowIDs: [Int] { group.isEmpty ? [windowID] : group.map(\.windowID) }
}

/// One entry of the Actions section: a command at a click, or a choice of values opened beside the bar. Disabled with
/// the reason when it does not apply to the space.
nonisolated struct ControlBarAction: Equatable {
    let entry: ControlBarConfig.Action
    let title: String
    let symbol: ActionSymbol
    /// The command a click runs; nil for an entry that opens its choices
    let command: Command?
    var choices: [ControlBarChoiceGroup] = []
    /// The state of an entry that turns something on or off; nil for the others
    var isOn: Bool?
    var disabledReason: String?

    /// The entry's help: its title with why it does not apply, or with whether it is on
    var help: String {
        if let disabledReason { return "\(title): \(disabledReason)" }
        if let isOn { return "\(title): " + (isOn ? String(localized: "On") : String(localized: "Off")) }
        return title
    }
}

/// Values of a choice under one heading: the modes of the Layout section, the inner gaps, the angles of a rotation
nonisolated struct ControlBarChoiceGroup: Equatable {
    var title: String?
    var choices: [ControlBarChoice]
}

/// One entry of a choice; a click runs its command and closes the choice
nonisolated struct ControlBarChoice: Equatable {
    /// The command a click runs
    let command: Command
    let title: String
    /// Shown with TilingBud's symbol for the command; a value (a gap, an angle, a space number) is shown as text only
    var showsSymbol = false
    var isSelected = false
    var disabledReason: String?

    init(command: Command, title: String, showsSymbol: Bool = false, isSelected: Bool = false, disabledReason: String? = nil) {
        self.command = command
        self.title = title
        self.showsSymbol = showsSymbol
        self.isSelected = isSelected
        self.disabledReason = disabledReason
    }
}

/// The gaps of a space as the Gaps choice marks them: the values set, and whether they are off for the moment
nonisolated struct ControlBarGaps: Equatable {
    var inner = LayoutSettings().innerGap
    var outer = LayoutSettings().outerGap
    var off = false
}

/// The places of the saved layout arranging a space that wait for their windows, shown faint after the windows
nonisolated struct ControlBarWaiting: Equatable {
    /// The layout, which opens them when it is applied again
    let layout: String
    let places: [PlaceMatch]
}

nonisolated enum ControlBarSection: Equatable {
    /// The space's label (`label`, `label_block`)
    case space(ControlBarSpaceLabel)
    /// The space's layout mode, and the mode saved in the configuration while another one is chosen; a click opens
    /// the space's layout menu
    case layout(LayoutMode, saved: LayoutMode? = nil)
    /// The arranged windows in the layout's order, the one in front marked
    case windows([ControlBarItem], front: Int?)
    /// The floating windows, the covered ones marked
    case floating([ControlBarItem], covered: Set<Int>)
    /// The places of the saved layout still without their window, after the windows
    case waiting(ControlBarWaiting)
    case actions([ControlBarAction])
    /// The name of the saved layout arranging the space; a click opens the space's layout menu
    case presets(active: String)
    /// The shortcut mode that is on
    case mode(String)

    var kind: ControlBarConfig.Section {
        switch self {
        case .space: return .space
        case .layout: return .layout
        case .windows, .waiting: return .windows
        case .floating: return .floating
        case .actions: return .actions
        case .presets: return .presets
        case .mode: return .mode
        }
    }
}

/// How the bar marks the window in front: in the color of the focused window's border (`[borders] focused_color`, the
/// first color of a gradient: a gradient around a small icon only looks smeared), with a line of half its width.
nonisolated struct ControlBarFocusMark: Equatable {
    var color: CGColor = CGColor(srgbRed: 0.30, green: 0.60, blue: 1.0, alpha: 1)
    /// Line width around an icon: half the window border's, from 1.5 to 3 pt
    var width: CGFloat = 2

    init() {}

    init(color: CGColor, borderWidth: CGFloat) {
        self.color = color
        width = min(3, max(1.5, borderWidth / 2))
    }

    /// Room between the icon's shape and the ring
    static let gap: CGFloat = 1.5
    /// A macOS app icon's shape inside its image, as Apple's icon grid lays it out (824 of 1024 points, centered): the
    /// room around it and its corner radius, as shares of the image's side
    static let iconShapeInset: CGFloat = 100 / 1024
    static let iconShapeCornerRadius: CGFloat = 185.4 / 1024

    /// The ring around an app icon filling `bounds`: the line's middle, the same distance from the icon's shape all
    /// round, with corners concentric to the shape's
    func ringPath(around bounds: CGRect) -> CGPath {
        let side = min(bounds.width, bounds.height)
        let distance = Self.gap + width / 2
        let shape = bounds.insetBy(dx: side * Self.iconShapeInset, dy: side * Self.iconShapeInset)
        let radius = side * Self.iconShapeCornerRadius + distance
        return CGPath(roundedRect: shape.insetBy(dx: -distance, dy: -distance), cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

nonisolated struct ControlBarModel: Equatable {
    let spaceID: Int
    let edge: ScreenEdge
    var style = ControlBarConfig.Style.floating
    /// Thickness of the open bar across its edge (`size`)
    var thickness: CGFloat = 32
    var backgroundOpacity = 0.4
    var border = false
    var theme = MenuBarConfig.Theme.soft
    var focusMark = ControlBarFocusMark()
    /// In window server coordinates (origin at the top left of the main display)
    let frame: CGRect
    let sections: [ControlBarSection]
    /// Where each kind of section stands along the bar; a kind not listed stands at its start
    var placements: [ControlBarConfig.Section: ControlBarConfig.Placement] = [:]
    /// Floating windows that windows above them hide, in whichever section their icon is
    var covered: Set<Int> = []

    /// Size of one button along the bar, centered across it
    var buttonLength: CGFloat { Self.buttonLength(thickness: thickness) }

    /// Corner radius of the open bar from its theme, in proportion to its thickness as a pill's to the menu bar's height
    var cornerRadius: CGFloat {
        switch theme {
        case .soft: return thickness / 4
        case .square: return 2
        case .rounded: return thickness / 2
        }
    }

    /// Corner radius of a button's mark: concentric with the bar's corners
    var innerCornerRadius: CGFloat { max(1.5, cornerRadius - (thickness - buttonLength) / 2) }

    static func buttonLength(thickness: CGFloat) -> CGFloat { thickness - 8 }

    /// Room between the bar's edge and its first and last item, along the bar
    static let contentInset: CGFloat = 6

    static let spacing: CGFloat = 6
    /// Width of the line between two sections
    static let separatorThickness: CGFloat = 2
    /// Room on either side of the line between two sections
    static let separatorSpacing: CGFloat = 10
    /// What a line between two sections adds to the bar's length, beyond the spacing between two buttons
    static let separatorLength: CGFloat = separatorThickness + 2 * separatorSpacing - spacing

    /// Everything about a space the model is made from
    struct Input {
        var space: Space
        var windows: [Int: Window]
        var state: SpaceBarState
        /// The arranged windows in the layout's order (`SpaceWindowList.arranged`)
        var arranged: [Int]
        /// The floating windows of the space on screen (`SpaceWindowList.floating`)
        var floating: [Int]
        var covered: Set<Int>
        var config: ControlBarConfig
        var area: CGRect
        /// Where a docked strip runs (`stripArea(screen:usable:dock:…)`); nil runs it along `area`
        var stripArea: CGRect?
        /// Distance of the windows to the edges of the space, which the bar keeps to its edge too
        var outerGap = LayoutSettings().outerGap
        /// The bar was shown or hidden by `space --toggle control-bar`; nil follows `show`
        var toggled: Bool?
        /// The pointer rests at the bar's edge (`show = "hover"`)
        var hovered = false
        /// Apps that refuse Accessibility and why, by process ID: their windows get a warning
        var refusing: [Int: AccessibilityRefusal] = [:]
        /// The keys that switch to the space
        var shortcut: KeyCombo?
        var gaps = ControlBarGaps()
        var autoBalances = false
        var focusMark = ControlBarFocusMark()
        /// The shortcut mode that is on (`shortcuts --mode`)
        var mode: String?
        /// The saved layout arranging the space, for the Presets section
        var activeLayout: String?
        /// The places of the space's saved layout that wait for their windows
        var waiting: ControlBarWaiting?
    }

    /// The bar of a space, nil when the space has none.
    static func make(_ input: Input) -> ControlBarModel? {
        let config = input.config
        // A stacked space, or a bsp space with a stack, hides windows behind others: the bar lists them
        let stackedReason = (input.state.mode == .stacked || input.state.hasStacks) && config.replacesStackBar && !input.arranged.isEmpty
        let coveredReason = config.coveredFloating && !input.covered.isEmpty
        let shown: Bool
        if let toggled = input.toggled {
            shown = toggled
        } else {
            switch config.show {
            case .auto: shown = stackedReason || coveredReason
            case .always, .docked: shown = true
            case .hover: shown = input.hovered
            case .off: shown = false
            }
        }
        guard shown else { return nil }
        // Shown for its reason only, `auto` keeps to the sections that are the reason (it looks like the two bars
        // it replaces); a bar the user asked for has every configured section
        let onlyReasons = input.toggled == nil && config.show == .auto

        // With one icon per app, an app's floating windows join the icon of its arranged windows while the Windows
        // section is shown: whether a window floats does not matter for finding it
        let showsWindows = config.placement(of: .windows) != nil && (!onlyReasons || stackedReason)
        var joined: [Int] = []
        if config.iconGrouping == .perApp, showsWindows {
            let arrangedApps = Set(input.arranged.compactMap { input.windows[$0]?.pid })
            joined = input.floating.filter { input.windows[$0].map { arrangedApps.contains($0.pid) } ?? false }
        }
        let floating = input.floating.filter { !joined.contains($0) }

        var sections: [ControlBarSection] = []
        var placements: [ControlBarConfig.Section: ControlBarConfig.Placement] = [:]
        for (kind, placement) in config.placedSections {
            placements[kind] = placement
            switch kind {
            case .space:
                guard !onlyReasons else { continue }
                let space = input.space
                let segments = SpaceLabelPart.segments(config.label, name: space.label, number: space.labelNumber,
                                                       shortcut: input.shortcut, icon: space.icon)
                sections.append(.space(ControlBarSpaceLabel(segments: segments, block: config.labelBlock,
                                                            help: spaceHelp(space, shortcut: input.shortcut),
                                                            blockColor: config.blockColor)))
            case .layout:
                if !onlyReasons { sections.append(.layout(input.state.mode, saved: input.state.saved)) }
            case .windows:
                guard !onlyReasons || stackedReason else { continue }
                let items = items(input.arranged + joined, input.windows, grouping: config.iconGrouping, floating: Set(joined))
                if !items.isEmpty {
                    let front = input.arranged.first { input.windows[$0]?.hasFocus == true }
                    sections.append(.windows(items, front: front))
                }
                if !onlyReasons, let waiting = input.waiting, !waiting.places.isEmpty { sections.append(.waiting(waiting)) }
            case .floating:
                guard !onlyReasons || coveredReason else { continue }
                let items = items(floating, input.windows, grouping: config.iconGrouping, refusing: input.refusing)
                guard !items.isEmpty else { continue }
                sections.append(.floating(items, covered: input.covered.intersection(floating)))
            case .presets:
                // Only while a saved layout arranges the space; the layout menu offers all of them
                if !onlyReasons, let active = input.activeLayout { sections.append(.presets(active: active)) }
            case .actions:
                guard !onlyReasons else { continue }
                let actions = config.actions.map {
                    action($0, mode: input.state.mode, floating: input.floating, gaps: input.gaps, autoBalances: input.autoBalances,
                           keptLayout: input.activeLayout)
                }
                if !actions.isEmpty { sections.append(.actions(actions)) }
            case .mode:
                if let mode = input.mode { sections.append(.mode(mode)) }
            }
        }
        let frame: CGRect
        // Sections in the middle or at the end need the whole edge, as a docked bar has it anyway
        let spansEdge = sections.contains { placements[$0.kind] != .start }
        if config.isDocked || (spansEdge && !sections.isEmpty) {
            // A docked bar is there even with nothing to show: its room stays the same
            frame = stripFrame(edge: config.edge, thickness: config.size, in: input.outerGap.inset(input.stripArea ?? input.area))
        } else {
            guard !sections.isEmpty else { return nil }
            frame = Self.frame(for: sections, edge: config.edge, thickness: config.size,
                               in: input.outerGap.inset(input.area))
        }
        return ControlBarModel(spaceID: input.space.id, edge: config.edge, style: config.style, thickness: config.size,
                               backgroundOpacity: config.backgroundOpacity, border: config.border, theme: config.theme,
                               focusMark: input.focusMark,
                               frame: frame, sections: sections, placements: placements,
                               covered: input.covered.intersection(input.floating))
    }

    /// The room a `docked` bar takes from the usable area at its edge, with the space's outer gap there; nil for a bar
    /// that keeps none
    static func reservedThickness(config: ControlBarConfig, toggled: Bool?, outerGap: EdgeGaps) -> CGFloat? {
        guard config.isDocked, toggled ?? (config.show != .off) else { return nil }
        return outerGap[config.edge] + config.size
    }

    /// The area a docked strip runs along: the screen below the menu bar, unless the strip
    /// there would meet the Dock; then the usable area, which leaves the Dock's side out. A Dock in the middle of the
    /// bottom does not shorten a strip at the left edge. Without the Dock's bounds (hidden, or not listed) the screen
    /// below the menu bar, which is the usable area then.
    /// - Parameters:
    ///   - screen: The display's frame; `usable` its usable area (`visibleFrame`), both in window coordinates
    ///   - dock: The Dock's bounds on this display
    static func stripArea(screen: CGRect, usable: CGRect, dock: CGRect?, edge: ScreenEdge, thickness: CGFloat,
                          outerGap: EdgeGaps) -> CGRect {
        let belowMenuBar = CGRect(x: screen.minX, y: usable.minY, width: screen.width, height: screen.maxY - usable.minY)
        guard let dock else { return usable }
        let strip = stripFrame(edge: edge, thickness: thickness, in: outerGap.inset(belowMenuBar))
        return strip.intersects(dock) ? usable : belowMenuBar
    }

    /// The frame of a docked bar: along the whole edge of `inner`, the usable area without the space's outer gap
    static func stripFrame(edge: ScreenEdge, thickness: CGFloat, in inner: CGRect) -> CGRect {
        switch edge {
        case .left: return CGRect(x: inner.minX, y: inner.minY, width: thickness, height: inner.height)
        case .right: return CGRect(x: inner.maxX - thickness, y: inner.minY, width: thickness, height: inner.height)
        case .top: return CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: thickness)
        case .bottom: return CGRect(x: inner.minX, y: inner.maxY - thickness, width: inner.width, height: thickness)
        }
    }

    /// The icons for windows in their order, grouped as every surface groups them (`SpaceEntries`)
    /// - Parameter floating: Floating windows among `ids` that join their app's icon
    private static func items(_ ids: [Int], _ windows: [Int: Window], grouping: IconGroupingMode,
                              floating: Set<Int> = [], refusing: [Int: AccessibilityRefusal] = [:]) -> [ControlBarItem] {
        SpaceEntries.entries(ids.compactMap { windows[$0] }, grouping: grouping).map { entry in
            let window = entry.window
            let refusal = refusing[window.pid]
            let warning: String? = switch refusal {
            case .refuses: String(localized: "\(window.app) does not answer Accessibility, so TilingBud cannot arrange this window. Restarting the app usually helps.")
            case .notAllowed: String(localized: "TilingBud may not control \(window.app), so it cannot arrange this window. Choose \"Override System Protections\" for TilingBud in System Settings.")
            case nil: nil
            }
            let isPutAway = entry.members.allSatisfy { $0.state == .minimized || $0.state == .appHidden }
            guard entry.count > 1 else {
                return ControlBarItem(windowID: window.id, pid: window.pid,
                                      title: window.title.isEmpty ? window.app : "\(window.app): \(window.title)", warning: warning,
                                      refusal: refusal, isPutAway: isPutAway)
            }
            return ControlBarItem(windowID: window.id, pid: window.pid, title: entry.title, warning: warning, refusal: refusal,
                                  group: entry.members.map { ControlBarWindow(windowID: $0.id, title: $0.title, isFloating: floating.contains($0.id)) },
                                  focusedWindowID: entry.members.first(where: \.hasFocus)?.id, isPutAway: isPutAway)
        }
    }

    /// Why a command does not apply to a space with this layout; nil when it does
    static func disabledReason(_ command: Command, mode: LayoutMode, floating: [Int]) -> String? {
        switch command {
        case .balanceSpace:
            return mode == .bsp || mode == .scroll ? nil : String(localized: "Needs a space with the Split or Scroll layout")
        case .toggleZoom(fullscreen: false), .toggleSplit, .rotateSpace, .mirrorSpace, .preselect:
            return mode == .bsp ? nil : String(localized: "Needs a space with the Split layout")
        case .changeMainCount, .changeMainRatio, .swapWithMain, .promoteWindow:
            return mode == .main ? nil : String(localized: "Needs a space with the Main and Secondary layout")
        case .toggleGaps, .setSpaceGaps, .toggleAutoBalance, .toggleZoom(fullscreen: true):
            return mode == .off ? String(localized: "Needs a space with a layout") : nil
        case .raiseFloating:
            return floating.isEmpty ? String(localized: "No floating windows on this space") : nil
        default:
            return nil
        }
    }

    /// The values a choice offers for gaps, in points
    static let gapChoices: [CGFloat] = [0, 4, 8, 12, 16]

    /// An entry of the Actions section with its symbol, its command or its choices, and why it does not apply
    /// - Parameter keptLayout: the saved layout arranging the space; it keeps its sizes, so balancing automatically is
    ///   off there
    static func action(_ entry: ControlBarConfig.Action, mode: LayoutMode, floating: [Int],
                       gaps: ControlBarGaps = ControlBarGaps(), autoBalances: Bool = false,
                       keptLayout: String? = nil) -> ControlBarAction {
        let reason = { (command: Command) in disabledReason(command, mode: mode, floating: floating) }
        let choice = { (command: Command, title: String, showsSymbol: Bool) in
            ControlBarChoice(command: command, title: title, showsSymbol: showsSymbol, disabledReason: reason(command))
        }
        switch entry {
        case .balance:
            return ControlBarAction(entry: entry, title: Command.balanceSpace.title, symbol: .balance, command: .balanceSpace,
                                    disabledReason: reason(.balanceSpace))
        case .autoBalance:
            return ControlBarAction(entry: entry, title: Command.toggleAutoBalance.title, symbol: .autoBalance,
                                    command: .toggleAutoBalance, isOn: autoBalances && keptLayout == nil,
                                    disabledReason: reason(.toggleAutoBalance)
                                        ?? keptLayout.map { String(localized: "“\($0)” keeps its sizes while windows come and go") })
        case .raiseFloating:
            return ControlBarAction(entry: entry, title: Command.raiseFloating.title, symbol: .raiseFloating,
                                    command: .raiseFloating, disabledReason: reason(.raiseFloating))
        case .overview:
            let overview = Command.showOverview(space: nil)
            return ControlBarAction(entry: entry, title: overview.title, symbol: .overview, command: overview,
                                    disabledReason: reason(overview))
        case .gaps:
            let inner = gapChoices.map { points in
                ControlBarChoice(command: .setSpaceGaps(inner: .points(points), outer: nil), title: String(localized: "\(points.formatted()) pt"),
                                 isSelected: !gaps.off && gaps.inner == points)
            }
            let outer = gapChoices.map { points in
                ControlBarChoice(command: .setSpaceGaps(inner: nil, outer: .points(points)), title: String(localized: "\(points.formatted()) pt"),
                                 isSelected: !gaps.off && gaps.outer == EdgeGaps(points))
            }
            let more = [ControlBarChoice(command: .toggleGaps, title: String(localized: "Off for Now"), isSelected: gaps.off),
                        ControlBarChoice(command: .setSpaceGaps(inner: .reset, outer: .reset), title: String(localized: "Reset"))]
            return ControlBarAction(entry: entry, title: String(localized: "Gaps"), symbol: .toggleGaps, command: nil,
                                    choices: [ControlBarChoiceGroup(title: String(localized: "Inner"), choices: inner),
                                              ControlBarChoiceGroup(title: String(localized: "Outer"), choices: outer),
                                              ControlBarChoiceGroup(choices: more)],
                                    disabledReason: reason(.toggleGaps))
        case .arrange:
            let rotate = [90, 180, 270].map { choice(.rotateSpace($0), "\($0)°", false) }
            let mirror = [choice(.mirrorSpace(.horizontal), String(localized: "Flip Horizontally"), true),
                          choice(.mirrorSpace(.vertical), String(localized: "Flip Vertically"), true)]
            return ControlBarAction(entry: entry, title: String(localized: "Rotate & Flip"), symbol: .rotate, command: nil,
                                    choices: [ControlBarChoiceGroup(title: String(localized: "Rotate"), choices: rotate),
                                              ControlBarChoiceGroup(title: String(localized: "Flip"), choices: mirror),
                                              ControlBarChoiceGroup(choices: [choice(.toggleSplit, String(localized: "Toggle Split Direction"), true)])],
                                    disabledReason: reason(.rotateSpace(90)))
        }
    }

    /// "Space 7: Work, ⌃F1": what the Space section stands for, whichever parts it shows
    private static func spaceHelp(_ space: Space, shortcut: KeyCombo?) -> String {
        var help = String(localized: "Space \(space.labelNumber)")
        if !space.label.isEmpty { help += ": \(space.label)" }
        if let shortcut { help += ", \(shortcut.displayString)" }
        return help
    }

    /// The bar's frame: centered along its edge of `area` (the usable area without the space's outer gap), as long as its
    /// buttons and labels
    static func frame(for sections: [ControlBarSection], edge: ScreenEdge, thickness: CGFloat,
                      in area: CGRect) -> CGRect {
        let button = buttonLength(thickness: thickness)
        let lengths = sections.flatMap { section -> [CGFloat] in
            switch section {
            case .space(let label):
                return [SpaceLabelLayout(label, buttonLength: button, vertical: edge.isVertical,
                                         atBarStart: sections.first == section).length]
            case .layout: return [button]
            case .windows(let items, _), .floating(let items, _): return items.map { _ in button }
            case .waiting(let waiting): return waiting.places.map { _ in button }
            case .actions(let actions): return actions.map { _ in button }
            case .presets(let name): return [ModeLabelLayout(name, buttonLength: button).length]
            case .mode(let name): return [ModeLabelLayout(name, buttonLength: button).length]
            }
        }
        let content = lengths.reduce(0, +) + CGFloat(max(0, lengths.count - 1)) * spacing
            + CGFloat(max(0, sections.count - 1)) * separatorLength + 2 * contentInset
        let length = min(content, edge.isVertical ? area.height : area.width)
        switch edge {
        case .left:
            return CGRect(x: area.minX, y: area.midY - length / 2, width: thickness, height: length)
        case .right:
            return CGRect(x: area.maxX - thickness, y: area.midY - length / 2, width: thickness, height: length)
        case .top:
            return CGRect(x: area.midX - length / 2, y: area.minY, width: length, height: thickness)
        case .bottom:
            return CGRect(x: area.midX - length / 2, y: area.maxY - thickness, width: length, height: thickness)
        }
    }
}


/// The Mode section: the mode's name on a block, as before the pills of the menu bar item. Across a vertical bar the
/// name is turned, so it reads along the bar.
nonisolated struct ModeLabelLayout {
    let font: CTFont
    let textWidth: CGFloat
    /// Room along the bar, with the block's padding
    let length: CGFloat

    init(_ name: String, buttonLength: CGFloat) {
        let size = max(9, (buttonLength * 0.5).rounded())
        font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): font])
        textWidth = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)).rounded(.up)
        length = textWidth + 2 * SpaceLabelLayout.blockPadding
    }
}

/// The label of the Space section: its pieces, which of them sit on a block, and what it explains.
nonisolated struct ControlBarSpaceLabel: Equatable {
    let segments: [SpaceLabelPart.Segment]
    /// `none`, `first` or `label` (`[control_bar] label_block`)
    let block: MenuBarConfig.LabelBlock
    let help: String
    /// `[control_bar] block_color`
    var blockColor = MenuBarConfig.BlockColor.auto
}

/// Where the pieces of the Space section go along the bar, so the model's frame and the view's drawing agree. At a
/// left or right edge, text wider than a button is turned on its side and runs along the bar. Text is measured by its
/// capitals and descenders, not its line height, so the room before and after it looks the same.
nonisolated struct SpaceLabelLayout {

    struct Piece {
        let segment: SpaceLabelPart.Segment
        let font: CTFont
        let textWidth: CGFloat
        let capHeight: CGFloat
        let descent: CGFloat
        let isTurned: Bool
        /// Start and room of the piece along the bar, from the label's start, with the block's padding
        let offset: CGFloat
        let length: CGFloat
        /// Start and room of the text within the piece
        let textStart: CGFloat
        let textLength: CGFloat
        /// Whether the piece sits on the block
        let onBlock: Bool

        /// The space's own symbol or emoji, larger than the text and not setting its baseline
        var isIcon: Bool {
            if case .icon = segment.kind { return true }
            return false
        }

        /// The number or the space's own symbol: it takes a cell as large as a button, drawn in its middle
        var isCell: Bool { isIcon || segment.kind == .number }
    }

    /// Room between two pieces: the room between two buttons, so the label keeps the bar's grid
    static let gap: CGFloat = ControlBarModel.spacing
    /// Room between a block's edge and the text on it, the same at both ends along the bar; a number or symbol has
    /// room of its own in its cell and takes less
    static let blockPadding: CGFloat = 10
    static let cellBlockPadding: CGFloat = ControlBarModel.contentInset
    /// Font sizes as shares of a button: the number's capitals take about half a cell, a symbol or emoji as much of it
    /// as an app's icon takes of its button
    static let numberShare: CGFloat = 0.62
    static let iconShare: CGFloat = 0.8
    static let textShare: CGFloat = 0.5
    static let shortcutShare: CGFloat = 0.42

    let pieces: [Piece]
    let length: CGFloat
    /// The capitals of the largest font among the texts: text across the bar (and turned text) stands on one baseline
    /// that centers them
    var capHeight: CGFloat { pieces.filter { !$0.isCell }.map(\.capHeight).max() ?? pieces.map(\.capHeight).max() ?? 0 }

    /// - Parameter atBarStart: The section is the bar's first, so its block starts at the bar's edge
    init(_ label: ControlBarSpaceLabel, buttonLength: CGFloat, vertical: Bool, atBarStart: Bool) {
        var pieces: [Piece] = []
        var offset: CGFloat = 0
        for (index, segment) in label.segments.enumerated() {
            let isIcon = if case .icon = segment.kind { true } else { false }
            let isCell = isIcon || segment.kind == .number
            let share = switch segment.kind {
            case .shortcut: Self.shortcutShare
            case .number: Self.numberShare
            case .icon: Self.iconShare
            default: Self.textShare
            }
            let size = (buttonLength * share).rounded()
            let font = CTFontCreateUIFontForLanguage(segment.kind == .number ? .emphasizedSystem : .system, max(9, size), nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, max(9, size), nil)
            let attributed = NSAttributedString(string: segment.text, attributes: [.init(kCTFontAttributeName as String): font])
            let textWidth = segment.isSymbol ? size
                : CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)).rounded(.up)
            let capHeight = CTFontGetCapHeight(font)
            let descent = CTFontGetDescent(font)
            let isTurned = vertical && !isCell && textWidth > buttonLength
            let onBlock = label.block == .label || (label.block == .first && index == 0)
            // A piece that starts or ends a block keeps padding there; at the bar's edge the bar's inset is part of it
            let padding = isCell ? Self.cellBlockPadding : Self.blockPadding
            let startsBlock = onBlock && (label.block == .first || index == 0)
            let lead = startsBlock ? max(0, padding - (atBarStart ? ControlBarModel.contentInset : 0)) : 0
            let trail = onBlock && (label.block == .first || index == label.segments.count - 1) ? padding : 0
            // A cell is a button long, longer only for a number wider than that ("10" on a top bar)
            let textLength = isCell ? max(buttonLength, vertical ? 0 : textWidth)
                : vertical && !isTurned ? (capHeight + descent).rounded(.up) : textWidth
            let length = lead + textLength + trail
            pieces.append(Piece(segment: segment, font: font, textWidth: textWidth, capHeight: capHeight, descent: descent,
                                isTurned: isTurned, offset: offset, length: length, textStart: lead, textLength: textLength,
                                onBlock: onBlock))
            offset += length + Self.gap
        }
        self.pieces = pieces
        length = max(0, offset - Self.gap)
    }
}
