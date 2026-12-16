// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBar.swift
//  TilingBud
//
//  The control bar of a space: an own window at an edge of the display with the space's layout, its
//  windows, its floating windows and actions. It replaces the icon bar of `stacked` spaces and the bar of covered
//  floating windows. Each bar lives on its space like the borders, so it slides with the space; being
//  TilingBud's own window it can stay above the other apps' windows, which macOS does not allow for theirs. Every
//  click runs a command of the command language.
//

import AppKit
import os

/// The window of one bar. A protocol so the controller can be tested without creating windows.
@MainActor
protocol ControlBarOverlay: AnyObject {
    var windowNumber: Int { get }
    /// Shows the model at the frame (AppKit screen coordinates)
    func show(_ model: ControlBarModel, spaceIndex: Int, frame: CGRect)
    func close()
}

/// The thin window along the edge that shows the bar while the pointer rests on it (`show = "hover"`), with a small
/// handle in its middle that shows where the bar is.
@MainActor
protocol ControlBarTrigger: AnyObject {
    var windowNumber: Int { get }
    func show(frame: CGRect, edge: ScreenEdge)
    func close()
}

/// What a click in a bar asks for; the controller turns it into a command or a rule edit.
enum ControlBarRequest: Equatable {
    case focus(windowID: Int)
    case run(Command)
    /// Dock a floating window's app to an edge: writes the app's rule, after the user confirmed it
    case dock(windowID: Int, edge: ScreenEdge)
    /// The pointer entered or left the bar (for `show = "hover"`)
    case pointer(inside: Bool)
    /// Quit an app and open it again: for an app that refuses Accessibility
    case restartApp(pid: Int)
    /// Open the list in System Settings that holds the Accessibility grant: for an app TilingBud may not control
    case openAccessibilitySettings
    /// Open the layout menu of a space beside a button of its bar (screen coordinates)
    case layoutMenu(space: Int, beside: CGRect?, barEdge: ScreenEdge)
}

@MainActor
final class ControlBarController {

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")
    /// Width of the hover trigger across its edge: room for its handle
    static let triggerThickness: CGFloat = 6

    /// Bars by space ID
    private var panels: [Int: ControlBarOverlay] = [:]
    private var triggers: [Int: ControlBarTrigger] = [:]
    /// Spaces whose bar `space --toggle control-bar` showed (true) or hid (false), until `show` changes or a restart
    private var toggled: [Int: Bool] = [:]
    private var lastShow: [Int: ControlBarConfig.Show] = [:]
    /// Spaces whose trigger the pointer rests on
    private var hovered: Set<Int> = []
    private var last: (snapshot: SpaceSnapshot, states: [Int: SpaceBarState], lists: [Int: SpaceWindowList])?

    private let request: (ControlBarRequest) -> Void
    private let makeOverlay: (@escaping (ControlBarRequest) -> Void) -> ControlBarOverlay
    private let makeTrigger: (@escaping (Bool) -> Void) -> ControlBarTrigger
    private let moveToSpace: (Int, Int) -> Void
    private let spaceOfWindow: (Int) -> Int?
    /// Each space is a Mission Control space of its own, which macOS slides in and out: a bar is put on its space and
    /// stays there while the space is hidden. Workspaces share the one space each display shows, so there only the bar
    /// of the shown workspace is kept and no bar is put on a space.
    var spacesSlide = true
    private let primaryDisplayHeight: () -> CGFloat
    /// The windows on screen, front to back, without TilingBud's own
    private let onScreen: () -> [CoveredWindows.Listed]
    /// Whether a window is a top-level window: sheets, popovers, panels and other child windows are never listed
    /// Usable area of a space's display, in window server coordinates
    private let area: (Space) -> CGRect?
    /// The frame of a space's display and the Dock's bounds on it, for the docked strip (`ControlBarModel.stripArea`)
    var screenAndDock: (Space) -> (screen: CGRect, dock: CGRect?)? = { _ in nil }

    /// The settings of a space; the configuration and its display profiles decide
    var config: (Space) -> ControlBarConfig = { _ in ControlBarConfig() }
    /// Distance of the windows to the edges of a space, which the bar keeps to its edge too
    var outerGap: (Space) -> EdgeGaps = { _ in LayoutSettings().outerGap }
    /// The shortcut mode that is on, for the Mode section
    var shortcutMode: () -> String? = { nil }
    /// The gaps of a space, which the Gaps choice marks
    var gaps: (Space) -> ControlBarGaps = { _ in ControlBarGaps() }
    /// Whether the space balances itself, which the Balance Automatically entry shows
    var autoBalances: (Space) -> Bool = { _ in false }
    /// Called when the room a docked bar takes changed (toggled), so the layout arranges again
    var reservationChanged: () -> Void = {}
    /// The focused window's mark on the bar of a space: the color and width of the border on its display
    var focusMark: (Space) -> ControlBarFocusMark = { _ in ControlBarFocusMark() }
    /// Why an app refuses Accessibility, by process ID, nil for one that answers: its windows get a warning
    var refusal: (Int) -> AccessibilityRefusal? = { _ in nil }
    /// The keys that switch to the space, by its number or its name, for its Space section
    var switchShortcut: (Space) -> KeyCombo? = { _ in nil }
    /// The saved layout arranging a space, for the Presets section
    var activeLayout: (Space, SpaceBarState) -> String? = { _, _ in nil }
    /// The places of the space's saved layout that wait for their windows
    var waiting: (Space) -> ControlBarWaiting? = { _ in nil }
    /// While the setup assistant is open no bar is shown and none takes room: the assistant asks first how the bar
    /// should be, and the configuration decides when it closes
    var isHeld = false {
        didSet {
            guard isHeld != oldValue else { return }
            refresh()
            reservationChanged()
        }
    }

    /// - Parameters:
    ///   - request: Runs what a click asks for
    ///   - appMenu: TilingBud's menu, for a right click on the bar
    ///   - windowMenu: The menu of a window (`WindowMenu`), for a right click on its icon
    ///   - layoutMenu: The layout menu of a space by index (`LayoutMenu`), for a right click on the Layout and Presets
    ///     buttons
    ///   - makeOverlay: Creates the window of a bar, given what a click does; nil creates a `ControlBarPanel`
    ///   - makeTrigger: Creates a hover trigger, given what entering (true) and leaving (false) it does
    ///   - moveToSpace: Puts a bar's window (by window number) on a space
    ///   - spaceOfWindow: The space a window is on now, by window number
    init(request: @escaping (ControlBarRequest) -> Void,
         appMenu: @escaping () -> NSMenu? = { nil },
         windowMenu: @escaping (Int) -> NSMenu? = { _ in nil },
         layoutMenu: @escaping (Int) -> NSMenu? = { _ in nil },
         area: @escaping (Space) -> CGRect?,
         onScreen: @escaping () -> [CoveredWindows.Listed] = {
             CoveredWindows.listed(from: SystemWindowServer(api: .system).onScreenWindowInfos(),
                                   ownPID: Int(ProcessInfo.processInfo.processIdentifier))
         },
         makeOverlay: ((@escaping (ControlBarRequest) -> Void) -> ControlBarOverlay)? = nil,
         makeTrigger: ((@escaping (Bool) -> Void) -> ControlBarTrigger)? = nil,
         moveToSpace: @escaping (Int, Int) -> Void = { SkyLightAPI.system.moveOwnWindows([$0], toSpace: $1) },
         spaceOfWindow: @escaping (Int) -> Int? = { SystemWindowServer(api: .system).spaceIDs(forWindows: [$0])[$0]?.first },
         primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 }) {
        self.request = request
        self.area = area
        self.onScreen = onScreen
        self.makeOverlay = makeOverlay ?? { ControlBarPanel(request: $0, appMenu: appMenu, windowMenu: windowMenu, layoutMenu: layoutMenu) }
        self.makeTrigger = makeTrigger ?? { ControlBarTriggerPanel(onHover: $0) }
        self.moveToSpace = moveToSpace
        self.spaceOfWindow = spaceOfWindow
        self.primaryDisplayHeight = primaryDisplayHeight
    }

    /// Number of bars shown (for tests and diagnostics)
    var barCount: Int { panels.count }
    var triggerCount: Int { triggers.count }

    /// Whether the bar of a space with the layout `off` lists its windows: only a bar that is shown anyway (`show =
    /// "always"`, `"docked"` or `"hover"`, or a toggled bar); `auto` gives such a space no bar for covered windows
    private func listsUnmanaged(_ space: Space) -> Bool {
        [.always, .docked, .hover].contains(config(space).show) || toggled[space.id] == true
    }

    /// Why the apps of these windows refuse Accessibility, by process ID; apps that answer are left out
    private func refusals(of ids: [Int], _ windows: [Int: Window]) -> [Int: AccessibilityRefusal] {
        var refusals: [Int: AccessibilityRefusal] = [:]
        for pid in Set(ids.compactMap { windows[$0]?.pid }) {
            refusals[pid] = refusal(pid)
        }
        return refusals
    }

    /// The room the bar of a space takes from the usable area at its edge; nil when it keeps none
    func reservation(for space: Space) -> (edge: ScreenEdge, points: CGFloat)? {
        guard !isHeld else { return nil }
        let config = config(space)
        return ControlBarModel.reservedThickness(config: config, toggled: toggled[space.id], outerGap: outerGap(space))
            .map { (config.edge, $0) }
    }

    /// `space --toggle control-bar`: shows the bar if the space has none, else hides it
    func toggle(spaceID: Int) {
        guard let last, let space = last.snapshot.spaces.first(where: { $0.id == spaceID }) else { return }
        let shown = panels[spaceID] != nil
        toggled[spaceID] = !shown
        refresh()
        if config(space).isDocked { reservationChanged() }
    }

    /// Draws every bar again from the last snapshot, for a change of the settings or of a bar's state
    func refresh() {
        if let last { update(snapshot: last.snapshot, states: last.states, lists: last.lists) }
    }

    /// Shows a bar on every shown space that needs one and removes the others. A bar of a space that is not shown
    /// stays as it was: it lives on its space and slides in with it.
    ///
    /// - Parameters:
    ///   - states: Mode of every space (`LayoutManager.barStates`)
    ///   - lists: The windows of every space (`LayoutManager.windowLists`): the arranged ones and those that float
    func update(snapshot: SpaceSnapshot, states: [Int: SpaceBarState], lists: [Int: SpaceWindowList]) {
        last = (snapshot, states, lists)
        let windows = Dictionary(snapshot.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The on-screen list is read only while some shown space has floating windows to check
        var listed: [CoveredWindows.Listed]?
        var wanted: Set<Int> = []
        var wantedTriggers: Set<Int> = []

        for space in snapshot.spaces where space.type != .fullscreen && !isHeld {
            let config = config(space)
            if let shown = lastShow[space.id], shown != config.show {
                toggled[space.id] = nil
                if config.isDocked { reservationChanged() }
            }
            lastShow[space.id] = config.show
            guard space.isVisible else {
                // A hidden space keeps its bar so it slides in with its space
                if spacesSlide, panels[space.id] != nil { wanted.insert(space.id) }
                continue
            }
            guard let state = states[space.id], let area = area(space) else { continue }
            let listsFloating = state.mode != .off || listsUnmanaged(space)
            let ids = (listsFloating ? lists[space.id]?.floating ?? [] : []).filter { id in
                // A minimized window and one of a hidden app stay listed, faint, as in the menu bar; a click shows them
                [.shown, .minimized, .appHidden].contains(windows[id]?.state) && (config.allSpacesWindows || windows[id]?.isSticky != true)
            }
            if !ids.isEmpty, listed == nil { listed = onScreen() }
            let covered = ids.isEmpty ? [] : CoveredWindows.covered(Set(ids), onScreen: listed ?? [])
            let input = ControlBarModel.Input(space: space, windows: windows, state: state, arranged: lists[space.id]?.arranged ?? [], floating: ids, covered: covered,
                                              config: config, area: area,
                                              stripArea: config.isDocked ? screenAndDock(space).map {
                                                  ControlBarModel.stripArea(screen: $0.screen, usable: area, dock: $0.dock, edge: config.edge,
                                                                            thickness: config.size, outerGap: outerGap(space))
                                              } : nil,
                                              outerGap: outerGap(space), toggled: toggled[space.id],
                                              hovered: hovered.contains(space.id),
                                              refusing: refusals(of: ids, windows),
                                              shortcut: switchShortcut(space),
                                              gaps: gaps(space), autoBalances: autoBalances(space), focusMark: focusMark(space),
                                              mode: shortcutMode(), activeLayout: activeLayout(space, state), waiting: waiting(space))
            if config.show == .hover, toggled[space.id] == nil, !hovered.contains(space.id) {
                showTrigger(on: space, edge: config.edge, area: area)
                wantedTriggers.insert(space.id)
            }
            guard let model = ControlBarModel.make(input) else { continue }
            wanted.insert(space.id)
            let spaceID = space.id
            let panel = panels[spaceID] ?? makeOverlay { [weak self] request in self?.handle(request, fromBarOf: spaceID) }
            panels[spaceID] = panel
            panel.show(model, spaceIndex: space.index, frame: Self.cocoaFrame(model.frame, primaryDisplayHeight: primaryDisplayHeight()))
            // A bar joins the shown space when it is ordered in, and follows the active space when TilingBud becomes
            // active (the helper window jump does that): put it back each time
            if spacesSlide, spaceOfWindow(panel.windowNumber) != space.id {
                moveToSpace(panel.windowNumber, space.id)
            }
        }
        for (spaceID, panel) in panels where !wanted.contains(spaceID) {
            panel.close()
            panels[spaceID] = nil
        }
        for (spaceID, trigger) in triggers where !wantedTriggers.contains(spaceID) {
            trigger.close()
            triggers[spaceID] = nil
        }
    }

    private func handle(_ request: ControlBarRequest, fromBarOf spaceID: Int) {
        switch request {
        case .pointer(let inside):
            pointer(inside: inside, spaceID: spaceID)
        default:
            self.request(request)
        }
    }

    // MARK: Hover

    private func showTrigger(on space: Space, edge: ScreenEdge, area: CGRect) {
        let trigger = triggers[space.id] ?? makeTrigger { [weak self] inside in self?.pointer(inside: inside, spaceID: space.id) }
        triggers[space.id] = trigger
        trigger.show(frame: Self.cocoaFrame(Self.triggerFrame(edge: edge, in: area), primaryDisplayHeight: primaryDisplayHeight()),
                     edge: edge)
        if spaceOfWindow(trigger.windowNumber) != space.id {
            moveToSpace(trigger.windowNumber, space.id)
        }
    }

    /// The pointer entered or left the trigger or the bar of a space; the bar shows at once
    func pointer(inside: Bool, spaceID: Int) {
        let changed = inside ? hovered.insert(spaceID).inserted : hovered.remove(spaceID) != nil
        guard changed, let last else { return }
        update(snapshot: last.snapshot, states: last.states, lists: last.lists)
    }

    /// The trigger's frame: the whole edge of the usable area
    static func triggerFrame(edge: ScreenEdge, in area: CGRect) -> CGRect {
        switch edge {
        case .left: return CGRect(x: area.minX, y: area.minY, width: triggerThickness, height: area.height)
        case .right: return CGRect(x: area.maxX - triggerThickness, y: area.minY, width: triggerThickness, height: area.height)
        case .top: return CGRect(x: area.minX, y: area.minY, width: area.width, height: triggerThickness)
        case .bottom: return CGRect(x: area.minX, y: area.maxY - triggerThickness, width: area.width, height: triggerThickness)
        }
    }

    /// Window server coordinates (top left origin) to AppKit screen coordinates (bottom left origin).
    static func cocoaFrame(_ frame: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryDisplayHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// "Dock on the Left/Right" in a window icon's menu: it writes the app's rule, which docks every window of
/// the app, so it asks first and names that effect.
enum ControlBarDocking {
    /// - Parameters:
    ///   - confirm: Asks the user with a message and an explanation; true to go ahead
    ///   - edit: Changes the configuration file's text
    /// - Returns: Whether the rule was written
    @discardableResult
    static func dock(app: String, edge: ScreenEdge, confirm: (String, String) -> Bool, edit: ((String) -> String) -> Void) -> Bool {
        let message = edge == .left ? String(localized: "Dock \(app) on the left?") : String(localized: "Dock \(app) on the right?")
        let explanation = String(localized: "This writes a rule for \(app): every window of the app floats and is docked at this edge. You can change the rule in Settings > Apps.")
        guard confirm(message, explanation) else { return false }
        edit { AppRules.setting("dock", to: .string(edge.rawValue), forApp: app, in: $0) }
        return true
    }

    /// Asks with an alert whose buttons are Dock and Cancel
    static func askWithAlert(_ message: String, _ explanation: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = explanation
        alert.addButton(withTitle: String(localized: "Dock"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Windows

/// The window of one bar. Clicks reach it without activating TilingBud.
final class ControlBarPanel: NSPanel, ControlBarOverlay {

    let barView: ControlBarView

    init(request: @escaping (ControlBarRequest) -> Void, appMenu: @escaping () -> NSMenu?, windowMenu: @escaping (Int) -> NSMenu?,
         layoutMenu: @escaping (Int) -> NSMenu?) {
        barView = ControlBarView(request: request, appMenu: appMenu, windowMenu: windowMenu, layoutMenu: layoutMenu)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own edge and depth
        hasShadow = false
        isReleasedWhenClosed = false
        // Above the tiled windows: the window that covers the floating ones would otherwise cover the bar as well, the
        // next time it gets the focus
        level = .floating
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        // A panel hides whenever its app is not active; the bar has to stay on its space
        // macos-behavior: panel-hides-on-deactivate
        hidesOnDeactivate = false
        // On one space, which `SLSMoveWindowsToManagedSpace` can set; a `.transient` window cannot be moved at all and
        // stays where it was ordered in (measured on 26.6.2). Stationary keeps it out of Mission Control's window
        // overview; never in the window switcher
        // macos-behavior: own-window-stationary
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        contentView = barView
    }

    func show(_ model: ControlBarModel, spaceIndex: Int, frame: CGRect) {
        setFrame(frame, display: false)
        barView.update(model, spaceIndex: spaceIndex)
        if !isVisible { orderFront(nil) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A transparent strip along the edge that reports the pointer resting on it, without a global mouse monitor, and a
/// small handle in its middle.
final class ControlBarTriggerPanel: NSPanel, ControlBarTrigger {

    /// Width of the strip at the very edge that receives the pointer; the rest of the window lets clicks through
    static let stripThickness: CGFloat = 2
    static let handleThickness: CGFloat = 4
    static let handleLength: CGFloat = 44

    private let onHover: (Bool) -> Void
    private let strip = CALayer()
    private let handle = CALayer()

    init(onHover: @escaping (Bool) -> Void) {
        self.onHover = onHover
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = .floating
        animationBehavior = .none
        // macos-behavior: panel-hides-on-deactivate
        hidesOnDeactivate = false
        // macos-behavior: own-window-stationary
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        // A fully transparent window lets the mouse through; an almost transparent one receives it
        let view = ControlBarTrackingView(onHover: onHover)
        view.wantsLayer = true
        strip.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        handle.backgroundColor = NSColor.gray.withAlphaComponent(0.6).cgColor
        handle.cornerRadius = Self.handleThickness / 2
        view.layer?.addSublayer(strip)
        view.layer?.addSublayer(handle)
        contentView = view
    }

    func show(frame: CGRect, edge: ScreenEdge) {
        setFrame(frame, display: false)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let handleSize = edge.isVertical ? CGSize(width: Self.handleThickness, height: Self.handleLength)
                                         : CGSize(width: Self.handleLength, height: Self.handleThickness)
        let centered = CGRect(x: bounds.midX - handleSize.width / 2, y: bounds.midY - handleSize.height / 2,
                              width: handleSize.width, height: handleSize.height)
        // AppKit coordinates: the top edge has the largest y
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch edge {
        case .left:
            strip.frame = CGRect(x: 0, y: 0, width: Self.stripThickness, height: bounds.height)
            handle.frame = centered.offsetBy(dx: 1 - centered.minX, dy: 0)
        case .right:
            strip.frame = CGRect(x: bounds.maxX - Self.stripThickness, y: 0, width: Self.stripThickness, height: bounds.height)
            handle.frame = centered.offsetBy(dx: bounds.maxX - 1 - centered.maxX, dy: 0)
        case .top:
            strip.frame = CGRect(x: 0, y: bounds.maxY - Self.stripThickness, width: bounds.width, height: Self.stripThickness)
            handle.frame = centered.offsetBy(dx: 0, dy: bounds.maxY - 1 - centered.maxY)
        case .bottom:
            strip.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.stripThickness)
            handle.frame = centered.offsetBy(dx: 0, dy: 1 - centered.minY)
        }
        CATransaction.commit()
        if !isVisible { orderFront(nil) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Reports entering and leaving its bounds through a tracking area.
final class ControlBarTrackingView: NSView {
    private let onHover: (Bool) -> Void

    init(onHover: @escaping (Bool) -> Void) {
        self.onHover = onHover
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}
