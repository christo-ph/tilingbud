// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutManager.swift
//  TilingBud
//
//  Keeps managed spaces arranged. For every snapshot it compares the windows of each managed,
//  shown space with the leaves of that space's layout tree, removes windows that left, inserts
//  windows that arrived next to the focused one, computes the frames and places every window whose
//  actual frame differs from its place (like AeroSpace's refresh, so windows that resize themselves
//  back are corrected). Frames a window refuses become its minimum size; windows that do not fit or keep
//  changing their own size float and are reported. Nothing runs while nothing changes.
//

import Foundation
import CoreGraphics
import Combine
import os

nonisolated enum LayoutMode: String, CaseIterable, Equatable {
    /// Windows are left alone
    case off
    /// Windows are kept in a binary-split layout
    case bsp
    /// A main area and a secondary area beside it
    case main
    /// All windows on one frame, with an icon bar
    case stacked
    /// Columns side by side in a row wider than the screen, scrolled to the focus
    case scroll

    /// The modes that arrange windows, in the order Settings shows them
    static let arranging: [LayoutMode] = [.bsp, .main, .stacked, .scroll]

    /// Name in menus and Settings
    var displayName: String {
        switch self {
        case .off: return String(localized: "Off (windows are left alone)")
        case .bsp: return String(localized: "Split (columns and rows)")
        case .main: return String(localized: "Main and Secondary")
        case .stacked: return String(localized: "Stacked (one window at a time)")
        case .scroll: return String(localized: "Scroll (a row of columns)")
        }
    }

    /// Short name for tiles and pickers
    var shortName: String {
        switch self {
        case .off: return String(localized: "Off")
        case .bsp: return String(localized: "Split")
        case .main: return String(localized: "Main Area")
        case .stacked: return String(localized: "Stacked")
        case .scroll: return String(localized: "Scroll")
        }
    }
}

/// The windows a space lists, in the order every surface shows them: the
/// arranged windows in the layout's order, then the others in the order they came onto the space. The menu bar, the
/// control bar, the window menu, `query` and the commands read it; none of them orders or sorts windows itself.
/// Which windows a space has is decided by the snapshot (`SpaceSnapshot.windows(forSpace:)`); the layout adds only
/// the order and each window's role.
nonisolated struct SpaceWindowList: Equatable {
    enum Role: Equatable {
        /// Arranged by the space's layout
        case arranged
        /// Not arranged: it floats, is minimized or hidden, or its space is not shown or has the layout `off`
        case floating
        /// New on a shown arranged space, and the layout has not placed it yet: listed, but neither arranged nor
        /// floating until the layout's pass decides
        case undecided
    }

    struct Entry: Equatable {
        let id: Int
        let role: Role
    }

    var entries: [Entry] = []

    var ids: [Int] { entries.map(\.id) }
    var arranged: [Int] { ids(.arranged) }
    var floating: [Int] { ids(.floating) }
    /// Every window not arranged, floating or undecided, in its order
    var others: [Int] { entries.filter { $0.role != .arranged }.map(\.id) }

    private func ids(_ role: Role) -> [Int] { entries.filter { $0.role == role }.map(\.id) }
}

nonisolated struct SpaceBarState: Equatable {
    var mode: LayoutMode
    /// The mode saved in the configuration while another one is chosen by command; nil while the saved one is shown
    var saved: LayoutMode?
    /// Whether windows of the `bsp` space are stacked in a cell (`window --stack`), so some of them are hidden
    var hasStacks = false
}

/// Options of managed layouts, from `[tiling]` in the configuration.
nonisolated struct LayoutSettings: Equatable {
    var innerGap: CGFloat = 8
    var outerGap: EdgeGaps = 8
    /// Share of the first child of a new split
    var splitRatio: Double = 0.5
    var newWindowPlacement: LayoutPlacement = .second
    /// Where a window that floated comes back
    var tilePosition: TilePosition = .previous
    /// Where a window that floats lies (`float_position`): also a window a saved layout lets float as no place's
    var floatPosition: FloatPosition = .center
    /// Restore equal areas whenever windows join or leave (`bsp` only)
    var autoBalance = false
    /// A window dragged within its space keeps the place it is let go at (`bsp` only, `drag_keeps_place`)
    var dragKeepsPlace = true
    /// A tile is split side by side while it is at least this many times as wide as high (`LayoutTree.splitAxis`)
    var splitWidthMultiplier: Double = 1
    /// `main`: side of the main area, its share and how many windows it holds
    var mainPosition: MainPosition = .auto
    var mainRatio: Double = 0.5
    var mainCount = 1
    /// `stacked`: side of the icon bar
    var stackBar: StackBarSide = .off
    /// Gaps a layout sets for itself (`[tiling] stacked_outer_gap`); the other layouts use `innerGap` and `outerGap`
    var layoutInnerGaps: [LayoutMode: CGFloat] = [:]
    var layoutOuterGaps: [LayoutMode: EdgeGaps] = [:]
    /// Docked zone: when its strip exists, its size with `always`, and the edges rules dock windows to
    var dockZone: DockZoneMode = .auto
    var dockSize: CGFloat = 340
    var dockEdges: Set<ScreenEdge> = []
    /// `scroll`: width of a new column, the widths `window --ratio next|prev` steps through, how focusing scrolls the row
    var scrollWidth: Double = 0.5
    var scrollWidths: [Double] = [0.5, 0.667, 1.0]
    /// `scroll`: the shares of its column's height `window --height next|prev` steps a window through
    var scrollHeights: [Double] = [0.333, 0.5, 0.667]
    var scrollReveal: ScrollReveal = .nearest

    /// The options with the gaps of that layout in `innerGap` and `outerGap`
    func withGaps(of mode: LayoutMode) -> LayoutSettings {
        var settings = self
        settings.innerGap = layoutInnerGaps[mode] ?? innerGap
        settings.outerGap = layoutOuterGaps[mode] ?? outerGap
        return settings
    }
}

/// A window a managed space could not arrange, with the reason, for the log and Settings.
nonisolated struct LayoutReport: Equatable {
    enum Reason: Equatable {
        /// The minimum sizes of the windows do not fit on the display
        case doesNotFit
        /// The window changed its own size after every placement
        case keepsResizing
        /// The window cannot grow to its place: it has a maximum size, or a fixed one
        case fixedSize
    }
    let windowID: Int
    let spaceID: Int
    let reason: Reason
}

extension LayoutReport.Reason {
    /// Why the window floats, for the log and `query --window` (English)
    var logText: String {
        switch self {
        case .doesNotFit: "does not fit"
        case .keepsResizing: "keeps changing its size"
        case .fixedSize: "cannot grow to its place (a maximum or fixed size)"
        }
    }
}

/// Why the windows of an app that answers every Accessibility call with `kAXErrorAPIDisabled` float
nonisolated enum AccessibilityRefusal: Equatable {
    /// The app refuses Accessibility although TilingBud may control every app
    case refuses
    /// TilingBud may control some apps only ("Choose Apps"), and this one is not among them or not answered yet
    case notAllowed

    /// Why its windows float, for the log and `query --window` (English)
    var logText: String {
        switch self {
        case .refuses: "the app refuses Accessibility"
        case .notAllowed: "TilingBud may not control this app"
        }
    }

    /// Why its windows float and what helps, for Settings > Apps
    var text: LocalizedStringResource {
        switch self {
        case .refuses: "It does not answer Accessibility, so TilingBud cannot arrange its windows. Restarting the app usually helps."
        case .notAllowed: "TilingBud may not control this app"
        }
    }
}

/// An app whose windows TilingBud cannot arrange now because it refuses Accessibility, as Settings > Apps lists it
nonisolated struct RefusingApp: Equatable, Identifiable {
    let pid: Int
    let name: String
    let refusal: AccessibilityRefusal

    var id: Int { pid }
}

/// A space as the window that saves it shows it
nonisolated struct SpaceToSave {
    /// The arrangement with a place per window
    var plan: LayoutPlan
    /// The window of each place, in the plan's reading order
    var windowIDs: [Int]
    /// The frame of each place's window (window server coordinates)
    var frames: [CGRect]
    /// The title of each place's window now, offered as its title pattern
    var titles: [String] = []
}

@MainActor
final class LayoutManager: ObservableObject {

    /// Frames closer than this to the expected frame count as placed
    nonisolated static let tolerance: CGFloat = 2
    /// Points a window may end up larger or smaller than asked along an axis without having a minimum or maximum size
    /// there: a terminal rounds its size to its character grid (as Nehir measured)
    static let gridRounding: CGFloat = 32
    /// Placements in a row a window may deviate from before it floats: a minimum takes two refusals to learn, and one
    /// that changed in between a third
    static let deviationLimit = 4
    /// Passes one arrangement may take while a window comes closer to its place with every placement: Word shrinks
    /// by about 230 pt per placement after a zoom, from the display's width to a third of it in about 25
    static let progressPassLimit = 40


    /// The mode of every space at the last pass, and the one it had before (`space --layout recent`)
    private var currentModes: [Int: LayoutMode] = [:]
    /// A mode chosen by command, with the space's mode in the file when it was chosen
    private struct ChosenMode {
        let mode: LayoutMode
        let fileMode: LayoutMode
    }
    /// Modes chosen by command (`space --layout`, the control bar, the menu) until `space --layout reset` or a change of
    /// the space's mode in the file, also one made while TilingBud was not running,
    /// by `modeKey`; kept across restarts in `rememberedModes`
    private var modeOverrides: [String: ChosenMode] = [:]
    /// Where the chosen modes of spaces with a stable ID outlive a restart; nil keeps them for the session (tests)
    private let rememberedModes: UserDefaults?
    private static let rememberedModesKey = "layoutModesByStableSpaceID"
    /// The saved layout of each space at the last pass, to notice when the configuration changes it
    private var savedModes: [Int: LayoutMode] = [:]
    private var previousModes: [Int: LayoutMode] = [:]

    /// Windows that could not be arranged, per space
    @Published private(set) var reports: [LayoutReport] = []
    /// Mode and window order of every space, for its control bar; hidden spaces keep theirs
    @Published private(set) var barStates: [Int: SpaceBarState] = [:]
    /// The places the opener opens windows for, by space (`opening(_:on:)`)
    private var openingFor: [Int: [PlaceMatch]] = [:]
    /// The windows of every space in their order, arranged or not (`SpaceWindowList`); hidden spaces keep their
    /// layout's order
    @Published private(set) var windowLists: [Int: SpaceWindowList] = [:]
    /// When each window came onto its space, by a counter that only grows: renewed when a window changes space, kept
    /// for a window on all spaces wherever it is shown
    private var arrivals: [Int: (space: Int, rank: Int)] = [:]
    /// The windows the last pass saw; a window not among them is undecided on a shown arranged space
    private var passedWindows: Set<Int> = []
    private var nextArrival = 0
    /// The room a docked control bar takes at an edge of a space's usable area; the windows are arranged beside it
    var barReservation: (Space) -> (edge: ScreenEdge, points: CGFloat)? = { _ in nil }

    private struct SpaceLayout {
        var mode: LayoutMode
        /// `bsp` keeps its tree; `main` builds it from `order` on every change
        var tree = LayoutTree()
        /// Windows of `main` and `stacked` in order (main area first, newest last)
        var order: [Int] = []
        /// The columns of `scroll` and how far the row is scrolled
        var row = ScrollLayout()
        /// The window `scroll` last scrolled into view: the row scrolls again when the focus moves to another one
        var revealed: Int?
        /// Share of the main area after the user dragged its divider or changed it by command (until restart)
        var mainRatio: Double?
        /// Number of main windows changed by command (until restart)
        var mainCount: Int?
        /// The window the next new window splits, and the side it goes to (`window --insert`, `bsp`)
        var preselection: (window: Int, side: LayoutDirection)?
        /// A window that covers the area of its parent split or of the whole space (`window --toggle zoom-…`)
        var zoom: (window: Int, fullscreen: Bool)?
        /// Gaps switched off for the moment (`space --toggle gaps`), until switched on or TilingBud restarts
        var gapsOff = false
        /// Points between the windows and at the edges set by `space --inner-gap` and `--outer-gap`, until TilingBud restarts
        var innerGapOverride: CGFloat?
        var outerGapOverride: EdgeGaps?
        /// The window of the tree that had focus last: new windows split its area (a new window has
        /// focus itself already when it is reported)
        var lastFocused: Int?
        /// Usable area at the last arrangement
        var area: CGRect = .zero
        var minimums: [Int: CGSize] = [:]
        /// The size a window was asked for and the larger one it took at its last placement: a minimum is learned only
        /// when it takes the same size for the same request again
        var refusals: [Int: (asked: CGSize, taken: CGSize)] = [:]
        /// Frames placed last, which the windows are expected to have
        var expected: [Int: CGRect] = [:]
        /// The tree before a window was dropped, until the pass after the drop: a dropped window that turns out not to
        /// fit (a minimum size learned only then) goes back instead of floating over its neighbours
        var beforeDrop: (window: Int, tree: LayoutTree)?
        /// Placements in a row after which a window did not keep the frame it was given
        var deviations: [Int: Int] = [:]
        /// Gaps and options of the space's display at the last arrangement
        var settings = LayoutSettings()
        /// App of each arranged window, to recognize a tab that replaces another after the first has gone
        var pids: [Int: Int] = [:]
        /// Where windows that float now sat in the layout (`tile_position = "previous"`), until they close
        var slots: [Int: Slot] = [:]
        /// Tabs hidden behind a newer tab of their window, by the tab that holds their place, while still listed
        var tabsBehind: [Int: Int] = [:]
        /// Windows stacked in the cell of a window of the tree (`window --stack`, `bsp`), by that window, in stack order
        /// after it; they share its frame
        var stacks: [Int: [Int]] = [:]
        /// Places of a saved layout still waiting for their window, under an ID below
        /// zero: they take no area, their window goes where the layout has it when it opens
        var freePlaces: [Int: FreePlace] = [:]
        /// Windows that took a place of a saved layout, with the place's number in reading order (from 1); the others
        /// may still move into a free place that matches them
        var placeNumbers: [Int: Int] = [:]
        var placedWindows: Set<Int> { Set(placeNumbers.keys) }
        /// The places of a saved layout the space keeps, by number: a place whose window leaves (closed, minimized,
        /// its app hidden) is free again and waits for it
        var keptPlaces: [Int: PlaceMatch] = [:]
        /// The tree of the saved layout the space keeps in `bsp`: where a free place's window goes, whichever windows
        /// left before or after it
        var keptTree: PlanNode?
        /// Places of the saved layout that park, by number: a window that arrives
        /// matching one takes it while it holds a window, and the one there is minimized
        var parkingPlaces: [Int: PlaceMatch] = [:]
        /// Windows a parking place minimized, with that place's number
        var parked: [Int: Parked] = [:]

        struct Parked {
            let number: Int
            /// The snapshot listed the window as minimized; until then it is not arranged
            var reachedDock = false
        }
        /// The saved layout arranging the space lets windows that take no place float
        var floatsOthers = false
        /// Windows floating that way that were put where floating windows lie, once, when they appeared
        var placedStrangers: Set<Int> = []
        /// The app and frame of each placed stranger as of the last pass, for its tabs (`placeStrangers`)
        var strangerPlaces: [Int: (pid: Int, frame: CGRect)] = [:]
        /// Windows of no place the user took into the arrangement (`window --toggle float`)
        var joinedStrangers: Set<Int> = []

        /// Whether a window stays out of the arrangement as a stranger to the saved layout: it took no place and
        /// matches no free one
        func leavesFloating(_ window: Window, wantsPlace: Bool) -> Bool {
            guard floatsOthers, !placedWindows.contains(window.id), !joinedStrangers.contains(window.id), !wantsPlace else { return false }
            return !freePlaces.values.contains { $0.match.matches(LayoutManager.candidate(window, document: nil)) }
        }

        enum Slot: Equatable {
            case tree(TreeSlot)
            /// Index in `order` (`main`, `stacked`)
            case order(Int)
            /// Index of its column in the row (`scroll`)
            case column(Int)
        }

        var windowIDs: [Int] {
            switch mode {
            case .bsp: tree.windowIDs.flatMap { [$0] + (stacks[$0] ?? []) }
            case .scroll: row.windowIDs
            case .off, .main, .stacked: order
            }
        }

        /// Free places in reading order
        var freePlaceIDs: [Int] { freePlaces.sorted { $0.value.number < $1.value.number }.map(\.key) }

        /// The window of the tree whose cell holds a window: itself, or the window its stack belongs to
        func cell(of id: Int) -> Int { stacks.first { $0.value.contains(id) }?.key ?? id }

        /// The windows of a window's cell in stack order: the window of the tree first
        func stack(of id: Int) -> [Int] {
            let cell = cell(of: id)
            return [cell] + (stacks[cell] ?? [])
        }

        /// Takes a window out of the tree or out of a stack, the next window of its stack taking its cell, or out of its
        /// column (`scroll`)
        mutating func takeOut(_ id: Int) {
            row.remove(id)
            if let behind = stacks.removeValue(forKey: id), let next = behind.first {
                tree.replace(id, with: next)
                if behind.count > 1 { stacks[next] = Array(behind.dropFirst()) }
                if preselection?.window == id { preselection?.window = next }
                if zoom?.window == id { zoom?.window = next }
            } else if let cell = stacks.first(where: { $0.value.contains(id) })?.key {
                stacks[cell]?.removeAll { $0 == id }
                if stacks[cell]?.isEmpty == true { stacks[cell] = nil }
            } else {
                tree.remove(id)
            }
        }

        mutating func forget(_ id: Int) {
            takeOut(id)
            if preselection?.window == id { preselection = nil }
            if zoom?.window == id { zoom = nil }
            order.removeAll { $0 == id }
            if revealed == id { revealed = nil }
            minimums[id] = nil
            refusals[id] = nil
            expected[id] = nil
            deviations[id] = nil
            pids[id] = nil
            placeNumbers[id] = nil
            joinedStrangers.remove(id)
        }

        /// Gives a window's place, with everything known about it, to another window (a tab switch)
        mutating func replace(_ id: Int, with newID: Int, pid: Int) {
            tree.replace(id, with: newID)
            if let behind = stacks.removeValue(forKey: id) { stacks[newID] = behind }
            stacks = stacks.mapValues { $0.map { $0 == id ? newID : $0 } }
            order = order.map { $0 == id ? newID : $0 }
            row.replace(id, with: newID)
            if revealed == id { revealed = newID }
            if preselection?.window == id { preselection?.window = newID }
            if zoom?.window == id { zoom?.window = newID }
            if lastFocused == id { lastFocused = newID }
            expected[newID] = expected.removeValue(forKey: id)
            minimums[newID] = minimums.removeValue(forKey: id)
            refusals[id] = nil
            deviations[id] = nil
            pids[id] = nil
            pids[newID] = pid
            if let number = placeNumbers.removeValue(forKey: id) { placeNumbers[newID] = number }
        }
    }

    private let place: ([Int: CGRect]) async throws -> [Int: PlacementResult]
    private let readAttributes: ([Window]) async -> [Int: WindowAttributes]
    private let area: (Space) -> CGRect?
    private let policy: FloatingPolicy
    private let settle: Duration
    /// A window's frame now, from the window server; nil falls back to the frame placed last
    private let currentFrame: (Int) -> CGRect?
    /// Whether the user holds the mouse button (dragging a window or divider): nothing is placed then
    private let isMouseDown: () -> Bool

    /// Moves windows to new origins without reading them back, for a `scroll` row following a swipe
    var moveWindows: ([Int: (pid: Int, origin: CGPoint)]) async -> Void = { _ in }
    /// `scroll` spaces whose row a swipe moves now: passes leave them alone until the swipe ends (`endSlide`)
    private var swipingSpaces: Set<Int> = []
    /// The origin each sliding window moves to next, while it still moves to the one before; each window keeps its
    /// own pace, so an app that answers slowly does not hold back the others
    private var pendingMoves: [Int: (pid: Int, origin: CGPoint)] = [:]
    private var movingWindows: Set<Int> = []
    /// The offset each sliding row moves to next, while a step to the one before still runs
    private var rowTargets: [Int: CGFloat] = [:]
    /// The snap running per space; a newer one, or a new swipe (`holdRow`), stops the one before
    private var snapIDs: [Int: Int] = [:]
    private var steppingRows: Set<Int> = []
    /// Calls back once per display refresh with the frame's time until the callback returns false (`DisplayTicks`);
    /// replaced in tests
    var displayTicks: (@escaping (TimeInterval) -> Bool) -> Void = { DisplayTicks.run($0) }
    /// How long a step of a sliding row waits for all its windows: long enough for apps that answer at once, short
    /// enough that a slow app (iTerm took 100 to 200 ms) does not set the row's pace
    static let stepWait: Duration = .milliseconds(30)

    /// The frame of a space's display and the edges other displays border; nil parks `scroll` columns at both sides
    var displayEdges: (Space) -> DisplayEdges? = { _ in nil }
    /// Layout mode of a space; the configuration decides (`[tiling] layout`, a `[[space]]` entry's `layout`)
    var mode: (Space) -> LayoutMode = { _ in .off }
    /// Layout mode of a space by the file alone, without display profiles: a mode chosen by command gives way when it
    /// changes (an edit, Settings), not when a display with a profile of its own is connected; nil uses `mode`
    var fileMode: ((Space) -> LayoutMode)?
    /// Gaps and options of every space, unless `settingsOfSpace` gives a space those of its display
    var settings = LayoutSettings()
    /// The saved layout a space keeps (`layout_preset`), as the variant for its display; nil without one or when no
    /// variant holds there
    var keptLayout: (Space) -> LayoutPlan? = { _ in nil }
    /// The bundle identifier of an app by its process ID, kept with a place so the app is found by it
    var bundleOf: (Int) -> String? = { _ in nil }
    /// Minimizes a window a parking place gives up
    var minimize: (Int) async -> Void = { _ in }
    /// The kept layout each space was last arranged by: it is arranged again when the layout or its variant changes
    private var appliedKeptLayouts: [Int: LayoutPlan] = [:]
    /// The last arrangement of every space per display, kept across restarts
    var arrangementMemory = ArrangementMemory(file: nil)
    /// The key a space's arrangement is kept under on the display it is on now; nil for a space without a stable ID
    var memoryKey: (Space) -> String? = { _ in nil }
    /// The key of every space at the last pass, to notice that it went to another display
    private var memoryKeys: [Int: String] = [:]
    /// The document or link each window shows (Accessibility), for saving a layout with its details and for matching
    /// windows to places that name one
    var readDocuments: ([Window]) async -> [Int: String] = { _ in [:] }
    /// The documents read last, by window
    private var documents: [Int: String] = [:]
    /// Gaps and options of a space by the display it is on (display profiles); nil uses `settings`
    var settingsOfSpace: ((Space) -> LayoutSettings)?
    /// Window IDs by their last focus, most recent first: a new window splits the neighbor of the focused window that
    /// was focused longest ago
    var focusOrder: () -> [Int] = { [] }
    /// The edge a rule docks a window to (`dock`); nil when it is not docked
    var dockEdge: (Window, WindowAttributes?) -> ScreenEdge? = { _, _ in nil }
    /// Process ID of the app in front; a window of it that closed keeps its place for `vanishGrace` (a closed tab)
    var frontmostApp: () -> Int? = { nil }
    /// Whether the window server shows the window now; one missing from the window list keeps its place while it does
    var isOnScreen: (Int) -> Bool = { _ in false }
    /// Whether an app refuses every Accessibility call (`kAXErrorAPIDisabled`), by process ID
    var refusesAccessibility: (Int) async -> Bool = { _ in false }
    /// Apps that refused Accessibility at the last check: their windows cannot be arranged and are listed as floating
    /// with a warning; asked again every `refusalRecheck`
    private(set) var refusingApps: Set<Int> = []
    /// Whether TilingBud may control some apps only: a refusal then means the app was not chosen
    var controlLimitedToSomeApps: () -> Bool = { false }
    private var refusalChecked: [Int: ContinuousClock.Instant] = [:]
    static let refusalRecheck: Duration = .seconds(30)
    /// After a placement a window's frame is not compared yet: apps settle late
    var settleInterval: Duration = .milliseconds(150)
    /// Points around a window where macOS lets the user grab its edge to resize it (an estimate, checked in the live check)
    static let resizeHandle: CGFloat = 8
    /// Wait before asking again about windows whose app did not describe them yet (new windows)
    var retryInterval: Duration = .milliseconds(300)
    static let retryLimit = 10
    /// How long a window that is missing from the window list but still open keeps its place
    var vanishGrace: Duration = .milliseconds(800)
    /// Asks for a new snapshot, published even when nothing changed: a missing window's place is decided on it
    var requestSnapshot: () -> Void = {}
    /// Windows missing from the window list while still open, and since when
    private var missingSince: [Int: ContinuousClock.Instant] = [:]
    private var missingCheck: Task<Void, Never>?

    private var layouts: [Int: SpaceLayout] = [:]
    /// The ID the next free place of a saved layout gets; below zero, so it never is a window's
    private var nextFreePlaceID = -1
    /// Windows a rule sends to a place of a saved layout (`slot`), until they took it or closed
    private var slotRequests: [Int: LayoutSlot.Place] = [:]

    /// A place of a saved layout without its window: what it waits for and its number in reading order (from 1)
    private struct FreePlace {
        let match: PlaceMatch
        let number: Int
        /// Where its window goes in `bsp`, tried in turn: beside the places it shares a split with, then beside the
        /// windows that stand there while no other place has its window. In `order` it goes after the places before it.
        var slots: [TreeSlot] = []
        /// `scroll`: the width of the column its window gets, right of the places before it
        var width: Double?

        func answers(_ place: LayoutSlot.Place) -> Bool {
            switch place {
            case .number(let wanted): return wanted == number
            case .app(let app): return match.app.caseInsensitiveCompare(app) == .orderedSame
            }
        }
    }
    /// The stable identifier of every space at the last pass, by space ID, to find a space macOS gave a new ID
    private var stableIDs: [Int: String] = [:]


    /// Whether the window was placed by the last pass that tried (a window that could not be placed is tried again)
    func isPlaced(_ id: Int) -> Bool { layouts.values.contains { $0.expected[id] != nil } }
    private var attributes: [Int: WindowAttributes] = [:]
    /// Space of each window at the last pass, to notice moves between spaces
    private var lastSpace: [Int: Int] = [:]
    /// Windows that just changed space and wait one more pass before they join
    private var arriving: Set<Int> = []
    /// Windows floated by the layout itself (they keep resizing or cannot grow to their place), until they close
    private var layoutFloating: [Int: LayoutReport.Reason] = [:]
    /// When each window was last placed, for the settle interval of the mouse check
    private(set) var placedAt: [Int: ContinuousClock.Instant] = [:]
    /// Docked windows placed at their edge, until they close or the user drags them away
    private(set) var dockedFrames: [Int: CGRect] = [:]
    /// Docked windows the user dragged away from their edge: floating without a dock until they close
    private var undocked: Set<Int> = []

    private var latest: SpaceSnapshot?
    private var running: Task<Void, Never>?
    private var dirty = false
    /// Windows on managed spaces whose attributes are still missing after the last pass
    private var waitingForAttributes: Set<Int> = []
    /// The change event the running pass answers, for the time until a new window is placed
    private var passChange: ContinuousClock.Instant?
    /// Edge, usable area and outer gap of each docked window, for the preview while the user drags it
    private var dockedPlaces: [Int: (edge: ScreenEdge, area: CGRect, outerGap: EdgeGaps)] = [:]
    /// The window that had the focus when the mouse button was last released (the one the user dragged, if any) and
    /// when: a window dragged to another display reaches its new space a few snapshots later
    private var released: (window: Int, at: ContinuousClock.Instant)?
    static let releaseMemory: Duration = .seconds(2)

    /// The window the user dragged and let go a moment ago
    private var releasedWindow: Int? {
        guard let released, ContinuousClock.now - released.at < Self.releaseMemory else { return nil }
        return released.window
    }

    // Windows reshaped without a drag (macOS's own tiling, the Window menu's "Move & Resize", another tool)
    /// When a placed window last moved or changed its size without a drag
    private var lastReshape: ContinuousClock.Instant = .now
    private var reshapeCheck: Task<Void, Never>?
    /// The attempt the next pass makes to put reshaped windows back, 0 for an ordinary pass
    private var restoreAttempt = 0
    /// The attempt the running pass makes; it learns nothing from what the windows did
    private var passRestores = 0
    /// Windows the running pass could not put back
    private var notRestored: Set<Int> = []
    /// When each window was put back, to let an app that keeps reshaping its window alone
    private var restores: [Int: [ContinuousClock.Instant]] = [:]
    /// The sizes of the arranged windows when the mouse button went down: only a change between press and release is a
    /// resize by the user
    private var sizesAtPress: [Int: CGSize] = [:]
    /// macOS holds its own arrangement while it animates (about 0.3 s): the windows are put back once they were quiet
    /// this long
    var reshapeQuiet: Duration = .milliseconds(500)
    /// Notifications this soon after TilingBud placed the window are the echo of its own placement
    var ownPlacementEcho: Duration = .milliseconds(500)
    static let restoreAttempts = 2
    /// At most this many restores of one window within `restoreWindow`; beyond, ordinary passes handle it
    static let restoreBudget = 3
    static let restoreWindow: Duration = .seconds(10)
    private var retries = 0
    private var retryTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "layout")
    /// A placement that takes longer is logged: one slow app holds up the whole pass
    private static let slowPlacement: Duration = .milliseconds(150)

    /// - Parameters:
    ///   - place: Places windows and reports the frames they took (`applyFrames`)
    ///   - readAttributes: Accessibility attributes of windows, for tileability
    ///   - area: Usable area of a space's display
    ///   - settle: Wait after a change before a pass. The backend already collects a burst of events into one snapshot
    ///     (`EventCoalescer`), so none by default
    init(place: @escaping ([Int: CGRect]) async throws -> [Int: PlacementResult],
         readAttributes: @escaping ([Window]) async -> [Int: WindowAttributes],
         area: @escaping (Space) -> CGRect?,
         policy: FloatingPolicy,
         settle: Duration = .zero,
         currentFrame: @escaping (Int) -> CGRect? = { _ in nil },
         isMouseDown: @escaping () -> Bool = { false },
         rememberedModes: UserDefaults? = nil) {
        self.place = place
        self.readAttributes = readAttributes
        self.area = area
        self.policy = policy
        self.settle = settle
        self.currentFrame = currentFrame
        self.isMouseDown = isMouseDown
        self.rememberedModes = rememberedModes
        let stored = rememberedModes?.dictionary(forKey: Self.rememberedModesKey) as? [String: [String: String]] ?? [:]
        modeOverrides = stored.compactMapValues { entry in
            guard let mode = entry["mode"].flatMap(LayoutMode.init(rawValue:)),
                  let fileMode = entry["file"].flatMap(LayoutMode.init(rawValue:)) else { return nil }
            return ChosenMode(mode: mode, fileMode: fileMode)
        }
    }

    /// Places no window while on: in Mission Control the user drags windows to other spaces and displays, and a pass
    /// in between put them back. Off again, a pass places what changed.
    var isPaused = false {
        didSet { if !isPaused && oldValue { schedule() } }
    }

    // MARK: - Input

    /// A new snapshot: schedules a pass.
    func handle(_ snapshot: SpaceSnapshot) {
        latest = snapshot
        // The lists follow the snapshot at once: a new window is listed before the layout's pass places it
        publishWindowLists(snapshot)
        schedule()
    }

    /// A window moved or changed its size, from Accessibility. An arranged or docked window that did so without a drag
    /// and not because TilingBud placed it (macOS's own tiling, another tool) is put back once the windows were quiet
    /// for `reshapeQuiet`; while the button is held the mouse release decides.
    func windowFrameChanged(_ id: Int) {
        guard layouts.values.contains(where: { $0.windowIDs.contains(id) }) || dockedFrames[id] != nil else { return }
        let now = ContinuousClock.now
        if let placed = placedAt[id], now - placed < ownPlacementEcho { return }
        let recent = (restores[id] ?? []).filter { now - $0 < Self.restoreWindow }
        restores[id] = recent
        guard recent.count < Self.restoreBudget else { return }
        lastReshape = now
        scheduleRestore(attempt: 1)
    }

    private func scheduleRestore(attempt: Int) {
        restoreAttempt = max(restoreAttempt, attempt)
        guard reshapeCheck == nil else { return }
        reshapeCheck = Task { [weak self] in
            while let wait = self.map({ $0.reshapeQuiet - (ContinuousClock.now - $0.lastReshape) }), wait > .zero {
                try? await Task.sleep(for: wait)
            }
            guard let self else { return }
            reshapeCheck = nil
            guard !isPaused, !isMouseDown() else {
                restoreAttempt = 0
                return
            }
            schedule()
        }
    }

    /// The display configuration or the settings changed: every managed space is placed again.
    func invalidate() {
        for id in layouts.keys { layouts[id]?.expected.removeAll() }
        schedule()
    }

    /// Gives every window of a `bsp` space an equal area, dropping the ratios dragged by hand; in `scroll` every column
    /// the focused column's width and every window of a column the same height
    /// - Returns: False when the space is not arranged as `bsp` or `scroll`
    @discardableResult
    func balance(spaceID: Int) -> Bool {
        guard var layout = layouts[spaceID], layout.mode == .bsp || layout.mode == .scroll else { return false }
        if layout.mode == .scroll {
            if let focused = layout.lastFocused ?? layout.row.windowIDs.first { layout.row.balance(like: focused) }
            layout.expected.removeAll()
            layout.revealed = nil
        }
        layout.tree.balance()
        layouts[spaceID] = layout
        schedule()
        return true
    }

    // MARK: - Commands

    /// Arranges a managed space anew, as when it was arranged the first time: its windows left to right by where they
    /// are now, with equal shares; dragged ratios, zoom and a preselection are dropped (`space --tile`, "Tile
    /// Current Space"). The arrangement is the space's layout from then on, so a later pass does not undo it.
    /// - Returns: False when the space is not arranged by a layout (its layout is `off`, or it is not shown yet)
    @discardableResult
    func retile(spaceID: Int) -> Bool {
        guard var layout = layouts[spaceID], layout.mode != .off, let windows = latest?.windows else { return false }
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The order of the first arrangement (`NativeManager.readingOrder`), from where the windows are now
        let ordered = layout.windowIDs.compactMap { byID[$0] }
            .map { ($0.id, currentFrame($0.id) ?? $0.cgFrame) }
            .sorted { ($0.1.minX, $0.1.minY, $0.0) < ($1.1.minX, $1.1.minY, $1.0) }
            .map(\.0)
        layout.preselection = nil
        layout.zoom = nil
        layout.mainRatio = nil
        layout.mainCount = nil
        switch layout.mode {
        case .bsp:
            layout.tree = LayoutTree(balanced: ordered, in: layout.area, splitWidthMultiplier: layout.settings.splitWidthMultiplier)
        case .scroll:
            layout.row = ScrollLayout(windows: ordered, width: layout.settings.scrollWidth)
            layout.revealed = nil
        case .off, .main, .stacked:
            layout.order = ordered
        }
        commit(layout, of: spaceID)
        publishMarks()
        return true
    }

    /// Why an arrangement command changed nothing
    enum CommandError: Error, Equatable {
        /// The window is not arranged by a layout (floating, or its space is `off`)
        case notManaged
        /// The command needs another layout mode than the space has
        case needsMode(LayoutMode, has: LayoutMode)
        /// The window is the only one of its space: no split to change
        case noSplit
    }

    /// Exchanges a window's place with its nearest managed neighbor in a direction.
    /// - Returns: False when no managed window lies in that direction
    @discardableResult
    func swap(_ windowID: Int, toward direction: LayoutDirection) throws -> Bool {
        let (_, layout) = try managedLayout(of: windowID)
        guard let other = neighbor(of: windowID, toward: direction, in: layout) else { return false }
        try swap(windowID, with: other)
        return true
    }

    /// Exchanges the places of two windows arranged on the same space.
    func swap(_ windowID: Int, with other: Int) throws {
        let (spaceID, layout) = try managedLayout(of: windowID)
        guard other != windowID, layout.windowIDs.contains(other) else { throw CommandError.notManaged }
        var updated = layout
        if layout.mode == .bsp {
            // Stacks are exchanged with their cells
            updated.tree.swap(layout.cell(of: windowID), layout.cell(of: other))
        } else if layout.mode == .scroll {
            updated.row.swapColumns(of: windowID, other)
        } else if let a = layout.order.firstIndex(of: windowID), let b = layout.order.firstIndex(of: other) {
            updated.order.swapAt(a, b)
        }
        commit(updated, of: spaceID)
    }

    /// Takes a window out of its place and splits the area of its nearest managed neighbor in a direction (`bsp`), or
    /// puts it into the neighboring column (`scroll`).
    /// - Returns: False when no managed window lies in that direction
    @discardableResult
    func warp(_ windowID: Int, toward direction: LayoutDirection) throws -> Bool {
        let (_, layout) = try managedLayout(of: windowID, needingOneOf: [.bsp, .scroll])
        guard let target = neighbor(of: windowID, toward: direction, in: layout) else { return false }
        // It lands on the target's side it came from
        try warp(windowID, onto: target, placement: direction.towardsSecond ? .first : .second)
        return true
    }

    /// Takes a window out of its place and splits the area of another window of the same `bsp` space, or puts it at the
    /// bottom of that window's column (`scroll`).
    func warp(_ windowID: Int, onto target: Int, placement: LayoutPlacement = .second) throws {
        let (spaceID, layout) = try managedLayout(of: windowID, needingOneOf: [.bsp, .scroll])
        guard target != windowID, layout.windowIDs.contains(target) else { throw CommandError.notManaged }
        var updated = layout
        if layout.mode == .scroll {
            updated.row.move(windowID, intoColumnOf: target)
        } else if layout.stack(of: windowID).count > 1 {
            // Only the window leaves its stack; the others keep the cell
            updated.takeOut(windowID)
            updated.tree.insert(windowID, near: updated.cell(of: target), placement: placement, in: layout.area)
        } else {
            updated.tree.warp(windowID, onto: layout.cell(of: target), placement: placement, in: layout.area)
        }
        if updated.settings.autoBalance { updated.tree.balance() }
        commit(updated, of: spaceID)
    }

    /// Moves a window's edge in a direction by `delta` points (negative shrinks), in `bsp` and `main`.
    /// - Returns: False when the window has no neighbor on that side
    @discardableResult
    func resize(_ windowID: Int, edge: LayoutDirection, by delta: CGFloat) throws -> Bool {
        let (spaceID, layout) = try managedLayout(of: windowID)
        guard layout.mode != .stacked else { throw CommandError.needsMode(.bsp, has: layout.mode) }
        var updated = layout
        guard Self.resize(windowID, edge: edge, by: delta, in: &updated) else { return false }
        commit(updated, of: spaceID)
        return true
    }

    /// Rotates the arrangement of a `bsp` space clockwise by 90, 180 or 270 degrees.
    func rotate(spaceID: Int, degrees: Int) throws {
        var layout = try managedLayout(ofSpace: spaceID, needing: .bsp)
        layout.tree.rotate(degrees: degrees)
        commit(layout, of: spaceID)
    }

    /// Mirrors the arrangement of a `bsp` space: `.horizontal` swaps left and right, `.vertical` top and bottom.
    func mirror(spaceID: Int, axis: SplitAxis) throws {
        var layout = try managedLayout(ofSpace: spaceID, needing: .bsp)
        layout.tree.mirror(axis)
        commit(layout, of: spaceID)
    }

    /// Marks a window of a `bsp` space so the next new window splits it on `side`; the same side again clears the mark.
    /// - Returns: Whether a window is marked afterwards
    @discardableResult
    func preselect(_ windowID: Int, side: LayoutDirection) throws -> Bool {
        var (spaceID, layout) = try managedLayout(of: windowID, needing: .bsp)
        let cell = layout.cell(of: windowID)
        let same = layout.preselection.map { $0.window == cell && $0.side == side } ?? false
        layout.preselection = same ? nil : (cell, side)
        layouts[spaceID] = layout
        publishMarks()
        return !same
    }

    /// The marked window of every space and the side the next window goes to, for the borders
    @Published private(set) var preselections: [Int: LayoutDirection] = [:]
    /// Windows that are zoomed, for the borders
    @Published private(set) var zoomedWindows: Set<Int> = []

    private func publishMarks() {
        let marks = Dictionary(layouts.values.compactMap { $0.preselection.map { ($0.window, $0.side) } },
                               uniquingKeysWith: { first, _ in first })
        if marks != preselections { preselections = marks }
        let zoomed = Set(layouts.values.compactMap { $0.zoom?.window })
        if zoomed != zoomedWindows { zoomedWindows = zoomed }
    }

    /// Lets a window of a `bsp` or `main` space cover the area of its parent split, or the whole space; the same
    /// command again ends it.
    /// - Returns: Whether the window is zoomed afterwards
    @discardableResult
    func toggleZoom(_ windowID: Int, fullscreen: Bool) throws -> Bool {
        var (spaceID, layout) = try managedLayout(of: windowID)
        guard layout.mode != .stacked, layout.mode != .scroll else { throw CommandError.needsMode(.bsp, has: layout.mode) }
        let cell = layout.cell(of: windowID)
        let same = layout.zoom.map { $0.window == cell && $0.fullscreen == fullscreen } ?? false
        layout.zoom = same ? nil : (cell, fullscreen)
        commit(layout, of: spaceID)
        publishMarks()
        return !same
    }

    /// Sets the points between the windows and at the edges of a managed space; a change counts from what the space
    /// has now, and the gaps are on again afterwards.
    /// - Returns: The inner and outer gap afterwards
    @discardableResult
    func setGaps(spaceID: Int, inner: GapChange?, outer: GapChange?) throws -> (inner: CGFloat, outer: EdgeGaps) {
        guard var layout = layouts[spaceID], layout.mode != .off else { throw CommandError.notManaged }
        // The configured gaps on the space's display (display profiles), as the space is arranged with them
        let configured = latest?.spaces.first(where: { $0.id == spaceID }).map(configuredSettings(of:)) ?? settings.withGaps(of: layout.mode)
        let currentInner = layout.gapsOff ? 0 : layout.innerGapOverride ?? layout.settings.innerGap
        let currentOuter = layout.gapsOff ? .zero : layout.outerGapOverride ?? layout.settings.outerGap
        if let inner { layout.innerGapOverride = inner == .reset ? nil : inner.applied(to: currentInner, configured: configured.innerGap) }
        // A change by points moves every edge of the outer gap by the same amount and keeps their differences
        if let outer { layout.outerGapOverride = outer == .reset ? nil : outer.applied(to: currentOuter, configured: configured.outerGap) }
        layout.gapsOff = false
        commit(layout, of: spaceID)
        return (layout.innerGapOverride ?? configured.innerGap, layout.outerGapOverride ?? configured.outerGap)
    }

    /// Makes a window its space's priority window: the main window of `main`, the first of `stacked`, the one with the
    /// first half of the root split in `bsp`; that window takes the promoted window's place.
    func promote(_ windowID: Int) throws {
        let (_, layout) = try managedLayout(of: windowID)
        guard let first = layout.windowIDs.first, first != windowID else { return }
        try swap(windowID, with: first)
    }

    /// Exchanges the arrangements of two spaces whose windows `move` exchanges (`space --swap`): nothing is placed
    /// while the windows move, and afterwards each space has the other's arrangement and the mode chosen for it by
    /// command, so the windows keep their order.
    func exchangeArrangements(of a: Space, _ b: Space, while move: () async -> Void) async {
        let saved = (layouts[a.id], layouts[b.id])
        isPaused = true
        await move()
        layouts[a.id] = saved.1
        layouts[b.id] = saved.0
        for id in [a.id, b.id] { layouts[id]?.expected.removeAll() }
        let (keyA, keyB) = (Self.modeKey(a), Self.modeKey(b))
        (modeOverrides[keyA], modeOverrides[keyB]) = (modeOverrides[keyB], modeOverrides[keyA])
        // The saved layouts are exchanged in the file too: that is no new saved layout, which would drop the mode chosen
        // by command
        (savedModes[a.id], savedModes[b.id]) = (savedModes[b.id], savedModes[a.id])
        (currentModes[a.id], currentModes[b.id]) = (currentModes[b.id], currentModes[a.id])
        rememberModes()
        isPaused = false
        schedule()
    }

    private func fileMode(of space: Space) -> LayoutMode { fileMode?(space) ?? mode(space) }

    /// The mode a space is arranged in: the one chosen by command, else its saved one
    func mode(of space: Space) -> LayoutMode { modeOverrides[Self.modeKey(space)]?.mode ?? mode(space) }

    /// Arranges a space in a mode without writing it to the configuration, also after a restart; nil returns to the
    /// saved mode.
    func setMode(_ mode: LayoutMode?, of space: Space) {
        modeOverrides[Self.modeKey(space)] = mode.map { ChosenMode(mode: $0, fileMode: self.fileMode(of: space)) }
        rememberModes()
        schedule()
    }

    /// A space's stable ID survives restarts and display changes; a space without one keeps its mode for the session
    private static func modeKey(_ space: Space) -> String { space.stableID ?? "session:\(space.id)" }

    private func rememberModes() {
        guard let rememberedModes else { return }
        let stable = modeOverrides.filter { !$0.key.hasPrefix("session:") }
            .mapValues { ["mode": $0.mode.rawValue, "file": $0.fileMode.rawValue] }
        rememberedModes.set(stable, forKey: Self.rememberedModesKey)
    }

    /// The mode a space had before its current one (`space --layout recent`)
    func previousMode(ofSpace spaceID: Int) -> LayoutMode? { previousModes[spaceID] }

    /// Switches the gaps of a managed space off, or back to the configured ones.
    /// - Returns: Whether the gaps are off afterwards
    @discardableResult
    func toggleGaps(spaceID: Int) throws -> Bool {
        guard var layout = layouts[spaceID], layout.mode != .off else { throw CommandError.notManaged }
        layout.gapsOff.toggle()
        commit(layout, of: spaceID)
        return layout.gapsOff
    }

    /// Turns the split around a window of a `bsp` space between side by side and on top of each other.
    func toggleSplit(_ windowID: Int) throws {
        var (spaceID, layout) = try managedLayout(of: windowID, needing: .bsp)
        guard layout.tree.toggleSplit(of: layout.cell(of: windowID)) else { return }
        commit(layout, of: spaceID)
    }

    /// Exchanges a window of a `main` space with the first main window.
    func swapWithMain(_ windowID: Int) throws {
        var (spaceID, layout) = try managedLayout(of: windowID, needing: .main)
        guard let index = layout.order.firstIndex(of: windowID), index > 0 else { return }
        layout.order.swapAt(0, index)
        commit(layout, of: spaceID)
    }

    /// Changes the number of main windows of a `main` space by `delta`, at least one.
    /// - Returns: The number afterwards
    @discardableResult
    func changeMainCount(spaceID: Int, by delta: Int) throws -> Int {
        var layout = try managedLayout(ofSpace: spaceID, needing: .main)
        let count = max(1, (layout.mainCount ?? layout.settings.mainCount) + delta)
        layout.mainCount = count
        commit(layout, of: spaceID)
        return count
    }

    /// Changes the main area's share of a `main` space by `delta`, within 0.1 to 0.9.
    /// - Returns: The share afterwards
    @discardableResult
    func changeMainRatio(spaceID: Int, by delta: Double) throws -> Double {
        var layout = try managedLayout(ofSpace: spaceID, needing: .main)
        let ratio = min(0.9, max(0.1, (layout.mainRatio ?? layout.settings.mainRatio) + delta))
        layout.mainRatio = ratio
        commit(layout, of: spaceID)
        return ratio
    }

    /// Sets the share of the split around a window of a `bsp` space, or of the main area of a `main` space, within 0.1 to
    /// 0.9, or the width of its column in a `scroll` space, within 0.1 to 1; `share` maps the current share to the new one.
    /// - Returns: The share afterwards
    @discardableResult
    func setRatio(of windowID: Int, _ share: (Double) -> Double) throws -> Double {
        var (spaceID, layout) = try managedLayout(of: windowID)
        let result: Double
        switch layout.mode {
        case .main:
            result = min(0.9, max(0.1, share(layout.mainRatio ?? layout.settings.mainRatio)))
            layout.mainRatio = result
        case .bsp:
            guard let new = layout.tree.setShare(of: layout.cell(of: windowID), share) else { throw CommandError.noSplit }
            result = new
        case .scroll:
            guard let index = layout.row.column(of: windowID) else { throw CommandError.notManaged }
            result = ScrollLayout.clamped(share(layout.row.columns[index].width))
            layout.row.setWidth(result, ofColumn: index)
        default:
            throw CommandError.needsMode(.bsp, has: layout.mode)
        }
        commit(layout, of: spaceID)
        return result
    }

    /// Sets a window's share of its column's height in a `scroll` space; `share` maps the current share to the new one.
    /// - Returns: The share afterwards
    @discardableResult
    func setHeight(of windowID: Int, _ share: (Double) -> Double) throws -> Double {
        var (spaceID, layout) = try managedLayout(of: windowID, needing: .scroll)
        guard let result = layout.row.setHeight(of: windowID, share) else { throw CommandError.noSplit }
        commit(layout, of: spaceID)
        return result
    }

    /// The window after (or before) a window in stack order, wrapping around: of a `stacked` space, or of the window's
    /// stack in a `bsp` space (the window itself when it has its cell alone).
    func stackNeighbor(of windowID: Int, forward: Bool) throws -> Int {
        let (_, layout) = try managedLayout(of: windowID)
        let order: [Int]
        switch layout.mode {
        case .stacked: order = layout.order
        case .bsp: order = layout.stack(of: windowID)
        case .scroll: order = layout.row.tabs(of: windowID) ?? [windowID]
        default: throw CommandError.needsMode(.stacked, has: layout.mode)
        }
        guard let index = order.firstIndex(of: windowID) else { return windowID }
        return order[(index + (forward ? 1 : order.count - 1)) % order.count]
    }

    /// Puts a window into the cell of another window of its `bsp` space (`window --stack`): it leaves its own place
    /// and joins the windows there, first in their stack; the windows of a stack share the cell's frame.
    func stack(_ windowID: Int, onto target: Int) throws {
        var (spaceID, layout) = try managedLayout(of: windowID, needingOneOf: [.bsp, .scroll])
        guard target != windowID, layout.windowIDs.contains(target) else { throw CommandError.notManaged }
        if layout.mode == .scroll {
            layout.row.tab(windowID, intoColumnOf: target)
            commit(layout, of: spaceID)
            return
        }
        guard layout.cell(of: target) != layout.cell(of: windowID) else { return }
        layout.takeOut(windowID)
        let cell = layout.cell(of: target)
        layout.tree.replace(cell, with: windowID)
        layout.stacks[windowID] = [cell] + (layout.stacks.removeValue(forKey: cell) ?? [])
        if layout.preselection?.window == cell { layout.preselection?.window = windowID }
        if layout.zoom?.window == cell { layout.zoom?.window = windowID }
        if layout.settings.autoBalance { layout.tree.balance() }
        commit(layout, of: spaceID)
    }

    /// Puts a window into the cell of its nearest managed neighbor in a direction (`bsp`).
    /// - Returns: False when no managed window lies in that direction
    @discardableResult
    func stack(_ windowID: Int, toward direction: LayoutDirection) throws -> Bool {
        let (_, layout) = try managedLayout(of: windowID, needingOneOf: [.bsp, .scroll])
        guard let target = neighbor(of: windowID, toward: direction, in: layout) else { return false }
        try stack(windowID, onto: target)
        return true
    }

    /// Takes a window out of its stack into a cell of its own beside the stack (`window --unstack`), or out of its
    /// column into a column of its own right of it (`scroll`).
    /// - Returns: False when the window was not in a stack or shared no column
    @discardableResult
    func unstack(_ windowID: Int) throws -> Bool {
        var (spaceID, layout) = try managedLayout(of: windowID, needingOneOf: [.bsp, .scroll])
        if layout.mode == .scroll {
            guard layout.row.expel(windowID) else { return false }
            commit(layout, of: spaceID)
            return true
        }
        let stack = layout.stack(of: windowID)
        guard let other = stack.first(where: { $0 != windowID }) else { return false }
        layout.takeOut(windowID)
        layout.tree.insert(windowID, near: layout.cell(of: other), in: layout.area)
        commit(layout, of: spaceID)
        return true
    }

    private func managedLayout(of windowID: Int, needing mode: LayoutMode? = nil) throws -> (Int, SpaceLayout) {
        guard let (spaceID, layout) = layouts.first(where: { $0.value.windowIDs.contains(windowID) }) else {
            throw CommandError.notManaged
        }
        if let mode, layout.mode != mode { throw CommandError.needsMode(mode, has: layout.mode) }
        return (spaceID, layout)
    }

    private func managedLayout(of windowID: Int, needingOneOf modes: [LayoutMode]) throws -> (Int, SpaceLayout) {
        let (spaceID, layout) = try managedLayout(of: windowID)
        guard modes.contains(layout.mode) else { throw CommandError.needsMode(modes[0], has: layout.mode) }
        return (spaceID, layout)
    }

    /// The windows of each column of a `scroll` space, left to right; nil for any other space
    func columns(ofSpace spaceID: Int) -> [[Int]]? {
        guard let layout = layouts[spaceID], layout.mode == .scroll else { return nil }
        return layout.row.columns.map(\.windows)
    }

    /// Whether a window stands in the row of a `scroll` space
    func standsInRow(_ windowID: Int) -> Bool {
        layouts.values.contains { $0.mode == .scroll && $0.row.column(of: windowID) != nil }
    }

    /// The windows of a `stacked` space's stack, in the order its bar lists them; nil for any other space
    func stackedOrder(ofSpace spaceID: Int) -> [Int]? {
        guard let layout = layouts[spaceID], layout.mode == .stacked else { return nil }
        return layout.order
    }

    /// The window of a `scroll` row a direction leads to (`ScrollLayout.neighbor`)
    func rowNeighbor(of windowID: Int, toward direction: LayoutDirection) -> Int? {
        layouts.values.first { $0.mode == .scroll && $0.row.column(of: windowID) != nil }?.row.neighbor(of: windowID, toward: direction)
    }

    /// The row of a shown `scroll` space whose usable area holds a point (window server coordinates): how far it is
    /// scrolled, how wide its view is and where it can come to rest; nil over any other space and while Mission Control
    /// is open
    func row(at point: CGPoint) -> (spaceID: Int, offset: CGFloat, viewWidth: CGFloat, snapOffsets: [CGFloat])? {
        guard !isPaused else { return nil }
        let shown = Set((latest?.spaces ?? []).filter(\.isVisible).map(\.id))
        guard let (spaceID, layout) = layouts.first(where: { shown.contains($0.key) && $0.value.mode == .scroll && $0.value.area.contains(point) }),
              !layout.row.isEmpty else { return nil }
        let content = layout.settings.outerGap.inset(layout.area)
        return (spaceID, layout.row.offset, content.width, layout.row.snapOffsets(in: content, gap: layout.settings.innerGap))
    }

    /// Scrolls the row of a `scroll` space to an offset (a swipe, the scroll wheel); the focus stays where it is, and
    /// the row scrolls to it again only when it moves to another window
    func scrollRow(ofSpace spaceID: Int, to offset: CGFloat) {
        guard !isPaused, var layout = layouts[spaceID], layout.mode == .scroll else { return }
        layout.row.scroll(to: offset, in: layout.settings.outerGap.inset(layout.area), gap: layout.settings.innerGap)
        layout.revealed = layout.lastFocused
        layouts[spaceID] = layout
        schedule()
    }

    /// Moves the row of a `scroll` space with the fingers (as Paneru does): only windows
    /// whose place moved are moved, by their position alone, and nothing is read back. The row moves in steps: each
    /// step sends every window its new place and waits until they all arrived, at most `stepWait`, so the gaps stay
    /// even; a window still busy after that follows on its own, and an offset that comes during a step replaces the one
    /// waiting, so the row keeps up instead of lagging behind. Passes leave the space alone until `endSlide`.
    func slideRow(ofSpace spaceID: Int, to offset: CGFloat) {
        guard !isPaused, layouts[spaceID]?.mode == .scroll else { return }
        swipingSpaces.insert(spaceID)
        rowTargets[spaceID] = offset
        guard steppingRows.insert(spaceID).inserted else { return }
        Task { [weak self] in
            while let self, let target = self.rowTargets.removeValue(forKey: spaceID) {
                let moved = self.step(spaceID, to: target)
                let deadline = ContinuousClock.now + Self.stepWait
                // Limit: polls every 2 ms instead of a continuation per window; fine for a handful of windows
                while !self.movingWindows.isDisjoint(with: moved), ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            self?.steppingRows.remove(spaceID)
        }
    }

    /// One step of a sliding row: the row at `offset`, each window that has to move sent its new origin; returns them
    private func step(_ spaceID: Int, to offset: CGFloat) -> Set<Int> {
        guard !isPaused, var layout = layouts[spaceID], layout.mode == .scroll else { return [] }
        let content = layout.settings.outerGap.inset(layout.area)
        layout.row.scroll(to: offset, in: content, gap: layout.settings.innerGap)
        layout.revealed = layout.lastFocused
        let display = latest?.spaces.first(where: { $0.id == spaceID }).flatMap(displayEdges) ?? DisplayEdges(screen: layout.area, neighbours: [])
        let frames = layout.row.frames(in: content, gap: layout.settings.innerGap, screen: display.screen, neighbours: display.neighbours)
        let now = ContinuousClock.now
        var moved: Set<Int> = []
        for (id, frame) in frames {
            guard let expected = layout.expected[id], let pid = layout.pids[id],
                  abs(expected.width - frame.width) <= Self.tolerance, abs(expected.height - frame.height) <= Self.tolerance,
                  !Self.isClose(expected, frame) else { continue }
            layout.expected[id] = frame
            placedAt[id] = now
            slide(id, pid: pid, to: frame.origin)
            moved.insert(id)
        }
        layouts[spaceID] = layout
        return moved
    }

    private func slide(_ id: Int, pid: Int, to origin: CGPoint) {
        pendingMoves[id] = (pid, origin)
        guard movingWindows.insert(id).inserted else { return }
        Task { [weak self] in
            while let self, let next = self.pendingMoves.removeValue(forKey: id) {
                await self.moveWindows([id: next])
            }
            self?.movingWindows.remove(id)
        }
    }

    /// A new swipe or wheel turn takes the row where it is: a snap still running stops, so it neither pulls the row
    /// on nor puts it at its old target afterwards
    func holdRow(ofSpace spaceID: Int) {
        snapIDs[spaceID, default: 0] += 1
    }

    /// Ends a swipe: the row springs into its resting place (`RowScrollMotion.Snap`), one step per display refresh,
    /// and a pass then places it exactly there
    func endSlide(ofSpace spaceID: Int, into snap: RowScrollMotion.Snap) {
        let snapID = (snapIDs[spaceID] ?? 0) + 1
        snapIDs[spaceID] = snapID
        var start: TimeInterval?
        displayTicks { [weak self] now in
            guard let self, self.snapIDs[spaceID] == snapID, self.swipingSpaces.contains(spaceID) else { return false }
            let elapsed = now - (start ?? now)
            start = start ?? now
            let done = snap.isDone(at: elapsed)
            self.slideRow(ofSpace: spaceID, to: done ? snap.to : snap.offset(at: elapsed))
            guard done else { return true }
            Task { [weak self] in
                while self?.movingWindows.isEmpty == false || self?.steppingRows.contains(spaceID) == true {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                guard let self, self.snapIDs[spaceID] == snapID, self.swipingSpaces.remove(spaceID) != nil else { return }
                self.scrollRow(ofSpace: spaceID, to: snap.to)
            }
            return false
        }
    }

    /// Puts the column of a window of a `scroll` space in the middle of the screen once (`window --center`)
    func centerColumn(of windowID: Int) throws {
        var (spaceID, layout) = try managedLayout(of: windowID, needing: .scroll)
        guard let index = layout.row.column(of: windowID) else { return }
        layout.row.reveal(index, in: layout.settings.outerGap.inset(layout.area), gap: layout.settings.innerGap, mode: .center)
        layout.revealed = windowID
        layouts[spaceID] = layout
        layouts[spaceID]?.expected.removeAll()
        schedule()
    }

    private func managedLayout(ofSpace spaceID: Int, needing mode: LayoutMode) throws -> SpaceLayout {
        guard let layout = layouts[spaceID], layout.mode != .off else { throw CommandError.notManaged }
        guard layout.mode == mode else { throw CommandError.needsMode(mode, has: layout.mode) }
        return layout
    }

    /// The nearest managed window in a direction, by the frames the layout placed
    private func neighbor(of windowID: Int, toward direction: LayoutDirection, in layout: SpaceLayout) -> Int? {
        if layout.mode == .scroll { return layout.row.neighbor(of: windowID, toward: direction) }
        guard let origin = layout.expected[windowID] else { return nil }
        let cell = layout.cell(of: windowID)
        let others = layout.expected.filter { layout.cell(of: $0.key) != cell && layout.windowIDs.contains($0.key) }
        return DirectionSearch.nearest(from: origin, direction: direction, among: others)
    }

    /// Stores a changed arrangement and places it
    private func commit(_ layout: SpaceLayout, of spaceID: Int) {
        var placed = layout
        placed.expected.removeAll()
        // A `scroll` row brings the focused column back into view after the change
        placed.revealed = nil
        layouts[spaceID] = placed
        schedule()
    }

    /// Moves a window's edge in its tree; in `main` only the divider between the main and the secondary area is kept
    @discardableResult
    private static func resize(_ windowID: Int, edge: LayoutDirection, by delta: CGFloat, in layout: inout SpaceLayout) -> Bool {
        if layout.mode == .scroll {
            return layout.row.resize(windowID, edge: edge, by: delta, in: layout.settings.outerGap.inset(layout.area),
                                     gap: layout.settings.innerGap)
        }
        guard layout.tree.resize(layout.cell(of: windowID), edge: edge, by: delta, in: layout.area,
                                 innerGap: layout.settings.innerGap, outerGap: layout.settings.outerGap) else { return false }
        if layout.mode == .main {
            layout.mainRatio = layout.tree.mainShare(position: layout.settings.mainPosition, in: layout.area,
                                                     count: layout.mainCount ?? layout.settings.mainCount) ?? layout.mainRatio
        }
        return true
    }

    /// The tree of a managed space, for commands and tests
    func tree(ofSpace spaceID: Int) -> LayoutTree? { layouts[spaceID]?.tree }

    /// Whether a window is arranged by the layout of its space
    func manages(_ window: Window) -> Bool { layouts[window.space]?.windowIDs.contains(window.id) ?? false }

    /// Why the layout keeps a window of a managed space out of its arrangement, as far as its own state says
    enum LeftOut: Equatable {
        /// Floated by the layout itself until it closes
        case floated(LayoutReport.Reason)
        /// The saved layout arranging the space lets windows that take none of its places float
        case strangerToSavedLayout
        /// The description read when the window appeared makes it float, though the window's description now would not
        case describedAsFloatingWhenItAppeared(subrole: String?)
        /// Just moved to its space: it joins on the next pass
        case arriving
        /// Its Accessibility description is still missing; the layout asks again
        case waitingForDescription
        /// Its space is hidden: the layout arranges it when the space is shown
        case spaceHidden
    }

    /// The reason the layout's state gives for leaving a window out; nil when it arranges the window or has no reason
    /// of its own (the floating policy, the window's state)
    /// - Parameter current: the window's Accessibility description read now
    func leftOut(_ window: Window, current: WindowAttributes?) -> LeftOut? {
        guard !manages(window) else { return nil }
        if let reason = layoutFloating[window.id] { return .floated(reason) }
        if layouts[window.space]?.leavesFloating(window, wantsPlace: slotRequests[window.id] != nil) == true {
            return .strangerToSavedLayout
        }
        if let known = attributes[window.id], policy.isFloating(window, attributes: known),
           !policy.isFloating(window, attributes: current) {
            return .describedAsFloatingWhenItAppeared(subrole: known.subrole)
        }
        if arriving.contains(window.id) { return .arriving }
        if waitingForAttributes.contains(window.id) { return .waitingForDescription }
        if latest?.spaces.first(where: { $0.id == window.space })?.isVisible == false { return .spaceHidden }
        return nil
    }

    /// Whether a window is arranged by its space's layout; nil where its space has none (layout `off`, full screen),
    /// so it can neither float nor be tiled there. On a space not arranged yet (not shown since the start) it is
    /// what the floating policy says it will be.
    func isArranged(_ window: Window) -> Bool? {
        guard let space = latest?.spaces.first(where: { $0.id == window.space }), space.type != .fullscreen,
              mode(of: space) != .off else { return nil }
        guard layouts[space.id] != nil else { return !window.isSticky && !policy.isFloating(window, attributes: attributes[window.id]) }
        return manages(window)
    }

    /// Where the layout of a space puts its windows, for the overview (`space --overview`): a `scroll` row unparked at
    /// its full length; with the space's area, the part the screen shows. Nil for a space without a layout.
    func overview(ofSpace spaceID: Int) -> (frames: [Int: CGRect], inView: CGRect)? {
        guard let layout = layouts[spaceID], layout.mode != .off else { return nil }
        if layout.mode == .scroll {
            let frames = layout.row.frames(in: layout.settings.outerGap.inset(layout.area), gap: layout.settings.innerGap,
                                           screen: .infinite, neighbours: [])
            return (frames, layout.area)
        }
        return (layout.expected.filter { layout.windowIDs.contains($0.key) }, layout.area)
    }

    /// Frames placed last per window of a space, which the windows are expected to have
    func expectedFrames(ofSpace spaceID: Int) -> [Int: CGRect] { layouts[spaceID]?.expected ?? [:] }

    /// Where a window dragged to `dragged` (its frame now) would go: the managed window of its space under the window's
    /// middle (`DropZone.anchor`) and the zone of it. In `bsp` the edge strip of the target, or of the window's own place,
    /// puts it beside everything that has that place at that edge. `main` exchanges places for every zone; `stacked` and
    /// floating windows have no drop target. A drop that would put the window where it already is (below the window it is
    /// below) is no target: the drag is then a move within the space.
    func dropTarget(of windowID: Int, frame dragged: CGRect) -> (target: Int, zone: DropZone)? {
        guard let (_, layout) = try? managedLayout(of: windowID), [.bsp, .main, .scroll].contains(layout.mode) else { return nil }
        let anchor = DropZone.anchor(of: dragged, in: layout.settings.outerGap.inset(layout.area))
        let places = layout.expected.filter { layout.windowIDs.contains($0.key) }
        guard let (target, frame) = places.first(where: { $0.key != windowID && $0.value.contains(anchor) }) else {
            // Over its own place: a move within the space, unless the window is pushed into the place's edge strip
            guard layout.mode == .bsp, let own = places[windowID], let side = DropZone.edgeStrip(at: anchor, in: own) else { return nil }
            let group = layout.tree.outermostGroup(of: windowID, toward: side).subtracting([windowID])
            guard let first = layout.tree.windowIDs.first(where: group.contains),
                  layout.tree.warpChanges(windowID, beside: group, side: side) else { return nil }
            return (first, .beside(side, windows: group))
        }
        guard let zone = DropZone.zone(at: anchor, in: frame) else { return nil }
        switch (layout.mode, zone) {
        case (.main, _): return (target, .swap)
        case (.scroll, .side):
            var dropped = layout.row
            dropped.drop(windowID, onto: target, zone: zone)
            return dropped.columns == layout.row.columns ? nil : (target, zone)
        case (.bsp, .side(let side)):
            let group = DropZone.edgeStrip(at: anchor, in: frame) == side
                ? layout.tree.outermostGroup(of: target, toward: side).subtracting([windowID]) : [target]
            if group.count > 1 {
                return layout.tree.warpChanges(windowID, beside: group, side: side) ? (target, .beside(side, windows: group)) : nil
            }
            return layout.tree.warpChanges(windowID, onto: target, side: side, in: layout.area) ? (target, zone) : nil
        default: return (target, zone)
        }
    }

    /// The managed window of a shown space whose place contains the point (where a drag starts)
    func managedWindow(at point: CGPoint) -> Int? {
        // A docked window, or one that left its strip, floats above the tiled ones: the preview says whether it stays
        // docked or docks again
        if let docked = dockedFrames.first(where: { dockedPlaces[$0.key] != nil && $0.value.contains(point) })?.key { return docked }
        if let floating = undocked.first(where: { dockedPlaces[$0] != nil && currentFrame($0)?.contains(point) == true }) { return floating }
        let shown = Set((latest?.spaces ?? []).filter(\.isVisible).map(\.id))
        for (spaceID, layout) in layouts where shown.contains(spaceID) {
            if let (id, _) = layout.expected.first(where: { layout.windowIDs.contains($0.key) && $0.value.contains(point) }) { return id }
        }
        return nil
    }

    /// The managed windows of shown spaces whose edge macOS lets the user grab at `point` (within `resizeHandle`), the
    /// one containing the point first: a press on the edge between two windows is in either of them
    func managedWindows(near point: CGPoint) -> [Int] {
        let shown = Set((latest?.spaces ?? []).filter(\.isVisible).map(\.id))
        let near = layouts.filter { shown.contains($0.key) }.flatMap { _, layout in
            layout.expected.filter { layout.windowIDs.contains($0.key) && $0.value.insetBy(dx: -Self.resizeHandle, dy: -Self.resizeHandle).contains(point) }
        }
        return (near.filter { $0.value.contains(point) } + near.filter { !$0.value.contains(point) }).map(\.key)
    }

    /// What releasing a window dragged to `point`, with its frame now `current`, changes, for the preview: the area it gets
    /// and what it goes beside (a drop), the area it docks in, or the windows that make room (a move within the space);
    /// nil where releasing puts it back
    func dropPreview(of windowID: Int, at point: CGPoint, frame current: CGRect? = nil) -> DropPreview? {
        let apps = Dictionary((latest?.windows ?? []).map { ($0.id, $0.app) }, uniquingKeysWith: { first, _ in first })
        if let place = dockedPlaces[windowID], let current {
            // The display under the pointer: dragged to another one, the window docks there or leaves the zone
            let shown = (latest?.spaces ?? []).filter(\.isVisible)
            var targetArea = place.area, outerGap = place.outerGap
            if let target = shown.first(where: { area($0)?.contains(point) == true }), let shownArea = area(target) {
                targetArea = shownArea
                outerGap = configuredSettings(of: target).outerGap
            }
            let otherDisplay = targetArea != place.area
            // Out of the zone: only a window that is docked now says that it leaves
            if undocked.contains(windowID), !DockZone.isInStrip(current, edge: place.edge, in: targetArea, outerGap: outerGap) { return nil }
            return Self.dockPreview(of: current, edge: place.edge, in: targetArea, outerGap: outerGap,
                                    otherDisplay: otherDisplay || undocked.contains(windowID))
        }
        if let current, let (target, zone) = dropTarget(of: windowID, frame: current),
           let (_, layout) = try? managedLayout(of: windowID), let frame = layout.expected[target] {
            var dropped = layout
            Self.drop(windowID, onto: target, zone: zone, in: &dropped)
            guard Self.dropFits(in: dropped) else {
                let dragged = apps[windowID] ?? String(localized: "Window \(windowID)")
                return DropPreview(area: frame, text: String(localized: "\(dragged) does not fit here"))
            }
            let app = apps[target] ?? String(localized: "Window \(target)")
            let text = zone.explanation(targetApp: app, windowCount: layout.windowIDs.count - 1)
            // Where the drop puts the windows: the place the window leaves changes the target's frame too
            let after = Self.frames(of: dropped)
            guard let own = after[windowID] else { return nil }
            // A swap: only the outline of the place the window takes (`main` exchanges places in its order, not in its tree)
            if zone == .swap {
                return DropPreview(areas: [DropPreview.Area(frame: layout.mode == .main ? frame : own, text: text, style: .outline)])
            }
            // Two areas whatever the number of windows: where the window lands, and what it goes beside
            let beside: Set<Int>
            if case .beside(_, let windows) = zone { beside = windows } else { beside = [target] }
            let outline = beside.compactMap { after[$0] }.reduce(nil) { (union: CGRect?, frame) in union?.union(frame) ?? frame }
            return DropPreview(areas: [DropPreview.Area(frame: own, text: text)]
                               + (outline.map { [DropPreview.Area(frame: $0, text: "", style: .outline)] } ?? []))
        }
        guard let current, let (_, layout) = try? managedLayout(of: windowID),
              let shifted = Self.shifted(windowID, to: current, pointer: point, in: layout) else { return nil }
        return DropPreview.changes(from: Self.frames(of: layout), to: Self.frames(of: shifted), moved: windowID, apps: apps)
    }

    /// What releasing a window whose edge the user drags to `current` changes, for the preview: the window with its new
    /// share of the area, and the windows that make room; nil where nothing follows the edge (`stacked`, `off`)
    func resizePreview(of windowID: Int, frame current: CGRect) -> DropPreview? {
        guard let (_, layout) = try? managedLayout(of: windowID), layout.mode != .stacked, let expected = layout.expected[windowID],
              let (edge, delta) = Self.draggedEdge(from: expected, to: current) else { return nil }
        var resized = layout
        guard Self.resize(windowID, edge: edge, by: delta, in: &resized) else { return nil }
        let before = Self.frames(of: layout), after = Self.frames(of: resized)
        guard let frame = after[windowID] else { return nil }
        let content = layout.settings.outerGap.inset(layout.area)
        let horizontal = edge == .east || edge == .west
        let percent = Int((100 * (horizontal ? frame.width / content.width : frame.height / content.height)).rounded())
        let own = DropPreview.Area(frame: frame, text: horizontal ? String(localized: "\(percent) % of the width")
                                                                  : String(localized: "\(percent) % of the height"))
        let apps = Dictionary((latest?.windows ?? []).map { ($0.id, $0.app) }, uniquingKeysWith: { first, _ in first })
        let others = DropPreview.changes(from: before, to: after, moved: windowID, apps: apps)?.areas ?? []
        return DropPreview(areas: [own] + others)
    }

    /// Where the layout puts the windows of a space, with the minimum sizes they were found to have (as the placement
    /// does: without them a preview marked other places than the windows then got); a `scroll` row as if its display
    /// had no neighbours
    private static func frames(of layout: SpaceLayout) -> [Int: CGRect] {
        if layout.mode == .scroll {
            return layout.row.frames(in: layout.settings.outerGap.inset(layout.area), gap: layout.settings.innerGap,
                                     screen: layout.area, neighbours: [])
        }
        return layout.tree.solve(in: layout.area, innerGap: layout.settings.innerGap, outerGap: layout.settings.outerGap,
                                 minimums: layout.minimums).frames
    }

    /// The layout with a window that was dragged within its space, not onto another window, moved to where it was let
    /// go (`bsp` and `scroll`): its edges shared with a neighbor follow it (`LayoutTree.shift`, `ScrollLayout.shift`)
    /// and the windows beside it make room. Nil where the window goes back: with `drag_keeps_place` off, in another
    /// mode, with the pointer outside the space, or without a neighbor along the move.
    private static func shifted(_ windowID: Int, to frame: CGRect, pointer: CGPoint, in layout: SpaceLayout) -> SpaceLayout? {
        guard layout.mode == .bsp || layout.mode == .scroll, layout.settings.dragKeepsPlace, layout.area.contains(pointer),
              let expected = layout.expected[windowID] else { return nil }
        var shifted = layout
        let offset = CGVector(dx: frame.minX - expected.minX, dy: frame.minY - expected.minY)
        if layout.mode == .scroll {
            guard shifted.row.shift(windowID, by: offset, in: layout.settings.outerGap.inset(layout.area),
                                    gap: layout.settings.innerGap) else { return nil }
            return shifted
        }
        guard shifted.tree.shift(windowID, by: offset, in: layout.area, innerGap: layout.settings.innerGap,
                                 outerGap: layout.settings.outerGap) else { return nil }
        return shifted
    }

    /// What releasing a docked window the user drags does: back flush at its edge where it is, while it lies at least
    /// half in its strip, or out of the docked zone
    static func dockPreview(of frame: CGRect, edge: ScreenEdge, in area: CGRect, outerGap: EdgeGaps,
                            otherDisplay: Bool = false) -> DropPreview {
        guard DockZone.isInStrip(frame, edge: edge, in: area, outerGap: outerGap) else {
            return DropPreview(area: frame, text: String(localized: "Leaves the reserved area"))
        }
        let docked = DockZone.frame(of: DockZone.Docked(id: 0, edge: edge, frame: frame), in: area, outerGap: outerGap)
        let text: String
        switch (edge, otherDisplay) {
        case (.left, true): text = String(localized: "Docks on the left of this display")
        case (.right, true): text = String(localized: "Docks on the right of this display")
        case (.top, true): text = String(localized: "Docks at the top of this display")
        case (.bottom, true): text = String(localized: "Docks at the bottom of this display")
        case (.left, false): text = String(localized: "Stays docked on the left")
        case (.right, false): text = String(localized: "Stays docked on the right")
        case (.top, false): text = String(localized: "Stays docked at the top")
        case (.bottom, false): text = String(localized: "Stays docked at the bottom")
        }
        return DropPreview(area: docked, text: text)
    }

    /// The mouse button was released: if the user resized the focused window, the split of the edge
    /// they dragged follows; if they moved it onto another managed window, it is inserted by the drop zone;
    /// moved within its space in `bsp`, it keeps the place it was let go at and its neighbors make room (`shifted`);
    /// otherwise it goes back to its place. Only the focused window counts as dragged by the user (the one clicked),
    /// as in AeroSpace: another window that changed resized itself and is simply placed again by the next pass.
    ///
    /// - Parameters:
    ///   - currentFrame: A window's frame now (from the window server)
    ///   - pointer: Where the button was released, in window server coordinates
    ///   - pressed: The managed window the button went down in; without one, the focused window. A quick drag ends
    ///     before the snapshot knows that the press focused the window
    /// The mouse button went down: the arranged windows' sizes now, for the release to tell a drag from a click
    func mousePressed(currentFrame: (Int) -> CGRect?) {
        // A window just moved to another space can still be expected on the one it left: each window once
        sizesAtPress = Dictionary(uniqueKeysWithValues: Set(layouts.values.flatMap(\.expected.keys)).compactMap { id in
            currentFrame(id).map { (id, $0.size) }
        })
    }

    func mouseReleased(currentFrame: (Int) -> CGRect?, pointer: CGPoint? = nil, pressed: Int? = nil) {
        let atPress = sizesAtPress
        sizesAtPress = [:]
        // A drag in Mission Control moved the window elsewhere, it did not resize it
        guard !isPaused else { return }
        let now = ContinuousClock.now
        // The window under the press, the focused one, or one whose edge is at the pointer. A press on the edge between
        // two windows can land in the neighbour, whose resize handle is the other window's: the one of them whose size
        // changed is the dragged one
        let atPointer = pointer.map { point in
            layouts.values.flatMap(\.expected.keys).filter { currentFrame($0)?.insetBy(dx: -Self.resizeHandle, dy: -Self.resizeHandle).contains(point) == true }
        } ?? []
        // A window that left the screen while the button was held (a workspace switch parked it) was not dragged
        let notShown = Set((latest?.windows ?? []).filter { $0.state != .shown }.map(\.id))
        let candidates = ([pressed, latest?.windows.first(where: \.hasFocus)?.id].compactMap { $0 } + atPointer.sorted())
            .filter { !notShown.contains($0) }
        let focused = candidates.first { id in
            guard let actual = currentFrame(id), let expected = layouts.values.lazy.compactMap({ $0.expected[id] }).first else { return false }
            return abs(actual.width - expected.width) > Self.tolerance || abs(actual.height - expected.height) > Self.tolerance
        } ?? candidates.first
        released = focused.map { ($0, now) }
        for (spaceID, layout) in layouts {
            var updated = layout
            for (id, expected) in layout.expected where id == focused {
                if let placed = placedAt[id], now - placed < settleInterval { continue }
                guard let actual = currentFrame(id), !Self.fits(actual, asked: expected) else { continue }
                // A window that had changed its own size before the press was clicked, not resized
                let unchangedSincePress = atPress[id].map {
                    abs(actual.width - $0.width) <= Self.tolerance && abs(actual.height - $0.height) <= Self.tolerance
                } ?? false
                let resized = !unchangedSincePress && (abs(actual.width - expected.width) > Self.tolerance
                    || abs(actual.height - expected.height) > Self.tolerance)
                if resized, layout.mode != .stacked, let (edge, delta) = Self.draggedEdge(from: expected, to: actual) {
                    let followed = Self.resize(id, edge: edge, by: delta, in: &updated)
                    Self.logger.info("space \(spaceID, privacy: .public): window \(id, privacy: .public) resized at its \(edge.rawValue, privacy: .public) edge by \(Int(delta), privacy: .public) points, \(followed ? "kept" : "nothing follows it", privacy: .public)")
                } else if !resized, pointer != nil, let (target, zone) = dropTarget(of: id, frame: actual) {
                    var dropped = updated
                    Self.drop(id, onto: target, zone: zone, in: &dropped)
                    if Self.dropFits(in: dropped) {
                        dropped.beforeDrop = (id, updated.tree)
                        updated = dropped
                        Self.logger.info("space \(spaceID, privacy: .public): window \(id, privacy: .public) dropped onto \(target, privacy: .public) (\(String(describing: zone), privacy: .public))")
                    } else {
                        Self.logger.info("space \(spaceID, privacy: .public): window \(id, privacy: .public) does not fit beside \(target, privacy: .public), back to its place")
                    }
                } else if !resized, let pointer, let shifted = Self.shifted(id, to: actual, pointer: pointer, in: updated) {
                    updated = shifted
                    Self.logger.info("space \(spaceID, privacy: .public): window \(id, privacy: .public) moved within its space, its neighbors make room")
                }
                // Resized or moved: the next pass places it (and its neighbors) from the tree again
                updated.expected[id] = nil
            }
            layouts[spaceID] = updated
        }
        // Always a pass: placing waits while the button is held, and a close button click on an
        // unfocused window is not always reported (AeroSpace refreshes on every release for this)
        schedule()
    }

    /// The least room a dropped window whose minimum size is not known yet is given. Without it a drop into a full
    /// space asked the window to be 0 points wide: the preview marked nothing for it, and it was then left floating
    /// over its neighbours.
    static let smallestDroppedWindow = CGSize(width: 150, height: 100)

    /// Whether every window of a space has room for its known minimum after a drop (`bsp`, `main`). A `scroll` row and
    /// a `stacked` space always have room.
    private static func dropFits(in dropped: SpaceLayout) -> Bool {
        guard dropped.mode != .scroll, dropped.mode != .stacked else { return true }
        return dropped.tree.solve(in: dropped.area, innerGap: dropped.settings.innerGap, outerGap: dropped.settings.outerGap,
                                  minimums: dropped.minimums).overflow.isEmpty
    }

    /// Inserts a dropped window by its zone: exchange with the target, split the target on that side, or go beside a group
    /// (`bsp`)
    private static func drop(_ windowID: Int, onto target: Int, zone: DropZone, in layout: inout SpaceLayout) {
        let known = layout.minimums[windowID] ?? .zero
        layout.minimums[windowID] = CGSize(width: max(known.width, smallestDroppedWindow.width),
                                           height: max(known.height, smallestDroppedWindow.height))
        switch (layout.mode, zone) {
        case (.bsp, .side(let side)):
            layout.tree.warp(windowID, onto: target, side: side, in: layout.area)
            // A window moved to another split changes the arrangement as a window leaving and joining does
            if layout.settings.autoBalance { layout.tree.balance() }
        case (.bsp, .beside(let side, let windows)):
            layout.tree.warp(windowID, beside: windows, side: side)
            if layout.settings.autoBalance { layout.tree.balance() }
        case (.bsp, .swap):
            layout.tree.swap(windowID, target)
        case (.scroll, _):
            layout.row.drop(windowID, onto: target, zone: zone)
        default:
            if let a = layout.order.firstIndex(of: windowID), let b = layout.order.firstIndex(of: target) {
                layout.order.swapAt(a, b)
            }
        }
        // Every window may have a new place
        layout.expected.removeAll()
    }

    /// The edge that moved most between two frames, as a direction and how far it moved outwards.
    static func draggedEdge(from old: CGRect, to new: CGRect) -> (LayoutDirection, CGFloat)? {
        let moves: [(LayoutDirection, CGFloat)] = [
            (.east, new.maxX - old.maxX), (.west, old.minX - new.minX),
            (.south, new.maxY - old.maxY), (.north, old.minY - new.minY)
        ]
        guard let largest = moves.max(by: { abs($0.1) < abs($1.1) }), abs(largest.1) > tolerance else { return nil }
        return largest
    }

    /// Waits until no pass is running or scheduled (for tests).
    func waitUntilIdle() async {
        while running != nil || retryTask != nil || reshapeCheck != nil {
            if let reshapeCheck { await reshapeCheck.value }
            if let retryTask { await retryTask.value }
            if let running { await running.value }
        }
    }

    // MARK: - Passes

    private func schedule() {
        guard running == nil else {
            dirty = true
            return
        }
        running = Task { [weak self] in
            guard let self else { return }
            if self.settle > .zero { try? await Task.sleep(for: self.settle) }
            repeat {
                self.dirty = false
                await self.pass()
            } while self.dirty
            self.running = nil
        }
    }

    private func pass() async {
        guard let snapshot = latest else { return }
        passChange = Responsiveness.shared.takeChange()
        passRestores = restoreAttempt
        restoreAttempt = 0
        notRestored = []
        waitingForAttributes = []
        let windowIDs = Set(snapshot.windows.map(\.id))
        attributes = attributes.filter { windowIDs.contains($0.key) }
        layoutFloating = layoutFloating.filter { windowIDs.contains($0.key) }
        slotRequests = slotRequests.filter { windowIDs.contains($0.key) }
        undocked.formIntersection(windowIDs)
        // A window the window server's list left out for a moment is still in the snapshot (`SpaceStore`)
        dockedFrames = dockedFrames.filter { windowIDs.contains($0.key) }
        dockedPlaces = dockedPlaces.filter { windowIDs.contains($0.key) }
        policy.carryTogglesToTabs(snapshot.windows)
        policy.forgetWindows(except: windowIDs)
        adoptRenumberedSpaces(snapshot)
        noteSpaceChanges(snapshot)

        var newReports: [LayoutReport] = []
        for space in snapshot.spaces {
            let saved = mode(space)
            // A new mode in the file (menu, Settings, an edit, also while TilingBud was off) replaces the one chosen by command
            if let chosen = modeOverrides[Self.modeKey(space)], chosen.fileMode != fileMode(of: space) {
                modeOverrides[Self.modeKey(space)] = nil
                rememberModes()
            }
            savedModes[space.id] = saved
            var mode = modeOverrides[Self.modeKey(space)]?.mode ?? saved
            // A managed space that keeps a saved layout has its mode
            let kept = mode == .off || space.type == .fullscreen ? nil : keptLayout(space)
            if let kept { mode = kept.mode }
            if let last = currentModes[space.id], last != mode { previousModes[space.id] = last }
            currentModes[space.id] = mode
            guard space.type != .fullscreen, mode != .off else {
                layouts[space.id] = nil
                appliedKeptLayouts[space.id] = nil
                continue
            }
            // A hidden space keeps its tree and is arranged when it is shown
            guard space.isVisible, let usable = area(space) else { continue }
            if let kept, appliedKeptLayouts[space.id] != kept {
                await readDocuments(of: snapshot.windows.filter { $0.space == space.id }, for: kept.orderedPlaces)
                layouts[space.id] = arrangement(by: kept, on: space, keepingFreePlaces: true)
                Self.logger.info("space \(space.id, privacy: .public): arranged by the saved layout it keeps")
            }
            appliedKeptLayouts[space.id] = kept
            // Arranged for the first time (at launch) or on another display: its last arrangement there comes back,
            // with the windows still on it
            let key = memoryKey(space)
            if kept == nil, let key, layouts[space.id] == nil || memoryKeys[space.id].map({ $0 != key }) == true,
               var remembered = arrangementMemory.plan(for: key), remembered.mode == mode {
                // Floating the other windows belongs to a saved layout applied on purpose and ends with a restart, as
                // its free places do: nothing on the space would say why a new window floats
                remembered.floatsOthers = false
                layouts[space.id] = arrangement(by: remembered, on: space, keepingFreePlaces: false)
                Self.logger.info("space \(space.id, privacy: .public): last arrangement on this display restored")
            }
            memoryKeys[space.id] = key
            let area = Self.area(usable, without: barRoom(of: space))
            // A swipe moves the row itself; the pass after it places the row exactly
            if swipingSpaces.contains(space.id) {
                newReports += reports.filter { $0.spaceID == space.id }
                continue
            }
            newReports += await arrange(space, mode: mode, in: area, snapshot: snapshot)
            if let key, let layout = layouts[space.id] {
                let plan = plan(of: layout, windows: snapshot.windows, seenTitles: true)
                if !plan.orderedPlaces.isEmpty { arrangementMemory.remember(plan, for: key) }
            }
        }
        // macOS can still hold its arrangement: one more attempt once the windows were quiet again
        if passRestores > 0, !notRestored.isEmpty, passRestores < Self.restoreAttempts {
            lastReshape = .now
            scheduleRestore(attempt: passRestores + 1)
        }
        passRestores = 0
        let managedSpaces = Set(snapshot.spaces.map(\.id))
        layouts = layouts.filter { managedSpaces.contains($0.key) }
        passedWindows = windowIDs
        publishWindowLists(snapshot)
        updateBarStates(snapshot)
        publishMarks()
        scheduleRetryIfWaiting()
        if newReports != reports {
            for report in newReports where !reports.contains(report) {
                Self.logger.info("space \(report.spaceID, privacy: .public): window \(report.windowID, privacy: .public) \(report.reason.logText, privacy: .public), left floating")
            }
            reports = newReports
        }
    }

    /// The departed windows that really left. A window the window server's list left out for a moment is still in the
    /// snapshot (`SpaceStore` keeps it). A window listed elsewhere (another space, minimized, floating) leaves at once;
    /// so does a closed window, unless its app is in front: closing a tab shows the next tab a pass later, which then
    /// takes the place (seen in Finder: the next tab appeared 300 ms after the closed one left), so it keeps its place
    /// for `vanishGrace`. A window back on the space whose app does not describe it yet keeps its place too: while the
    /// display sleeps apps answer no Accessibility calls, and after the wake the windows would join again in another
    /// order. A window the list leaves out for longer than the store keeps it keeps its place while it is on screen.
    // macos-behavior: next-tab-appears-after-closed-tab-left
    // macos-behavior: no-accessibility-while-display-sleeps
    // macos-behavior: window-list-misses-windows
    private func keepingMissingWindows(_ departed: [Int], on space: Space, snapshot: SpaceSnapshot, pids: [Int: Int]) -> [Int] {
        let listed = Set(snapshot.windows.map(\.id))
        let front = frontmostApp()
        let now = ContinuousClock.now
        var kept: [Int] = []
        let undescribed = departed.filter { waitingForAttributes.contains($0) }
        if !undescribed.isEmpty {
            Self.logger.info("space \(space.id, privacy: .public): \(undescribed, privacy: .public) not described yet, keeping their places")
        }
        let shown = departed.filter { !listed.contains($0) && !undescribed.contains($0) && isOnScreen($0) }
        if !shown.isEmpty {
            Self.logger.info("space \(space.id, privacy: .public): \(shown, privacy: .public) missing from the window list but on screen, keeping their places")
            scheduleMissingCheck()
        }
        let leaving = departed.filter { !undescribed.contains($0) && !shown.contains($0) }.filter { id in
            let mayBeClosedTab = front != nil && pids[id] == front
            guard !listed.contains(id), mayBeClosedTab else {
                missingSince[id] = nil
                return true
            }
            let since = missingSince[id] ?? now
            if now - since >= vanishGrace {
                missingSince[id] = nil
                return true
            }
            missingSince[id] = since
            kept.append(id)
            return false
        }
        if !kept.isEmpty {
            Self.logger.info("space \(space.id, privacy: .public): \(kept, privacy: .public) closed in the app in front, keeping their places for its next tab")
            scheduleMissingCheck()
        }
        return leaving
    }

    private func scheduleMissingCheck() {
        guard missingCheck == nil else { return }
        missingCheck = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.vanishGrace)
            self.missingCheck = nil
            self.requestSnapshot()
        }
    }

    /// Lists the windows of every space (`SpaceWindowList`): the snapshot's windows of the space, the arranged ones in
    /// the layout's order, then the others by arrival. On a shown arranged space a window the layout's pass has not
    /// placed yet (new, waiting for its Accessibility description or for its place) is undecided.
    private func publishWindowLists(_ snapshot: SpaceSnapshot) {
        noteArrivals(snapshot)
        let pending = arriving.union(waitingForAttributes)
        var lists: [Int: SpaceWindowList] = [:]
        for space in snapshot.spaces where space.type != .fullscreen {
            let members = snapshot.windows(forSpace: space.id)
            let memberIDs = Set(members.map(\.id))
            let arranged = (layouts[space.id]?.windowIDs ?? []).filter(memberIDs.contains)
            let decides = space.isVisible && mode(of: space) != .off
            let others = members
                .filter { !arranged.contains($0.id) }
                .sorted { (arrivals[$0.id]?.rank ?? .max, $0.id) < (arrivals[$1.id]?.rank ?? .max, $1.id) }
                .map { window in
                    let undecided = decides && window.isVisible && !window.isSticky
                        && (pending.contains(window.id) || !passedWindows.contains(window.id))
                    return SpaceWindowList.Entry(id: window.id, role: undecided ? .undecided : .floating)
                }
            lists[space.id] = SpaceWindowList(entries: arranged.map { .init(id: $0, role: .arranged) } + others)
        }
        if lists != windowLists { windowLists = lists }
    }

    /// Gives every window that is new on its space the next rank; windows of one pass in the order of their IDs, which
    /// is the order they were opened in
    private func noteArrivals(_ snapshot: SpaceSnapshot) {
        let present = Set(snapshot.windows.map(\.id))
        arrivals = arrivals.filter { present.contains($0.key) }
        for window in snapshot.windows.sorted(by: { $0.id < $1.id }) {
            let space = window.isSticky ? -1 : window.space
            guard arrivals[window.id]?.space != space else { continue }
            arrivals[window.id] = (space, nextArrival)
            nextArrival += 1
        }
    }

    /// Mode and order of every space for its control bar, hidden ones included: a bar lives on its space and slides
    /// with it
    private func updateBarStates(_ snapshot: SpaceSnapshot) {
        var states: [Int: SpaceBarState] = [:]
        for space in snapshot.spaces where space.type != .fullscreen {
            let layout = layouts[space.id]
            let mode = currentModes[space.id] ?? .off
            let saved = savedModes[space.id].flatMap { $0 == mode ? nil : $0 }
            states[space.id] = SpaceBarState(mode: mode, saved: saved,
                                             hasStacks: layout.map {
                                                 ($0.mode == .bsp && !$0.stacks.isEmpty) || ($0.mode == .scroll && $0.row.columns.contains(where: \.tabbed))
                                             } ?? false)
        }
        if states != barStates { barStates = states }
    }

    /// New windows often have no Accessibility description right after they appear, and a window that changed space
    /// waits one pass; nothing may change afterwards that would start another pass (a window dragged to the other
    /// display stayed floating until the user clicked there): pass again a few times.
    private func scheduleRetryIfWaiting() {
        guard !waitingForAttributes.isEmpty || !arriving.isEmpty else {
            retries = 0
            return
        }
        guard retries < Self.retryLimit, retryTask == nil else { return }
        retries += 1
        retryTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.retryInterval)
            self.retryTask = nil
            self.schedule()
        }
    }

    /// Why the windows of an app float that refused Accessibility at the last check; nil for an app that answers
    func refusal(of pid: Int) -> AccessibilityRefusal? {
        guard refusingApps.contains(pid) else { return nil }
        return controlLimitedToSomeApps() ? .notAllowed : .refuses
    }

    /// The apps among these windows' apps that refuse Accessibility now, one per app, ordered by name; an app without
    /// a window here is left out
    func refusingAppList(in windows: [Window]) -> [RefusingApp] {
        var names: [Int: String] = [:]
        for window in windows where names[window.pid] == nil { names[window.pid] = window.app }
        return names.compactMap { pid, name in refusal(of: pid).map { RefusingApp(pid: pid, name: name, refusal: $0) } }
            .sorted { first, second in
                let order = first.name.localizedStandardCompare(second.name)
                return order == .orderedSame ? first.pid < second.pid : order == .orderedAscending
            }
    }

    private func refusedRecently(_ pid: Int) -> Bool {
        guard refusingApps.contains(pid), let checked = refusalChecked[pid] else { return false }
        return checked.duration(to: .now) < Self.refusalRecheck
    }

    /// Asks the apps whose windows gave no description whether they refuse Accessibility altogether, so their windows
    /// are not asked again on every pass; an app that answered for some window is taken off the list. Returns the
    /// refusing ones among `pids`.
    private func checkRefusals(of pids: Set<Int>, answered: Set<Int>) async -> Set<Int> {
        var refusing: Set<Int> = []
        for pid in pids where await refusesAccessibility(pid) {
            refusing.insert(pid)
            refusalChecked[pid] = .now
            if refusingApps.insert(pid).inserted, let refusal = refusal(of: pid) {
                Self.logger.info("pid \(pid, privacy: .public): \(refusal.logText, privacy: .public), its windows float until it answers")
            }
        }
        for pid in answered.subtracting(refusing) where refusingApps.remove(pid) != nil {
            refusalChecked[pid] = nil
        }
        return refusing
    }

    /// Places the docked windows on a space at their edge, once, and returns the area left for the tiled windows. A
    /// docked window the user drags away from its edge is no longer docked until it closes, and its strip is released.
    private func arrangeDocked(on space: Space, in area: CGRect, settings: LayoutSettings, snapshot: SpaceSnapshot) async -> CGRect {
        // While the button is held the drag is not over; in Mission Control windows are dragged elsewhere
        let canPlace = !isPaused && !isMouseDown()
        let now = ContinuousClock.now
        var docked: [DockZone.Docked] = []
        var toPlace: [Int: CGRect] = [:]
        for window in snapshot.windows where window.isVisible {
            // A window on all spaces is docked on the display it is on now: dragged to another display, the snapshot
            // still had it on this one, which then undocked it
            let frame = currentFrame(window.id) ?? window.cgFrame
            // The display decides: a window let go on another display is on its old space in the snapshot for a moment
            guard area.intersects(frame), window.isSticky || window.space == space.id,
                  let edge = dockEdge(window, attributes[window.id]) else { continue }
            dockedPlaces[window.id] = (edge, area, settings.outerGap)
            if undocked.contains(window.id) {
                // Dragged back into its strip by the user: docked again
                guard canPlace, window.id == releasedWindow,
                      DockZone.isInStrip(frame, edge: edge, in: area, outerGap: settings.outerGap) else { continue }
                undocked.remove(window.id)
                Self.logger.info("space \(space.id, privacy: .public): window \(window.id, privacy: .public) dragged into its strip, docked again")
            }
            var movedAway = false
            if let placed = dockedFrames[window.id] {
                let settling = placedAt[window.id].map { now - $0 < settleInterval } ?? false
                movedAway = canPlace && !settling
                    && !DockZone.isAtEdge(frame, edge: edge, in: area, outerGap: settings.outerGap, tolerance: Self.tolerance)
                // Only the user's drag out of the strip undocks; dragged along the edge it snaps back there, and moved
                // by macOS's own tiling or by the app it goes back to its edge
                let dragged = window.id == releasedWindow
                if movedAway, dragged, !DockZone.isInStrip(frame, edge: edge, in: area, outerGap: settings.outerGap) {
                    undocked.insert(window.id)
                    dockedFrames[window.id] = nil
                    Self.logger.info("space \(space.id, privacy: .public): window \(window.id, privacy: .public) dragged away from its edge, no longer docked")
                    continue
                }
                if !movedAway { docked.append(DockZone.Docked(id: window.id, edge: edge, frame: settling ? placed : frame)) }
            }
            if canPlace, dockedFrames[window.id] == nil || movedAway {
                // Back at its edge: dragged by the user where it was let go, else with the size it had there, not the
                // size macOS or the app gave it
                let size = movedAway && window.id != releasedWindow ? dockedFrames[window.id] ?? frame : frame
                let target = DockZone.frame(of: DockZone.Docked(id: window.id, edge: edge, frame: size), in: area,
                                            outerGap: settings.outerGap)
                toPlace[window.id] = target
                docked.append(DockZone.Docked(id: window.id, edge: edge, frame: target))
            }
        }
        let listed = Set(snapshot.windows.map(\.id))
        for (id, frame) in dockedFrames where !listed.contains(id) {
            guard let place = dockedPlaces[id], place.area == area else { continue }
            docked.append(DockZone.Docked(id: id, edge: place.edge, frame: frame))
        }
        if !toPlace.isEmpty {
            Self.logger.info("space \(space.id, privacy: .public): docking \(toPlace.keys.sorted(), privacy: .public)")
            // Marked before: the windows report the move while it happens
            for id in toPlace.keys { placedAt[id] = .now }
            let results = (try? await place(toPlace)) ?? [:]
            for (id, frame) in toPlace {
                if passRestores > 0 { restores[id, default: []].append(.now) }
                if case .placed(let result)? = results[id], let actual = result.actual, passRestores == 0 || Self.isClose(actual, frame) {
                    dockedFrames[id] = actual
                } else if passRestores > 0 {
                    // Put back while macOS still held its arrangement: the place at the edge stays the target
                    dockedFrames[id] = frame
                    notRestored.insert(id)
                } else {
                    dockedFrames[id] = frame
                }
                placedAt[id] = .now
            }
        }
        return DockZone.remainingArea(of: area, docked: docked, mode: settings.dockZone, reservedEdges: settings.dockEdges,
                                      size: settings.dockSize, outerGap: settings.outerGap)
    }

    /// A window that changed space waits one pass before it joins its new space.
    private func noteSpaceChanges(_ snapshot: SpaceSnapshot) {
        var current: [Int: Int] = [:]
        var stillArriving: Set<Int> = []
        for window in snapshot.windows {
            current[window.id] = window.space
            if let before = lastSpace[window.id], before != window.space, !arriving.contains(window.id) {
                stillArriving.insert(window.id)
            }
        }
        arriving = stillArriving
        lastSpace = current
    }

    /// A space whose ID changed (macOS gives the spaces of a display new IDs after a logout or when the display comes
    /// back) keeps its arrangement: it is found by its stable identifier
    private func adoptRenumberedSpaces(_ snapshot: SpaceSnapshot) {
        let present = Set(snapshot.spaces.map(\.id))
        for space in snapshot.spaces where layouts[space.id] == nil {
            guard let stableID = space.stableID,
                  let oldID = stableIDs.first(where: { $0.value == stableID && !present.contains($0.key) })?.key,
                  let layout = layouts.removeValue(forKey: oldID) else { continue }
            layouts[space.id] = layout
            // Its windows did not move: they are on the same space under its new ID
            lastSpace = lastSpace.mapValues { $0 == oldID ? space.id : $0 }
            for map in [\LayoutManager.currentModes, \.savedModes, \.previousModes] {
                if let mode = self[keyPath: map].removeValue(forKey: oldID) { self[keyPath: map][space.id] = mode }
            }
        }
        stableIDs = Dictionary(snapshot.spaces.compactMap { space in space.stableID.map { (space.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
    }

    /// The options configured for a space: those of its display, with the gaps of its layout
    private func configuredSettings(of space: Space) -> LayoutSettings {
        (settingsOfSpace?(space) ?? settings).withGaps(of: mode(of: space))
    }

    /// Where a window taken out of the layout of its space lies: the grid when given, else `float_position` on the
    /// space's display; nil where it stays. The one place that decides it, for commands and the saved layouts' strangers.
    func floatingFrame(for window: Window, grid: FloatingPlacement.Grid?, last: CGRect?, in area: CGRect) -> CGRect? {
        let position = latest?.spaces.first(where: { $0.id == window.space }).map(configuredSettings(of:))?.floatPosition
            ?? settings.floatPosition
        return Self.floatingFrame(position: position, grid: grid, last: last, in: area)
    }

    /// Where a window lies for a `float_position`: the grid when given; the middle half for `center` and for `last`
    /// without a frame it floated at before; nil for `stay`
    nonisolated static func floatingFrame(position: FloatPosition, grid: FloatingPlacement.Grid?, last: CGRect?, in area: CGRect) -> CGRect? {
        switch (grid, position) {
        case (let grid?, _): return grid.frame(in: area)
        case (nil, .stay): return nil
        case (nil, .last): return last ?? FloatingPlacement.Grid.middleHalf.frame(in: area)
        case (nil, .center): return FloatingPlacement.Grid.middleHalf.frame(in: area)
        }
    }

    /// The values a space is arranged with: the configured ones, with the gaps the space was given by command
    private func effectiveSettings(of space: Space) -> LayoutSettings {
        var settings = configuredSettings(of: space)
        if let layout = layouts[space.id] {
            if let inner = layout.innerGapOverride { settings.innerGap = inner }
            if let outer = layout.outerGapOverride { settings.outerGap = outer }
            if layout.gapsOff {
                settings.innerGap = 0
                settings.outerGap = .zero
            }
        }
        return settings
    }

    /// The gaps a space has: set by command or configured, and whether they are off for the moment
    func gaps(of space: Space) -> (inner: CGFloat, outer: EdgeGaps, off: Bool) {
        let configured = configuredSettings(of: space)
        let layout = layouts[space.id]
        return (layout?.innerGapOverride ?? configured.innerGap, layout?.outerGapOverride ?? configured.outerGap, layout?.gapsOff ?? false)
    }

    /// The distance of the windows to the edges of a space: the outer gap of its layout.
    /// The control bar keeps the same distance to its edge.
    func outerGap(of space: Space) -> EdgeGaps {
        effectiveSettings(of: space).outerGap
    }

    /// Whether windows joining or leaving a space give its windows equal areas again (`auto_balance`)
    func autoBalances(_ space: Space) -> Bool {
        effectiveSettings(of: space).autoBalance
    }

    /// The room a docked control bar takes from the windows: the bar and its distance to the edge (the outer gap), then
    /// the inner gap to the windows. The arrangement keeps the outer gap at every edge of the area it gets, so the room
    /// counts the inner gap in place of it.
    private func barRoom(of space: Space) -> (edge: ScreenEdge, points: CGFloat)? {
        guard let bar = barReservation(space) else { return nil }
        return (bar.edge, bar.points + effectiveSettings(of: space).innerGap - outerGap(of: space)[bar.edge])
    }

    /// Scrolls a `scroll` row to the focused window (a new window has the focus already when it is reported), or to the
    /// window that arrived last while none of the row has had it, when the focus moved to another window or windows
    /// joined or left; a row the user scrolled stays while nothing of that changes
    private static func reveal(in layout: inout SpaceLayout, arrived: Int?, changed: Bool) {
        guard let target = layout.lastFocused ?? arrived, changed || target != layout.revealed,
              let column = layout.row.column(of: target) else { return }
        layout.row.reveal(column, in: layout.settings.outerGap.inset(layout.area), gap: layout.settings.innerGap,
                          mode: layout.settings.scrollReveal)
        layout.revealed = target
    }

    /// Where the windows of the `scroll` spaces go when TilingBud quits: every one fully in view, since a column out of
    /// view would otherwise stay at the screen edge with only a strip showing
    func framesInView() -> [Int: CGRect] {
        var frames: [Int: CGRect] = [:]
        for layout in layouts.values where layout.mode == .scroll {
            let content = layout.settings.outerGap.inset(layout.area)
            for (id, frame) in layout.expected {
                let inView = CGRect(x: max(content.minX, min(frame.minX, content.maxX - frame.width)),
                                    y: max(content.minY, min(frame.minY, content.maxY - frame.height)),
                                    width: frame.width, height: frame.height)
                if inView != frame { frames[id] = inView }
            }
        }
        return frames
    }

    /// Puts every window of the `scroll` spaces in view (`framesInView`), for quitting
    func putInView() async {
        let frames = framesInView()
        guard !frames.isEmpty else { return }
        _ = try? await place(frames)
    }

    private func arrange(_ space: Space, mode: LayoutMode, in usableArea: CGRect, snapshot: SpaceSnapshot) async -> [LayoutReport] {
        // The values of the space's display; the stored layout keeps them for the mouse release and the stack bar
        let settings = effectiveSettings(of: space)
        let candidates = snapshot.windows.filter {
            $0.space == space.id && $0.isVisible && !$0.isSticky && !arriving.contains($0.id)
        }
        // Windows on all spaces are not arranged, but the bar lists them as floating, which needs their subrole
        let onAllSpaces = snapshot.windows.filter { $0.space == space.id && $0.isVisible && $0.isSticky }
        let unknown = (candidates + onAllSpaces).filter { attributes[$0.id] == nil && !refusedRecently($0.pid) }
        if !unknown.isEmpty {
            // Only answers with a subrole are kept: a window that does not report one yet is asked again
            for (id, read) in await readAttributes(unknown) where read.subrole != nil {
                attributes[id] = read
            }
            let missing = unknown.filter { attributes[$0.id] == nil }
            let refusing = await checkRefusals(of: Set(missing.map(\.pid)), answered: Set(unknown.map(\.pid)))
            let waiting = missing.filter { !refusing.contains($0.pid) }.map(\.id)
            if !waiting.isEmpty {
                Self.logger.info("space \(space.id, privacy: .public): \(waiting, privacy: .public) without accessibility description yet, asking again")
            }
            waitingForAttributes.formUnion(waiting)
        }
        // `stacked` overlaps its windows by design and ignores the docked zone
        let area = mode == .stacked
            ? usableArea
            : await arrangeDocked(on: space, in: usableArea, settings: settings, snapshot: snapshot)
        let arranging = layouts[space.id].flatMap { $0.mode == mode ? $0 : nil }
        let managed = NativeManager.readingOrder(candidates.filter { window in
            guard let known = attributes[window.id] else { return false }
            return layoutFloating[window.id] == nil && !policy.isFloating(window, attributes: known)
                && arranging?.leavesFloating(window, wantsPlace: slotRequests[window.id] != nil) != true
        })

        var layout = layouts[space.id] ?? SpaceLayout(mode: mode)
        // Another mode keeps the windows' order: the main window of `main`, the first window of `bsp` and the first
        // of the stack are the same window. A space arranged for the first time takes the reading order.
        var carriedOrder: [Int] = []
        if layout.mode != mode {
            carriedOrder = layout.windowIDs
            layout = SpaceLayout(mode: mode)
        }
        if layout.area != area || layout.settings != settings {
            layout.area = area
            layout.settings = settings
            layout.expected.removeAll()
        }
        let managedIDs = Set(managed.map(\.id))
        let known = Set(layout.windowIDs)
        var departed = layout.windowIDs.filter { !managedIDs.contains($0) }
        var arrived = managed.filter { !known.contains($0.id) }
        // macOS tabs are windows of their own and only the selected one is on screen: selecting another tab or closing
        // one makes a window of the same app appear where another one left. It takes that place; nothing is split.
        for old in departed {
            guard let place = layout.expected[old], let pid = layout.pids[old],
                  let index = arrived.firstIndex(where: { $0.pid == pid && Self.isClose($0.cgFrame, place) }) else { continue }
            let tab = arrived.remove(at: index)
            layout.replace(old, with: tab.id, pid: pid)
            departed.removeAll { $0 == old }
            Self.logger.info("space \(space.id, privacy: .public): window \(tab.id, privacy: .public) took the place of \(old, privacy: .public) (tab)")
        }
        // A new tab is listed with exactly the place of the window it opened in, while the tab it hides stays listed
        // for a moment (seen in Finder). It takes that place at once; the hidden tab is not arranged while listed.
        // macos-behavior: new-tab-listed-over-its-window
        let listed = Set(candidates.map(\.id))
        for old in layout.windowIDs where listed.contains(old) {
            guard let pid = layout.pids[old], let place = layout.expected[old],
                  let index = arrived.firstIndex(where: { $0.pid == pid && Self.isClose($0.cgFrame, place) }) else { continue }
            let tab = arrived.remove(at: index)
            layout.replace(old, with: tab.id, pid: pid)
            layout.tabsBehind[old] = tab.id
            Self.logger.info("space \(space.id, privacy: .public): window \(tab.id, privacy: .public) opened as a tab over \(old, privacy: .public)")
        }
        layout.tabsBehind = layout.tabsBehind.filter { listed.contains($0.key) }
        arrived.removeAll { layout.tabsBehind[$0.id].map(layout.windowIDs.contains) == true }
        departed = keepingMissingWindows(departed, on: space, snapshot: snapshot, pids: layout.pids)
        for id in managedIDs { missingSince[id] = nil }
        if !carriedOrder.isEmpty {
            // Windows of the old order first, in it; the others after them in reading order
            arrived = arrived.enumerated().sorted { a, b in
                (carriedOrder.firstIndex(of: a.element.id) ?? Int.max, a.offset) < (carriedOrder.firstIndex(of: b.element.id) ?? Int.max, b.offset)
            }.map(\.element)
        }
        // A window that left but is still on the space floats now (also on all spaces): its place is kept for when it
        // comes back
        let onSpace = Set((candidates + onAllSpaces).map(\.id))
        for id in departed where onSpace.contains(id) {
            if mode == .bsp, let slot = layout.tree.slot(of: id) { layout.slots[id] = .tree(slot) }
            if mode == .scroll, let index = layout.row.column(of: id) { layout.slots[id] = .column(index) }
            if mode != .bsp, mode != .scroll, let index = layout.order.firstIndex(of: id) { layout.slots[id] = .order(index) }
        }
        layout.slots = layout.slots.filter { onSpace.contains($0.key) }
        for id in departed {
            freePlace(of: id, in: &layout)
            layout.forget(id)
        }
        if layout.freePlaces.values.contains(where: \.match.opensDocument) {
            await readDocuments(of: managed.filter { !layout.placedWindows.contains($0.id) }, for: layout.freePlaces.values.map(\.match))
        }
        fillFreePlaces(in: &layout, from: managed, arrived: &arrived, space: space)
        let parking = park(in: &layout, arrived: &arrived, snapshot: snapshot, space: space)
        if mode != .bsp { layout.preselection = nil }
        if mode == .stacked || mode == .scroll { layout.zoom = nil }
        switch mode {
        case .bsp:
            layout.tree.splitWidthMultiplier = settings.splitWidthMultiplier
            if layout.tree.isEmpty && !arrived.isEmpty {
                // First arrangement of the space: keep the order the windows already have
                layout.tree = LayoutTree(balanced: arrived.map(\.id), in: area, splitWidthMultiplier: settings.splitWidthMultiplier)
            } else {
                for window in arrived {
                    if settings.tilePosition == .previous, case .tree(let slot)? = layout.slots.removeValue(forKey: window.id),
                       layout.tree.restore(window.id, to: slot, in: area) {
                        continue
                    }
                    // The first new window goes where the user preselected; the others split the neighbor of the
                    // window the user works in that was used longest ago, on the side next to it, so the window in use
                    // keeps its size
                    let preselected = layout.preselection
                    layout.preselection = nil
                    let frames = layout.tree.solve(in: area, innerGap: 0, outerGap: 0).frames
                    let target = preselected?.window
                        ?? InsertionTarget.window(toSplitBeside: layout.lastFocused, frames: frames, recency: focusOrder())
                    layout.tree.insert(window.id, near: target, placement: settings.newWindowPlacement,
                                       ratio: settings.splitRatio, side: preselected?.side,
                                       toward: preselected == nil ? layout.lastFocused : nil, in: area)
                }
            }
            // A saved layout keeps its ratios while its windows leave and come back (Cmd-H, minimize, close)
            if settings.autoBalance && layout.keptPlaces.isEmpty && (!departed.isEmpty || !arrived.isEmpty) { layout.tree.balance() }
        case .scroll:
            // A new window gets a column right of the focused one; one that floated goes back to its column's index
            for window in arrived {
                if settings.tilePosition == .previous, case .column(let index)? = layout.slots.removeValue(forKey: window.id) {
                    layout.row.insert(window.id, after: index - 1, width: settings.scrollWidth)
                } else {
                    layout.row.insert(window.id, after: layout.lastFocused.flatMap(layout.row.column(of:)), width: settings.scrollWidth)
                }
            }
        case .main, .stacked, .off:
            // New windows join the end: the secondary area of `main`, the back of `stacked`; one that floated goes back
            // to its index
            for window in arrived {
                if settings.tilePosition == .previous, case .order(let index)? = layout.slots.removeValue(forKey: window.id) {
                    layout.order.insert(window.id, at: min(index, layout.order.count))
                } else {
                    layout.order.append(window.id)
                }
            }
        }
        for window in managed { layout.pids[window.id] = window.pid }
        if mode == .main {
            layout.tree = LayoutTree(main: layout.order, count: layout.mainCount ?? settings.mainCount,
                                     ratio: layout.mainRatio ?? settings.mainRatio, position: settings.mainPosition, in: area)
        }
        if let focused = snapshot.windows.first(where: \.hasFocus)?.id, layout.windowIDs.contains(focused) {
            layout.lastFocused = focused
        }
        if mode == .scroll {
            Self.reveal(in: &layout, arrived: arrived.last?.id, changed: !departed.isEmpty || !arrived.isEmpty)
        }
        if !departed.isEmpty || !arrived.isEmpty {
            Self.logger.info("space \(space.id, privacy: .public): joined \(arrived.map(\.id), privacy: .public), left \(departed, privacy: .public)")
        }

        var reports: [LayoutReport] = []
        /// Whether the windows took their places (or there was nothing to place) before the passes ran out
        var settled = false
        /// Whether a drop was undone in this pass: its windows go back in the next pass if this one runs out
        var undone = false
        // A window that took a larger size is asked once more; a corrective pass follows a learned minimum; a window that
        // comes closer to its place with every placement is asked again while it does
        var passes = 0
        var passLimit = 3
        while passes < passLimit {
            passes += 1
            var solution: LayoutSolution
            switch mode {
            case .stacked:
                solution = StackedLayout.solve(layout.order, in: area, margin: settings.outerGap, bar: settings.stackBar,
                                               gap: settings.innerGap, minimums: layout.minimums)
            case .scroll:
                let display = displayEdges(space) ?? DisplayEdges(screen: area, neighbours: [])
                solution = LayoutSolution(frames: layout.row.frames(in: settings.outerGap.inset(area), gap: settings.innerGap,
                                                                    screen: display.screen, neighbours: display.neighbours),
                                          overflow: [])
            case .off, .bsp, .main:
                solution = layout.tree.solve(in: area, innerGap: settings.innerGap, outerGap: settings.outerGap,
                                             minimums: layout.minimums)
            }
            if let undo = layout.beforeDrop, !solution.overflow.isEmpty {
                Self.logger.info("space \(space.id, privacy: .public): window \(undo.window, privacy: .public) does not fit where it was dropped, back to its place")
                layout.tree = undo.tree
                layout.beforeDrop = nil
                undone = true
                continue
            }
            reports = solution.overflow.map { LayoutReport(windowID: $0, spaceID: space.id, reason: .doesNotFit) }
            // A zoomed window covers more than its place; the tree and the other windows stay as they are
            if let zoom = layout.zoom, solution.frames[zoom.window] != nil {
                solution.frames[zoom.window] = zoom.fullscreen
                    ? settings.outerGap.inset(area)
                    : layout.tree.parentArea(of: zoom.window, in: area, innerGap: settings.innerGap, outerGap: settings.outerGap)
                        ?? solution.frames[zoom.window]
            }
            // The windows of a stack share the frame of their cell
            for (cell, behind) in layout.stacks {
                guard let frame = solution.frames[cell] else { continue }
                for id in behind { solution.frames[id] = frame }
            }
            guard !isPaused else { break }
            // The user is dragging: the mouse release decides what the drag meant
            guard !isMouseDown() else {
                Self.logger.info("space \(space.id, privacy: .public): mouse button held, placing later")
                break
            }
            let now = ContinuousClock.now
            let changed = solution.frames.filter { id, frame in
                // A new place in the tree: always
                guard let expected = layout.expected[id], Self.isClose(expected, frame) else { return true }
                // Same place, but the window is elsewhere (it resized itself back): unless it was
                // placed a moment ago and its app is still settling
                if let placed = placedAt[id], now - placed < settleInterval { return false }
                guard let actual = currentFrame(id) else { return false }
                return !Self.fits(actual, asked: frame)
            }
            guard !changed.isEmpty else {
                settled = true
                break
            }
            Self.logger.info("space \(space.id, privacy: .public): placing \(changed.keys.sorted(), privacy: .public)")
            let results: [Int: PlacementResult]
            let started = ContinuousClock.now
            // Marked before: the windows report the move while it happens, which is not a reshape by someone else
            for id in changed.keys { placedAt[id] = started }
            do {
                results = try await place(changed)
                let took = ContinuousClock.now - started
                Responsiveness.shared.record(took, for: .placement)
                if took > Self.slowPlacement {
                    Self.logger.info("space \(space.id, privacy: .public): placing took \(took.formatted(.units(allowed: [.milliseconds])), privacy: .public)")
                }
            } catch {
                Self.logger.error("space \(space.id, privacy: .public): placing \(changed.count, privacy: .public) windows failed: \(error.localizedDescription, privacy: .public)")
                results = [:]
            }
            var learnedMinimum = false
            var askAgain = false
            var progressed = false
            for (id, frame) in changed {
                layout.expected[id] = frame
                placedAt[id] = .now
                guard case .placed(let result)? = results[id], let actual = result.actual else {
                    Self.logger.info("space \(space.id, privacy: .public): window \(id, privacy: .public) not placed: \(String(describing: results[id] ?? .unreachable), privacy: .public)")
                    layout.expected[id] = nil
                    continue
                }
                if passRestores > 0 { restores[id, default: []].append(.now) }
                if Self.fits(actual, asked: frame) {
                    layout.deviations[id] = nil
                    layout.refusals[id] = nil
                    continue
                }
                // Put back after a reshape: macOS may still hold its arrangement, which says nothing about the
                // window's minimum size or whether it keeps resizing itself
                if passRestores > 0 {
                    notRestored.insert(id)
                    continue
                }
                Self.logger.info("space \(space.id, privacy: .public): window \(id, privacy: .public) asked for \(String(describing: frame), privacy: .public), took \(String(describing: actual), privacy: .public)")
                // Closer to its place than at the last placement for the same request: the window gets there in steps
                // (Word after a zoom), which is no resizing of its own
                // macos-behavior: window-resizes-in-steps
                if let last = layout.refusals[id], Self.isSame(last.asked, frame.size),
                   Self.distance(actual.size, frame.size) < Self.distance(last.taken, frame.size) - Self.gridRounding {
                    layout.deviations[id] = nil
                    layout.refusals[id] = (asked: frame.size, taken: actual.size)
                    layout.expected[id] = actual
                    askAgain = true
                    progressed = true
                    continue
                }
                layout.deviations[id, default: 0] += 1
                // Much larger than asked along an axis, twice in a row for the same request: the window has a minimum
                // size there. A first refusal is asked again; a few points more is its content grid, no minimum
                let refusal = (asked: frame.size, taken: actual.size)
                let repeated = layout.refusals[id].map { Self.isSame($0.asked, refusal.asked) && Self.isSame($0.taken, refusal.taken) } ?? false
                let refusesWidth = actual.width > frame.width + Self.gridRounding
                let refusesHeight = actual.height > frame.height + Self.gridRounding
                // Smaller than asked along an axis, twice for the same request: the window cannot grow to its place
                // (a maximum or fixed size). Asking again cannot change that, so it floats now instead of after
                // `deviationLimit` passes, while the other windows make room and move back each time
                let staysSmaller = actual.width < frame.width - Self.gridRounding || actual.height < frame.height - Self.gridRounding
                if staysSmaller && repeated {
                    layout.refusals[id] = nil
                    layoutFloating[id] = .fixedSize
                    layout.forget(id)
                    reports.append(LayoutReport(windowID: id, spaceID: space.id, reason: .fixedSize))
                    continue
                }
                if staysSmaller && !refusesWidth && !refusesHeight {
                    layout.refusals[id] = refusal
                    askAgain = true
                } else if (refusesWidth || refusesHeight) && !repeated {
                    layout.refusals[id] = refusal
                    askAgain = true
                } else if repeated {
                    layout.refusals[id] = nil
                    let minimum = CGSize(width: refusesWidth ? actual.width : layout.minimums[id]?.width ?? 0,
                                         height: refusesHeight ? actual.height : layout.minimums[id]?.height ?? 0)
                    if minimum != (layout.minimums[id] ?? .zero) {
                        layout.minimums[id] = minimum
                        learnedMinimum = true
                    }
                }
                layout.expected[id] = actual
            }
            // A window that never keeps its frame floats instead of being chased forever
            for (id, count) in layout.deviations where count >= Self.deviationLimit {
                layoutFloating[id] = .keepsResizing
                layout.forget(id)
                reports.append(LayoutReport(windowID: id, spaceID: space.id, reason: .keepsResizing))
            }
            if progressed { passLimit = min(passLimit + 1, Self.progressPassLimit) }
            guard learnedMinimum || askAgain else {
                settled = true
                break
            }
        }
        // A drop is judged once the windows took their places: the minimum sizes it runs into are learned one window
        // after another, which may take more passes than one
        if settled {
            layout.beforeDrop = nil
        } else if layout.beforeDrop != nil || undone, !isPaused, !isMouseDown() {
            schedule()
        }
        await placeStrangers(candidates, on: space, in: area, layout: &layout)
        if !arrived.isEmpty, let change = passChange {
            Responsiveness.shared.record(.now - change, for: .newWindow)
        }
        layouts[space.id] = layout
        // Windows floated earlier for resizing themselves stay listed while they are on the space
        let reported = Set(reports.map(\.windowID))
        let stillFloating = candidates.filter { layoutFloating[$0.id] != nil && !reported.contains($0.id) }
        for id in parking { await minimize(id) }
        return reports + stillFloating.map { LayoutReport(windowID: $0.id, spaceID: space.id, reason: layoutFloating[$0.id] ?? .keepsResizing) }
    }

    /// A managed window that matches a free place takes it: one that just arrived, or one already arranged whose title
    /// now matches; of several, the one focused last
    private func fillFreePlaces(in layout: inout SpaceLayout, from managed: [Window], arrived: inout [Window], space: Space) {
        guard !layout.freePlaces.isEmpty else { return }
        let rank = Dictionary(focusOrder().enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let waiting = managed.filter { !layout.placedWindows.contains($0.id) }
            .sorted { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
        // A window a rule sends to a place takes it first, whatever it matches
        var pairs: [(freeID: Int, window: Window)] = []
        for window in waiting {
            guard let wanted = slotRequests[window.id],
                  let freeID = layout.freePlaceIDs.first(where: { layout.freePlaces[$0]?.answers(wanted) == true }) else { continue }
            pairs.append((freeID, window))
            slotRequests[window.id] = nil
        }
        // A window of an app that is opened for a place takes that place, whatever its title shows yet: a new Finder
        // window shows another folder, a new browser window its start page, a new editor window its project only later
        for window in waiting where !pairs.contains(where: { $0.window.id == window.id }) {
            let candidate = candidate(window)
            guard let index = openingFor[space.id]?.firstIndex(where: { place in
                      var anyTitle = place
                      anyTitle.title = nil
                      anyTitle.project = nil
                      return anyTitle.matches(candidate)
                  }),
                  let place = openingFor[space.id]?[index],
                  let freeID = layout.freePlaceIDs.first(where: { id in
                      layout.freePlaces[id]?.match == place && !pairs.contains { $0.freeID == id }
                  }) else { continue }
            pairs.append((freeID, window))
            openingFor[space.id]?.remove(at: index)
        }
        // A place with a document takes the window that shows it first, then every place the window focused last
        for showing in [true, false] {
            for freeID in layout.freePlaceIDs where !pairs.contains(where: { $0.freeID == freeID }) {
                guard let match = layout.freePlaces[freeID]?.match, !showing || match.opensDocument,
                      let window = waiting.first(where: { window in
                          let candidate = candidate(window)
                          return !pairs.contains { $0.window.id == window.id } && match.matches(candidate)
                              && (!showing || match.isShown(by: candidate))
                      }) else { continue }
                pairs.append((freeID, window))
            }
        }
        for (_, window) in pairs {
            if layout.windowIDs.contains(window.id) {
                layout.takeOut(window.id)
                layout.order.removeAll { $0 == window.id }
            }
            arrived.removeAll { $0.id == window.id }
        }
        // A window whose places beside it wait for windows coming back with it tries again after them: two windows that
        // shared a split and come back together both take their places
        var unplaced = pairs
        var placedOne = true
        while placedOne {
            placedOne = false
            for (freeID, window) in unplaced {
                guard let free = layout.freePlaces[freeID], Self.put(window.id, into: free, of: &layout) else { continue }
                Self.settle(window, in: freeID, of: &layout)
                Self.logger.info("space \(space.id, privacy: .public): window \(window.id, privacy: .public) took its place of the saved layout")
                unplaced.removeAll { $0.freeID == freeID }
                placedOne = true
            }
        }
        for (freeID, window) in unplaced where layout.freePlaces[freeID] != nil {
            // None of the places beside it has a window yet: it joins as a new window does
            Self.settle(window, in: freeID, of: &layout)
            arrived.append(window)
        }
    }

    /// Gives a window back on the space the number of its free place, which it no longer waits in; the places that
    /// share a split with that place now stand beside the window
    private static func settle(_ window: Window, in freeID: Int, of layout: inout SpaceLayout) {
        guard let free = layout.freePlaces.removeValue(forKey: freeID) else { return }
        layout.freePlaces = layout.freePlaces.mapValues { other in
            var other = other
            other.slots = other.slots.map { slot in
                guard slot.sibling.contains(freeID) else { return slot }
                var sibling = slot.sibling
                sibling.remove(freeID)
                sibling.insert(window.id)
                return TreeSlot(sibling: sibling, axis: slot.axis, ratio: slot.ratio, isFirst: slot.isFirst)
            }
            return other
        }
        layout.placeNumbers[window.id] = free.number
        layout.pids[window.id] = window.pid
    }

    /// Puts each window a saved layout lets float as no place's where floating windows lie (`float_position`), once
    /// when it appears and a little apart from the others placed so, so it does not lie half over the arranged windows
    /// where macOS opened it; afterwards it stays where the user moves it
    private func placeStrangers(_ candidates: [Window], on space: Space, in area: CGRect, layout: inout SpaceLayout) async {
        let strangers = candidates.filter { window in
            guard let known = attributes[window.id] else { return false }
            return layoutFloating[window.id] == nil && !policy.isFloating(window, attributes: known)
                && layout.leavesFloating(window, wantsPlace: slotRequests[window.id] != nil)
        }
        layout.placedStrangers.formIntersection(strangers.map(\.id))
        // macOS tabs are windows of their own sharing one frame: a stranger appearing where a placed stranger of its
        // app stands or stood a pass ago is one of its tabs and stays there
        // macos-behavior: new-tab-listed-over-its-window
        var places = layout.strangerPlaces
        for window in strangers where layout.placedStrangers.contains(window.id) {
            places[window.id] = (pid: window.pid, frame: window.cgFrame)
        }
        for window in strangers where !layout.placedStrangers.contains(window.id) && places.contains(where: { id, place in
            id != window.id && place.pid == window.pid && Self.isClose(place.frame, window.cgFrame)
        }) {
            layout.placedStrangers.insert(window.id)
        }
        var frames: [Int: CGRect] = [:]
        for window in strangers where !layout.placedStrangers.contains(window.id) {
            // A window that appears has not floated before: `last` lies in the middle, as `center` does
            guard let frame = Self.floatingFrame(position: layout.settings.floatPosition, grid: nil, last: nil, in: area) else { return }
            let step = CGFloat(layout.placedStrangers.count) * Self.strangerStep
            frames[window.id] = FloatingPlacement.moved(frame, dx: step, dy: step, in: area)
            layout.placedStrangers.insert(window.id)
        }
        layout.strangerPlaces = Dictionary(uniqueKeysWithValues: strangers.filter { layout.placedStrangers.contains($0.id) }
            .map { ($0.id, (pid: $0.pid, frame: frames[$0.id] ?? $0.cgFrame)) })
        guard !frames.isEmpty else { return }
        Self.logger.info("space \(space.id, privacy: .public): \(Array(frames.keys), privacy: .public) float beside the saved layout, placed in the middle")
        _ = try? await place(frames)
    }

    /// How far each further floating window of a saved layout lies from the one before, down and to the right
    private static let strangerStep: CGFloat = 40

    /// Parking places: a window that arrives matching a parking place that holds a window
    /// takes its place and the one there goes to the Dock; a window parked so that comes back from the Dock takes its
    /// place again and parks the one there. Returns the windows to minimize.
    private func park(in layout: inout SpaceLayout, arrived: inout [Window], snapshot: SpaceSnapshot, space: Space) -> [Int] {
        guard !layout.parkingPlaces.isEmpty else { return [] }
        // A parked window that closed is forgotten; one listed as minimized has reached the Dock
        let listed = Dictionary(snapshot.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        layout.parked = layout.parked.filter { listed[$0.key] != nil }
        for (id, window) in listed where window.isMinimized { layout.parked[id]?.reachedDock = true }
        // Still on its way to the Dock: not arranged meanwhile
        arrived.removeAll { layout.parked[$0.id]?.reachedDock == false }
        var minimizing: [Int] = []
        for window in arrived {
            let number = layout.parked[window.id]?.number
                ?? layout.parkingPlaces.keys.sorted().first { layout.parkingPlaces[$0]?.matches(candidate(window)) == true }
            layout.parked[window.id] = nil
            guard let number, let holder = layout.placeNumbers.first(where: { $0.value == number })?.key else { continue }
            layout.replace(holder, with: window.id, pid: window.pid)
            // Unlike a tab, the window is somewhere else and has to be placed
            layout.expected[window.id] = nil
            layout.parked[holder] = SpaceLayout.Parked(number: number)
            minimizing.append(holder)
            arrived.removeAll { $0.id == window.id }
            Self.logger.info("space \(space.id, privacy: .public): window \(window.id, privacy: .public) took the parking place of \(holder, privacy: .public)")
        }
        return minimizing
    }

    /// Puts a window where a free place has it: in `bsp` by its slots, the first window of an empty tree as its
    /// root; in `order` after the windows of the places before it. False when nothing a slot stands beside is there.
    private static func put(_ windowID: Int, into free: FreePlace, of layout: inout SpaceLayout) -> Bool {
        if layout.mode == .scroll {
            let before = layout.row.windowIDs.last { (layout.placeNumbers[$0] ?? Int.max) < free.number }
            layout.row.insert(windowID, after: before.flatMap(layout.row.column(of:)) ?? -1,
                              width: free.width ?? layout.settings.scrollWidth)
            return true
        }
        guard layout.mode == .bsp else {
            let before = layout.order.lastIndex { (layout.placeNumbers[$0] ?? Int.max) < free.number }
            layout.order.insert(windowID, at: before.map { $0 + 1 } ?? 0)
            return true
        }
        if layout.tree.isEmpty {
            layout.tree = LayoutTree(root: .window(windowID))
            return true
        }
        // Beside its nearest places in the saved layout that have their windows. The slot it waited in is only right
        // while the windows beside it then are still there: after a sleep all of them left one by one and came back.
        // Its ratio holds when it has the same neighbors, so a split the user dragged stays.
        let standing = Dictionary(layout.placeNumbers.filter { layout.tree.contains($0.key) }.map { ($0.value, $0.key) },
                                  uniquingKeysWith: { first, _ in first })
        if let planned = layout.keptTree?.slot(ofPlace: free.number, windows: standing) {
            let waited = free.slots.first { $0.sibling == planned.sibling && $0.axis == planned.axis && $0.isFirst == planned.isFirst }
            if layout.tree.restore(windowID, to: waited ?? planned, in: layout.area) { return true }
        }
        return free.slots.contains { layout.tree.restore(windowID, to: $0, in: layout.area) }
    }

    fileprivate static func candidate(_ window: Window, document: String?, bundle: String? = nil) -> PlaceMatch.Candidate {
        PlaceMatch.Candidate(id: window.id, app: window.app, bundle: bundle, title: window.title, document: document)
    }

    /// A window as places see it, with its app's bundle identifier: a place saved as "iTerm2" or "Code" names the app
    /// by bundle, the window list says "iTerm" or "Visual Studio Code"
    func candidate(_ window: Window) -> PlaceMatch.Candidate {
        Self.candidate(window, document: documents[window.id], bundle: bundleOf(window.pid))
    }

    /// Frees the saved layout's place of a window that leaves the layout, where the window was, so the window (or another
    /// one it matches) takes it again when it comes back
    private func freePlace(of id: Int, in layout: inout SpaceLayout) {
        guard let number = layout.placeNumbers[id], let match = layout.keptPlaces[number],
              !layout.placeNumbers.contains(where: { $0.key != id && $0.value == number }) else { return }
        var free = FreePlace(match: match, number: number)
        if layout.mode == .bsp { free.slots = [layout.tree.slot(of: id)].compactMap { $0 } }
        if layout.mode == .scroll { free.width = layout.row.column(of: id).map { layout.row.columns[$0].width } }
        layout.freePlaces[nextFreePlaceID] = free
        nextFreePlaceID -= 1
    }

    /// Reads the documents of windows when a place names one; the documents of windows gone are dropped
    private func readDocuments(of windows: [Window], for places: [PlaceMatch]) async {
        guard places.contains(where: \.opensDocument), !windows.isEmpty else { return }
        let read = await readDocuments(windows)
        let listed = Set((latest?.windows ?? []).map(\.id))
        documents = documents.filter { listed.contains($0.key) }
        for window in windows { documents[window.id] = read[window.id] }
    }

    // MARK: - Saved layouts

    /// Arranges a space by a saved layout: its mode, the windows of the space in the places they
    /// match with the saved ratios, places without a window kept free until one appears; windows that match no place
    /// join as new windows do
    func apply(_ plan: LayoutPlan, to space: Space) async {
        await readDocuments(of: (latest?.windows ?? []).filter { $0.space == space.id }, for: plan.orderedPlaces)
        setMode(plan.mode, of: space)
        layouts[space.id] = arrangement(by: plan, on: space, keepingFreePlaces: true)
        // Kept from now on (applied layouts), the next pass does not arrange the space by it a second time
        appliedKeptLayouts[space.id] = plan
        schedule()
    }

    /// The arrangement of a space by a plan, with the windows of the last snapshot. A place without its window stays
    /// free, or goes with its split when the plan is a restored arrangement.
    private func arrangement(by plan: LayoutPlan, on space: Space, keepingFreePlaces: Bool) -> SpaceLayout {
        let windows = (latest?.windows ?? []).filter { $0.space == space.id && $0.isVisible && !$0.isSticky }
        let places = plan.orderedPlaces
        let filled = PlaceMatching.assign(places, windows: windows.map(candidate), focusOrder: focusOrder()).filled
        var layout = SpaceLayout(mode: plan.mode)
        layout.floatsOthers = plan.floatsOthers
        var ids: [Int?] = []
        for (index, (place, window)) in zip(places, filled).enumerated() {
            if place.parks { layout.parkingPlaces[index + 1] = place }
            if keepingFreePlaces { layout.keptPlaces[index + 1] = place }
            if let window {
                ids.append(window)
                layout.placeNumbers[window] = index + 1
            } else if keepingFreePlaces {
                layout.freePlaces[nextFreePlaceID] = FreePlace(match: place, number: index + 1)
                ids.append(nextFreePlaceID)
                nextFreePlaceID -= 1
            } else {
                ids.append(nil)
            }
        }
        if plan.mode == .bsp, let tree = plan.tree {
            if keepingFreePlaces { layout.keptTree = tree }
            var remaining = ids[...]
            layout.tree = LayoutTree(root: Self.node(of: tree, ids: &remaining))
        } else if plan.mode == .scroll {
            let columns = plan.placeColumns
            layout.row = ScrollLayout(columns: columns.compactMap { column in
                let windows = ids[column.places].compactMap { $0 }
                // The heights hold while every place of the column has its window
                let heights = windows.count == column.places.count ? column.heights : []
                return windows.isEmpty ? nil : ScrollLayout.Column(windows: windows, width: column.width, heights: heights,
                                                                   tabbed: column.tabbed && windows.count > 1)
            })
            for column in columns {
                for index in column.places { if let id = ids[index] { layout.freePlaces[id]?.width = column.width } }
            }
        } else {
            layout.order = ids.compactMap { $0 }
            layout.mainRatio = plan.mainRatio
            layout.mainCount = plan.mainCount
        }
        // A free place takes no area: it keeps where its window goes, and the windows there fill the space
        let free = layout.freePlaceIDs
        for id in free where plan.mode == .bsp {
            var alone = layout.tree
            for other in free where other != id { alone.remove(other) }
            layout.freePlaces[id]?.slots = [layout.tree.slot(of: id), alone.slot(of: id)].compactMap { $0 }
        }
        for id in free {
            layout.tree.remove(id)
            layout.order.removeAll { $0 == id }
            layout.row.remove(id)
        }
        for window in windows where layout.placedWindows.contains(window.id) { layout.pids[window.id] = window.pid }
        Self.logger.info("space \(space.id, privacy: .public): saved layout, \(layout.placedWindows.count, privacy: .public) of \(places.count, privacy: .public) places filled")
        return layout
    }

    /// The tree of a plan with the IDs of its places in reading order; a place without an ID goes with its split
    private static func node(of plan: PlanNode, ids: inout ArraySlice<Int?>) -> LayoutNode? {
        switch plan {
        case .place:
            return ids.popFirst().flatMap { $0 }.map(LayoutNode.window)
        case .split(let axis, let ratio, let first, let second):
            switch (node(of: first, ids: &ids), node(of: second, ids: &ids)) {
            case let (first?, second?): return .split(axis: axis, ratio: ratio, first: first, second: second)
            case let (only?, nil), let (nil, only?): return only
            case (nil, nil): return nil
            }
        }
    }

    /// The arrangement of a managed space as a plan, to save it; nil while the space is not managed
    func plan(ofSpace space: Space) -> LayoutPlan? {
        guard let layout = layouts[space.id], layout.mode != .off else { return nil }
        return plan(of: layout, windows: latest?.windows ?? [])
    }

    /// The plan of a space to save: with `details` each place also keeps the document or link its window shows
    func plan(ofSpace space: Space, details: Bool) async -> LayoutPlan? {
        guard let layout = layouts[space.id], layout.mode != .off else { return nil }
        let windows = (latest?.windows ?? []).filter { layout.windowIDs.contains($0.id) }
        let documents = details ? await readDocuments(windows) : [:]
        return plan(of: layout, windows: windows, documents: documents)
    }

    /// A space as the save window shows it: its plan with the document each window shows, and the window and frame
    /// of every place in reading order; nil while the space is not managed
    func spaceToSave(_ space: Space) async -> SpaceToSave? {
        guard let layout = layouts[space.id], layout.mode != .off else { return nil }
        let arranged = layout.mode == .bsp ? layout.tree.windowIDs : layout.windowIDs
        let windows = (latest?.windows ?? []).filter { arranged.contains($0.id) }
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The plan describes only windows still listed, so the places line up with these
        let ids = arranged.filter { byID[$0] != nil }
        let documents = await readDocuments(windows)
        return SpaceToSave(plan: plan(of: layout, windows: windows, documents: documents), windowIDs: ids,
                           frames: ids.compactMap { byID[$0]?.cgFrame }, titles: ids.map { byID[$0]?.title ?? "" })
    }

    /// A space's arrangement now, its windows described by their apps, for the previews of the layout menu; nil where
    /// it has no layout
    func currentPlan(ofSpace spaceID: Int) -> LayoutPlan? {
        guard let layout = layouts[spaceID], layout.mode != .off else { return nil }
        return plan(of: layout, windows: latest?.windows ?? [])
    }

    /// The plan of a space's arrangement: each window described by its app (and the document it shows, when known),
    /// a free place by what it waits for
    /// - Parameter seenTitles: each place keeps its window's title (the remembered arrangement)
    private func plan(of layout: SpaceLayout, windows: [Window], documents: [Int: String] = [:], seenTitles: Bool = false) -> LayoutPlan {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = LayoutPlan(mode: layout.mode, tree: layout.tree.root, order: layout.order, row: layout.row,
                              mainRatio: layout.mainRatio, mainCount: layout.mainCount) { id in
            byID[id].map { place(of: $0, in: layout, documents: documents, seenTitle: seenTitles) }
        }
        plan.floatsOthers = layout.floatsOthers
        return plan
    }

    /// A window as a place: its app with the app's bundle identifier, the document it shows when known with the
    /// project its title names, and whether the place it holds parks; `seenTitle` its title, for the remembered
    /// arrangement only
    private func place(of window: Window, in layout: SpaceLayout, documents: [Int: String], seenTitle: Bool = false) -> PlaceMatch {
        var place = PlaceMatch(app: window.app, bundle: bundleOf(window.pid))
        if seenTitle, !window.title.isEmpty { place.seenTitle = window.title }
        if let document = documents[window.id] { place = place.showing(document) }
        if let file = place.file, !place.isFolder { place.project = PlaceMatch.project(of: file, title: window.title) }
        place.parks = layout.placeNumbers[window.id].map { layout.parkingPlaces[$0] != nil } ?? false
        return place
    }

    /// Ends the saved layout arranging a space (`space --layout-clear`): no free places wait any more, other windows no
    /// longer float, no place parks; the windows stay where they are and are arranged as usual. False when no saved
    /// layout arranged the space
    @discardableResult
    func stopLayout(spaceID: Int) -> Bool {
        guard var layout = layouts[spaceID],
              !layout.freePlaces.isEmpty || !layout.placeNumbers.isEmpty || layout.floatsOthers || !layout.parkingPlaces.isEmpty
        else { return false }
        layout.freePlaces.removeAll()
        layout.placeNumbers.removeAll()
        layout.parkingPlaces.removeAll()
        layout.parked.removeAll()
        layout.floatsOthers = false
        commit(layout, of: spaceID)
        return true
    }

    /// How many places of the saved layout arranging a space have their window, and how many it has; nil while no
    /// saved layout arranges it
    func placeCount(ofSpace spaceID: Int) -> (taken: Int, all: Int)? {
        guard let layout = layouts[spaceID], appliedKeptLayouts[spaceID] != nil || !layout.placeNumbers.isEmpty else { return nil }
        return (layout.placedWindows.count, layout.placedWindows.count + layout.freePlaces.count)
    }

    /// The free places of a space and the apps they wait for, in reading order
    func freePlaces(ofSpace spaceID: Int) -> [PlaceMatch] {
        guard let layout = layouts[spaceID] else { return [] }
        return layout.freePlaceIDs.compactMap { layout.freePlaces[$0]?.match }
    }

    /// Whether a window floats only because the saved layout of its space lets windows of no place float
    func floatsBesideLayout(_ window: Window) -> Bool {
        layouts[window.space]?.leavesFloating(window, wantsPlace: slotRequests[window.id] != nil) == true
    }

    /// Tries again to arrange a window the layout floated because it could not take its place ("Tile Window" on it):
    /// it counts as floating until the next pass says otherwise
    func tryAgain(_ window: Window) {
        layoutFloating[window.id] = nil
        reports.removeAll { $0.windowID == window.id }
        schedule()
    }

    /// Takes such a window into the arrangement of its space (`window --toggle float` on it)
    func join(_ window: Window) {
        guard var layout = layouts[window.space] else { return }
        layout.joinedStrangers.insert(window.id)
        commit(layout, of: window.space)
    }

    // MARK: Floating by command (the floating policy is the layout's; commands change it only here)

    /// Floats a window or arranges it from now on, whatever its rules say, until it closes (`window --toggle float`,
    /// `rules --add --one-shot`); the layout lets go of it or takes it on its next pass. A window that is arranged again
    /// remembers where it floated (`float_position = "last"`).
    func setFloats(_ floats: Bool, for window: Window) {
        policy.setFloats(floats, for: window)
        if !floats { policy.lastFloatingFrames[window.id] = currentFrame(window.id) ?? window.cgFrame }
        invalidate()
    }

    /// Where a window floated the last time before it was arranged again
    func lastFloatingFrame(of windowID: Int) -> CGRect? { policy.lastFloatingFrames[windowID] }

    /// Whether a window floats by its toggle and its rules, before its Accessibility description is read
    func floatsByChoice(_ window: Window) -> Bool { policy.isFloating(window, attributes: nil) }

    /// The app of a window goes onto all spaces: the window floats until the snapshots show it there or `until` passes;
    /// nil when putting it there failed
    func expectOnAllSpaces(_ windowID: Int, until: Date?) {
        policy.goingOnAllSpaces[windowID] = until
        invalidate()
    }

    /// Whether a free place of the window's space matches it, so the window is to take that place
    func hasFreePlace(for window: Window) -> Bool {
        guard let layout = layouts[window.space] else { return false }
        let candidate = candidate(window)
        return layout.freePlaces.values.contains { $0.match.matches(candidate) }
    }

    /// Whether a saved layout keeps the window on its space: it took a place there, a free place there waits for it,
    /// or the space keeps a saved layout not arranged yet (at launch, or while the space is hidden) with a place for it
    func keepsForPlace(_ window: Window) -> Bool {
        layouts[window.space]?.placedWindows.contains(window.id) == true || hasFreePlace(for: window)
            || awaitsKeptLayout(window)
    }

    /// Where a window that opened on another space belongs, and why
    struct WaitingSpace: Equatable {
        enum Source: Equatable {
            /// A free place of the saved layout the space keeps: applied on purpose, before any rule
            case keptLayout
            /// A free place of the space's remembered arrangement: a rule naming a
            /// space goes first
            case remembered
        }
        let space: Int
        let source: Source
    }

    /// The space with a free place for the window: of a saved layout another space keeps, else of another managed
    /// space's remembered arrangement. A place is free while fewer windows of its app are on that space than it
    /// has places for it. When the remembered places of several spaces are free, the one whose place had the window's
    /// title wins; without a single such space the window stays. Sticky windows, windows of a full-screen space
    /// and spaces whose layout is `off` are left out.
    func spaceWaiting(for window: Window) -> WaitingSpace? {
        guard let snapshot = latest else { return nil }
        let candidate = candidate(window)
        let others = snapshot.spaces.filter { $0.id != window.space && $0.type != .fullscreen }
        func isFree(_ places: [PlaceMatch], on space: Space) -> Bool {
            let taken = snapshot.windows.filter { other in
                other.space == space.id && other.id != window.id && places.contains { $0.matches(self.candidate(other)) }
            }
            return taken.count < places.count
        }
        for space in others {
            guard let kept = keptLayout(space) else { continue }
            let places = kept.orderedPlaces.filter { $0.matches(candidate) }
            if !places.isEmpty, isFree(places, on: space) { return WaitingSpace(space: space.id, source: .keptLayout) }
        }
        guard !window.isSticky, snapshot.spaces.first(where: { $0.id == window.space })?.type != .fullscreen else { return nil }
        let free: [(space: Space, places: [PlaceMatch])] = others.compactMap { space in
            guard mode(of: space) != .off, keptLayout(space) == nil, let key = memoryKey(space),
                  let remembered = arrangementMemory.plan(for: key) else { return nil }
            let places = remembered.orderedPlaces.filter { $0.matches(candidate) }
            return !places.isEmpty && isFree(places, on: space) ? (space, places) : nil
        }
        if free.count == 1 { return WaitingSpace(space: free[0].space.id, source: .remembered) }
        let byTitle = free.filter { $0.places.contains { $0.seenTitle == window.title } }
        return byTitle.count == 1 ? WaitingSpace(space: byTitle[0].space.id, source: .remembered) : nil
    }

    private func awaitsKeptLayout(_ window: Window) -> Bool {
        guard appliedKeptLayouts[window.space] == nil,
              let space = latest?.spaces.first(where: { $0.id == window.space }),
              let kept = keptLayout(space) else { return false }
        let candidate = candidate(window)
        return kept.orderedPlaces.contains { $0.matches(candidate) }
    }

    /// Applying a saved layout opens windows for these places of a space: the next window of each place's app that
    /// joins the space takes it while it is free, whatever its title; the next opening replaces them. Kept after the
    /// opener is done, since the window is placed by the next pass
    func opening(_ places: [PlaceMatch], on spaceID: Int) {
        openingFor[spaceID] = places
    }

    /// A window takes the place of another one of its app that is about to close (the empty window opened for a place
    /// whose document the app opens in a window of its own); where it joined already, it leaves that spot
    func handOver(_ windowID: Int, to newID: Int) {
        guard let spaceID = layouts.first(where: { $0.value.windowIDs.contains(windowID) })?.key,
              var layout = layouts[spaceID], let pid = layout.pids[windowID] else { return }
        if layout.windowIDs.contains(newID) {
            layout.takeOut(newID)
            layout.order.removeAll { $0 == newID }
        }
        layout.replace(windowID, with: newID, pid: pid)
        // The new window is somewhere else: what was asked of the closing one does not hold for it
        layout.expected[newID] = nil
        layouts[spaceID] = layout
        Self.logger.info("space \(spaceID, privacy: .public): window \(newID, privacy: .public) took the place of \(windowID, privacy: .public) (opened its document)")
        schedule()
    }

    /// A rule sends a window to a place of a saved layout (`slot`): it takes that place when it is free on the space
    /// the window comes to; a place that is taken lets it join as usual
    func place(_ windowID: Int, in slot: LayoutSlot) {
        slotRequests[windowID] = slot.place
        schedule()
    }

    /// A window of the space shown again for a free place of its saved layout (minimized, or of a hidden app) takes
    /// that place before any other window of its app: showing a hidden app shows its windows of other spaces too, and
    /// the one focused last would take the place. False when no free place waits for the window.
    func reservePlace(for window: Window) -> Bool {
        guard let layout = layouts[window.space],
              let free = layout.freePlaceIDs.compactMap({ layout.freePlaces[$0] }).first(where: { place in
                  place.match.matches(candidate(window)) && !slotRequests.values.contains { place.answers($0) }
              })
        else { return false }
        slotRequests[window.id] = .number(free.number)
        return true
    }

    /// The usable area without the room a docked control bar takes at its edge
    static func area(_ area: CGRect, without reservation: (edge: ScreenEdge, points: CGFloat)?) -> CGRect {
        guard let reservation else { return area }
        var rest = area
        switch reservation.edge {
        case .left:
            rest.origin.x += reservation.points
            rest.size.width -= reservation.points
        case .right:
            rest.size.width -= reservation.points
        case .top:
            rest.origin.y += reservation.points
            rest.size.height -= reservation.points
        case .bottom:
            rest.size.height -= reservation.points
        }
        return rest
    }

    /// A frame counts as placed when it is where it was asked and each side is within `gridRounding` of the asked one:
    /// a terminal rounds to its character grid either way (Terminal took 1255 × 964 of 1258 × 971)
    static func fits(_ actual: CGRect, asked: CGRect) -> Bool {
        abs(actual.minX - asked.minX) <= tolerance && abs(actual.minY - asked.minY) <= tolerance
            && abs(actual.width - asked.width) <= gridRounding && abs(actual.height - asked.height) <= gridRounding
    }

    /// How far a size is from another, along both axes
    private static func distance(_ a: CGSize, _ b: CGSize) -> CGFloat {
        abs(a.width - b.width) + abs(a.height - b.height)
    }

    private static func isSame(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
