// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarView.swift
//  TilingBud
//
//  The content of a control bar: its sections in a row or column of icon buttons on Liquid Glass, with a
//  line between two sections. Buttons are only built again when what they stand for changes:
//  a button replaced while it is clicked loses the click. Every click becomes a `ControlBarRequest`.
//

import AppKit

final class ControlBarView: NSView {

    /// The glass behind the buttons; its opacity comes from `background_opacity`. The buttons
    /// are not its content: they stay when the glass is hidden.
    private let background = NSGlassEffectView()
    /// The line around the bar (`border`), above the glass: the glass covers its layer's own border
    private let outline = ControlBarOutlineView()
    /// The block of the Space section (`label_block`), as on a pill: opaque across the bar's whole thickness, from the
    /// bar's start when the section is first, with the bar's corners there
    private let block = ControlBarBlockView()
    /// The sections at the bar's start, in its middle and at its end (`sections`, `sections_center`, `sections_end`)
    private let stack = NSStackView()
    private let centerStack = NSStackView()
    private let endStack = NSStackView()
    private var stacks: [NSStackView] { [stack, centerStack, endStack] }
    private let request: (ControlBarRequest) -> Void
    /// TilingBud's menu (as the menu bar item's), opened by a right click anywhere on the bar without a menu of its own
    private let appMenu: () -> NSMenu?
    /// The menu of a window, the same as in the menu bar (`WindowMenu`)
    private let windowMenu: (Int) -> NSMenu?
    /// The layout menu of a space by index (`LayoutMenu`), the same as in the menu bar
    private let layoutMenu: (Int) -> NSMenu?
    private let iconForPid: @MainActor (Int) -> NSImage?
    private var columnConstraints: [NSLayoutConstraint] = []
    private var rowConstraints: [NSLayoutConstraint] = []
    /// The distances kept before and after the middle sections, along a column and along a row; zero without them
    private var middleDistances: [NSLayoutConstraint] = []
    private(set) var model: ControlBarModel?
    private(set) var spaceIndex = 0
    /// What the buttons were built for; they are kept while it stays the same
    private var builtFor: [String] = []
    /// The window marked as in front, kept while the focus is on another space
    private var front: Int?
    /// What the last choice offered (for tests: the menu only opens from a button in a window)
    private(set) var shownChoices: [ControlBarChoiceGroup]?

    init(request: @escaping (ControlBarRequest) -> Void, appMenu: @escaping () -> NSMenu? = { nil },
         windowMenu: @escaping (Int) -> NSMenu? = { _ in nil },
         layoutMenu: @escaping (Int) -> NSMenu? = { _ in nil },
         iconForPid: @escaping @MainActor (Int) -> NSImage? = { AppIcons.shared.icon(forProcess: $0) }) {
        self.request = request
        self.appMenu = appMenu
        self.windowMenu = windowMenu
        self.layoutMenu = layoutMenu
        self.iconForPid = iconForPid
        super.init(frame: .zero)
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        wantsLayer = true
        addSubview(block)
        for part in stacks {
            part.spacing = ControlBarModel.spacing
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        outline.autoresizingMask = [.width, .height]
        outline.isHidden = true
        addSubview(outline)
        let inset = ControlBarModel.contentInset
        // The middle sections sit in the bar's middle as long as they keep a section's distance from the others; on a
        // bar only as long as its sections (floating, the Settings preview) they move off the middle instead
        func middle(_ constraint: NSLayoutConstraint) -> NSLayoutConstraint {
            constraint.priority = .defaultHigh
            return constraint
        }
        columnConstraints = stacks.map { $0.centerXAnchor.constraint(equalTo: centerXAnchor) } + [
            stack.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            middle(centerStack.centerYAnchor.constraint(equalTo: centerYAnchor)),
            centerStack.topAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor),
            endStack.topAnchor.constraint(greaterThanOrEqualTo: centerStack.bottomAnchor),
            endStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ]
        rowConstraints = stacks.map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) } + [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            middle(centerStack.centerXAnchor.constraint(equalTo: centerXAnchor)),
            centerStack.leadingAnchor.constraint(greaterThanOrEqualTo: stack.trailingAnchor),
            endStack.leadingAnchor.constraint(greaterThanOrEqualTo: centerStack.trailingAnchor),
            endStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset)
        ]
        // The two distances before the end's own constraint: before and after the middle, along a column, then a row
        middleDistances = Array(columnConstraints.suffix(3).prefix(2)) + Array(rowConstraints.suffix(3).prefix(2))
        NSLayoutConstraint.activate(columnConstraints)
    }

    required init?(coder: NSCoder) { nil }

    /// The block of the Space section in the bar's coordinates, nil without one (for tests)
    var blockFrame: CGRect? { block.isHidden ? nil : block.frame }

    /// Whether the line around the bar is drawn (for tests)
    var showsBorder: Bool { !outline.isHidden }

    /// Whether the panel behind the buttons is drawn (for tests)
    var showsBackground: Bool { !background.isHidden }

    /// The Space section, if the bar has one (for tests)
    var spaceLabel: ControlBarSpaceLabelView? { arranged.lazy.compactMap { $0 as? ControlBarSpaceLabelView }.first }

    /// The Mode section, if the bar shows one (for tests)
    var modeLabel: ControlBarModeView? { arranged.lazy.compactMap { $0 as? ControlBarModeView }.first }

    /// The views of every section, from the bar's start to its end
    private var arranged: [NSView] { stacks.flatMap(\.arrangedSubviews) }

    /// Buttons in bar order (for tests)
    var buttons: [ControlBarButton] { arranged.compactMap { $0 as? ControlBarButton } }

    func update(_ model: ControlBarModel, spaceIndex: Int) {
        self.model = model
        self.spaceIndex = spaceIndex
        let vertical = model.edge.isVertical
        stacks.forEach { $0.orientation = vertical ? .vertical : .horizontal }
        NSLayoutConstraint.deactivate(vertical ? rowConstraints : columnConstraints)
        NSLayoutConstraint.activate(vertical ? columnConstraints : rowConstraints)
        let signature = model.sections.map { "\(model.placements[$0.kind] ?? .start) " + Self.signature($0) }
            + ["style \(model.style.rawValue)", "thickness \(model.thickness)",
               "theme \(model.theme.rawValue)", "edge \(model.edge.rawValue)"]
        if signature != builtFor {
            arranged.forEach { $0.removeFromSuperview() }
            for section in model.sections {
                let part = stackView(for: model.placements[section.kind] ?? .start)
                // A line between two sections of the same place
                if let previous = part.arrangedSubviews.last {
                    let line = ControlBarSeparator(vertical: vertical, length: buttonLength - 8)
                    part.addArrangedSubview(line)
                    part.setCustomSpacing(ControlBarModel.separatorSpacing, after: previous)
                    part.setCustomSpacing(ControlBarModel.separatorSpacing, after: line)
                }
                for view in views(for: section, vertical: vertical) { part.addArrangedSubview(view) }
            }
            builtFor = signature
        }
        // As far from the sections before and after as a line between two sections is, as the bar's length counts it
        let apart = ControlBarModel.separatorLength + ControlBarModel.spacing
        let hasMiddle = !centerStack.arrangedSubviews.isEmpty
        middleDistances[0].constant = hasMiddle && !stack.arrangedSubviews.isEmpty ? apart : 0
        middleDistances[2].constant = middleDistances[0].constant
        middleDistances[1].constant = hasMiddle && !endStack.arrangedSubviews.isEmpty ? apart : 0
        middleDistances[3].constant = middleDistances[1].constant
        let radius = model.cornerRadius
        background.cornerRadius = radius
        layer?.cornerRadius = radius
        background.alphaValue = model.backgroundOpacity
        background.isHidden = model.backgroundOpacity == 0
        outline.isHidden = !model.border
        outline.cornerRadius = radius
        block.cornerRadius = radius
        needsLayout = true
        outline.needsDisplay = true
        refreshMarks()
    }

    /// What decides the buttons of a section: its kind, its windows and its actions with whether they apply
    private static func signature(_ section: ControlBarSection) -> String {
        switch section {
        case .space(let label): return "space \(label.segments.map(\.text)) \(label.block.rawValue) \(label.blockColor.text) \(label.help)"
        case .layout(let mode, let saved): return "layout \(mode.rawValue) \(saved?.rawValue ?? "")"
        case .windows(let items, _): return "windows " + items.map { signature($0) }.joined(separator: ",")
        case .floating(let items, _): return "floating " + items.map { signature($0) }.joined(separator: ",")
        case .actions(let actions): return "actions " + actions.map { signature($0) }.joined(separator: ",")
        case .presets(let name):
            return "presets " + name
        case .waiting(let waiting): return "waiting \(waiting.layout) " + waiting.places.map(\.appKey).joined(separator: ",")
        case .mode(let name): return "mode \(name)"
        }
    }

    private func stackView(for placement: ControlBarConfig.Placement) -> NSStackView {
        switch placement {
        case .start: return stack
        case .center: return centerStack
        case .end: return endStack
        }
    }

    private static func signature(_ action: ControlBarAction) -> String {
        let choices = action.choices.flatMap(\.choices).map { "\($0.title)/\($0.isSelected)/\($0.disabledReason ?? "")" }
        return "\(action.entry.rawValue)/\(action.isOn.map(String.init) ?? "")/\(action.disabledReason ?? "")/\(choices)"
    }

    private static func signature(_ item: ControlBarItem) -> String {
        "\(item.windowID)/\(item.pid)/\(item.title)/\(item.warning ?? "")/\(item.group.map { "\($0.windowID):\($0.title)" })/\(item.focusedWindowID ?? 0)"
    }

    private func refreshMarks() {
        guard let model else { return }
        var front: Int?
        var covered = model.covered
        for section in model.sections {
            switch section {
            case .windows(_, let focused):
                if let focused { self.front = focused }
                front = self.front
            case .floating(_, let coveredWindows):
                covered.formUnion(coveredWindows)
            default:
                break
            }
        }
        for button in buttons {
            // The window in front gets a ring like its border; a covered floating window a fill, as does an entry that
            // is on. An app icon is marked for any of its windows.
            button.ring(front.map(button.windowIDs.contains) == true ? model.focusMark : nil)
            let isMarked = button.isOn || !button.windowIDs.isDisjoint(with: covered)
            button.layer?.backgroundColor = isMarked ? NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor : NSColor.clear.cgColor
        }
    }

    // MARK: Buttons

    private func views(for section: ControlBarSection, vertical: Bool) -> [NSView] {
        if case .mode(let name) = section { return [ControlBarModeView(name: name, buttonLength: buttonLength, vertical: vertical)] }
        if case .presets(let name) = section {
            let view = ControlBarLayoutNameView(name: name, buttonLength: buttonLength, vertical: vertical)
            view.onClick = { [weak self, weak view] in
                guard let self, let view else { return }
                let frame = view.window?.convertToScreen(view.convert(view.bounds, to: nil))
                self.request(.layoutMenu(space: self.spaceIndex, beside: frame, barEdge: self.model?.edge ?? .right))
            }
            view.contextMenu = { [weak self] in self.flatMap { $0.layoutMenu($0.spaceIndex) } }
            return [view]
        }
        guard case .space(let label) = section else { return makeButtons(for: section) }
        let view = ControlBarSpaceLabelView(label: label, buttonLength: buttonLength, vertical: vertical,
                                            atBarStart: model?.sections.first == section)
        view.onFrameChange = { [weak self] in self?.layoutBlock() }
        return [view]
    }

    private func makeButtons(for section: ControlBarSection) -> [ControlBarButton] {
        switch section {
        case .space, .mode, .presets:
            return []
        case .layout(let mode, _):
            let button = makeButton(image: LayoutSymbol.image(for: mode, size: symbolSize), title: String(localized: "Layout: \(mode.shortName)"))
            // A click or a right click opens the layout menu beside the bar, as in the menu bar
            button.command = .chooseLayoutPreset
            button.onClick = { [weak self, weak button] in
                guard let self, let button else { return }
                let frame = button.window?.convertToScreen(button.convert(button.bounds, to: nil))
                self.request(.layoutMenu(space: self.spaceIndex, beside: frame, barEdge: self.model?.edge ?? .right))
            }
            button.fallbackMenu = { [weak self] in self.flatMap { $0.layoutMenu($0.spaceIndex) } }
            return [button]
        case .windows(let items, _):
            return items.map { windowButton($0, floating: false) }
        case .floating(let items, _):
            return items.map { windowButton($0, floating: true) }
        case .waiting(let waiting):
            // Faint icons of the apps the layout waits for; a click opens a window for that one place, as applying the
            // layout does (its project, a new window of a running app, on this space). Applying the whole layout again
            // opened every missing app and rearranged the space
            return waiting.places.map { place in
                let button = makeButton(image: Self.appIcon(of: place) ?? NSImage(named: NSImage.applicationIconName),
                                        title: String(localized: "\(place.app) is missing: click to open it"))
                button.alphaValue = 0.4
                let command = Command.openLayoutPlace(app: place.bundle ?? place.app, space: spaceIndex)
                button.command = command
                button.onClick = { [weak self] in self?.run(command) }
                return button
            }
        case .actions(let actions):
            return actions.map { action in
                let button = makeButton(image: action.symbol.image(size: symbolSize), title: action.help)
                button.isEnabled = action.disabledReason == nil
                button.isOn = action.isOn == true
                button.command = action.command
                button.onClick = { [weak self, weak button] in
                    guard let self else { return }
                    if let command = action.command {
                        self.run(command)
                    } else if let button {
                        self.showChoices(action.choices, from: button)
                    }
                }
                return button
            }
        }
    }

    private func windowButton(_ item: ControlBarItem, floating: Bool) -> ControlBarButton {
        let icon = iconForPid(item.pid)
        let button = makeButton(image: icon ?? NSImage(named: NSImage.applicationIconName), title: item.warning ?? item.title)
        button.windowID = item.windowID
        button.windowIDs = Set(item.windowIDs)
        button.isFloatingWindow = floating
        if item.isPutAway { button.alphaValue = 0.4 }
        button.onClick = { [weak self] in self?.request(.focus(windowID: Self.windowToFocus(item))) }
        if item.warning != nil {
            // Nothing of the window menu works without Accessibility; restarting the app usually brings it back, and an
            // app TilingBud may not control needs the grant changed in System Settings
            button.menu = item.refusal == .notAllowed ? settingsMenu() : restartMenu(for: item)
            addWarningBadge(to: button)
        } else if item.group.isEmpty {
            button.menu = windowMenu(item.windowID)
        } else {
            button.menu = groupMenu(for: item, floating: floating)
        }
        if !item.group.isEmpty {
            button.listed = item
            addCountBadge(item.group.count, to: button)
        }
        return button
    }

    /// The icon of an app that may not run: found by its bundle identifier, else by its name in the app folders
    private static func appIcon(of place: PlaceMatch) -> NSImage? {
        AppLauncher().find(place.appKey).map { NSWorkspace.shared.icon(forFile: $0.url.path) }
    }

    /// The window a click on an icon focuses: an app icon goes through the app's windows in turn, from the focused one
    static func windowToFocus(_ item: ControlBarItem) -> Int {
        let ids = item.windowIDs
        guard let focused = item.focusedWindowID, let index = ids.firstIndex(of: focused) else { return item.windowID }
        return ids[(index + 1) % ids.count]
    }

    /// The number of windows an app icon stands for, at its bottom right corner
    private func addCountBadge(_ count: Int, to button: ControlBarButton) {
        let badge = ControlBarCountBadge(count: count, height: (buttonLength * 0.5).rounded())
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            badge.bottomAnchor.constraint(equalTo: button.bottomAnchor)
        ])
    }

    /// The menu of an app icon: each of its windows with that window's menu
    private func groupMenu(for item: ControlBarItem, floating: Bool) -> NSMenu {
        let menu = NSMenu()
        for window in item.group {
            let entry = NSMenuItem(title: window.title.isEmpty ? item.title : window.title, action: nil, keyEquivalent: "")
            entry.submenu = windowMenu(window.windowID)
            menu.addItem(entry)
        }
        return menu
    }

    /// A small warning sign at the icon's top right corner
    private func addWarningBadge(to button: ControlBarButton) {
        let badge = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        badge.symbolConfiguration = .init(paletteColors: [.black, .systemYellow])
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        let side = (buttonLength * 0.45).rounded()
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: side),
            badge.heightAnchor.constraint(equalToConstant: side),
            badge.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            badge.topAnchor.constraint(equalTo: button.topAnchor)
        ])
    }

    private func restartMenu(for item: ControlBarItem) -> NSMenu {
        let menu = NSMenu()
        let app = NSRunningApplication(processIdentifier: pid_t(item.pid))?.localizedName ?? item.title
        menu.addItem(ControlBarMenuItem(title: String(localized: "Restart \(app)")) { [weak self] in
            self?.request(.restartApp(pid: item.pid))
        })
        return menu
    }

    private func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ControlBarMenuItem(title: String(localized: "Open System Settings")) { [weak self] in
            self?.request(.openAccessibilitySettings)
        })
        return menu
    }

    /// Size of one button along the bar, from the bar's size setting
    private var buttonLength: CGFloat { model?.buttonLength ?? ControlBarModel.buttonLength(thickness: 32) }

    /// Size of a symbol in a button: a whole multiple of the symbols' grid, so their edges land on pixels; a button too
    /// small for the grid gets the symbol scaled down
    private var symbolSize: CGFloat {
        let fitting = buttonLength * 0.85
        guard fitting >= ActionSymbol.grid else { return fitting.rounded() }
        return (fitting / ActionSymbol.grid).rounded(.down) * ActionSymbol.grid
    }

    private func makeButton(image: NSImage?, title: String, size: CGSize? = nil) -> ControlBarButton {
        let size = size ?? CGSize(width: buttonLength, height: buttonLength)
        let button = ControlBarButton(image: image ?? NSImage(), target: nil, action: nil)
        button.target = button
        button.action = #selector(ControlBarButton.clicked)
        button.isBordered = false
        // A symbol keeps its size on the pixel grid; an app icon fills the button
        button.imageScaling = image?.isTemplate == true ? .scaleNone : .scaleProportionallyUpOrDown
        button.contentTintColor = .controlBarInk
        button.helpText = title
        button.willAct = { [weak self] in self?.hideHelp() }
        button.fallbackMenu = { [weak self] in self?.appMenu() }
        button.setAccessibilityLabel(title)
        button.wantsLayer = true
        // Concentric with the bar's corners: the bar's radius less the room around the button
        button.layer?.cornerRadius = model?.innerCornerRadius ?? 6
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size.width),
            button.heightAnchor.constraint(equalToConstant: size.height)
        ])
        return button
    }

    private func run(_ command: Command) { request(.run(command)) }

    // MARK: Choices

    /// Opens a choice as a menu beside the bar, towards the middle of the screen; choosing an entry runs it
    private func showChoices(_ groups: [ControlBarChoiceGroup], from button: NSButton) {
        shownChoices = groups
        guard let window = button.window else { return }
        let menu = ControlBarChoicesMenu.make(groups, symbolSize: ActionSymbol.grid) { [weak self] command in
            self?.run(command)
        }
        let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let origin = Self.choicesOrigin(beside: buttonFrame, menuSize: menu.size, barEdge: model?.edge ?? .right)
        menu.popUp(positioning: nil, at: origin, in: nil)
    }

    /// The top left corner of a choice's menu in screen coordinates: beside the button, on the side away from the bar's edge
    static func choicesOrigin(beside button: CGRect, menuSize: CGSize, barEdge: ScreenEdge) -> CGPoint {
        switch barEdge {
        case .right: return CGPoint(x: button.minX - menuSize.width, y: button.maxY)
        case .left: return CGPoint(x: button.maxX, y: button.maxY)
        case .top: return CGPoint(x: button.minX, y: button.minY)
        case .bottom: return CGPoint(x: button.minX, y: button.maxY + menuSize.height)
        }
    }

    /// TilingBud's own symbol for a command, the mode's symbol for a layout, else a system symbol
    static func image(for command: Command, description: String, size: CGFloat) -> NSImage? {
        if let symbol = ActionSymbol(command) { return symbol.image(size: size) }
        if case .setLayout(let choice, _) = command {
            if case .mode(let mode) = choice { return LayoutSymbol.image(for: mode, size: size) }
            return NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: description)
        }
        return NSImage(systemSymbolName: "command", accessibilityDescription: description)
    }

    // MARK: Menus

    override func layout() {
        super.layout()
        layoutBlock()
    }

    /// Puts the block behind the Space section's parts on it, once Auto Layout has placed the section
    private func layoutBlock() {
        guard let model, let label = spaceLabel, let end = label.blockEnd else {
            block.isHidden = true
            return
        }
        let frame = convert(label.frame, from: label.superview)
        let isFirst = stack.arrangedSubviews.first === label
        let vertical = model.edge.isVertical
        // Along the bar: from the bar's start (top or left) when the section is first, else from the section's start
        if vertical {
            let top = isFirst ? bounds.maxY : frame.maxY
            block.frame = CGRect(x: 0, y: frame.maxY - end, width: bounds.width, height: top - (frame.maxY - end))
        } else {
            let start = isFirst ? bounds.minX : frame.minX
            block.frame = CGRect(x: start, y: 0, width: frame.minX + end - start, height: bounds.height)
        }
        block.roundedEnd = isFirst ? (vertical ? .top : .left) : nil
        block.color = label.label.blockColor
        block.isHidden = false
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { request(.pointer(inside: true)) }

    override func mouseExited(with event: NSEvent) {
        helpTask?.cancel()
        helpTarget = nil
        if helpPanel.isVisible { helpPanel.orderOut(nil) }
        // The pointer may be on its way into the window list
        if listPanel.isVisible { hideListUnlessPointed() }
        request(.pointer(inside: false))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        hideHelp()
        return appMenu()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = arranged.first { view in view.superview.map { view.frame.contains($0.convert(point, from: self)) } == true }
        showHelp(for: hit as? ControlBarHelping & NSView)
    }

    // MARK: Help

    /// How long the pointer rests on a button before its help shows; the next one shows at once while help is up
    static let helpDelay: Duration = .milliseconds(250)
    /// The bar's window never becomes key and TilingBud is not the active app, so AppKit shows no tool tips: the bar
    /// shows its own
    private lazy var helpPanel = ControlBarHelpPanel()
    /// The windows of an app icon, shown instead of its help
    private lazy var listPanel: ControlBarWindowListPanel = {
        let panel = ControlBarWindowListPanel()
        panel.onExit = { [weak self] in self?.hideListUnlessPointed() }
        return panel
    }()
    private var helpTask: Task<Void, Never>?
    private weak var helpTarget: NSView?

    /// Whether the window list of an app icon is shown (for tests)
    var showsWindowList: Bool { listPanel.isVisible }

    private func showHelp(for target: (ControlBarHelping & NSView)?) {
        guard target !== helpTarget else { return }
        helpTask?.cancel()
        helpTarget = target
        guard let target, target.helpText != nil || (target as? ControlBarButton)?.listed != nil else {
            // Between two icons the list stays: the pointer may be on its way into it
            helpPanel.orderOut(nil)
            return
        }
        if helpPanel.isVisible || listPanel.isVisible {
            present(target)
            return
        }
        helpTask = Task { [weak self, weak target] in
            try? await Task.sleep(for: Self.helpDelay)
            guard !Task.isCancelled, let self, let target else { return }
            present(target)
        }
    }

    /// Shows the help of an item beside the bar, or the windows of an app icon
    private func present(_ target: ControlBarHelping & NSView) {
        guard let window, let edge = model?.edge else { return }
        let item = window.convertToScreen(target.convert(target.bounds, to: nil))
        if let button = target as? ControlBarButton, let listed = button.listed {
            helpPanel.orderOut(nil)
            showWindowList(of: listed, floating: button.isFloatingWindow, beside: item, bar: window.frame, edge: edge)
        } else if let text = target.helpText {
            listPanel.orderOut(nil)
            helpPanel.show(text, beside: item, bar: window.frame, edge: edge)
        }
    }

    /// Opens the help of the item under the pointer at once (for tests, which cannot rest the pointer)
    func presentHelp(for target: ControlBarHelping & NSView) { present(target) }

    private func showWindowList(of item: ControlBarItem, floating: Bool, beside itemFrame: CGRect, bar: CGRect, edge: ScreenEdge) {
        let icon = iconForPid(item.pid) ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        let rows = item.group.map { window in
            let title = window.isFloating ? String(localized: "\(window.title) · floating", comment: "a window title") : window.title
            let row = WindowListRow(icon: icon, app: item.title, title: title, width: ControlBarWindowListPanel.rowWidth,
                                    isFront: window.windowID == item.focusedWindowID)
            row.onClick = { [weak self] in
                self?.request(.focus(windowID: window.windowID))
                self?.listPanel.orderOut(nil)
            }
            row.menuProvider = { [weak self] in self?.windowMenu(window.windowID) }
            return row
        }
        listPanel.show(rows, beside: itemFrame, bar: bar, edge: edge)
    }

    /// Hides the window list a moment after the pointer left the bar or the list, unless it is over one of them again
    private func hideListUnlessPointed() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, listPanel.isVisible else { return }
            let pointer = NSEvent.mouseLocation
            if !listPanel.frame.contains(pointer), !(window?.frame.contains(pointer) ?? false) {
                listPanel.orderOut(nil)
            }
        }
    }

    private func hideHelp() {
        helpTask?.cancel()
        helpTarget = nil
        if helpPanel.isVisible { helpPanel.orderOut(nil) }
        if listPanel.isVisible { listPanel.orderOut(nil) }
    }
}

/// A piece of the bar that explains itself when the pointer rests on it.
protocol ControlBarHelping: AnyObject {
    var helpText: String? { get }
}

/// The Mode section: the mode's name in white on a block in the accent color, as before the pills of the menu bar item;
/// turned on a vertical bar so it reads along it.
final class ControlBarModeView: NSView, ControlBarHelping {
    let name: String
    private let layout: ModeLabelLayout
    private let vertical: Bool
    var helpText: String? { String(localized: "Shortcut mode \(name): Escape leaves it") }

    init(name: String, buttonLength: CGFloat, vertical: Bool) {
        self.name = name
        self.vertical = vertical
        layout = ModeLabelLayout(name, buttonLength: buttonLength)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: vertical ? buttonLength : layout.length),
            heightAnchor.constraint(equalToConstant: vertical ? layout.length : buttonLength)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(helpText)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(bounds.width, bounds.height) / 4
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let attributed = NSAttributedString(string: name, attributes: [.font: layout.font as NSFont, .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(attributed)
        let capHeight = CTFontGetCapHeight(layout.font)
        context.saveGState()
        if vertical {
            // Read from bottom to top, as the turned parts of the space label
            context.translateBy(x: bounds.midX + capHeight / 2, y: bounds.minY + SpaceLabelLayout.blockPadding)
            context.rotate(by: .pi / 2)
            context.textPosition = .zero
        } else {
            context.textPosition = CGPoint(x: SpaceLabelLayout.blockPadding, y: bounds.midY - capHeight / 2)
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// The name of the saved layout arranging the space, below the space's label, read along the bar as the space's name;
/// a click or a right click opens the space's layout menu
final class ControlBarLayoutNameView: NSView, ControlBarHelping {
    let name: String
    private let layout: ModeLabelLayout
    private let vertical: Bool
    var onClick: (() -> Void)?
    /// The layout menu, for a right click
    var contextMenu: (() -> NSMenu?)?
    var helpText: String? { String(localized: "Layout \(name): click to choose another") }

    init(name: String, buttonLength: CGFloat, vertical: Bool) {
        self.name = name
        self.vertical = vertical
        layout = ModeLabelLayout(name, buttonLength: buttonLength)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: vertical ? buttonLength : layout.length),
            heightAnchor.constraint(equalToConstant: vertical ? layout.length : buttonLength)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(helpText)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let attributed = NSAttributedString(string: name, attributes: [.font: layout.font as NSFont,
                                                                        .foregroundColor: NSColor.secondaryLabelColor])
        let line = CTLineCreateWithAttributedString(attributed)
        let capHeight = CTFontGetCapHeight(layout.font)
        context.saveGState()
        if vertical {
            // Read from bottom to top, as the turned parts of the space label
            context.translateBy(x: bounds.midX + capHeight / 2, y: bounds.minY + SpaceLabelLayout.blockPadding)
            context.rotate(by: .pi / 2)
            context.textPosition = .zero
        } else {
            context.textPosition = CGPoint(x: SpaceLabelLayout.blockPadding, y: bounds.midY - capHeight / 2)
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// The Space section: the space's number, name and shortcut one after the other along the bar, text too wide for a
/// left or right bar turned on its side. The bar draws the block behind the parts on it.
final class ControlBarSpaceLabelView: NSView, ControlBarHelping {
    let label: ControlBarSpaceLabel
    let layout: SpaceLabelLayout
    private let vertical: Bool
    var helpText: String? { label.help }

    init(label: ControlBarSpaceLabel, buttonLength: CGFloat, vertical: Bool, atBarStart: Bool) {
        self.label = label
        self.vertical = vertical
        layout = SpaceLabelLayout(label, buttonLength: buttonLength, vertical: vertical, atBarStart: atBarStart)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: vertical ? buttonLength : layout.length),
            heightAnchor.constraint(equalToConstant: vertical ? layout.length : buttonLength)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label.help)
    }

    required init?(coder: NSCoder) { nil }

    /// The room of a piece in the view; along the bar from its top (vertical) or left end
    /// An SF Symbol in the text's color, `side` long, centered in its room
    private func drawSymbol(_ image: NSImage, side: CGFloat, in room: CGRect, color: CGColor) {
        let side = min(side, room.width, room.height)
        // The symbol's own shape, scaled to fit the square
        let scale = side / max(image.size.width, image.size.height, 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let box = CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
        let fill = NSColor(cgColor: color) ?? .labelColor
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            fill.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: box)
    }

    private func rect(offset: CGFloat, length: CGFloat) -> CGRect {
        vertical ? CGRect(x: 0, y: bounds.height - offset - length, width: bounds.width, height: length)
                 : CGRect(x: offset, y: 0, width: length, height: bounds.height)
    }

    var onFrameChange: (() -> Void)?

    // The stack places the label after the bar's own layout: the block follows the label's frame
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        onFrameChange?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onFrameChange?()
    }

    /// Where the parts on the block end along the bar, from the label's start; nil without a block. The bar draws the
    /// block itself, across its whole thickness, as a pill's block fills the pill's height.
    var blockEnd: CGFloat? {
        layout.pieces.last(where: \.onBlock).map { $0.offset + $0.length }
    }

    /// Draws each text on its baseline: across the bar all texts share one, which centers the largest capitals, so a
    /// smaller shortcut stands on the same line as the name; along a left or right bar an upright text fills its room
    /// from its capitals' top to its descenders
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // On a block of a color of its own, the parts on it are black or white, whichever reads better
        let onBlock = label.blockColor.nsColor.map { MenuBarConfig.BlockColor.textColor(on: $0.cgColor) }
        for piece in layout.pieces {
            var color = (piece.segment.kind == .shortcut ? NSColor.secondaryLabelColor : NSColor.controlBarInk).cgColor
            if piece.onBlock, let onBlock {
                color = onBlock.copy(alpha: piece.segment.kind == .shortcut ? 0.65 : 1) ?? onBlock
            }
            if case .icon(let icon) = piece.segment.kind, let image = icon.image(size: piece.textWidth) {
                drawSymbol(image, side: piece.textWidth, in: rect(offset: piece.offset + piece.textStart, length: piece.textLength), color: color)
                continue
            }
            let attributed = NSAttributedString(string: piece.segment.text, attributes: [
                .init(kCTFontAttributeName as String): piece.font,
                .init(kCTForegroundColorFromContextAttributeName as String): true
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let room = rect(offset: piece.offset + piece.textStart, length: piece.textLength)
            context.saveGState()
            context.setFillColor(color)
            context.textMatrix = .identity
            if piece.isTurned {
                // Read from bottom to top
                context.translateBy(x: room.maxX, y: room.minY)
                context.rotate(by: .pi / 2)
                context.textPosition = CGPoint(x: 0, y: (room.width - layout.capHeight) / 2)
            } else if piece.isCell {
                // A number or emoji in the middle of its cell
                let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                context.textPosition = CGPoint(x: room.midX - bounds.midX, y: room.midY - bounds.midY)
            } else if vertical {
                context.textPosition = CGPoint(x: room.midX - piece.textWidth / 2, y: room.minY + piece.descent)
            } else {
                context.textPosition = CGPoint(x: room.minX, y: room.midY - layout.capHeight / 2)
            }
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}

/// The block of the Space section: opaque in the text background color (light in the light look, dark in the dark
/// one, with the label color on it) or in `block_color`; rounded like the bar at the bar's start, square elsewhere.
final class ControlBarBlockView: NSView {
    enum End { case top, left }

    var cornerRadius: CGFloat = 10 { didSet { needsDisplay = true } }
    var roundedEnd: End? { didSet { needsDisplay = true } }
    var color = MenuBarConfig.BlockColor.auto { didSet { if color != oldValue { needsDisplay = true } } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        (color.nsColor ?? NSColor.textBackgroundColor).setFill()
        guard let roundedEnd else {
            bounds.fill()
            return
        }
        // Round only the corners at the bar's start, by drawing the rounded shape past the far end
        let radius = min(cornerRadius, bounds.width / 2, bounds.height / 2)
        let extended = roundedEnd == .left ? CGRect(x: 0, y: 0, width: bounds.width + radius, height: bounds.height)
                                           : CGRect(x: 0, y: -radius, width: bounds.width, height: bounds.height + radius)
        NSBezierPath(rect: bounds).setClip()
        NSBezierPath(roundedRect: extended, xRadius: radius, yRadius: radius).fill()
    }
}

/// The line around the bar, drawn above its glass; clicks go through it.
final class ControlBarOutlineView: NSView {
    var cornerRadius: CGFloat = 10

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius - 0.5, yRadius: cornerRadius - 0.5)
        path.lineWidth = 1
        NSColor.labelColor.withAlphaComponent(0.35).setStroke()
        path.stroke()
    }
}

/// The help of the bar: a small glass label beside the item the pointer rests on, on the inner side of the bar.
final class ControlBarHelpPanel: NSPanel {
    /// Room around the text, across and along
    private static let padding = CGSize(width: 12, height: 7)
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        ignoresMouseEvents = true
        animationBehavior = .none
        // macos-behavior: panel-hides-on-deactivate
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let glass = NSGlassEffectView()
        glass.cornerRadius = 10
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.padding.width),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.padding.width),
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.padding.height),
            label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.padding.height)
        ])
        glass.contentView = content
        contentView = glass
    }

    /// Shows the text beside `item`, outside the bar's frame at its inner side (screen coordinates).
    func show(_ text: String, beside item: CGRect, bar: CGRect, edge: ScreenEdge) {
        label.stringValue = text
        let size = CGSize(width: label.intrinsicContentSize.width + 2 * Self.padding.width,
                          height: label.intrinsicContentSize.height + 2 * Self.padding.height)
        let gap: CGFloat = 8
        let origin: CGPoint
        switch edge {
        case .left: origin = CGPoint(x: bar.maxX + gap, y: item.midY - size.height / 2)
        case .right: origin = CGPoint(x: bar.minX - gap - size.width, y: item.midY - size.height / 2)
        case .top: origin = CGPoint(x: item.midX - size.width / 2, y: bar.minY - gap - size.height)
        case .bottom: origin = CGPoint(x: item.midX - size.width / 2, y: bar.maxY + gap)
        }
        setFrame(CGRect(origin: origin, size: size), display: true)
        orderFront(nil)
    }
}

/// The windows of an app icon beside the bar, as the list under a pill: a click on a row focuses the window, a right
/// click opens its menu.
final class ControlBarWindowListPanel: NSPanel {
    static let width: CGFloat = 300
    /// Width of a row: the list's width less its padding
    static let rowWidth: CGFloat = width - 32

    /// Called when the pointer leaves the list
    var onExit: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        level = .popUpMenu
        animationBehavior = .none
        // macos-behavior: panel-hides-on-deactivate
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows the rows beside `item`, outside the bar's frame at its inner side, kept on the bar's screen (screen
    /// coordinates).
    func show(_ rows: [WindowListRow], beside item: CGRect, bar: CGRect, edge: ScreenEdge) {
        let background = ControlBarTrackingView { [weak self] inside in if !inside { self?.onExit?() } }
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]
        background.addSubview(effect)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.spacing = 6
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        contentView = background
        let size = CGSize(width: Self.width, height: min(stack.fittingSize.height, 500))
        effect.frame = CGRect(origin: .zero, size: size)
        let gap: CGFloat = 8
        var origin: CGPoint
        switch edge {
        case .left: origin = CGPoint(x: bar.maxX + gap, y: item.midY - size.height / 2)
        case .right: origin = CGPoint(x: bar.minX - gap - size.width, y: item.midY - size.height / 2)
        case .top: origin = CGPoint(x: item.midX - size.width / 2, y: bar.minY - gap - size.height)
        case .bottom: origin = CGPoint(x: item.midX - size.width / 2, y: bar.maxY + gap)
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(bar) })?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        }
        setFrame(CGRect(origin: origin, size: size), display: true)
        orderFront(nil)
    }
}

/// The number on an app icon: a capsule drawn with the look's colors, light with dark text in the light look and dark
/// with white text in the dark look; drawn anew when the look changes.
final class ControlBarCountBadge: NSView {
    let text: String
    private let font: NSFont
    private let height: CGFloat

    init(count: Int, height: CGFloat) {
        text = "\(count)"
        self.height = height
        font = .systemFont(ofSize: max(9, (height * 0.68).rounded()), weight: .bold)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: NSColor.controlBarInk] }

    override var intrinsicContentSize: NSSize {
        let width = (text as NSString).size(withAttributes: attributes).width
        return NSSize(width: max(height, width + height * 0.5), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A button of the bar. The bar's window never becomes key, so a click must work as the first click into it; a right
/// click or a click with the control key opens its menu.
final class ControlBarButton: NSButton, ControlBarHelping {
    /// What the button does, shown when the pointer rests on it
    var helpText: String?
    /// The window the button stands for, if any
    var windowID: Int?
    /// Every window the button stands for: one, or the windows of an app icon
    var windowIDs: Set<Int> = []
    /// The app icon whose windows resting on the button lists; nil for a button of one window
    var listed: ControlBarItem?
    /// The button stands for floating windows (their menu offers tiling and docking)
    var isFloatingWindow = false
    /// An entry that is turned on, marked with a fill like a pressed toggle
    var isOn = false
    /// The command of an action button
    var command: Command?
    var onClick: (() -> Void)?
    /// Runs before a click or the menu, so the help gets out of the way
    var willAct: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var ringLayer: CAShapeLayer?

    /// The ring around the icon of the window in front, in the color of the window's border, around the icon's shape
    /// rather than the button's square; nil removes it
    func ring(_ mark: ControlBarFocusMark?) {
        guard let mark, let layer else {
            ringLayer?.removeFromSuperlayer()
            ringLayer = nil
            return
        }
        let ring = ringLayer ?? CAShapeLayer()
        ring.fillColor = nil
        ring.strokeColor = mark.color
        ring.lineWidth = mark.width
        ring.path = mark.ringPath(around: bounds)
        if ringLayer == nil {
            layer.masksToBounds = false
            layer.addSublayer(ring)
            ringLayer = ring
        }
    }

    override func layout() {
        super.layout()
        if let ring = ringLayer, let color = ring.strokeColor {
            var mark = ControlBarFocusMark()
            mark.color = color
            mark.width = ring.lineWidth
            ring.path = mark.ringPath(around: bounds)
        }
    }

    /// Whether the button has the ring of the window in front (for tests)
    var hasRing: Bool { ringLayer != nil }

    @objc func clicked() {
        willAct?()
        onClick?()
    }

    /// The menu for a button without one of its own: TilingBud's menu
    var fallbackMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        willAct?()
        return menu ?? fallbackMenu?()
    }
}

/// The line between two sections of the bar, across it
final class ControlBarSeparator: NSView {

    init(vertical: Bool, length: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = ControlBarModel.separatorThickness / 2
        translatesAutoresizingMaskIntoConstraints = false
        let thickness = ControlBarModel.separatorThickness
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: vertical ? length : thickness),
            heightAnchor.constraint(equalToConstant: vertical ? thickness : length)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    /// The color follows the bar's theme (light or dark)
    override func updateLayer() {
        layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
    }
}

/// A menu item that runs a closure.
final class ControlBarMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        handler = {}
        super.init(coder: coder)
    }

    @objc private func choose() { handler() }
}

extension ActionSymbol {

    /// The symbol of a command, nil for one without its own (it keeps a system symbol)
    init?(_ command: Command) {
        switch command {
        case .balanceSpace: self = .balance
        case .toggleAutoBalance: self = .autoBalance
        case .toggleGaps: self = .toggleGaps
        case .setSpaceGaps(let inner, let outer):
            switch (inner, outer) {
            case (_?, nil): self = .innerGap
            case (nil, _?): self = .outerGap
            default: self = .toggleGaps
            }
        case .toggleZoom(let fullscreen): self = fullscreen ? .zoomFullScreen : .zoomParent
        case .raiseFloating: self = .raiseFloating
        case .rotateSpace: self = .rotate
        // `.horizontal` mirrors children side by side: left and right swap
        case .mirrorSpace(let axis): self = axis == .horizontal ? .mirrorLeftRight : .mirrorTopBottom
        case .toggleSplit: self = .toggleSplit
        case .toggleFloat: self = .toggleFloat
        case .toggleControlBar: self = .toggleControlBar
        case .createSpace: self = .createSpace
        case .destroySpace: self = .destroySpace
        case .moveWindow: self = .moveToSpace
        case .moveWindowToDisplay: self = .moveToDisplay
        case .focusWindow(.direction(.west)): self = .focusWest
        case .focusWindow(.direction(.east)): self = .focusEast
        case .focusWindow(.direction(.north)): self = .focusNorth
        case .focusWindow(.direction(.south)): self = .focusSouth
        case .focusWindow: self = .focusWindow
        case .swapWindow, .swapWithMain: self = .swapWindow
        case .centerWindow: self = .centerWindow
        case .gridWindow: self = .gridWindow
        case .closeWindow: self = .closeWindow
        case .minimizeWindow: self = .minimizeWindow
        default: return nil
        }
    }
}

extension NSColor {
    /// The bar's symbols and texts: anthracite in the light look, where black stands out too hard against the glass,
    /// and the label color in the dark one
    static let controlBarInk = NSColor(name: "controlBarInk") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .labelColor
            : NSColor(srgbRed: 0.24, green: 0.25, blue: 0.27, alpha: 1)
    }
}
