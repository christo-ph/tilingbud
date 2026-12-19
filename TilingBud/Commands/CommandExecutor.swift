// SPDX-License-Identifier: GPL-3.0-or-later
//
//  CommandExecutor.swift
//  TilingBud
//
//  Carries out commands against the tiling manager, the space store and the configuration. Shortcuts,
//  the command server and the menu bar all run their commands here, so a command means the same everywhere.
//

import Foundation
import CoreGraphics
import os

/// What a command returns: a JSON document for queries, and a message to show
struct CommandResult: Equatable {
    var data: Data?
    var message: String?
    /// What the user is told where the command ran from the menu, the control bar or a small window
    var notice: LocalizedStringResource?
}

/// A command that ran and did not have its effect; the message says which step failed
struct CommandFailure: LocalizedTextError, Equatable {
    let text: LocalizedStringResource

    init(message: LocalizedStringResource) {
        text = message
    }

    /// In English
    var message: String { text.english }
}

@MainActor
struct CommandExecutor {
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")
    /// Requests of AI apps: domain, flag and verdict only, never values (names, titles, typed text)
    private static let aiLogger = Logger(subsystem: "com.quantor.TilingBud", category: "commands")

    /// How long a second `window --toggle float` on a window on all spaces counts as the answer to the first
    static let secondPressWindow: TimeInterval = 4
    /// How long a window put on all spaces floats before the snapshots show it there
    // macos-behavior: all-spaces-shows-late
    static let allSpacesShowsWithin: TimeInterval = 3

    let manager: TilingManagerProtocol
    let store: SpaceStore
    let config: ConfigStore
    /// The layout of the managed spaces; nil while it is not set up (tests)
    var layout: () -> LayoutManager? = { nil }
    /// The saved layouts (`layouts/*.json`)
    var layoutStore: LayoutStore?
    /// The display a space is on, for the variant of a saved layout (`DisplayConfigurations.display(of:)`)
    var displayOfSpace: (Space) -> (display: DisplayFacts, setup: [DisplayFacts])? = { _ in nil }
    /// The values on a space's display, display profiles applied (`DisplayConfigurations.config(forDisplay:)`)
    var configOfSpace: ((Space) -> AppConfig)?
    /// Applies the window rules to every open window
    var applyRules: () async -> Void = {}
    /// Applies a rule once to the windows open now (space, all spaces) and returns those it matched
    var applyRuleOnce: (WindowRule) async -> [Window] = { _ in [] }
    /// What TilingBud sees of a window and does with it; nil in tests
    var inspectWindow: ((Window) async -> CommandJSON.WindowInspection)?
    /// Why a window the window server knows is not listed (`query --window` of such a window); nil when it does not exist
    var unlistedWindowReason: ((Int) -> String?)?
    /// Windows of regular apps on another level than normal windows, with their level; nil in tests
    var otherLevelWindows: (() async -> [(window: Window, level: Int)])?
    /// Names given to windows with `window --label`, for this session
    var windowLabels = WindowLabels()
    /// The id, name and frame of a connected display by its identifier
    var describeDisplay: (String) -> CommandJSON.DisplayDescription? = CommandJSON.DisplayDescription.connected
    /// A window on all spaces whose `window --toggle float` waits for its second press, shared by copies of the executor
    let pendingSingleSpace = PendingPress()
    /// Opens the window menu at a window and returns when it closed (`window --menu`)
    var showWindowMenu: ((Window) async -> Void)?
    /// Why Accessibility is missing (windows cannot be arranged, keys cannot be sent), nil when it is granted
    var accessibilityMissing: () -> Error? = { nil }
    /// The area windows may cover on a space (without menu bar and Dock), by space ID
    var usableArea: (Int) -> CGRect? = { _ in nil }
    /// Window IDs by the time they last had focus, most recent first
    var focusOrder: () -> [Int] = { [] }
    /// A window's frame now, from the window server (origin top left). The store publishes a snapshot only when
    /// something it shows changed, so its frames are old after the layout moved windows (a swap).
    var currentFrame: (Int) -> CGRect? = { _ in nil }
    /// The pointer in window server coordinates (origin top left)
    var pointerLocation: () -> CGPoint? = { CGEvent(source: nil)?.location }
    /// Window IDs on screen, front to back
    var onScreenOrder: () -> [Int] = { [] }
    /// Shows or hides the control bar of a space, by space ID; nil in tests
    var toggleControlBar: ((Int) -> Void)?
    /// Opens the Settings window (`settings`)
    var openSettings: (() -> Void)?
    /// Shows the saved layouts to choose one for a space (`space --layout-choose`); nil in tests
    var chooseLayout: ((Space) -> Void)?
    /// Shows the overview of a space's windows (`space --overview`); nil in tests
    var showOverview: ((Space) -> Void)?
    /// Asks for a name to save a space's arrangement under (`space --layout-save` without a name); nil in tests
    var askToSaveLayout: ((Space) -> Void)?
    /// The time, for the second press that arranges a window on all spaces
    var now: () -> Date = Date.init
    /// Finds and opens apps (`app --open`)
    var apps = AppLauncher()
    /// Posts a key press and types text in the app in front without running a shortcut (`key --send`, `key --type`)
    var sendKey: (KeyCombo) -> Void = { ShortcutController.shared.send($0) }
    /// Chooses the "New Window" entry of a running app's menu (a saved layout opens what it waits for)
    var openNewWindow: (pid_t) -> Bool = { AppMenuNewWindow.open(ofApp: $0) }
    /// How long opening a saved layout's apps waits for their windows
    var layoutOpenerTiming = LayoutOpener.Timing()
    var typeText: (String) -> Void = { ShortcutController.shared.type($0) }
    /// Turns a shortcut mode on or off (`shortcuts --mode`); nil while shortcuts are not set up (tests)
    var setShortcutMode: ((String?) throws -> Void)?
    /// The bindings and the mode that is on, for `query --shortcuts`
    var shortcuts: () -> (bindings: [ShortcutBinding], modes: [ShortcutMode], active: String?) = { ([], [], nil) }

    /// Parses and runs a request of the command server
    func reply(to request: CommandWire.Request) async -> CommandWire.Reply {
        if request.protocolVersion < CommandWire.oldestSupportedProtocol {
            return .failure(.outdated, "this tilingbud is too old for the running TilingBud; update it with Install Command Line Tool… in TilingBud's menu")
        }
        if request.protocolVersion > CommandWire.protocolVersion {
            return .failure(.outdated, "this tilingbud is newer than the running TilingBud; update TilingBud")
        }
        let command: Command
        do {
            command = try CommandParser.parse(tokens: request.args)
        } catch {
            if request.access != nil { Self.aiLogger.info("AI request: not understood") }
            return .failure(.usage, error.localizedDescription)
        }
        if let access = request.access, let refusal = aiRefusal(of: command, access: access) {
            Self.aiLogger.info("AI request \(command.domainAndFlag, privacy: .public): \(refusal.verdict, privacy: .public)")
            return .failure(.failed, refusal.message)
        }
        do {
            let result = try await perform(command)
            if request.access != nil { Self.aiLogger.info("AI request \(command.domainAndFlag, privacy: .public): ran") }
            return .success(data: result.data, message: result.message)
        } catch {
            if request.access != nil { Self.aiLogger.info("AI request \(command.domainAndFlag, privacy: .public): failed") }
            // The tool's output is the same on every system: English
            return .failure(.failed, error.englishDescription)
        }
    }

    /// Why a command of an AI app does not run, in this order: AI apps are turned off, the command is never theirs, or
    /// it is destructive and came through `run`; nil when it runs
    private func aiRefusal(of command: Command, access: CommandWire.Access) -> (verdict: String, message: String)? {
        guard config.config.mcp.enabled else {
            return ("turned off", "AI apps are turned off: turn on AI apps in Settings > Command Line")
        }
        switch command.aiAccess {
        case .refused(let name):
            return ("refused", "AI apps cannot run `\(name)`")
        case .destructive where access == .ai:
            return ("destructive refused", "`\(command.domainAndFlag)` is destructive: ask the user, then use run_destructive")
        case .destructive, .allowed:
            return nil
        }
    }

    @discardableResult
    func perform(_ command: Command) async throws -> CommandResult {
        try checkCapability(for: command)
        let result = try await run(command)
        if Self.changesState(command) { await store.refresh(force: true) }
        return result
    }

    private func run(_ command: Command) async throws -> CommandResult {
        switch command {
        case .focusSpace(let target, let display):
            guard let space = try resolve(target, on: display, from: store.focusedSpace) else { return CommandResult() }
            try await manager.switchToSpace(index: space.index)

        case .focusDisplay(let target):
            // Its shown space: switching there gives its last active window the focus (or its desktop)
            guard let focused = store.focusedSpace else { throw CommandFailure(message: "no space has focus") }
            guard let number = try display(target, from: focused.display), number != focused.display,
                  let shown = store.snapshot.regularSpaces(onDisplay: number).first(where: \.isVisible) else { return CommandResult() }
            try await manager.switchToSpace(index: shown.index)

        case .moveWindowToDisplay(let target, let follow):
            let window = try focusedWindow()
            guard let origin = store.snapshot.spaces.first(where: { $0.id == window.space }),
                  let number = try display(target, from: origin.display), number != origin.display,
                  let shown = store.snapshot.regularSpaces(onDisplay: number).first(where: \.isVisible) else { return CommandResult() }
            try await moveWindow(to: .index(shown.index), on: nil, follow: follow ?? false,
                                 wholeApp: false, windowID: window.id)

        case .toggleGaps:
            let space = try space(nil)
            var off = false
            try arranging { off = try $0.toggleGaps(spaceID: space.id) }
            return CommandResult(message: off ? "no gaps on space \(space.index)" : "space \(space.index) has its gaps again")

        case .setSpaceGaps(let inner, let outer):
            let space = try space(nil)
            var values: (inner: CGFloat, outer: EdgeGaps) = (0, .zero)
            try arranging { values = try $0.setGaps(spaceID: space.id, inner: inner, outer: outer) }
            return CommandResult(message: "space \(space.index): inner gap \(values.inner.formatted()) pt, outer gap \(values.outer.text) pt")

        case .createSpace:
            _ = try await manager.createSpace(onDisplay: nil)

        case .destroySpace(let index):
            try await manager.destroySpace(id: try space(index).id)

        case .tileSpace(let index):
            let space = try space(index)
            // Arranged only through the layout, so a later pass never undoes the arrangement
            guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
            if let blocked = accessibilityMissing() { throw CommandFailure(message: blocked.text) }
            if layout.retile(spaceID: space.id) { return CommandResult(message: "space \(space.index) is arranged anew") }
            layout.setMode(.bsp, of: space)
            return CommandResult(message: "space \(space.index) is arranged as bsp")

        case .balanceSpace:
            let space = try space(nil)
            guard layout()?.balance(spaceID: space.id) == true else {
                throw CommandFailure(message: "space \(space.number) is not arranged as bsp or scroll")
            }

        case .raiseFloating:
            let space = try space(nil)
            let floating = floatingWindows(onSpace: space.id)
            guard let last = floating.first else {
                return CommandResult(message: "space \(space.index) has no floating window to bring to the front")
            }
            // From the back of their order to the front, so the order is kept; the one focused last ends in front
            let screenOrder = onScreenOrder()
            let backToFront = floating.dropFirst().sorted {
                (screenOrder.firstIndex(of: $0) ?? Int.max) > (screenOrder.firstIndex(of: $1) ?? Int.max)
            }
            for id in backToFront + [last] { try await manager.focusWindow(id: id) }
            return CommandResult(message: "brought \(floating.count) floating windows of space \(space.index) to the front")

        case .toggleControlBar:
            let space = try space(nil)
            guard let toggleControlBar else { throw CommandFailure(message: "the control bar is not set up") }
            toggleControlBar(space.id)
            return CommandResult(message: "control bar of space \(space.index) toggled")

        case .toggleAutoBalance:
            // The value on the focused space's display; a display profile that sets it there gets the change
            let space = try space(nil)
            let enabled = !values(of: space).autoBalance
            if let display = displayOfSpace(space) {
                config.setValue(.bool(enabled), forKey: "auto_balance", inTable: "tiling", on: display.display, in: display.setup)
            } else {
                config.setFileValue(.bool(enabled), forKey: "auto_balance", inTable: "tiling")
            }
            return CommandResult(message: "auto_balance is \(enabled ? "on" : "off")")

        case .moveWindow(let target, let follow, let wholeApp, let windowID, let display):
            try await moveWindow(to: target, on: display, follow: follow ?? false, wholeApp: wholeApp,
                                 windowID: windowID)

        case .focusWindow(.id(let id)):
            guard store.snapshot.windows.contains(where: { $0.id == id }) else { throw CommandFailure(message: "window \(id) does not exist") }
            try await manager.focusWindow(id: id)

        case .focusWindow(.label(let name)):
            try await manager.focusWindow(id: try labeledWindow(name))

        case .labelWindow(let name):
            let window = try focusedWindow()
            windowLabels.set(name, for: window.id)
            return CommandResult(message: name.map { "window \(window.id) is labeled \($0)" } ?? "window \(window.id) has no label")

        case .labelSpace(let name):
            let space = try space(nil)
            guard space.stableID != nil else { throw CommandFailure(message: "space \(space.index) has no identifier yet, try again in a moment") }
            guard let name else {
                config.removeSpaceValue(forKey: "name", of: space)
                return CommandResult(message: "space \(space.index) has no name")
            }
            if let other = store.snapshot.spaces.first(where: {
                $0.id != space.id && config.config.name(of: $0)?.caseInsensitiveCompare(name) == .orderedSame
            }) {
                throw CommandFailure(message: "space \(other.index) is named \(name) already")
            }
            config.renameSpace(space, to: name)
            return CommandResult(message: "space \(space.index) is named \(name)")

        case .focusWindow(let target):
            // Any window of the space counts for a direction, arranged or not; no window there changes nothing
            let window = try focusedWindow()
            guard let other = try self.window(target, from: window, arrangedOnly: false) else { return CommandResult() }
            try await manager.focusWindow(id: other)

        case .toggleZoom(let fullscreen):
            let window = try focusedWindow()
            var zoomed = false
            try arranging { zoomed = try $0.toggleZoom(window.id, fullscreen: fullscreen) }
            return CommandResult(message: zoomed ? "window \(window.id) is zoomed" : "window \(window.id) is back in its place")

        case .toggleAllSpaces(let windowID):
            let window = try self.window(windowID)
            guard window.isSticky else {
                let wasArranged = layout()?.isArranged(window) == true
                let area = usableArea(window.space)
                layout()?.expectOnAllSpaces(window.id, until: now().addingTimeInterval(Self.allSpacesShowsWithin))
                do {
                    try await manager.setApplicationOnAllSpaces(pid: window.pid, enabled: true, restoreSpaceID: nil)
                } catch {
                    layout()?.expectOnAllSpaces(window.id, until: nil)
                    throw error
                }
                // It floats from now on and lies where a window taken out of the layout lies (`float_position`)
                if wasArranged, let area, let frame = floatingFrame(for: window, grid: nil, in: area) {
                    _ = try await manager.applyFrames([window.id: frame])
                }
                return CommandResult(message: "\(window.app) is on all spaces")
            }
            // The layout arranges its windows there unless they float, at `tile_position` like a window tiled again
            let shown = try await putOnShownSpaceOnly(window)
            layout()?.invalidate()
            return CommandResult(message: "\(window.app) is on space \(shown.index) only")

        case .toggleSplit:
            let window = try focusedWindow()
            try arranging { try $0.toggleSplit(window.id) }

        case .closeWindow(let id):
            try await manager.closeWindow(id: try windowID(id))

        case .minimizeWindow(let id, let minimized):
            try await manager.setWindowMinimized(id: try windowID(id), minimized: minimized)

        case .preselect(let direction):
            let window = try focusedWindow()
            var marked = false
            try arranging { marked = try $0.preselect(window.id, side: direction) }
            return CommandResult(message: marked ? "the next window goes \(direction.rawValue) of window \(window.id)" : "preselection cleared")

        case .swapWithMain:
            let window = try focusedWindow()
            try arranging { try $0.swapWithMain(window.id) }

        case .changeMainCount(let delta):
            let space = try space(nil)
            var count = 0
            try arranging { count = try $0.changeMainCount(spaceID: space.id, by: delta) }
            return CommandResult(message: "\(count) main window\(count == 1 ? "" : "s")")

        case .changeMainRatio(let delta):
            let space = try space(nil)
            var ratio = 0.0
            try arranging { ratio = try $0.changeMainRatio(spaceID: space.id, by: delta) }
            return CommandResult(message: "main area \(Int((ratio * 100).rounded())) %")

        case .swapWindow(.direction(let direction)):
            let window = try focusedWindow()
            try arranging { try $0.swap(window.id, toward: direction) }

        case .swapWindow(let target):
            let window = try focusedWindow()
            guard let other = try self.window(target, from: window, arrangedOnly: true) else { return CommandResult() }
            try arranging { try $0.swap(window.id, with: other) }

        case .warpWindow(.direction(let direction)):
            let window = try focusedWindow()
            try arranging { try $0.warp(window.id, toward: direction) }

        case .warpWindow(let target):
            let window = try focusedWindow()
            guard let other = try self.window(target, from: window, arrangedOnly: true) else { return CommandResult() }
            try arranging { try $0.warp(window.id, onto: other) }

        case .stackWindow(.direction(let direction)):
            let window = try focusedWindow()
            try arranging { try $0.stack(window.id, toward: direction) }

        case .stackWindow(let target):
            let window = try focusedWindow()
            guard let other = try self.window(target, from: window, arrangedOnly: true) else { return CommandResult() }
            try arranging { try $0.stack(window.id, onto: other) }

        case .toggleNativeFullScreen(let windowID):
            let window = try self.window(windowID)
            let fullScreen = try await manager.toggleNativeFullScreen(id: window.id)
            return CommandResult(message: "window \(window.id) \(fullScreen ? "is in full screen" : "left full screen")")

        case .toggleMissionControl(let mode):
            try await manager.showMissionControl(mode)

        case .swapSpace(let target):
            let (space, other) = try spacePair(target)
            let failed = await exchangeContent(of: space, other)
            return CommandResult(message: "spaces \(space.number) and \(other.number) swapped" + Self.notMoved(failed))

        case .moveSpaceContent(let target):
            let (space, other) = try spacePair(target)
            let regular = store.snapshot.regularSpaces(onDisplay: space.display)
            guard let from = regular.firstIndex(where: { $0.id == space.id }),
                  let to = regular.firstIndex(where: { $0.id == other.id }) else { return CommandResult() }
            // One place at a time: the spaces in between move one place towards where the space came from
            let step = to > from ? 1 : -1
            var failed: [Int] = []
            for position in stride(from: from, to: to, by: step) {
                failed += await exchangeContent(of: regular[position], regular[position + step])
            }
            return CommandResult(message: "space \(space.number) is now space \(other.number)" + Self.notMoved(failed))

        case .unstackWindow:
            let window = try focusedWindow()
            var unstacked = false
            try arranging { unstacked = try $0.unstack(window.id) }
            if !unstacked { throw CommandFailure(message: "window \(String(window.id)) is not in a stack") }

        case .resizeWindow(let direction, let points):
            // An arranged window moves its edge in the layout, any other window is resized where it is
            let window = try focusedWindow()
            if layout()?.manages(window) == true {
                try arranging { try $0.resize(window.id, edge: direction, by: CGFloat(points)) }
            } else {
                try await placeUnarranged(window) { FloatingPlacement.resized($0, edge: direction, by: CGFloat(points), in: $1) }
            }

        case .setRatio(let value, let relative):
            let window = try focusedWindow()
            var share = 0.0
            try arranging { share = try $0.setRatio(of: window.id) { relative ? $0 + value : value } }
            return CommandResult(message: "share \(Int((share * 100).rounded())) %")

        case .stepRatio(let forward):
            let window = try focusedWindow()
            let values = store.snapshot.spaces.first { $0.id == window.space }.map(values(of:)) ?? config.config
            // A `scroll` column steps through widths, where the whole screen is a step
            let steps = layout()?.standsInRow(window.id) == true ? values.scrollWidths : values.ratioSteps
            var share = 0.0
            try arranging { share = try $0.setRatio(of: window.id) { Self.step(from: $0, through: steps, forward: forward) } }
            return CommandResult(message: "share \(Int((share * 100).rounded())) %")

        case .setHeight(let value, let relative):
            let window = try focusedWindow()
            var share = 0.0
            try arranging { share = try $0.setHeight(of: window.id) { relative ? $0 + value : value } }
            return CommandResult(message: "height \(Int((share * 100).rounded())) %")

        case .stepHeight(let forward):
            let window = try focusedWindow()
            let steps = (store.snapshot.spaces.first { $0.id == window.space }.map(values(of:)) ?? config.config).scrollHeights
            var share = 0.0
            try arranging { share = try $0.setHeight(of: window.id) { Self.step(from: $0, through: steps, forward: forward) } }
            return CommandResult(message: "height \(Int((share * 100).rounded())) %")

        case .gridWindow(let grid):
            try await placeUnarranged(try focusedWindow()) { grid.frame(in: $1) }

        case .centerWindow:
            let window = try focusedWindow()
            if layout()?.standsInRow(window.id) == true {
                try arranging { try $0.centerColumn(of: window.id) }
            } else {
                try await placeUnarranged(window) { FloatingPlacement.centered($0, in: $1) }
            }

        case .moveWindowBy(let dx, let dy):
            try await placeUnarranged(try focusedWindow()) { FloatingPlacement.moved($0, dx: CGFloat(dx), dy: CGFloat(dy), in: $1) }

        case .setLayout(let choice, let index):
            let space = try space(index)
            guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
            let current = layout.mode(of: space)
            let cycle = values(of: space).layoutCycle
            let mode: LayoutMode
            switch choice {
            case .reset:
                layout.setMode(nil, of: space)
                return CommandResult(message: "space \(space.index) is arranged as saved: \(layout.mode(of: space).rawValue)")
            case .save:
                // The saved layout changes, so the layout drops the chosen mode and keeps arranging the same way
                config.setSpaceValue(.string(current.rawValue), forKey: "layout", of: space)
                return CommandResult(message: "space \(space.index) is saved as \(current.rawValue)")
            case .mode(let chosen): mode = chosen
            case .next, .prev:
                // A mode outside the cycle starts it at its first mode
                guard let position = cycle.firstIndex(of: current) else { mode = cycle.first ?? current; break }
                mode = cycle[(position + (choice == .next ? 1 : cycle.count - 1)) % cycle.count]
            case .recent:
                guard let previous = layout.previousMode(ofSpace: space.id) else { return CommandResult() }
                mode = previous
            }
            guard mode != current else { return CommandResult() }
            layout.setMode(mode, of: space)
            return CommandResult(message: "space \(space.index) is arranged as \(mode.rawValue)")

        case .saveLayoutPreset(let saving):
            let space = try space(saving.space)
            guard let layout = layout(), let store = layoutStore else { throw CommandFailure(message: "the layout is not set up") }
            guard var plan = await layout.plan(ofSpace: space, details: saving.keepsDetails), !plan.orderedPlaces.isEmpty else {
                throw CommandFailure(message: "space \(space.index) is not managed or has no windows; nothing is saved")
            }
            if let edited = saving.places {
                guard edited.count == plan.orderedPlaces.count else {
                    throw CommandFailure(message: "the windows of space \(space.index) changed while saving; nothing is saved")
                }
                for (index, place) in edited.enumerated() { plan.replacePlace(at: index, with: place) }
            }
            guard store.layouts[saving.name] == nil || saving.replace else {
                throw CommandFailure(message: "a layout \"\(saving.name)\" exists; add --replace to save over it")
            }
            guard let display = displayOfSpace(space) else { throw CommandFailure(message: "the display of space \(space.index) is not known") }
            do {
                try store.save(plan, as: saving.name, for: display.display, in: display.setup,
                               opensApps: saving.opensApps, floatsOthers: saving.floatsOthers, opensAtLaunch: saving.opensAtLaunch)
            } catch {
                throw CommandFailure(message: "the layout could not be saved: \(error.text)")
            }
            guard saving.keepsForSpace else { return CommandResult(message: "space \(space.index) is saved as layout \(saving.name)") }
            // The space keeps it from now on: its places, parking and floating others take effect at once
            config.setSpaceValue(.string(saving.name), forKey: "layout_preset", of: space)
            return CommandResult(message: "space \(space.index) is saved as layout \(saving.name) and keeps it")

        case .applyLayoutPreset(let name, let index):
            let space = try space(index)
            guard let layout = layout(), let layouts = layoutStore else { throw CommandFailure(message: "the layout is not set up") }
            guard let saved = layouts.layouts[name] else { throw CommandFailure(message: "there is no saved layout \"\(name)\"") }
            guard let display = displayOfSpace(space), let plan = saved.plan(for: display.display, in: display.setup) else {
                throw CommandFailure(message: "the layout \"\(name)\" has no variant for the display of space \(space.index)")
            }
            // Kept from now on, also after a restart: the space's entry names it, as Settings > Spaces shows
            config.setSpaceValue(.string(name), forKey: "layout_preset", of: space)
            await layout.apply(plan, to: space)
            // A minimized window or one of a hidden app is shown again and takes its place: nothing is opened for it
            let notShown = store.snapshot.windows.filter { $0.space == space.id && !$0.isVisible }
            let hidden = notShown.map(layout.candidate)
            let free = layout.freePlaces(ofSpace: space.id)
            for window in notShown where window.state == .minimized || window.state == .appHidden {
                if layout.reservePlace(for: window) { try? await manager.focusWindow(id: window.id) }
            }
            let missing = free.filter { place in !hidden.contains(where: place.matches) }
            Self.logger.info("space \(space.index, privacy: .public): layout applied, \(free.count, privacy: .public) free place(s), \(missing.count, privacy: .public) to open, opens apps: \(saved.opensApps, privacy: .public)")
            let opening = saved.opensApps ? try await openMissing(missing, on: space) : LayoutOpener.Report()
            let waiting = layout.freePlaces(ofSpace: space.id).map(\.app)
            var message = "space \(space.index) is arranged by layout \(name)"
            if !opening.opened.isEmpty { message += "; opened: \(opening.opened.joined(separator: ", "))" }
            if !opening.broughtOver.isEmpty { message += "; brought over from another space: \(opening.broughtOver.joined(separator: ", "))" }
            if !waiting.isEmpty { message += "; free places wait for \(waiting.joined(separator: ", "))" }
            if !opening.notOpened.isEmpty { message += "; not opened: \(opening.notOpened.joined(separator: ", "))" }
            for conflict in saved.rulesSendingAway(config.config.rules) {
                message += "; the rule in line \(conflict.rule.line) sends \(conflict.app) to space \(conflict.rule.space?.text ?? ""), the layout keeps it here"
            }
            return CommandResult(message: message, notice: Self.notice(of: opening, layout: name))

        case .openLayoutPlace(let app, let index):
            let space = try space(index)
            guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
            guard let place = layout.freePlaces(ofSpace: space.id).first(where: { $0.app == app || $0.bundle == app }) else {
                throw CommandFailure(message: "no free place of the layout of space \(space.index) waits for \(app)")
            }
            let opening = try await openMissing([place], on: space)
            guard opening.notOpened.isEmpty else { throw CommandFailure(message: "\(place.app) could not be opened for its place") }
            return CommandResult(message: "opened \(place.app) for its place on space \(space.index)")

        case .chooseLayoutPreset:
            let space = try space(nil)
            guard let chooseLayout else { throw CommandFailure(message: "the saved layouts cannot be shown") }
            chooseLayout(space)

        case .showOverview(let index):
            let space = try space(index)
            guard let showOverview else { throw CommandFailure(message: "the overview cannot be shown") }
            showOverview(space)

        case .askToSaveLayoutPreset:
            let space = try space(nil)
            guard let askToSaveLayout else { throw CommandFailure(message: "the saved layouts cannot be shown") }
            askToSaveLayout(space)

        case .clearLayoutPreset(let index):
            let space = try space(index)
            guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
            let kept = config.config.keptLayout(of: space)
            if kept != nil { config.removeSpaceValue(forKey: "layout_preset", of: space) }
            guard layout.stopLayout(spaceID: space.id) || kept != nil else {
                throw CommandFailure(message: "space \(space.index) is arranged by no saved layout")
            }
            return CommandResult(message: "space \(space.index) no longer uses layout \(kept ?? ""); its windows are arranged as usual")

        case .promoteWindow:
            let window = try focusedWindow()
            try arranging { try $0.promote(window.id) }

        case .rotateSpace(let degrees):
            let space = try space(nil)
            try arranging { try $0.rotate(spaceID: space.id, degrees: degrees) }

        case .mirrorSpace(let axis):
            let space = try space(nil)
            try arranging { try $0.mirror(spaceID: space.id, axis: axis) }

        case .toggleFloat(app: false, let windowID, let grid):
            let window = try self.window(windowID)
            guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
            // A window on all spaces always floats: one frame has no place in the layout of every space. Asked twice,
            // its app goes onto the shown space only and the window is arranged there
            // A window the layout could not arrange (a fixed size) keeps floating whatever the toggle says
            let refusal = layout.reports.first { $0.windowID == window.id }?.reason.logText
            if window.isSticky {
                if pendingSingleSpace.windowID == window.id, pendingSingleSpace.until > now() {
                    pendingSingleSpace.windowID = nil
                    let shown = try await putOnShownSpaceOnly(window)
                    if let refusal { return CommandResult(message: "\(window.app) is on space \(shown.index) only; window \(window.id) \(refusal) and stays floating") }
                    layout.setFloats(false, for: window)
                    return CommandResult(message: "\(window.app) is on space \(shown.index) only, window \(window.id) is arranged")
                }
                pendingSingleSpace.windowID = window.id
                pendingSingleSpace.until = now().addingTimeInterval(Self.secondPressWindow)
                throw CommandFailure(message: "\(window.app) is on all spaces, where windows always float. Press again to put it on this space only and arrange it")
            }
            // Floated by the layout itself (it could not take its place): the layout tries it again
            if let refusal, grid == nil {
                layout.setFloats(false, for: window)
                layout.tryAgain(window)
                return CommandResult(message: "window \(window.id) of \(window.app) is tried again; it \(refusal) before")
            }
            // Floating only because the space's saved layout lets windows of no place float: it joins the arrangement
            if grid == nil, layout.floatsBesideLayout(window) {
                layout.join(window)
                return CommandResult(message: "window \(window.id) of \(window.app) is arranged with the saved layout")
            }
            let area = usableArea(window.space)
            let isArranged = layout.isArranged(window) == true
            // A grid that cannot be applied fails before the window changes, so running the command again does the same
            if grid != nil, isArranged {
                if let blocked = accessibilityMissing() { throw CommandFailure(message: blocked.text) }
                if area == nil { throw CommandFailure(message: "the usable area of the window's space is unknown") }
            }
            let floats = isArranged
            layout.setFloats(floats, for: window)
            // The layout lets go of the window on its next pass; it is placed now, as it floats from here on
            if floats {
                guard let area else { return CommandResult(message: "window \(window.id) floats") }
                if let frame = floatingFrame(for: window, grid: grid, in: area) { _ = try await manager.applyFrames([window.id: frame]) }
            }
            return CommandResult(message: "window \(window.id) \(floats ? "floats" : "is arranged")")

        case .toggleFloat(app: true, let windowID, _):
            let window = try self.window(windowID)
            let floats = AppRules.appRule(window.app, in: config.config.rules)?.floating != true
            config.edit { text in
                floats ? AppRules.setting("float", to: .bool(true), forApp: window.app, in: text)
                       : AppRules.removing("float", forApp: window.app, in: text)
            }
            return CommandResult(message: "\(window.app) \(floats ? "floats" : "is tiled")")

        case .querySpaces(let fields):
            await store.refresh(force: true)
            return CommandResult(data: try CommandJSON.selecting(fields, from: CommandJSON.spaces(store.snapshot, layoutMode: layout().map { layout in { layout.mode(of: $0) } })))

        case .queryDisplays(let fields):
            await store.refresh(force: true)
            return CommandResult(data: try CommandJSON.selecting(fields, from: CommandJSON.displays(store.snapshot, describe: describeDisplay)))

        case .queryWindows(let index, let fields, let all):
            await store.refresh(force: true)
            let space = try index.map { try self.space($0) }
            let otherLevel = all ? await otherLevelWindows?() ?? [] : []
            let windows = try CommandJSON.windows(store.snapshot, space: space?.id, isArranged: layout().map { layout in { layout.isArranged($0) } },
                                                  otherLevel: otherLevel)
            return CommandResult(data: try CommandJSON.selecting(fields, from: windows))

        case .queryCapabilities:
            return CommandResult(data: try CommandJSON.capabilities(manager.capabilities))

        case .windowMenu:
            let window = try focusedWindow()
            guard let showWindowMenu else { throw CommandFailure(message: "the window menu needs the menu bar") }
            await showWindowMenu(window)

        case .inspectWindow(let id):
            guard let inspectWindow else { throw CommandFailure(message: "windows cannot be explained yet") }
            await store.refresh(force: true)
            if let id, !store.snapshot.windows.contains(where: { $0.id == id }), let reason = unlistedWindowReason?(id) {
                throw CommandFailure(message: "\(reason)")
            }
            return CommandResult(data: try CommandJSON.inspection(await inspectWindow(try window(id))))

        case .reloadConfig:
            config.reload()
            return CommandResult(message: "configuration \(config.lastReloadSummary)")

        case .applyRules:
            await applyRules()

        case .addRule(let pairs, let oneShot):
            let (rule, entries): (WindowRule, [(key: String, value: TOMLValue)])
            switch WindowRuleParser.rule(fromPairs: pairs) {
            case .success(let made): (rule, entries) = made
            case .failure(let problem): throw CommandFailure(message: problem.message)
            }
            guard oneShot else {
                config.edit { ConfigWriter.appendingArrayTable("rule", entries: entries, to: $0) }
                await applyRules()
                return CommandResult(message: "rule added: \(rule.summary)")
            }
            let kept = entries.map(\.key).filter { WindowRule.actionKeys.contains($0) && !Self.oneShotKeys.contains($0) }
            guard kept.isEmpty else {
                throw CommandFailure(message: "--one-shot applies space, float and all_spaces, not \(kept.joined(separator: ", "))")
            }
            let matched = await applyRuleOnce(rule)
            if let floating = rule.floating, let layout = layout() {
                for window in matched where layout.floatsByChoice(window) != floating {
                    layout.setFloats(floating, for: window)
                }
            }
            return CommandResult(message: "applied once to \(matched.count) window\(matched.count == 1 ? "" : "s")")

        case .removeRule(let word):
            let rules = config.config.rules
            let removed: [WindowRule]
            if let index = Int(word) {
                guard rules.indices.contains(index - 1) else { throw CommandFailure(message: "there is no rule \(index) (rules: \(rules.count))") }
                removed = [rules[index - 1]]
            } else {
                removed = rules.filter { $0.app?.caseInsensitiveCompare(word) == .orderedSame }
                guard !removed.isEmpty else { throw CommandFailure(message: "no rule names the app \(word)") }
            }
            // From the bottom up, so the lines of the rules above stay where they are
            config.edit { text in
                removed.map(\.line).sorted(by: >).reduce(text) { ConfigWriter.removingArrayTable("rule", atLine: $1, from: $0) }
            }
            return CommandResult(message: "removed \(removed.count) rule\(removed.count == 1 ? "" : "s")")

        case .queryRules:
            return CommandResult(data: try CommandJSON.rules(config.config.rules, in: config.text))

        case .querySignals:
            return CommandResult(data: try CommandJSON.signals(config.config.signals))

        case .refresh:
            break

        case .openSettings:
            guard let openSettings else { throw CommandFailure(message: "Settings cannot be opened") }
            openSettings()
            return CommandResult(message: "Settings opened")

        case .checkForUpdate:
            return CommandResult(message: "\(try await UpdateController.shared.checkCommand())")

        case .installUpdate:
            return CommandResult(message: "\(try UpdateController.shared.installCommand())")

        case .doctor:
            return CommandResult(message: DiagnosticReport.text(
                capabilities: manager.capabilities, configIssues: config.issues,
                responsiveness: Responsiveness.shared.reportLines()))

        case .help(let domain):
            return CommandResult(message: CommandParser.helpText(domain: domain))

        case .openApp(let opening):
            guard let app = apps.find(opening.app) else { throw CommandFailure(message: "no app named \"\(opening.app)\" was found") }
            if let pid = app.pid, !opening.newInstance, opening.file == nil, opening.url == nil {
                try await bringForward(pid: pid)
            } else {
                try await apps.open(app.url, opening)
            }

        case .sendKey(let combo):
            if let missing = accessibilityMissing() { throw CommandFailure(message: missing.text) }
            sendKey(combo)

        case .typeText(let text):
            if let missing = accessibilityMissing() { throw CommandFailure(message: missing.text) }
            typeText(text)

        case .setShortcutMode(let name):
            guard let setShortcutMode else { throw CommandFailure(message: "shortcuts are not set up") }
            try setShortcutMode(name)
            return CommandResult(message: name.map { "shortcut mode \($0)" } ?? "default shortcuts")

        case .queryShortcuts:
            let current = shortcuts()
            return CommandResult(data: try CommandJSON.shortcuts(current.bindings, modes: current.modes, active: current.active))
        }
        return CommandResult()
    }

    /// Brings a running app to the front through the focus path of `window --focus`, so its space is shown: its
    /// window that had the focus last, else the app itself when it shows no window
    private func bringForward(pid: pid_t) async throws {
        let windows = store.snapshot.windows.filter { $0.pid == Int(pid) && !$0.isMinimized }
        let order = focusOrder()
        let latest = windows.min { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
        guard let latest else { return apps.activate(pid) }
        try await manager.focusWindow(id: latest.id)
    }

    /// The window with this id, or the focused one for nil
    private func window(_ id: Int?) throws -> Window {
        guard let id else {
            guard let focused = store.focusedWindow else { throw CommandFailure(message: "no window has focus") }
            return focused
        }
        guard let window = store.snapshot.windows.first(where: { $0.id == id }) else {
            throw CommandFailure(message: "window \(id) does not exist")
        }
        return window
    }

    // MARK: - Moving windows

    /// Moves, then (with follow) shows the target space and focuses the window. A failed step is named; the
    /// steps before it are not undone (a window that moved stays moved).
    private func moveWindow(to target: SpaceTarget, on display: DisplayTarget?, follow: Bool, wholeApp: Bool, windowID: Int?) async throws {
        let window = try window(windowID)
        let origin = store.snapshot.spaces.first { $0.id == window.space }
        guard let destination = try resolve(target, on: display, from: origin) else { return }

        do {
            if wholeApp {
                _ = try await manager.moveApplicationWindows(pid: window.pid, toSpace: destination.id)
                if follow { try await manager.switchToSpace(index: destination.index) }
            } else {
                try await manager.moveWindow(id: window.id, toSpace: destination.id, follow: follow)
            }
        } catch {
            throw CommandFailure(message: "moving \(window.app) to space \(destination.number) failed: \(error.text)")
        }
        guard follow else {
            // macOS keeps the moved window focused, on its new space and display, and the pointer follows the focus
            // there: the focus stays on the space the window left
            if window.hasFocus, let stay = recentWindow(onSpaceOf: window) { try? await manager.focusWindow(id: stay) }
            return
        }
        do {
            try await manager.focusWindow(id: window.id)
        } catch {
            throw CommandFailure(message: "moved to space \(destination.number), but focusing the window failed: \(error.text)")
        }
    }

    /// The most recently focused other window on the window's space, else any other window shown there
    private func recentWindow(onSpaceOf window: Window) -> Int? {
        let others = store.snapshot.windows.filter {
            $0.space == window.space && $0.id != window.id && $0.isVisible
        }.map(\.id)
        return focusOrder().first(where: others.contains) ?? others.first
    }

    // MARK: - Targets

    /// The space a target names. A number counts over all displays (Mission Control's order, as the switch shortcuts
    /// are bound), or on the display `--display` names, as Mission Control numbers each display. `next`/`prev` go over
    /// the regular spaces of the named display, or of the reference space's display for `display` nil (the active
    /// display for `space --focus`, the window's display for `window --space`), from the reference space or that
    /// display's shown space, and give nil at either end, where nothing is to be done.
    private func resolve(_ target: SpaceTarget, on display: DisplayTarget?, from reference: Space?) throws -> Space? {
        guard let reference else { throw CommandFailure(message: "no space has focus") }
        guard let displayNumber = try self.display(display, from: reference.display) else { return nil }
        let regular = store.snapshot.regularSpaces(onDisplay: displayNumber)
        switch target {
        case .index(let number):
            return display == nil ? try spaceOverall(number) : try space(number, onDisplay: displayNumber)
        case .next, .prev:
            let start = displayNumber == reference.display ? reference : regular.first(where: \.isVisible)
            guard let position = regular.firstIndex(where: { $0.id == start?.id }) else { return nil }
            let neighbor = position + (target == .next ? 1 : -1)
            return regular.indices.contains(neighbor) ? regular[neighbor] : nil
        case .recent:
            let visible = regular.first(where: \.isVisible) ?? reference
            guard let previous = store.previousShownSpace[displayNumber], previous != visible.id else { return nil }
            return regular.first { $0.id == previous }
        case .name(let name):
            return try space(named: name)
        }
    }

    /// The one space with this name, on whatever display it is now
    private func space(named name: String) throws -> Space {
        let named = store.snapshot.spaces(named: name, nameOf: config.config.name(of:))
        guard named.count == 1, let space = named.first else {
            throw CommandFailure(message: named.isEmpty
                ? "no space is named \"\(name)\""
                : "\(named.count) spaces are named \"\(name)\"; give them different names")
        }
        return space
    }

    /// The display a target names, counted from `current`; nil for `next`/`prev` at either end
    private func display(_ target: DisplayTarget?, from current: Int) throws -> Int? {
        let numbers = Set(store.snapshot.spaces.map(\.display))
        switch target {
        case nil: return current
        case .number(let number):
            guard numbers.contains(number) else { throw CommandFailure(message: "display \(number) does not exist (\(numbers.count) connected)") }
            return number
        case .next: return numbers.contains(current + 1) ? current + 1 : nil
        case .prev: return numbers.contains(current - 1) ? current - 1 : nil
        case .recent: return store.previousFocusedDisplay.flatMap { numbers.contains($0) && $0 != current ? $0 : nil }
        }
    }

    /// The space with this number on a display
    private func space(_ number: Int, onDisplay display: Int) throws -> Space {
        guard let space = store.snapshot.space(number: number, onDisplay: display) else {
            let regular = store.snapshot.regularSpaces(onDisplay: display)
            throw CommandFailure(message: "space \(number) does not exist on display \(display) (spaces: \(regular.count))")
        }
        return space
    }

    // MARK: - Arranging

    /// Gives a window the layout does not place a new frame, worked out from its frame and its space's usable area
    private func placeUnarranged(_ window: Window, _ frame: (CGRect, CGRect) -> CGRect) async throws {
        if let blocked = accessibilityMissing() { throw CommandFailure(message: blocked.text) }
        guard layout()?.manages(window) != true else {
            throw CommandFailure(message: "the layout places this window; float it first with window --toggle float")
        }
        guard let area = usableArea(window.space) else { throw CommandFailure(message: "the usable area of the window's space is unknown") }
        _ = try await manager.applyFrames([window.id: frame(window.cgFrame, area)])
    }

    /// The window named by ID, or the focused one
    private func windowID(_ id: Int?) throws -> Int {
        guard let id else { return try focusedWindow().id }
        guard store.snapshot.windows.contains(where: { $0.id == id }) else { throw CommandFailure(message: "window \(id) does not exist") }
        return id
    }

    private func focusedWindow() throws -> Window {
        guard let window = store.focusedWindow else { throw CommandFailure(message: "no window has focus") }
        return window
    }

    /// The focused space and the space a target names on the same display, for `space --swap` and `space --move`
    private func spacePair(_ target: SpaceTarget) throws -> (Space, Space) {
        guard let space = store.focusedSpace else { throw CommandFailure(message: "no space has focus") }
        guard let other = try resolve(target, on: nil, from: space), other.id != space.id else {
            throw CommandFailure(message: "there is no other space \(target.text)")
        }
        guard other.type != .fullscreen, space.type != .fullscreen else { throw CommandFailure(message: "a full-screen space cannot be swapped") }
        guard other.display == space.display else {
            throw CommandFailure(message: "space \(other.index) is on display \(other.display), this one on display \(space.display): spaces are swapped on one display")
        }
        return (space, other)
    }

    /// Moves the windows of each space to the other, keeping their arrangement, and exchanges the spaces' `[[space]]`
    /// name and layout and the space numbers in rules. Mission Control's order of the desktops stays.
    /// - Returns: The windows that could not be moved
    private func exchangeContent(of a: Space, _ b: Space) async -> [Int] {
        let windows = store.snapshot.windows.filter { !$0.isSticky }
        let first = windows.filter { $0.space == a.id }.map(\.id), second = windows.filter { $0.space == b.id }.map(\.id)
        var failed: [Int] = []
        let move = {
            for (ids, target) in [(first, b.id), (second, a.id)] {
                for id in ids {
                    do { try await manager.moveWindow(id: id, toSpace: target) } catch { failed.append(id) }
                }
            }
        }
        if let layout = layout() { await layout.exchangeArrangements(of: a, b, while: move) } else { await move() }
        config.edit { Self.exchangingSettings(of: a, b, config: config.config, in: $0) }
        await store.refresh(force: true)
        return failed
    }

    /// The step after (or before) the one nearest to `share`, wrapping at the end of `steps`
    nonisolated static func step(from share: Double, through steps: [Double], forward: Bool) -> Double {
        guard let nearest = steps.indices.min(by: { abs(steps[$0] - share) < abs(steps[$1] - share) }) else { return share }
        return steps[(nearest + (forward ? 1 : steps.count - 1)) % steps.count]
    }

    /// The file with the `[[space]]` name and layout of two spaces exchanged, and rules that send windows to one of them
    /// by number sending them to the other. A rule's number counts on its `display` (the main display without one); a
    /// rule naming its display by name is left as it is.
    static func exchangingSettings(of a: Space, _ b: Space, config: AppConfig, in text: String) -> String {
        var text = text
        // Rules first: they are found by line, which a new [[space]] entry would shift
        for rule in config.rules {
            guard case .index(let number)? = rule.space else { continue }
            let display: Int
            switch rule.display {
            case nil: display = 1
            case .number(let numbered): display = numbered
            case .name: continue
            }
            guard display == a.display, number == a.number || number == b.number else { continue }
            text = ConfigWriter.setting("space", to: .integer(number == a.number ? b.number : a.number), inArrayTable: "rule", atLine: rule.line, of: text)
        }
        let entries = (config.spaceEntry(of: a), config.spaceEntry(of: b))
        for (space, entry) in [(a, entries.1), (b, entries.0)] {
            guard let id = space.stableID else { continue }
            for (key, value) in [("name", entry?.name.map(TOMLValue.string)), ("layout", entry?.layout.map { TOMLValue.string($0.rawValue) })] {
                text = value.map { ConfigWriter.setting(key, to: $0, inArrayTable: "space", where: "id", is: id, headerComment: "space \(space.index)", of: text) }
                    ?? ConfigWriter.removing(key, inArrayTable: "space", where: "id", is: id, of: text)
            }
        }
        return text
    }

    private static func notMoved(_ windows: [Int]) -> String {
        windows.isEmpty ? "" : "; not moved: \(windows.map(String.init).joined(separator: ", "))"
    }

    /// The window with this label, while it is open
    private func labeledWindow(_ name: String) throws -> Int {
        guard let id = windowLabels.window(named: name), store.snapshot.windows.contains(where: { $0.id == id }) else {
            throw CommandFailure(message: "no window has the label \"\(name)\"")
        }
        return id
    }

    /// The window a target names, seen from `window`; nil when there is none, which changes nothing
    /// - Parameter arrangedOnly: Only windows the layout arranges count (the partner of a swap or warp)
    private func window(_ target: WindowTarget, from window: Window, arrangedOnly: Bool) throws -> Int? {
        let arranged = { (candidate: Window) in self.layout()?.manages(candidate) ?? false }
        let onSpace = store.snapshot.windows.filter {
            $0.space == window.space && $0.isVisible && (!arrangedOnly || arranged($0))
        }
        let frameOf = { (candidate: Window) in self.currentFrame(candidate.id) ?? candidate.cgFrame }
        switch target {
        case .id(let id):
            guard store.snapshot.windows.contains(where: { $0.id == id }) else { throw CommandFailure(message: "window \(id) does not exist") }
            return id
        case .direction(let direction):
            // In a `scroll` row the neighbor is the next column or the window above or below, also out of view
            if let layout = layout(), layout.standsInRow(window.id) {
                return layout.rowNeighbor(of: window.id, toward: direction)
            }
            // In a `stacked` space the windows lie on one frame: east and south lead to the next window of the stack,
            // west and north to the one before, nothing past either end (as AeroSpace's accordion and i3's tabs); the
            // space's floating windows follow the stack
            if let stack = layout()?.stackedOrder(ofSpace: window.space) {
                let shown = Set(onSpace.map(\.id))
                let floating = (layout()?.windowLists[window.space]?.floating ?? []).filter(shown.contains)
                let order = stack.filter(shown.contains) + floating
                guard let index = order.firstIndex(of: window.id) else { return nil }
                let neighbor = index + (direction.towardsSecond ? 1 : -1)
                return order.indices.contains(neighbor) ? order[neighbor] : nil
            }
            let frames = Dictionary(onSpace.filter { $0.id != window.id }.map { ($0.id, frameOf($0)) }, uniquingKeysWith: { first, _ in first })
            return DirectionSearch.nearest(from: frameOf(window), direction: direction, among: frames)
        case .recent:
            let ids = Set(onSpace.map(\.id))
            return focusOrder().first { $0 != window.id && ids.contains($0) }
        case .next, .prev, .first, .last:
            // The arranged windows in the order the space lists them, the order the bars show
            let shown = Set(onSpace.map(\.id))
            let order = (layout()?.windowLists[window.space]?.arranged ?? []).filter(shown.contains)
            guard !order.isEmpty else { return nil }
            switch target {
            case .first: return order.first
            case .last: return order.last
            default:
                guard let index = order.firstIndex(of: window.id) else { return order.first }
                let step = target == .next ? 1 : order.count - 1
                return order[(index + step) % order.count]
            }
        case .mouse:
            // The window list is front to back: the first window under the pointer is the one seen there
            guard let point = pointerLocation() else { return nil }
            return onSpace.first { frameOf($0).contains(point) }?.id
        case .stack(let next):
            var neighbor: Int?
            try arranging { neighbor = try $0.stackNeighbor(of: window.id, forward: next) }
            return neighbor
        case .label(let name):
            return try labeledWindow(name)
        case .index(let number):
            // In `scroll` the N-th column, at the window of it the focus had last; else the space's list order
            if let columns = layout()?.columns(ofSpace: window.space) {
                guard columns.indices.contains(number - 1) else { return nil }
                let column = columns[number - 1]
                return focusOrder().first(where: column.contains) ?? column.first
            }
            let shown = Set(onSpace.map(\.id))
            let order = (layout()?.windowLists[window.space]?.arranged ?? []).filter(shown.contains)
            return order.indices.contains(number - 1) ? order[number - 1] : nil
        case .floating(let next):
            let order = floatingWindows(onSpace: window.space)
            guard !order.isEmpty else { return nil }
            // From a tiled window the cycle starts after the floating window focused last
            let index = order.firstIndex(of: window.id) ?? 0
            return order[(index + (next ? 1 : order.count - 1)) % order.count]
        }
    }

    /// The floating windows of a space on screen, most recently focused first; windows never focused follow in the
    /// space's order
    private func floatingWindows(onSpace spaceID: Int) -> [Int] {
        let shown = Set(store.snapshot.windows.filter(\.isVisible).map(\.id))
        let floating = (layout()?.windowLists[spaceID]?.floating ?? []).filter(shown.contains)
        let recent = focusOrder().filter(floating.contains)
        return recent + floating.filter { !recent.contains($0) }
    }

    /// Runs an arrangement command on the layout, with a message for each reason it cannot
    private func arranging(_ command: (LayoutManager) throws -> Void) throws {
        if let blocked = accessibilityMissing() { throw CommandFailure(message: blocked.text) }
        guard let layout = layout() else { throw CommandFailure(message: "the layout is not set up") }
        do {
            try command(layout)
        } catch LayoutManager.CommandError.notManaged {
            throw CommandFailure(message: "nothing here is arranged by a layout: the window floats or the space's layout is off")
        } catch LayoutManager.CommandError.needsMode(let needed, let has) {
            throw CommandFailure(message: "this needs a space arranged as \(needed.rawValue); this one is \(has.rawValue)")
        } catch LayoutManager.CommandError.noSplit {
            throw CommandFailure(message: "the window has the space to itself: there is no split to change")
        }
    }

    /// The space with this index over all displays (`index` in `query --spaces`, as yabai counts); a full-screen
    /// space cannot be a target
    private func spaceOverall(_ number: Int) throws -> Space {
        let spaces = store.snapshot.spaces
        guard let space = spaces.first(where: { $0.index == number }) else {
            throw CommandFailure(message: "space \(number) does not exist (spaces: \(spaces.count))")
        }
        guard space.type != .fullscreen else { throw CommandFailure(message: "space \(number) is a full-screen space") }
        return space
    }

    /// Opens what free places of a saved layout wait for, one window per place (`LayoutOpener`). The windows open on
    /// the space shown, so the space is shown first. Returns the apps that got no window.
    /// At launch: every space keeping a saved layout that opens its apps at launch gets what its places miss opened,
    /// without showing the space; a window that opens elsewhere is brought to it. The names of what could not be opened
    func openKeptLayoutsAtLaunch() async -> [String] {
        guard let layouts = layoutStore else { return [] }
        var notOpened: [String] = []
        for space in store.snapshot.spaces where space.type != .fullscreen {
            guard let name = config.config.keptLayout(of: space), let saved = layouts.layouts[name], saved.opensAtLaunch,
                  let display = displayOfSpace(space), let plan = saved.plan(for: display.display, in: display.setup) else { continue }
            let windows = store.snapshot.windows.filter { $0.space == space.id }
                .compactMap { layout()?.candidate($0) }
            let places = plan.orderedPlaces
            let filled = PlaceMatching.assign(places, windows: windows, focusOrder: []).filled
            let missing = places.indices.filter { filled[$0] == nil }.map { places[$0] }
            do {
                notOpened += try await openMissing(missing, on: space, showsSpace: false).notOpened
            } catch {
                notOpened += missing.map(\.app)
            }
        }
        return notOpened
    }

    /// - Parameter showsSpace: The space is shown while its apps open and again afterwards (applying by hand); at
    ///   launch it is not, the windows are brought to it
    private func openMissing(_ places: [PlaceMatch], on space: Space, showsSpace: Bool = true) async throws -> LayoutOpener.Report {
        guard !places.isEmpty else { return LayoutOpener.Report() }
        if let missing = accessibilityMissing() { throw CommandFailure(message: missing.text) }
        if showsSpace, !space.isVisible { try await manager.switchToSpace(index: space.index) }
        let opener = LayoutOpener(
            apps: apps,
            windowsOfApp: { [store] pid in
                await store.refresh(force: true)
                return Set(store.snapshot.windows.filter { $0.pid == Int(pid) }.map(\.id))
            },
            openNewWindow: openNewWindow,
            closeWindow: { [manager] id in try await manager.closeWindow(id: id) },
            handOver: { [layout] from, to in layout()?.handOver(from, to: to) },
            isHere: { [store] id in store.snapshot.windows.first { $0.id == id }?.space == space.id },
            bringHere: { [manager, store] id in
                guard let window = store.snapshot.windows.first(where: { $0.id == id }) else { return false }
                guard window.space != space.id else { return true }
                do {
                    try await manager.moveWindow(id: id, toSpace: space.id)
                    return true
                } catch {
                    return false
                }
            },
            timing: layoutOpenerTiming)
        // Each window opened takes its place, whatever it shows before its document is opened
        layout()?.opening(places, on: space.id)
        let report = await opener.open(places)
        // Bringing an app to the front shows the space of its windows; the layout's space is shown again
        await store.refresh(force: true)
        if showsSpace, store.focusedSpace?.id != space.id { try? await manager.switchToSpace(index: space.index) }
        return report
    }

    /// What applying a layout tells the user where it ran from the menu, the bar or the chooser: what was opened,
    /// brought over or not found; nil when nothing had to be opened
    static func notice(of report: LayoutOpener.Report, layout name: String) -> LocalizedStringResource? {
        var parts: [String] = []
        if !report.opened.isEmpty { parts.append(String(localized: "Opened \(report.opened.formatted(.list(type: .and)))")) }
        if !report.broughtOver.isEmpty {
            parts.append(String(localized: "Brought \(report.broughtOver.formatted(.list(type: .and))) over from another space"))
        }
        if !report.notOpened.isEmpty {
            parts.append(String(localized: "Could not open \(report.notOpened.formatted(.list(type: .and)))"))
        }
        guard !parts.isEmpty else { return nil }
        return "\(name): \(parts.joined(separator: " · "))"
    }

    /// The space with this number over all displays, or the focused one for nil
    private func space(_ number: Int?) throws -> Space {
        guard let focused = store.focusedSpace else { throw CommandFailure(message: "no space has focus") }
        guard let number else { return focused }
        return try spaceOverall(number)
    }

    // MARK: - Capabilities

    /// The capability a command needs; nil for commands that need no particular feature
    static func capability(for command: Command) -> Capability? {
        switch command {
        case .focusSpace, .focusDisplay: return .spaceSwitching
        case .moveWindowToDisplay: return .windowMove
        case .createSpace, .destroySpace: return .spaceManagement
        case .swapSpace, .moveSpaceContent: return .windowMove
        case .tileSpace, .balanceSpace: return .tiling
        case .raiseFloating: return .focus
        case .moveWindow: return .windowMove
        case .focusWindow, .closeWindow, .minimizeWindow, .toggleNativeFullScreen: return .focus
        case .swapWindow, .warpWindow, .resizeWindow, .setLayout, .rotateSpace, .mirrorSpace, .preselect, .swapWithMain,
             .changeMainCount, .changeMainRatio, .setRatio, .stepRatio, .setHeight, .stepHeight, .stackWindow, .unstackWindow, .promoteWindow, .toggleZoom, .toggleSplit, .gridWindow, .centerWindow, .moveWindowBy, .toggleGaps, .setSpaceGaps,
             .saveLayoutPreset, .applyLayoutPreset, .clearLayoutPreset, .openLayoutPlace:
            return .tiling
        case .toggleAllSpaces: return .windowProperties
        case .toggleAutoBalance, .toggleControlBar, .toggleFloat, .windowMenu, .toggleMissionControl, .querySpaces, .queryDisplays, .labelWindow, .labelSpace, .addRule, .removeRule, .queryRules, .querySignals, .queryWindows, .queryCapabilities, .inspectWindow,
             .reloadConfig, .applyRules, .refresh, .openSettings, .chooseLayoutPreset, .showOverview, .askToSaveLayoutPreset, .doctor, .checkForUpdate, .installUpdate, .help, .openApp, .sendKey, .typeText, .setShortcutMode,
             .queryShortcuts:
            return nil
        }
    }

    /// The actions `rules --add --one-shot` carries out; the others (border, dock, always on top) only work as rules the
    /// app keeps
    private static let oneShotKeys: Set<String> = ["space", "float", "all_spaces"]

    /// Where a window taken out of the layout lies (`LayoutManager.floatingFrame`); nil where it stays
    private func floatingFrame(for window: Window, grid: FloatingPlacement.Grid?, in area: CGRect) -> CGRect? {
        let last = layout()?.lastFloatingFrame(of: window.id)
        return layout()?.floatingFrame(for: window, grid: grid, last: last, in: area)
            ?? LayoutManager.floatingFrame(position: config.config.floatPosition, grid: grid, last: last, in: area)
    }

    /// Takes the window's app off all spaces onto the space shown now (macOS assigns spaces per app)
    private func putOnShownSpaceOnly(_ window: Window) async throws -> Space {
        let shown = try space(nil)
        try await manager.setApplicationOnAllSpaces(pid: window.pid, enabled: false, restoreSpaceID: shown.id)
        return shown
    }

    /// Fails before anything is changed when the command's feature is not available
    private func checkCapability(for command: Command) throws {
        guard let capability = Self.capability(for: command),
              let status = manager.capabilities[capability], !status.isAvailable else { return }
        guard let advice = status.advice else { throw CommandFailure(message: "\(capability.displayNameText) is not available") }
        throw CommandFailure(message: "\(capability.displayNameText) is not available: \(advice)")
    }

    /// Whether the store is read again after the command, so a query right after it sees the change
    private static func changesState(_ command: Command) -> Bool {
        switch command {
        case .querySpaces, .queryDisplays, .labelWindow, .queryRules, .querySignals, .queryWindows, .queryCapabilities, .inspectWindow, .reloadConfig, .toggleAutoBalance, .toggleControlBar,
             .windowMenu, .openSettings, .chooseLayoutPreset, .showOverview, .askToSaveLayoutPreset, .doctor, .checkForUpdate, .installUpdate, .help, .sendKey, .typeText, .setShortcutMode, .queryShortcuts:
            return false
        default: return true
        }
    }
}

/// Names given to windows for this session (`window --label`); a reference type, so every copy of the executor sees
/// the same names. A name belongs to one window, a window has one name.
final class WindowLabels {
    private var windowByName: [String: Int] = [:]

    func set(_ name: String?, for windowID: Int) {
        windowByName = windowByName.filter { $0.value != windowID }
        if let name { windowByName[name] = windowID }
    }

    func window(named name: String) -> Int? { windowByName[name] }
}

/// The window a first press of `window --toggle float` on a window on all spaces names, and until when a second press
/// counts as its answer
final class PendingPress {
    var windowID: Int?
    var until = Date.distantPast
}

extension CommandExecutor {
    /// The values on a space's display, the file's without display configurations (tests)
    func values(of space: Space) -> AppConfig { configOfSpace?(space) ?? config.config }
}
