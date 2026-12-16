// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BorderController.swift
//  TilingBud
//
//  Draws a colored border around windows of other apps. Each border is a transparent, click-through
//  window ordered directly behind (or in front of) its target window, on the target's space, so the
//  window server slides it with the window during a space switch. Radius and window kind come from
//  the window server. The window server reports moves and resizes of the bordered windows as events;
//  a timer asks for their frames as well, in case those events do not arrive.
//

import Foundation
import AppKit
import QuartzCore

/// One border. A protocol so the controller can be tested without creating windows.
@MainActor
protocol BorderOverlay: AnyObject {
    /// - Parameter markedEdge: The side drawn twice as thick: where the next window goes (`window --insert`)
    func show(frame: CGRect, paint: BorderPaint, width: CGFloat, radius: CGFloat, markedEdge: LayoutDirection?)
    /// Moves a shown border without drawing it again (its window moved, same size and focus)
    func move(to origin: CGPoint)
    /// The border's window number, for `BorderFollower`
    var windowNumber: Int { get }
    /// Puts the border on the space of its window
    func place(on space: BorderSpace)
    func order(_ order: BorderOrder, relativeTo windowID: Int)
    func hide()
    func close()
}

@MainActor
protocol BorderOverlayFactory {
    func makeOverlay() -> BorderOverlay
}

/// Where a window is right now, read directly from the window server.
nonisolated struct LiveWindowInfo: Equatable {
    let frame: CGRect
    let isOnScreen: Bool
}

@MainActor
final class BorderController {

    /// Radius used when the window server reports none and the configuration sets none
    static let fallbackRadius = 16.0

    private let factory: BorderOverlayFactory
    private let liveInfo: (Int) -> LiveWindowInfo?
    private let primaryDisplayHeight: () -> CGFloat
    private let windowProperties: (Int) -> WindowServerProperties?
    /// Asks for the move events of these windows; false when the window server sends none
    private let watchWindows: ([Int]) -> Bool
    /// Whether the window server sends move events of the bordered windows
    private var moveEventsArrive = true
    private let follower: BorderFollower?

    /// Window server properties of each window, read once per window
    private var propertiesByWindow: [Int: WindowServerProperties] = [:]

    /// Border values of a space by its ID, those of its display (display profiles); a change redraws every border
    var configOfSpace: (Int) -> BorderConfig = { _ in BorderConfig() } {
        didSet { shownFrames.removeAll() }
    }
    /// Whether a window rule says the window gets no border (`border = false`)
    var isWithoutBorder: (Window) -> Bool = { _ in false }
    /// The values each bordered window is drawn with
    private var targetConfigs: [Int: BorderConfig] = [:]
    private var overlays: [Int: BorderOverlay] = [:]
    /// The window the next new window splits and its side, per window (`window --insert`)
    var preselections: [Int: LayoutDirection] = [:] {
        didSet { if preselections != oldValue { shownFrames.removeAll() } }
    }
    /// Zoomed windows, drawn with a border twice as wide (`window --toggle zoom-…`)
    var zoomedWindows: Set<Int> = [] {
        didSet { if zoomedWindows != oldValue { shownFrames.removeAll() } }
    }
    /// Space each border was placed on
    private var overlaySpaces: [Int: BorderSpace] = [:]
    private var targets: [Int: BorderTarget] = [:]
    private var shownFrames: [Int: CGRect] = [:]
    private var lastFocus: [Int: Bool] = [:]
    /// Bordered windows that were on screen since their border exists. A border drawn ahead for a window that is not
    /// on screen yet (on the space a switch is about to show) stays on that space until its window appears.
    private var seenOnScreen: Set<Int> = []
    private var watchedWindows: [Int] = []
    private var timer: Timer?

    /// Hides every border while on: while Mission Control shows the windows scaled down, the borders would stay where
    /// their windows were. Off again, each border is drawn at its window's frame.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            for target in targets.values {
                let live = liveInfo(target.windowID)
                apply(target, frame: live?.frame ?? target.frame, isOnScreen: live?.isOnScreen ?? !isSuspended, reorder: true)
            }
        }
    }

    /// Number of borders that currently exist (for tests and diagnostics).
    var overlayCount: Int { overlays.count }

    /// - Parameters:
    ///   - windowProperties: Radius and kind of a window from the window server
    ///   - watchWindows: Asks for move and resize events of these windows (see `windowChanged`)
    init(
        factory: BorderOverlayFactory,
        liveInfo: @escaping (Int) -> LiveWindowInfo? = BorderController.systemLiveInfo,
        primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 },
        windowProperties: @escaping (Int) -> WindowServerProperties? = { WindowServerProperties.read(windowID: $0, api: .system) },
        watchWindows: @escaping ([Int]) -> Bool = { _ in true },
        follower: BorderFollower? = nil
    ) {
        self.factory = factory
        self.liveInfo = liveInfo
        self.primaryDisplayHeight = primaryDisplayHeight
        self.windowProperties = windowProperties
        self.watchWindows = watchWindows
        self.follower = follower
    }

    // MARK: - Input

    /// The values of some displays changed (display profiles, displays connected): every border is drawn again
    func redrawAll() {
        shownFrames.removeAll()
    }

    /// Chooses the windows that get a border and creates, updates or removes borders to match.
    func update(with snapshot: SpaceSnapshot) {
        // TilingBud's own windows get a border like any other window
        let windows = snapshot.windowsIncludingOwn
        let known = Set(windows.map(\.id))
        propertiesByWindow = propertiesByWindow.filter { known.contains($0.key) }

        let visible = Set(snapshot.spaces.filter(\.isVisible).map(\.id))
        let configOf = { (window: Window) in self.configOfSpace(window.space) }
        let selected = BorderTargets.select(windows: windows, visibleSpaceIDs: visible, config: configOf,
                                            isWithoutBorder: isWithoutBorder)
        let windowsByID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        targetConfigs = Dictionary(selected.compactMap { target in windowsByID[target.windowID].map { (target.windowID, configOf($0)) } },
                                   uniquingKeysWith: { first, _ in first })
        targets = Dictionary(selected.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })

        for id in overlays.keys where targets[id] == nil { removeOverlay(id) }
        // The snapshot's frames come from the public window list, which is off while a space transition runs
        for target in selected { apply(target, frame: liveInfo(target.windowID)?.frame ?? target.frame, isOnScreen: true, reorder: true) }
        updateWatchedWindows()
        updateTimer()
    }

    /// The window server reported that a window moved, changed size, order or visibility.
    func windowChanged(_ windowID: Int) {
        guard let target = targets[windowID] else { return }
        let live = liveInfo(windowID)
        apply(target, frame: live?.frame ?? target.frame, isOnScreen: isOnScreen(target, live), reorder: true)
    }

    /// Whether a border is shown: its window is on screen, or has not been yet
    private func isOnScreen(_ target: BorderTarget, _ live: LiveWindowInfo?) -> Bool {
        guard let live else { return false }
        if live.isOnScreen { seenOnScreen.insert(target.windowID) }
        return live.isOnScreen || !seenOnScreen.contains(target.windowID)
    }

    // MARK: - Drawing

    /// - Parameter reorder: Order the border next to its window even if nothing changed (the window
    ///   may have been raised); the timer leaves this out, as every ordering is a window server call
    private func apply(_ target: BorderTarget, frame: CGRect, isOnScreen: Bool, reorder: Bool = false) {
        let overlay: BorderOverlay
        if let existing = overlays[target.windowID] {
            overlay = existing
        } else {
            overlay = factory.makeOverlay()
            overlays[target.windowID] = overlay
        }

        guard isOnScreen, !isSuspended else {
            overlay.hide()
            shownFrames[target.windowID] = nil
            follower?.stopFollowing(target.windowID)
            return
        }
        let values = config(of: target)
        let shown = shownFrames[target.windowID]
        let changed = shown != frame || lastFocus[target.windowID] != target.focused
        if changed {
            let width = CGFloat(values.width) * (zoomedWindows.contains(target.windowID) ? 2 : 1)
            let overlayFrame = BorderGeometry.overlayFrame(forWindow: frame, width: width, primaryDisplayHeight: primaryDisplayHeight())
            if shown?.size == frame.size && lastFocus[target.windowID] == target.focused {
                overlay.move(to: overlayFrame.origin)
            } else {
                let paint = target.focused ? values.focusedColor : (values.unfocusedColor ?? values.focusedColor)
                overlay.show(frame: overlayFrame, paint: paint, width: width, radius: CGFloat(radius(of: target)),
                             markedEdge: preselections[target.windowID])
                follower?.follow(target.windowID, border: overlay.windowNumber, width: width, windowSize: frame.size)
            }
            shownFrames[target.windowID] = frame
            lastFocus[target.windowID] = target.focused
        }
        if overlaySpaces[target.windowID] != target.space {
            overlay.place(on: target.space)
            overlaySpaces[target.windowID] = target.space
        }
        if changed || reorder { overlay.order(values.order, relativeTo: target.windowID) }
    }

    /// The values a window's border is drawn with: those of its display
    private func config(of target: BorderTarget) -> BorderConfig {
        if let chosen = targetConfigs[target.windowID] { return chosen }
        guard case .one(let space) = target.space else { return BorderConfig() }
        return configOfSpace(space)
    }

    /// The configured radius, else the window's own radius from the window server.
    func radius(of target: BorderTarget) -> Double {
        config(of: target).radius ?? properties(of: target.windowID)?.cornerRadius ?? Self.fallbackRadius
    }

    private func properties(of windowID: Int) -> WindowServerProperties? {
        if let known = propertiesByWindow[windowID] { return known }
        let read = windowProperties(windowID)
        propertiesByWindow[windowID] = read
        return read
    }

    private func removeOverlay(_ id: Int) {
        overlays[id]?.close()
        overlays[id] = nil
        overlaySpaces[id] = nil
        shownFrames[id] = nil
        lastFocus[id] = nil
        seenOnScreen.remove(id)
        follower?.stopFollowing(id)
    }

    private func removeAll() {
        overlays.values.forEach { $0.close() }
        overlays.removeAll()
        overlaySpaces.removeAll()
        shownFrames.removeAll()
        lastFocus.removeAll()
        seenOnScreen.removeAll()
        targets.removeAll()
        follower?.stopFollowingAll()
        updateWatchedWindows()
        updateTimer()
    }

    // MARK: - Following windows

    private func updateWatchedWindows() {
        let ids = targets.keys.sorted()
        guard ids != watchedWindows else { return }
        watchedWindows = ids
        moveEventsArrive = watchWindows(ids)
    }

    /// Follows the windows on a timer only where move events do not do it: when they do not arrive, or a display asks
    /// to follow without them. A moving window is followed at the follow rate; after one second without movement the
    /// timer slows to 5 times a second, so it no longer wakes the app 60 times a second for nothing.
    private func updateTimer() {
        // Every bordered window's display has borders on; one of them asks to be followed without events
        let followsWithoutEvents = targetConfigs.values.contains(where: \.followWithoutEvents)
        if !targets.isEmpty && (followsWithoutEvents || !moveEventsArrive) && !isPaused {
            if timer == nil { scheduleTimer(interval: movingInterval) }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    static let movingInterval = 1.0 / Double(BorderConfig.followRate)
    static let quietInterval = 0.2
    /// The interval while a window moves: half the follow rate in Low Power Mode, at least 10 times a second
    private var movingInterval: TimeInterval { isLowPower ? min(Self.movingInterval * 2, 0.1) : Self.movingInterval }

    /// While the Mac is away (displays asleep, session locked) no timer runs; back, the borders are placed again
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused {
                timer?.invalidate()
                timer = nil
            } else {
                updateTimer()
                tick()
            }
        }
    }

    /// Low Power Mode lowers the follow rate
    var isLowPower = false {
        didSet {
            guard isLowPower != oldValue, let interval = timer?.timeInterval, interval != Self.quietInterval else { return }
            scheduleTimer(interval: movingInterval)
        }
    }
    /// The follow timer's interval while it runs (for tests)
    var followInterval: TimeInterval? { timer?.timeInterval }

    private func scheduleTimer(interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Ticks without movement at the follow rate; after one second of them the timer slows down
    private var quietTicks = 0

    /// Moves borders to where their windows are now.
    func tick() {
        if isSuspended { return }

        var moved = false
        for target in targets.values {
            let before = shownFrames[target.windowID]
            guard let live = liveInfo(target.windowID) else {
                apply(target, frame: target.frame, isOnScreen: false)
                continue
            }
            apply(target, frame: live.frame, isOnScreen: isOnScreen(target, live))
            if before != shownFrames[target.windowID] { moved = true }
        }
        quietTicks = moved ? 0 : quietTicks + 1
        guard let interval = timer?.timeInterval else { return }
        if moved, interval != movingInterval {
            scheduleTimer(interval: movingInterval)
        } else if quietTicks >= BorderConfig.followRate, interval != Self.quietInterval {
            scheduleTimer(interval: Self.quietInterval)
        }
    }

    // MARK: - System

    /// Frame and visibility of a window. The frame comes from the window server where possible: the
    /// public window list adds the offset of a running space transition (measured on 26.6.2: a window
    /// at x 5 reported down to x -7738 while sliding away), and a border moved to that position would
    /// travel twice, as the window server already slides the border with its space.
    // macos-behavior: window-list-transition-offset
    nonisolated static func systemLiveInfo(_ windowID: Int) -> LiveWindowInfo? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let info = list.first(where: { ($0[kCGWindowNumber as String] as? Int) == windowID }),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let listedFrame = CGRect(dictionaryRepresentation: bounds) else {
            return nil
        }
        let isOnScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let api = SkyLightAPI.system
        var frame = CGRect.zero
        guard let connection = api.mainConnectionID?(), let getBounds = api.getWindowBounds,
              getBounds(connection, UInt32(windowID), &frame) == 0, !frame.isEmpty else {
            return LiveWindowInfo(frame: listedFrame, isOnScreen: isOnScreen)
        }
        return LiveWindowInfo(frame: frame, isOnScreen: isOnScreen)
    }
}

// MARK: - Following on the event thread

/// Moves a border the moment the window server reports that its window moved, on the thread the event arrives on. The
/// way through the main queue and AppKit (`setFrame`, a new drawing) left a dragged window's border a frame or two
/// behind. Only a move at the same size is followed here; a resize is drawn again on the main thread, which also
/// brings AppKit's idea of the border's frame up to date after every move.
// macos-behavior: border-follows-on-event-thread
nonisolated final class BorderFollower: @unchecked Sendable {

    static let system = BorderFollower(
        bounds: { windowID in
            let api = SkyLightAPI.system
            var frame = CGRect.zero
            guard let connection = api.mainConnectionID?(), let getBounds = api.getWindowBounds,
                  getBounds(connection, UInt32(windowID), &frame) == 0, !frame.isEmpty else { return nil }
            return frame
        },
        move: { borderNumber, origin in
            let api = SkyLightAPI.system
            guard let connection = api.mainConnectionID?(), let move = api.moveWindow else { return false }
            var point = origin
            return move(connection, UInt32(borderNumber), &point) == 0
        })

    private struct Followed {
        let border: Int
        let width: CGFloat
        let windowSize: CGSize
    }

    /// A window's frame in window server coordinates (origin at the top left of the primary display)
    private let bounds: (Int) -> CGRect?
    /// Moves a border window, in the same coordinates; false when the window server refused
    private let move: (Int, CGPoint) -> Bool
    private let lock = NSLock()
    private var followed: [Int: Followed] = [:]

    init(bounds: @escaping (Int) -> CGRect?, move: @escaping (Int, CGPoint) -> Bool) {
        self.bounds = bounds
        self.move = move
    }

    /// The border reaches `width` beyond the window on every side and was drawn for a window of `windowSize`
    func follow(_ windowID: Int, border: Int, width: CGFloat, windowSize: CGSize) {
        lock.lock(); defer { lock.unlock() }
        followed[windowID] = Followed(border: border, width: width, windowSize: windowSize)
    }

    func stopFollowing(_ windowID: Int) {
        lock.lock(); defer { lock.unlock() }
        followed[windowID] = nil
    }

    func stopFollowingAll() {
        lock.lock(); defer { lock.unlock() }
        followed.removeAll()
    }

    /// Moves the window's border to where the window is now; false when it has none, changed size or the move failed
    @discardableResult
    func windowMoved(_ windowID: Int) -> Bool {
        lock.lock()
        let entry = followed[windowID]
        lock.unlock()
        guard let entry, let frame = bounds(windowID), frame.size == entry.windowSize else { return false }
        return move(entry.border, CGPoint(x: frame.minX - entry.width, y: frame.minY - entry.width))
    }
}

// MARK: - Real overlay window

@MainActor
final class WindowBorderOverlay: NSWindow, BorderOverlay {

    /// The line is the mask of a gradient layer, so one color and a gradient are drawn the same way
    private let gradient = CAGradientLayer()
    private let line = CAShapeLayer()
    private let api: SkyLightAPI
    private var space: BorderSpace?
    /// Whether the window's space is a Mission Control space to put the border on; workspaces share the shown one
    private let movesToSpaces: Bool

    init(api: SkyLightAPI = .system, movesToSpaces: Bool = true) {
        self.api = api
        self.movesToSpaces = movesToSpaces
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .normal
        isExcludedFromWindowsMenu = true
        // Ordering in and out must not fade or scale: a border that animates looks like it lags behind its window
        animationBehavior = .none
        // Stays on its window's space (from `place(on:)`) and slides with it; left out of Mission Control's window
        // overview and the window switcher. A `.transient` border floated along to the new space whenever a switch
        // activated TilingBud (its helper window) and showed there until the next snapshot removed it (26.6.2)
        // macos-behavior: own-window-stationary
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        // Not part of screenshots or screen sharing (set TILINGBUD_BORDERS_CAPTURABLE=1 to see them in captures)
        sharingType = ProcessInfo.processInfo.environment["TILINGBUD_BORDERS_CAPTURABLE"] != nil ? .readOnly : .none

        let content = NSView()
        content.wantsLayer = true
        content.layer?.addSublayer(gradient)
        contentView = content
        line.fillColor = nil
        line.strokeColor = NSColor.black.cgColor
        line.lineJoin = .round
        gradient.mask = line
        // Top left to bottom right (the layer's origin is at the bottom left)
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        // Never animate a change of path, color or size
        let still: [String: CAAction] = ["path": NSNull(), "colors": NSNull(), "lineWidth": NSNull(), "bounds": NSNull(),
                                         "position": NSNull(), "frame": NSNull()]
        gradient.actions = still
        line.actions = still
    }

    func show(frame: CGRect, paint: BorderPaint, width: CGFloat, radius: CGFloat, markedEdge: LayoutDirection?) {
        setFrame(frame, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = CGRect(origin: .zero, size: frame.size)
        gradient.frame = bounds
        line.frame = bounds
        let stroke = BorderGeometry.strokeRect(overlaySize: frame.size, width: width)
        let cornerRadius = BorderGeometry.strokeRadius(windowRadius: radius, width: width)
        let path = CGMutablePath()
        path.addRoundedRect(in: stroke, cornerWidth: cornerRadius, cornerHeight: cornerRadius)
        if let markedEdge { path.addLines(between: BorderGeometry.markLine(for: markedEdge, stroke: stroke, width: width, radius: cornerRadius)) }
        line.path = path
        line.lineWidth = width
        let colors = paint.colors
        gradient.colors = [colors.topLeft.nsColor.cgColor, colors.bottomRight.nsColor.cgColor]
        CATransaction.commit()
        if !isVisible {
            orderFront(nil)
            moveToSpace()
        }
    }

    func move(to origin: CGPoint) {
        setFrameOrigin(origin)
    }

    func place(on space: BorderSpace) {
        self.space = space
        if space == .all {
            collectionBehavior.insert(.canJoinAllSpaces)
        } else {
            collectionBehavior.remove(.canJoinAllSpaces)
        }
        moveToSpace()
    }

    /// A border ordered in joins the shown space; this puts it on its window's space explicitly
    /// (other display, window moved while its border existed). Without the function it stays on
    /// the space it joined.
    private func moveToSpace() {
        guard isVisible, movesToSpaces, case .one(let spaceID) = space else { return }
        api.moveOwnWindows([windowNumber], toSpace: spaceID)
    }

    /// The border takes its window's level first: windows are only ordered against windows of their own level, so a
    /// border at the normal level would stay behind a window that floats (always on top)
    func order(_ order: BorderOrder, relativeTo windowID: Int) {
        if let layer = Self.layer(ofWindow: windowID), level.rawValue != layer { level = NSWindow.Level(rawValue: layer) }
        self.order(order == .below ? NSWindow.OrderingMode.below : .above, relativeTo: windowID)
    }

    private static func layer(ofWindow windowID: Int) -> Int? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]]
        return list?.first { ($0[kCGWindowNumber as String] as? Int) == windowID }?[kCGWindowLayer as String] as? Int
    }

    func hide() {
        orderOut(nil)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
struct WindowBorderOverlayFactory: BorderOverlayFactory {
    /// False with workspaces, whose space IDs are no Mission Control spaces
    var movesToSpaces = true
    func makeOverlay() -> BorderOverlay { WindowBorderOverlay(movesToSpaces: movesToSpaces) }
}
