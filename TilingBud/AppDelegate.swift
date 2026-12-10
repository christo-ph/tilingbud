// SPDX-License-Identifier: GPL-3.0-or-later
        // The backup polling timer is created from the configuration ([performance] poll_interval), see restartPolling
//
//  AppDelegate.swift
//  TilingBud
//
//  Menu bar app delegate
//

import Cocoa
import SwiftUI
import Foundation
import QuartzCore
import os
import Combine
import Carbon.HIToolbox

class AppDelegate: NSObject, NSApplicationDelegate {
    private var tilingManager: NativeManager!
    /// The spaces and windows for everything that shows or acts on them
    private var store: SpaceStore!
    private var menuBarView: MenuBarStatusView!
    private var menuBarItem: MenuBarItem!
    private var switchSpaceShortcuts = SpaceSwitchShortcuts()
    private var pollingTimer: Timer?
    /// The safety net's interval (`performance.poll_interval`), its last read and the last change event, in seconds of
    /// system uptime
    private var safetyNetInterval: TimeInterval = 1
    private var lastSafetyNetRead = ProcessInfo.processInfo.systemUptime
    private var lastChangeEvent: TimeInterval?
    /// What safety-net reads found that no event had brought, since launch
    private var safetyNetFindings = (structure: 0, titles: 0)
    /// Pauses periodic work while the Mac is away and lowers its rates in Low Power Mode
    private let activityGate = ActivityGate()
    private var storeSubscription: AnyCancellable?
    private var modeSubscription: AnyCancellable?
    /// An announced update shows its mark
    private var updateSubscription: AnyCancellable?
    /// The active shortcut mode, shown before the pills and left with the menu's first entry
    private var shortcutMode: String?
    private var configSubscription: AnyCancellable?
    /// Caps Lock and Escape from `[keyboard]`
    private let keyRemapper = KeyRemapper.shared
    /// The hint a shortcut shows when it runs (`[keyboard] shortcut_hints`)
    private let shortcutHint = ShortcutHintPanel()
    private let switchTrouble = SwitchTroublePanel()
    /// Windows dragged from anywhere inside with a modifier held (`[keyboard] drag_windows`)
    private let windowDragger = WindowDragger()
    private var ruleSubscription: AnyCancellable?
    private var ruleEngine: RuleEngine?
    private var borderController: BorderController?
    private var missionControlMonitor: MissionControlMonitor?
    private var borderSubscription: AnyCancellable?
    private var preselectionSubscription: AnyCancellable?
    private let pointerFollower = PointerFollower()
    /// The window under the pointer gets the focus (`[tiling] focus_follows_mouse`)
    private var focusFollowsMouse: FocusFollowsMouse?
    /// Scrolls `scroll` rows by swipe and scroll wheel
    private var rowSwipe: RowSwipe?
    private var spacePlacer: SpacePlacer?
    private var pointerSubscription: AnyCancellable?
    /// Shell commands of `[[signal]]` entries, run on events
    private let signals = SignalController()
    /// The subscribers of `tilingbud subscribe`
    private let events = EventStream()
    private var signalSubscription: AnyCancellable?
    private var layoutManager: LayoutManager?
    /// Options for one window: context menu of the hover panel's window rows and `window --menu`
    private let windowMenu = WindowMenu()
    /// The windows that choose and save layouts (`space --layout-choose`, `space --layout-save` without a name)
    private let layoutPanels = LayoutPanels()
    private let overviewPanel = SpaceOverviewPanel()
    /// The values that apply on each display (display profiles)
    private var displayConfigurations: DisplayConfigurations?
    /// Runs the commands of shortcuts, the command server and the menu
    private var commandExecutor: CommandExecutor?
    /// The socket the `tilingbud` tool talks to
    private(set) var commandServer: CommandServer?
    private var controlBarController: ControlBarController?
    private var controlBarSubscription: AnyCancellable?
    private var layoutSubscription: AnyCancellable?
    /// Waits for the first desktop, then opens the apps of saved layouts that open them at launch, once
    private var launchOpening: AnyCancellable?
    /// The saved layouts (`layouts/*.json`)
    private let layoutStore = LayoutStore.shared
    private var savedLayoutsSubscription: AnyCancellable?
    private var keyboardLayoutObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    /// The mouse watched for dragged dividers and windows dropped onto others
    private var dragMonitors: DragMonitors?
    private var permissionObservation: AnyCancellable?
    /// Opens the requirements window when the grant becomes limited to some apps while TilingBud runs
    private var limitedGrantObservation: AnyCancellable?
    private var requirementsOverview: RequirementsOverviewController!
    /// The first start's assistant; Settings > General opens it again
    private var setupAssistant: SetupAssistantController!
    let settingsNavigation = SettingsNavigation()
    /// The Settings window: where it opens, its own window rules, the activation policy while it is open
    private lazy var settingsWindows = SettingsWindowController(navigation: settingsNavigation) { [weak self] in
        Task { await self?.store.refresh() }
    }
    /// The menu of the menu bar item and the control bar's right click
    private let statusMenu = StatusMenu()

    /// TilingBud lives in the menu bar: closing the Settings window, its only SwiftUI scene, must not quit it
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The unit tests run inside this app as host: no menu bar item, no permission prompt,
        // no monitoring (a second item would draw over the real one while tests run)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        // A hung app must not stall TilingBud for the system default of about 6 s per Accessibility call
        AXWindowAccess.capMessagingTimeoutForProcess()

        // Character keys in shortcuts are the keys printed with them on the selected keyboard layout ("z" on QWERTZ);
        // another layout reads the shortcuts again
        KeyCombo.useKeyboardLayout(KeyboardLayoutKeys.selected() ?? .ansi)
        keyboardLayoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                KeyCombo.useKeyboardLayout(KeyboardLayoutKeys.selected() ?? .ansi)
                ConfigStore.shared.reload()
            }
        }

        let configuration = ConfigStore.shared
        configuration.savedLayouts = { [layoutStore] in layoutStore.layouts }
        layoutStore.start()
        configuration.start()
        let manager = NativeManager(spaceMode: configuration.config.spaces, workspaceMemory: WorkspaceMemory())
        tilingManager = manager

        let store = SpaceStore(manager: tilingManager, readOwnWindows: { OwnWindows.read() }, windowExists: SystemWindowServer.windowExists)
        self.store = store

        // Permissions and system settings: TilingBud's own window explains what is missing and asks
        // macOS only when the user clicks "Request Access"; no system prompt appears on its own
        let permissions = PermissionMonitor.shared
        // The guided grant: System Settings shows the list, TilingBud's panel beside it the steps
        permissions.showGuide = { [weak permissions] permission in
            guard let permissions else { return }
            PermissionGuidePanel.shared.show(for: permission, monitor: permissions)
        }
        permissions.startPolling()
        let requirements = RequirementsModel(permissions: permissions) { [weak manager, configuration] in
            let fingers = configuration.config.scrollSwipeFingers
            // A swipe that scrolls rows wants the same finger count left free by macOS
            let swipe = fingers > 0
                ? [SystemRequirements.Need(requirement: .swipeFingersFree(fingers), feature: Capability.rowSwipe.displayName, isRequired: false)]
                : []
            return (manager?.requirementNeeds ?? []) + swipe
        }
        requirementsOverview = RequirementsOverviewController(model: requirements)
        setupAssistant = SetupAssistantController(requirements: requirements)
        setupAssistant.openChanged = { [weak self] open in
            self?.controlBarController?.isHeld = open
            // A notice held back while the assistant was open comes when it closes
            if !open, !requirements.isCommandLineToolCurrent { self?.requirementsOverview.show() }
        }
        // The assistant opens until it was closed once, and asks for the permissions first; later launches show only
        // what is missing
        if setupAssistant.opensAtLaunch(createdTheConfiguration: configuration.createdTheFile) {
            setupAssistant.show(at: configuration.createdTheFile ? .welcome : .permissions)
        } else if requirements.requiredMissing || requirements.hasLimited {
            requirementsOverview.show()
        }
        // TilingBud arranges the windows of every app: a grant for some apps only is as urgent as a missing one
        limitedGrantObservation = PermissionMonitor.shared.$accessibilityScope.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] scope in
                guard scope == .some, self?.setupAssistant.isOpen == false else { return }
                requirements.refresh()
                self?.requirementsOverview.show()
            }
        requirements.updateCommandLineTool = { [weak self] in self?.installCommandLineTool() }
        requirements.hideDock = { DockState.hide() }
        // A tilingbud of an older TilingBud that this one no longer answers is shown at launch as well
        Task { @MainActor [weak self] in
            await self?.checkCommandLineTool()
            // Not over the assistant: the overview would cover it
            if !requirements.isCommandLineToolCurrent, self?.setupAssistant.isOpen == false {
                self?.requirementsOverview.show()
            }
        }

        setUpStatusMenu()
        permissionObservation = requirements.$statuses.sink { [statusMenu] statuses in
            statusMenu.showsPermissions(statuses.contains { (!$0.isMet && $0.isRequired) || $0.isLimited })
        }

        // The item's view, and one per copy of the item on the other menu bars
        menuBarView = makeMenuBarView()
        menuBarItem = MenuBarItem(
            itemView: menuBarView, ownSpacesPerDisplay: configuration.config.menuBar.displays == .own,
            makeCopyView: { [unowned self] in makeMenuBarView() },
            configureButton: { [weak self] button in
                button.action = #selector(AppDelegate.togglePopover)
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.target = self
                // The button is only a container for the view: no border, title or highlight
                button.isBordered = false
                button.title = ""
                (button.cell as? NSButtonCell)?.highlightsBy = []
            })

        // Change events of macOS (workspace and window server events)
        try? tilingManager.startMonitoring { [weak self] in
            Logger(subsystem: "com.quantor.TilingBud", category: "events").info("backend change event, refreshing menu bar")
            self?.lastChangeEvent = ProcessInfo.processInfo.systemUptime
            self?.refreshStore()
            self?.missionControlMonitor?.changeEvent()
        }

        // Shortcuts, the command server and the menu run their commands through one executor
        var executor = CommandExecutor(manager: tilingManager, store: store, config: configuration,
                                       layout: { [weak self] in self?.layoutManager },
                                       applyRules: { [weak self] in await self?.ruleEngine?.applyNow() })
        let native = manager
        let inspector = WindowInspector(manager: native, store: store,
                                        layout: { [weak self] in self?.layoutManager }, rules: { [weak self] in self?.ruleEngine })
        executor.inspectWindow = { await inspector.inspect($0) }
        executor.unlistedWindowReason = { [weak native] in native?.unlistedWindowReason(id: $0) }
        executor.layoutStore = layoutStore
        executor.displayOfSpace = { [weak self] space in self?.displayConfigurations?.display(of: space) }
        executor.configOfSpace = { [weak self] space in
            self?.displayConfigurations?.config(forDisplay: space.displayIdentifier) ?? configuration.config
        }
        executor.applyRuleOnce = { [weak self] in await self?.ruleEngine?.applyOnce($0) ?? [] }
        executor.otherLevelWindows = { await native.otherLevelWindows() }
        executor.toggleControlBar = { [weak self] spaceID in self?.controlBarController?.toggle(spaceID: spaceID) }
        executor.openSettings = { [weak self] in self?.openSettings() }
        // The layout menu at the mouse, as a shortcut opens it
        executor.chooseLayout = { [weak self] space in
            self?.layoutMenu(for: space, run: { [weak self] in self?.runShowingFailure($0, from: "layout menu") })?
                .popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        executor.askToSaveLayout = { [weak self] space in self?.layoutPanels.askToSave(space) }
        executor.showOverview = { [weak self] space in self?.showOverview(of: space) }
        layoutPanels.perform = { [weak self] command in
            guard let executor = self?.commandExecutor else { return CommandResult() }
            return try await executor.perform(command)
        }
        layoutPanels.spaceToSave = { [weak self] space in await self?.layoutManager?.spaceToSave(space) }
        layoutPanels.changes = store.$snapshot.filter { !$0.isPrediction }.map { _ in () }.eraseToAnyPublisher()
        layoutPanels.windows = { [weak self] in self?.store.snapshot.windows ?? [] }
        layoutPanels.currentFrame = { BorderController.systemLiveInfo($0)?.frame }
        executor.focusOrder = { native.focusHistory.focusOrder }
        executor.currentFrame = { BorderController.systemLiveInfo($0)?.frame }
        executor.usableArea = { [weak native] in native?.usableArea(ofSpace: $0) }
        executor.onScreenOrder = {
            CoveredWindows.listed(from: SystemWindowServer(api: .system).onScreenWindowInfos(),
                                  ownPID: Int(ProcessInfo.processInfo.processIdentifier)).map(\.id)
        }
        executor.accessibilityMissing = { PermissionMonitor.shared.error(requiring: .accessibility) }
        executor.showWindowMenu = { [weak self] window in await self?.showWindowMenu(at: window) }
        executor.setShortcutMode = { try ShortcutController.shared.setMode($0) }
        executor.shortcuts = {
            let config = ConfigStore.shared.config
            return (config.shortcuts, config.shortcutModes, ShortcutController.shared.activeMode)
        }
        commandExecutor = executor
        setUpWindowMenu()
        menuBarView.windowMenu = windowMenu
        ShortcutController.shared.setExecutor(executor)
        startCommandServer(executor)

        // Window rules: applied to windows that appear, and consulted when tiling
        let rules = RuleEngine(manager: tilingManager, store: store, spaceName: { ConfigStore.shared.config.name(of: $0) })
        ruleEngine = rules
        tilingManager.floatingPolicy.ruleOutcome = { [weak rules, weak self] window, attributes in
            // A window of a display's dropped first space waits on the main display for its stand-in
            if self?.spacePlacer?.heldWindows.contains(window.id) == true { return true }
            return rules?.isFloating(window, attributes: attributes)
        }
        ruleSubscription = store.$snapshot.filter { !$0.isPrediction }.sink { snapshot in
            Task { @MainActor in
                await rules.handle(snapshot)
                await native.letHiddenWindowsGoAlong(in: snapshot)
            }
        }

        // Values per display: when displays change, every managed space and border takes those of its display
        let displays = DisplayConfigurations(store: configuration, onDisplaysChanged: { [weak self] in
            self?.layoutManager?.invalidate()
            self?.borderController?.redrawAll()
            Task { @MainActor in await self?.store.refresh(force: true) }
            self?.placeSpaces(after: .seconds(3))   // macOS gathers or separates the spaces first
        })
        displayConfigurations = displays

        // Spaces with a preferred display go there (Mission Control), at launch and whenever displays change
        spacePlacer = SpacePlacer(manager: tilingManager, store: store, entries: { configuration.config.spaceEntries },
                                  standsIn: { configuration.config.standInFirstSpaces })
        let configOfSpace = { (spaceID: Int) in
            displays.config(forDisplay: store.snapshot.spaces.first { $0.id == spaceID }?.displayIdentifier)
        }

        // Window borders follow the shared data and the configuration
        let borders = BorderController(factory: WindowBorderOverlayFactory(movesToSpaces: tilingManager?.spaceMode != .virtual), watchWindows: { ids in
            ConnectionEventHub.shared.watchWindows(ids, api: .system)
        }, follower: .system)
        ConnectionEventHub.shared.setMoveHandler { windowID in BorderFollower.system.windowMoved(windowID) }
        borders.configOfSpace = { configOfSpace($0).borders }
        borders.isWithoutBorder = { [weak self] window in self?.ruleEngine?.outcome(for: window).border == false }
        ConnectionEventHub.shared.setWindowHandler { [weak borders] windowID in borders?.windowChanged(windowID) }
        borderController = borders
        borderSubscription = store.$snapshot.sink { snapshot in
            borders.update(with: snapshot)
        }
        // Mission Control scales the windows down but leaves the borders where they were, the layout would put windows
        // dragged there back; closed without a choice, it can leave no window with the focus
        let missionControl = MissionControlMonitor { [weak self, weak borders] isOpen in
            borders?.isSuspended = isOpen
            self?.layoutManager?.isPaused = isOpen || self?.activityGate.isAway == true
            self?.tilingManager?.missionControlIsOpen = isOpen
            self?.signals.report(SignalOccurrence(event: isOpen ? .missionControlEntered : .missionControlLeft))
            self?.focusFollowsMouse?.isPaused = isOpen
            guard !isOpen, let manager = self?.tilingManager else { return }
            Task { try? await manager.restoreFocus() }
        }
        missionControl.start()
        missionControlMonitor = missionControl
        activityGate.observe { [weak self] in self?.activityChanged() }
        signalSubscription = store.$snapshot.sink { [signals] snapshot in signals.handle(snapshot) }
        focusFollowsMouse = FocusFollowsMouse(store: store, manager: tilingManager)
        signals.stream = events
        signals.observeWorkspace()
        // The pointer goes along when the focus moves to another display
        pointerSubscription = store.$snapshot.filter { !$0.isPrediction }.sink { [pointerFollower] snapshot in
            pointerFollower.handle(snapshot)
        }
        // Managed spaces stay arranged (`[tiling] layout`, "bsp" unless the configuration says otherwise)
        let layout = LayoutManager(
            place: { [weak native] frames in try await native?.applyFrames(frames) ?? [:] },
            readAttributes: { [weak native] windows in await native?.windowAttributes(windows) ?? [:] },
            area: { [weak native] space in native?.usableArea(ofSpace: space.id) },
            policy: native.floatingPolicy,
            currentFrame: { BorderController.systemLiveInfo($0)?.frame },
            isMouseDown: { [windowDragger] in NSEvent.pressedMouseButtons & 1 != 0 || windowDragger.isDragging },
            rememberedModes: .standard)
        layout.mode = { displays.config(forDisplay: $0.displayIdentifier).layoutMode(of: $0) }
        layout.fileMode = { configuration.config.layoutMode(of: $0) }
        layout.displayEdges = { [weak native] space in native?.displayEdges(ofSpace: space.id) }
        layout.moveWindows = { [weak native] moves in await native?.moveWindows(moves) }
        layout.settingsOfSpace = { displays.config(forDisplay: $0.displayIdentifier).layoutSettings }
        layout.arrangementMemory = ArrangementMemory()
        layout.memoryKey = { space in
            guard let stableID = space.stableID, let display = displays.display(of: space) else { return nil }
            return ArrangementMemory.key(space: stableID, display: display.display)
        }
        layout.keptLayout = { [layoutStore, weak self] space in
            guard let name = self?.activeLayout(of: space), let saved = layoutStore.layouts[name],
                  let display = displays.display(of: space) else { return nil }
            return saved.plan(for: display.display, in: display.setup)
        }
        layout.focusOrder = { [weak native] in native?.focusHistory.focusOrder ?? [] }
        layout.dockEdge = { [weak rules] window, attributes in
            rules?.outcome(for: window, attributes: attributes).dock
        }
        layout.frontmostApp = { NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) } }
        layout.isOnScreen = SystemWindowServer.isOnScreen
        layout.refusesAccessibility = { [weak native] pid in await native?.refusesAccessibility(pid: pid) ?? false }
        layout.controlLimitedToSomeApps = { PermissionMonitor.shared.accessibilityScope == .some }
        layout.readDocuments = { [weak native] windows in await native?.documents(of: windows) ?? [:] }
        layout.bundleOf = { NSRunningApplication(processIdentifier: pid_t($0))?.bundleIdentifier }
        layout.minimize = { [weak native] id in try? await native?.setWindowMinimized(id: id, minimized: true) }
        native.windowFrameChanged = { [weak layout, weak self] id in
            layout?.windowFrameChanged(id)
            self?.layoutPanels.windowMoved(id)
            if let self, signals.listensForFrameChanges, let frame = BorderController.systemLiveInfo(id)?.frame {
                signals.windowFrameChanged(id, frame: frame, in: store.snapshot)
            }
        }
        native.isWindowPlaced = { [weak layout] id in layout?.isPlaced(id) == true }
        native.showsTitlesOnDisplay = { displays.config(forDisplay: $0).menuBar.showWindowTitle }
        layout.requestSnapshot = { [weak store] in Task { await store?.refresh(force: true) } }
        layoutManager = layout
        // Launched while the screen is locked or the displays sleep: nothing is arranged until the Mac is back
        if activityGate.isAway { activityChanged() }
        rowSwipe = RowSwipe(layout: layout) { [weak native] status in native?.recordRowSwipe(status) }
        rowSwipe?.switchWorkspace = { [weak self] step in self?.runShowingFailure(.focusSpace(step > 0 ? .next : .prev), from: "swipe") }
        ruleEngine?.spaceKeeping = { name, snapshot in
            snapshot.spaces.first { configuration.config.keptLayout(of: $0) == name }
        }
        ruleEngine?.placeInSlot = { [weak layout] window, slot in layout?.place(window, in: slot) }
        // A window that opens on the space the save window is open for stays to join the layout being saved
        ruleEngine?.isKeptByLayout = { [weak layout, weak self] window in
            layout?.keepsForPlace(window) == true || window.space == self?.layoutPanels.savingSpaceID
        }
        ruleEngine?.spaceWaitingForWindow = { [weak layout] window in layout?.spaceWaiting(for: window) }
        layoutSubscription = store.$snapshot.filter { !$0.isPrediction }.sink { snapshot in layout.handle(snapshot) }
        // After the rules and the layout have seen the desktop at launch, so the windows that open are new to them and
        // go to the space whose layout waits for them
        launchOpening = store.$snapshot.first { !$0.isPrediction && !$0.spaces.isEmpty }.sink { [weak self] _ in
            Task { @MainActor in
                await Task.yield()
                guard let self, let notOpened = await self.commandExecutor?.openKeptLayoutsAtLaunch(), !notOpened.isEmpty else { return }
                self.shortcutHint.show(notice: String(localized: "Could not open \(notOpened.formatted(.list(type: .and)))"))
            }
        }
        // A changed layout file arranges the spaces that keep it again, and the file's names are checked against it
        savedLayoutsSubscription = layoutStore.$layouts.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                configuration.reload()
                layout.invalidate()
                self?.controlBarController?.refresh()
            }
        }
        // The border marks the side where the next window goes (`window --insert`)
        preselectionSubscription = layout.$preselections.combineLatest(layout.$zoomedWindows).sink { [weak borders] marks, zoomed in
            borders?.preselections = marks
            borders?.zoomedWindows = zoomed
            borders?.update(with: store.snapshot)
        }
        // The control bar of each space: its layout, windows, floating windows and actions; a click runs a command
        let controlBar = ControlBarController(request: { [weak self, weak native] request in
            switch request {
            case .focus(let windowID):
                Task {
                    do {
                        try await native?.focusWindow(id: windowID)
                    } catch {
                        Logger(subsystem: "com.quantor.TilingBud", category: "focus")
                            .error("control bar: focusing window \(windowID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
            case .run(let command):
                self?.runFromControlBar(command)
            case .dock(let windowID, let edge):
                self?.dockFromControlBar(windowID: windowID, edge: edge)
            case .restartApp(let pid):
                AppLauncher.restart(pid: pid)
            case .openAccessibilitySettings:
                PermissionMonitor.openAccessibilitySettings()
            case .layoutMenu(let index, let frame, let edge):
                guard let self, let space = store.snapshot.spaces.first(where: { $0.index == index }),
                      let menu = layoutMenu(for: space, run: { [weak self] in self?.runFromControlBar($0) }) else { return }
                let origin = frame.map { ControlBarView.choicesOrigin(beside: $0, menuSize: menu.size, barEdge: edge) } ?? NSEvent.mouseLocation
                menu.popUp(positioning: nil, at: origin, in: nil)
            case .pointer:
                break
            }
        }, appMenu: { [weak self] in self?.statusMenu.menu },
           windowMenu: { [weak self] id in
               guard let self, let window = store.snapshot.windows.first(where: { $0.id == id }) else { return nil }
               return windowMenu.menu(for: window)
           },
           layoutMenu: { [weak self] index in
               guard let self, let space = store.snapshot.spaces.first(where: { $0.index == index }) else { return nil }
               return layoutMenu(for: space, run: { [weak self] in self?.runFromControlBar($0) })
           },
           area: { [weak native] space in native?.usableArea(ofSpace: space.id) })
        controlBar.config = { space in displays.config(forDisplay: space.displayIdentifier).controlBar }
        controlBar.spacesSlide = tilingManager?.spaceMode != .virtual
        controlBar.focusMark = { space in
            let borders = displays.config(forDisplay: space.displayIdentifier).borders
            return ControlBarFocusMark(color: borders.focusedColor.colors.topLeft.nsColor.cgColor, borderWidth: borders.width)
        }
        // A docked bar takes its room from the layout; showing or hiding it arranges the space again
        controlBar.reservationChanged = { [weak layout] in layout?.invalidate() }
        controlBar.switchShortcut = { [weak self] space in self?.switchSpaceShortcuts.combo(for: space) }
        controlBar.activeLayout = { [weak self] space, state in self?.layoutChoices(for: space, state: state)?.active }
        controlBar.waiting = { [weak layout, weak self] space in
            guard let self, let name = activeLayout(of: space), let free = layout?.freePlaces(ofSpace: space.id) else { return nil }
            // A minimized window or one of a hidden app has its own faint icon in the bar: its place does not wait
            let putAway = store.snapshot.windows(forSpace: space.id).filter { $0.state == .minimized || $0.state == .appHidden }
                .compactMap { layout?.candidate($0) }
            let places = free.filter { place in !putAway.contains(where: place.matches) }
            return places.isEmpty ? nil : ControlBarWaiting(layout: name, places: places)
        }
        controlBar.refusal = { [weak layout] pid in layout?.refusal(of: pid) }
        controlBar.outerGap = { [weak layout] space in layout?.outerGap(of: space) ?? LayoutSettings().outerGap }
        controlBar.gaps = { [weak layout] space in
            guard let gaps = layout?.gaps(of: space) else { return ControlBarGaps() }
            return ControlBarGaps(inner: gaps.inner, outer: gaps.outer, off: gaps.off)
        }
        controlBar.autoBalances = { [weak layout] space in layout?.autoBalances(space) == true }
        controlBar.shortcutMode = { [weak self] in self?.shortcutMode }
        layout.barReservation = { [weak controlBar] space in controlBar?.reservation(for: space) }
        controlBar.isHeld = setupAssistant.isOpen
        controlBar.screenAndDock = { [weak native] space in native?.screenAndDock(ofSpace: space.id) }
        controlBarController = controlBar
        controlBarSubscription = layout.$barStates.combineLatest(layout.$windowLists, store.$snapshot.filter { !$0.isPrediction })
            .sink { states, lists, snapshot in
                controlBar.update(snapshot: snapshot, states: states, lists: lists)
            }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak layout] _ in
            MainActor.assumeIsolated { layout?.invalidate() }
        }
        dragMonitors = DragMonitors(layout: layout, windowDragger: windowDragger) { [weak self] windowID in
            Task { try? await self?.tilingManager.focusWindow(id: windowID) }
        }

        // A switch by focusing a window has no animation: read the new space at once so its border shows
        // The menu bar and the borders show a switch at once; what macOS reports replaces it when the switch is over
        tilingManager.onSpaceSwitchStarting = { [weak self] spaceID, focusWindowID in
            self?.store.showSwitch(toSpace: spaceID, focusing: focusWindowID)
        }
        tilingManager.onSpaceSwitchEnded = { [weak self] in
            Task { @MainActor in await self?.store.endShownSwitch() }
        }
        tilingManager.onSpaceSwitchTrouble = { [weak self] in self?.switchTrouble.show() }

        // Space names, shortcuts, rules and borders from the configuration file, at launch and after every reload
        configSubscription = configuration.didReload.sink { [weak self, configuration] in
            self?.applyConfiguration(configuration.config)
        }
        applyConfiguration(configuration.config)
        UpdateController.shared.checkAfterLaunch(configuration.config.updates)

        // Every change of the shared store redraws the menu bar item
        // `@Published` sends before it stores: the values come with the event
        storeSubscription = store.$snapshot.combineLatest(layout.$windowLists).sink { [weak self] snapshot, lists in
            self?.render(snapshot, lists: lists)
        }

        // A mode change redraws the item; the sink runs before the new value is stored, so it keeps the value itself
        modeSubscription = ShortcutController.shared.$activeMode.removeDuplicates().sink { [weak self] mode in
            guard let self else { return }
            shortcutMode = mode
            statusMenu.show(mode: mode)
            render(store.snapshot)
            controlBarController?.refresh()
        }

        updateSubscription = UpdateController.shared.$available.map { $0 != nil }.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                render(store.snapshot)
            }

        // Initial update of menu bar
        refreshStore()
    }

    private func placeSpaces(after delay: Duration) {
        guard let spacePlacer else { return }
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            await spacePlacer.placeSpaces()
        }
    }

    /// Reads a fresh snapshot; the store decides whether anything changed.
    private func refreshStore(force: Bool = false) {
        Task { @MainActor in
            await store.refresh(force: force)
        }
    }

    /// A menu bar view that can show app icons and act on windows (focus, move) from its hover list
    private func makeMenuBarView() -> MenuBarStatusView {
        let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        view.run = { [weak self] command in self?.runShowingFailure(command, from: "menu bar") }
        view.contextMenuRef = statusMenu.menu
        view.onUpdateClick = { UpdateController.shared.showAvailable() }
        return view
    }

    @objc func togglePopover() {
        guard let event = NSApp.currentEvent else { return }

        // A right click opens the context menu at the pointer, in screen coordinates: the event reports the item's
        // center, and the item's window can still be on the other display's menu bar when the click was on its copy
        // macos-behavior: status-item-click-center
        // A left click on a pill switches spaces; on the symbol alone (`show = "icon"`) it opens the menu too
        if event.type == .rightMouseUp || ConfigStore.shared.config.menuBar.show == .icon {
            statusMenu.menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    /// Starts the safety-net re-read of the window state. It is a fallback since macOS gives no event for windows
    /// moving between spaces; change detection in the store keeps unchanged reads from redrawing anything. While change
    /// events arrive it waits four intervals, and nothing runs while the Mac is away.
    /// TILINGBUD_DISABLE_POLL=1 turns it off to verify that events alone keep the display
    /// current.
    private func restartPolling(interval: TimeInterval) {
        guard ProcessInfo.processInfo.environment["TILINGBUD_DISABLE_POLL"] == nil else { return }
        if safetyNetInterval == interval, pollingTimer != nil { return }
        safetyNetInterval = interval
        scheduleSafetyNet()
    }

    private func scheduleSafetyNet() {
        pollingTimer?.invalidate()
        pollingTimer = nil
        guard !activityGate.isAway, ProcessInfo.processInfo.environment["TILINGBUD_DISABLE_POLL"] == nil else { return }
        let interval = activityGate.interval(safetyNetInterval)
        let now = ProcessInfo.processInfo.systemUptime
        let next = SafetyNetSchedule.nextRead(interval: interval, lastRead: lastSafetyNetRead, lastEvent: lastChangeEvent, now: now)
        let timer = Timer(timeInterval: max(next - now, 0.05), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.safetyNetFired() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        pollingTimer = timer
    }

    private func safetyNetFired() {
        let now = ProcessInfo.processInfo.systemUptime
        let next = SafetyNetSchedule.nextRead(interval: activityGate.interval(safetyNetInterval), lastRead: lastSafetyNetRead,
                                              lastEvent: lastChangeEvent, now: now)
        // Events arrived since the timer was set: the read moves on to the stretched time
        if next <= now + 0.05 {
            lastSafetyNetRead = now
            let before = store.snapshot
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.store.refresh()
                self.noteSafetyNetFinding(before: before, after: self.store.snapshot)
            }
        }
        scheduleSafetyNet()
    }

    /// Logs what a safety-net read found that no change event had brought, to decide how long its interval can be
    /// (category `events`): a change of windows or spaces, or of window titles only, with how often each happened
    private func noteSafetyNetFinding(before: SpaceSnapshot, after: SpaceSnapshot) {
        guard SpaceStore.fingerprint(of: before) != SpaceStore.fingerprint(of: after) else { return }
        let structural = SpaceStore.fingerprint(of: before, includingTitles: false) != SpaceStore.fingerprint(of: after, includingTitles: false)
        if structural { safetyNetFindings.structure += 1 } else { safetyNetFindings.titles += 1 }
        Logger(subsystem: "com.quantor.TilingBud", category: "events").info("safety net found \(structural ? "a window or space change" : "a title change", privacy: .public) without an event (so far \(self.safetyNetFindings.structure, privacy: .public) changes, \(self.safetyNetFindings.titles, privacy: .public) title changes)")
    }

    /// The Mac went away or came back, or Low Power Mode changed: periodic work pauses or resumes at the rates in effect;
    /// back, the window state is read once and menu bar and borders are drawn again
    private func activityChanged() {
        let away = activityGate.isAway
        Logger(subsystem: "com.quantor.TilingBud", category: "events").info("periodic work \(away ? "paused" : "running", privacy: .public)\(self.activityGate.isLowPower ? " (Low Power Mode)" : "", privacy: .public)")
        borderController?.isPaused = away
        // While locked or asleep macOS lists windows incompletely; the layout would arrange what is left
        layoutManager?.isPaused = away || missionControlMonitor?.isOpen == true
        borderController?.isLowPower = activityGate.isLowPower
        if away {
            missionControlMonitor?.stop()
        } else {
            missionControlMonitor?.start()
            lastSafetyNetRead = ProcessInfo.processInfo.systemUptime
            refreshStore(force: true)
            borderController?.redrawAll()
        }
        scheduleSafetyNet()
    }

    /// The saved layout arranging a space: the one its `[[space]]` entry keeps
    private func activeLayout(of space: Space) -> String? { ConfigStore.shared.config.keptLayout(of: space) }

    /// What every surface offers for a space's layout; nil where it cannot be arranged (a full screen space, no tiling)
    /// - Parameter state: The space's mode as the caller has it; the control bar passes the one it draws, since it is
    ///   handed `barStates` before `LayoutManager` holds them (a published value arrives before it is stored)
    private func layoutChoices(for space: Space, state: SpaceBarState? = nil) -> SpaceLayoutChoices? {
        let capabilities = tilingManager.capabilities
        guard capabilities.isEmpty || capabilities[.tiling]?.isAvailable == true,
              let state = state ?? layoutManager?.barStates[space.id] else { return nil }
        let display = displayConfigurations?.display(of: space)
        return SpaceLayoutChoices.make(state: state, layouts: layoutStore.layouts, kept: activeLayout(of: space),
                                       variant: { saved in display.flatMap { saved.variantIndex(for: $0.display, in: $0.setup) } },
                                       now: layoutManager?.currentPlan(ofSpace: space.id),
                                       windows: store.snapshot.windows(forSpace: space.id).filter(\.isVisible).map { PlaceMatch(app: $0.app) },
                                       target: space.id == store.focusedSpace?.id ? nil : space.index)
    }

    /// The layout menu of a space (`LayoutMenu`); nil where it cannot be arranged
    /// - Parameter run: runs a chosen command and shows why it failed
    private func layoutMenu(for space: Space, run: @escaping (Command) -> Void) -> NSMenu? {
        guard let choices = layoutChoices(for: space) else { return nil }
        let shortcuts = ConfigStore.shared.config.shortcuts
        let display = displayConfigurations?.display(of: space)?.display
        let catalog = AppCatalog.current(windows: store.snapshot.windows)
        let look = LayoutMenu.Look(screenRatio: display.map { $0.usableSize.width / max($0.usableSize.height, 1) } ?? 16 / 10,
                                   icon: catalog.icon(for:))
        return LayoutMenu.make(choices, look: look, shortcut: { command in shortcuts.first { $0.command == command }?.combo }) {
            [weak self] choice in
            switch choice {
            case .run(let command): run(command)
            case .open(let window): self?.openLayoutWindow(window, for: space)
            }
        }
    }

    /// The overview of a space's windows (`space --overview`): where its layout puts them, or where they are on a space
    /// without a layout; choosing one focuses it
    private func showOverview(of space: Space) {
        let windows = store.snapshot.windows.filter { $0.space == space.id && $0.state == .shown }
        let placed = layoutManager?.overview(ofSpace: space.id)
        let frames = placed?.frames ?? Dictionary(uniqueKeysWithValues: windows.map {
            ($0.id, CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.w, height: $0.frame.h))
        })
        let inView = placed?.inView ?? frames.values.reduce(CGRect.null) { $0.union($1) }
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame.size
            ?? CGSize(width: 1200, height: 800)
        let names = byID.mapValues { (app: $0.app, title: $0.title) }
        let overview = { (fitting: CGSize) in SpaceOverview(frames: frames, inView: inView, names: names, fitting: fitting) }
        let mode = layoutManager?.mode(of: space).shortName
        let name = SavedLayoutsPage.title(of: space, config: ConfigStore.shared.config)
        // At first a third of the screen's height: a split space stays a compact picture, a long `scroll` row takes up
        // to most of the width; the panel can be resized
        overviewPanel.show(title: mode.map { "\(name) · \($0)" } ?? name, overview: overview,
                           fitting: CGSize(width: screen.width * 0.8, height: screen.height * 0.35),
                           focused: windows.first(where: \.hasFocus)?.id,
                           icon: { id in byID[id].map(AppIcons.shared.icon(for:)) ?? NSImage() },
                           choose: { [weak self] id in self?.runShowingFailure(.focusWindow(.id(id)), from: "overview") })
    }

    /// Opens a window a layout entry asks for, for the space
    private func openLayoutWindow(_ window: SpaceLayoutChoices.Window, for space: Space) {
        switch window {
        case .save: layoutPanels.askToSave(space)
        case .savedLayouts: openSavedLayouts()
        case .settings: showSettings(at: .layoutDefaults)
        case .editor(let name):
            settingsNavigation.layoutToEdit = LayoutEditRequest(name: name, space: space.index)
            openSavedLayouts()
        }
    }

    // MARK: - Window menu

    private func setUpWindowMenu() {
        windowMenu.perform = { [weak self] command in _ = try await self?.commandExecutor?.perform(command) }
        windowMenu.spaces = { [weak self] in self?.store.snapshot.spaces ?? [] }
        windowMenu.canMove = { [weak self] in self?.tilingManager.capabilities[.windowMove]?.isAvailable == true }
        windowMenu.canSetAllSpaces = { [weak self] in self?.tilingManager.windowPropertyStatuses[.onAllSpaces]?.isAvailable == true }
        windowMenu.isArranged = { [weak self] window in self?.isArranged(window) }
        windowMenu.layoutMenu = { [weak self] space in
            self?.layoutMenu(for: space, run: { [weak self] in self?.runShowingFailure($0, from: "window menu") })
        }
        windowMenu.dock = { [weak self] window, edge in self?.dockFromControlBar(windowID: window.id, edge: edge) }
        windowMenu.openRule = { [weak self] window in
            guard let self else { return }
            settingsNavigation.ruleDraft = RuleDraft(window: window, floating: isArranged(window) == false)
            showSettings(at: .rules)
        }
    }

    /// A command from a control bar, run as a shortcut runs it
    private func runFromControlBar(_ command: Command) { runShowingFailure(command, from: "control bar") }

    /// Runs a command without keys (menu, control bar, the saved layouts' windows); why it failed is shown as a
    /// shortcut's hint is
    private func runShowingFailure(_ command: Command, from source: String) {
        Task {
            do {
                if let notice = try await commandExecutor?.perform(command).notice { shortcutHint.show(notice: String(localized: notice)) }
            } catch {
                Logger(subsystem: "com.quantor.TilingBud", category: "commands")
                    .error("\(source, privacy: .public): \(command.text, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                shortcutHint.show(failure: error.localizedDescription)
            }
        }
    }

    /// Docks the app of a window from the control bar, after the user confirmed the rule it writes
    private func dockFromControlBar(windowID: Int, edge: ScreenEdge) {
        guard let window = store.snapshot.windows.first(where: { $0.id == windowID }) else { return }
        ControlBarDocking.dock(app: window.app, edge: edge, confirm: { ControlBarDocking.askWithAlert($0, $1) }, edit: { ConfigStore.shared.edit($0) })
    }

    /// Whether the window is arranged by its space's layout; nil where its space has none
    private func isArranged(_ window: Window) -> Bool? { layoutManager?.isArranged(window) }

    /// The window menu at the window's top left corner. TilingBud takes the keyboard for the menu, so the window gets
    /// the focus back before the chosen option runs (a move without follow keeps the focus on the space left).
    private func showWindowMenu(at window: Window) async {
        NSApp.activate(ignoringOtherApps: true)
        let chosen = windowMenu.popUp(atCornerOf: window)
        try? await tilingManager.focusWindow(id: window.id)
        chosen?()
    }

    /// Whether the `tilingbud` on the PATH fits this app, for the requirements overview and the menu
    private func checkCommandLineTool() async {
        let status = await CommandLineToolFlow.check()
        requirementsOverview.model.isCommandLineToolCurrent = status.isCurrent
        statusMenu.showsCommandLineTool(status.needsInstall)
    }

    /// Links `tilingbud` into a folder on the PATH and says how it went
    private func installCommandLineTool() {
        Task { @MainActor in
            await CommandLineToolFlow.install()
            await checkCommandLineTool()
        }
    }

    /// The layout a space is arranged in: chosen by command, else saved for its display (display profiles can change it there)
    private func layoutMode(of space: Space) -> LayoutMode { layoutManager?.mode(of: space) ?? .off }

    /// Opening TilingBud while it runs (a double click on the app) opens Settings: without the menu bar item
    /// (`[menu_bar] show = "off"`) this is the way in
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func openSettings() {
        showSettings(at: nil)
    }

    // MARK: - Menu of the menu bar item

    private func setUpStatusMenu() {
        statusMenu.run = { [weak self] command in self?.runShowingFailure(command, from: "menu") }
        statusMenu.openSettings = { [weak self] anchor in self?.showSettings(at: anchor) }
        statusMenu.installCommandLineTool = { [weak self] in self?.installCommandLineTool() }
        statusMenu.leaveMode = { ShortcutController.shared.leaveMode() }
        statusMenu.layoutChoices = { [weak self] in self?.store.focusedSpace.flatMap { self?.layoutChoices(for: $0) } }
        statusMenu.layoutMenu = { [weak self] in
            self?.store.focusedSpace.flatMap { self?.layoutMenu(for: $0, run: { [weak self] in self?.runShowingFailure($0, from: "menu") }) }
        }
        statusMenu.unavailableFeatures = { [weak self] in self?.tilingManager.capabilities.values.filter { !$0.isAvailable }.count ?? 0 }
    }

    /// The content of the Settings window
    func makeSettingsView() -> SettingsView {
        SettingsView(
            readCapabilities: { [weak manager = tilingManager] in manager?.capabilities ?? [:] },
            spaceCount: store.snapshot.spaces.filter { $0.type != .fullscreen }.count,
            requirements: requirementsOverview.model,
            store: store,
            spaceActions: SpaceActions(
                create: { [weak manager = tilingManager] display in _ = try await manager?.createSpace(onDisplay: display) },
                remove: { [weak manager = tilingManager] id in try await manager?.destroySpace(id: id) },
                status: { [weak manager = tilingManager] in manager?.capabilities[.spaceManagement] ?? .unavailable(code: .backendUnsupported, advice: "Not reported") },
                retry: { [weak manager = tilingManager] in manager?.retrySpaceEditing() }),
            runningSpaceMode: tilingManager?.spaceMode ?? .native,
            unusedDesktops: { [weak manager = tilingManager] in manager?.unusedDesktops ?? [:] },
            ruleSpace: { [weak self] rule in
                guard let self, let target = rule.space,
                      case .success(let space)? = ruleEngine?.targetSpace(target, display: rule.display, in: store.snapshot) else { return nil }
                return space
            },
            layoutManager: layoutManager,
            ruleEngine: ruleEngine,
            unlistedWindows: { [weak manager = tilingManager] in manager?.unlistedWindows() ?? [] },
            arrangeAnyway: { [weak manager = tilingManager, weak store] id in
                manager?.arrangeAnyway(id)
                Task { await store?.refresh(force: true) }
            },
            refusingApps: { [weak self] in
                guard let self else { return [] }
                return layoutManager?.refusingAppList(in: store.snapshot.windows) ?? []
            },
            windowName: { [weak self] id in
                guard let window = self?.store.snapshot.windows.first(where: { $0.id == id }) else { return String(localized: "Window \(id)") }
                return window.title.isEmpty ? window.app : "\(window.app): \(window.title)"
            },
            commandServer: commandServer,
            perform: { [weak self] command in try await self?.commandExecutor?.perform(command) ?? CommandResult() },
            openSetupAssistant: { [weak self] in self?.setupAssistant.show() },
            navigation: settingsNavigation)
    }

    /// Called once the Settings window exists (`TilingBudApp`)
    func settingsWindowAppeared(_ window: NSWindow) { settingsWindows.windowAppeared(window) }

    private func showSettings(at anchor: SettingsAnchor?) { settingsWindows.show(at: anchor) }

    private func openSavedLayouts() {
        settingsNavigation.open(SettingsPage.savedLayouts)
        showSettings(at: nil)
    }

    // MARK: - Menu Bar Rendering

    /// Hands the configuration to every part that uses it; the values per display are read through
    /// `displayConfigurations`, which works them out again after a change of the file
    private func applyConfiguration(_ config: AppConfig) {
        switchSpaceShortcuts = config.switchSpaceShortcuts
        menuBarItem?.ownSpacesPerDisplay = config.menuBar.displays == .own
        menuBarItem?.isVisible = config.menuBar.show != .off
        menuBarItem?.showsSymbol = config.menuBar.show == .icon
        store.setTitleInterval(config.titleUpdateInterval)
        restartPolling(interval: config.pollInterval)
        controlBarController?.refresh()
        pointerFollower.isEnabled = config.mouseFollowsFocus
        focusFollowsMouse?.mode = config.focusFollowsMouse
        rowSwipe?.options = RowSwipe.Options(fingers: config.scrollSwipeFingers, modifier: config.scrollModifier,
                                             workspaceFingers: tilingManager?.spaceMode == .virtual ? TrackpadGestures.spaceSwitchFingers : [])
        tilingManager.pointerFollowsFocus = config.mouseFollowsFocus
        borderController?.redrawAll()
        render(store.snapshot)
        layoutManager?.invalidate()
        borderController?.update(with: store.snapshot)
        store.setSpaceNames(config.spaceNaming)
        ShortcutController.shared.apply(config.shortcuts, modes: config.shortcutModes, excludedApps: config.shortcutExcludedApps)
        keyRemapper.apply(config.keyboard)
        windowDragger.apply(config.keyboard)
        UpdateController.shared.apply(config.updates)
        let hints = config.keyboard.shortcutHints
        ShortcutController.shared.onRun = hints ? { [weak self] in self?.shortcutHint.show($0) } : nil
        // Why a shortcut did nothing shows also without the hints: a beep alone does not say it
        ShortcutController.shared.onFailure = { [weak self] binding, reason in self?.shortcutHint.show(binding, reason: reason) }
        ruleEngine?.setRules(config.rules)
        tilingManager.rules = config.rules
        signals.signals = config.signals
        settingsWindows.apply(rules: config.rules)
        ruleEngine?.appliesAtLaunch = config.applyRulesAtLaunch
        spacePlacer?.configurationChanged()
    }

    /// Draws the menu bar item for a snapshot: the windows of each space in its order, the focused window and the width.
    private func render(_ snapshot: SpaceSnapshot, lists: [Int: SpaceWindowList]? = nil) {
        AppIcons.shared.keep(processes: Set(snapshot.windowsIncludingOwn.map(\.pid)))
        menuBarItem.show(MenuBarRenderer.content(.init(
            snapshot: snapshot, lists: lists ?? layoutManager?.windowLists ?? [:], switchShortcuts: switchSpaceShortcuts,
            layoutMode: { [weak self] space in self?.layoutMode(of: space) ?? .off },
            options: { [weak self] display in self?.displayConfigurations?.config(forDisplay: display).menuBar ?? ConfigStore.shared.config.menuBar },
            mode: shortcutMode,
            showsUpdate: UpdateController.shared.available != nil)))
    }

    /// Windows of `scroll` spaces parked at the screen edge are put in view before TilingBud quits
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let rowsOutOfView = layoutManager.map { !$0.framesInView().isEmpty } ?? false
        // Opening again, the next start takes over the parked windows from the workspaces' memory: they stay parked
        let putsBackWorkspaces = tilingManager?.hasParkedWindows == true && !PermissionGuidePanel.isReopening
        guard rowsOutOfView || putsBackWorkspaces else { return .terminateNow }
        Task {
            // The windows of workspaces not shown first: a parked column of a row comes back to its place in the row
            if putsBackWorkspaces { await tilingManager?.putWindowsBack() }
            await layoutManager?.putInView()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        keyRemapper.restore()
        commandServer?.stop()
    }

    private func startCommandServer(_ executor: CommandExecutor) {
        let server = CommandServer(events: events) { request in await executor.reply(to: request) }
        do {
            try server.start()
            commandServer = server
        } catch {
            Logger(subsystem: "com.quantor.TilingBud", category: "commands").error("\(error.localizedDescription, privacy: .public)")
        }
    }
}
