// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutPlan.swift
//  TilingBud
//
//  A saved layout: the arrangement of a managed space with places instead of windows, so it outlives
//  the window IDs. A place names the app of the window that belongs there and may give a title pattern. A layout has
//  variants for different displays (a display condition each); one is stored as a JSON file in
//  `~/.config/TilingBud/layouts/`. Pure value types: `LayoutManager` turns a plan into a tree by matching windows to
//  places and back by describing the windows in it.
//

import Foundation

/// Which window belongs in a place: its app (the name TilingBud shows or the bundle identifier) and, if given, a
/// regular expression its title has to match; and how its window is opened when it is missing (the options of
/// `app --open`)
nonisolated struct PlaceMatch: Codable, Hashable {
    var app: String
    /// The app's bundle identifier, when it was known at saving: the app is opened and matched by it, so a file name
    /// that differs from the app's name (LedgerPro.app) does not matter
    var bundle: String?
    var title: String?
    /// A document or folder to open in the app, `~` for the home folder
    var file: String?
    /// The project folder the window belongs to (an editor's workspace): opened first in a window of its own, the
    /// file then opens in it
    var project: String?
    /// A link to open in the app
    var url: String?
    /// Start arguments, used when the app starts
    var arguments: [String]?
    /// A parking place: true lets a new matching window take the place and minimizes the one there; left
    /// out (nil) otherwise, so the file names it only where it is on
    var park: Bool?
    /// The title the window in this place had when the arrangement was remembered:
    /// only the remembered arrangement of a space has it, never a layout file. A hint, not a condition: `matches`
    /// ignores it, and among windows of one app the one with this title takes the place first
    var seenTitle: String?

    init(app: String, bundle: String? = nil, title: String? = nil, file: String? = nil, project: String? = nil, url: String? = nil,
         arguments: [String]? = nil, park: Bool? = nil) {
        self.app = app
        self.bundle = bundle
        self.title = title
        self.file = file
        self.project = project
        self.url = url
        self.arguments = arguments
        self.park = park
    }

    /// Whether the place parks other matching windows
    var parks: Bool {
        get { park == true }
        set { park = newValue ? true : nil }
    }

    /// How `app --open` opens the window of this place
    var opening: AppOpening { AppOpening(app: app, file: file, url: url, arguments: arguments ?? []) }

    /// How the place's project opens, before its file
    var projectOpening: AppOpening? { project.map { AppOpening(app: app, file: $0, arguments: arguments ?? []) } }

    /// How the app is looked up: by its bundle identifier when known, else by name
    var appKey: String { bundle ?? app }

    /// Whether opening it shows something of its own (a document or link) rather than only starting the app
    var opensDocument: Bool { file != nil || url != nil }

    /// Whether the place's file is a folder on this Mac
    var isFolder: Bool {
        guard let file else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: (file as NSString).expandingTildeInPath, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// The place with the document a window shows (a file URL or a link, as Accessibility reports it)
    func showing(_ document: String) -> PlaceMatch {
        var place = self
        if let url = URL(string: document), url.isFileURL {
            place.file = (url.path as NSString).abbreviatingWithTildeInPath
        } else if URL(string: document)?.scheme != nil {
            place.url = document
        }
        return place
    }

    /// The project a window's title names for its file: the nearest folder above the file whose name the title gives
    /// after a dash, as editors title their windows ("description.md — demo-workspace"); nil when none does
    static func project(of file: String, title: String) -> String? {
        let names = Set(title.components(separatedBy: " — ").flatMap { $0.components(separatedBy: " - ") }.dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) })
        var folder = (file as NSString).deletingLastPathComponent
        while !folder.isEmpty, folder != "/", folder != "~" {
            if names.contains((folder as NSString).lastPathComponent) { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A window the matching looks at
    struct Candidate: Equatable {
        let id: Int
        let app: String
        var bundle: String?
        var title: String
        /// The document or link the window shows, when it was read
        var document: String?
    }

    /// Whether a window shows the document or link of this place
    func isShown(by window: Candidate) -> Bool {
        guard opensDocument, let document = window.document else { return false }
        let shown = PlaceMatch(app: app).showing(document)
        return (file != nil && shown.file == file) || (url != nil && shown.url == url)
    }

    func matches(_ window: Candidate) -> Bool {
        let sameApp = app.caseInsensitiveCompare(window.app) == .orderedSame
            || window.bundle.map { app.caseInsensitiveCompare($0) == .orderedSame } == true
            || (bundle != nil && window.bundle == bundle)
        guard sameApp, belongsToProject(window) else { return false }
        guard let title else { return true }
        return window.title.range(of: title, options: .regularExpression) != nil
    }

    /// Whether a window belongs to the place's project: its document lies in the project folder, or its title names
    /// the folder after a dash, as editors title their windows ("README.md — demo-workspace"); any window of the app
    /// does for a place without a project
    func belongsToProject(_ window: Candidate) -> Bool {
        guard let project else { return true }
        let folder = NSString(string: project).expandingTildeInPath
        if let document = window.document, document.hasPrefix(folder + "/") { return true }
        let names = window.title.components(separatedBy: " — ").flatMap { $0.components(separatedBy: " - ") }.dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return names.contains((folder as NSString).lastPathComponent)
    }
}

/// The places of a `bsp` layout, split as the live tree is
nonisolated indirect enum PlanNode: Equatable {
    case place(PlaceMatch)
    /// `ratio` is the share of the first child
    case split(axis: SplitAxis, ratio: Double, first: PlanNode, second: PlanNode)

    /// Places from the first to the last leaf: the reading order
    var places: [PlaceMatch] {
        switch self {
        case .place(let match): return [match]
        case .split(_, _, let first, let second): return first.places + second.places
        }
    }

    /// Where the place with this number (from 1, in reading order) goes among the places that have their window
    /// (`windows`, by place number): the innermost split whose other side holds one of them, beside those windows;
    /// nil when none of the other places has its window
    func slot(ofPlace number: Int, windows: [Int: Int]) -> TreeSlot? {
        var node = self
        var firstNumber = 1
        var splits: [TreeSlot] = []
        while case .split(let axis, let ratio, let first, let second) = node {
            let firstCount = first.places.count
            let inFirst = number < firstNumber + firstCount
            let other = inFirst ? (firstNumber + firstCount) ..< (firstNumber + firstCount + second.places.count)
                                : firstNumber ..< (firstNumber + firstCount)
            splits.append(TreeSlot(sibling: Set(other.compactMap { windows[$0] }), axis: axis, ratio: ratio, isFirst: inFirst))
            if !inFirst { firstNumber += firstCount }
            node = inFirst ? first : second
        }
        return splits.last { !$0.sibling.isEmpty }
    }
}

/// A column of a `scroll` plan: how many of the plan's places, in order, stand in it, and its width
nonisolated struct PlanColumn: Equatable, Codable {
    var count: Int
    var width: Double
    /// Each place's share of the column's height, top to bottom; nil is equal heights
    var heights: [Double]?
    /// The places are tabs on one frame; nil or false is on top of each other
    var tabbed: Bool?
}

/// One arrangement: the mode and, for `bsp`, the tree of places; for `main`, `stacked` and `scroll` the places in order
/// (main area first, `scroll` column by column from the top) with the main area's share and count, or the columns
nonisolated struct LayoutPlan: Equatable {
    var mode: LayoutMode
    var tree: PlanNode?
    var places: [PlaceMatch] = []
    var mainRatio: Double?
    var mainCount: Int?
    /// `scroll`: the columns the places stand in, from left to right
    var columns: [PlanColumn] = []
    /// Windows that take no place float on the space instead of joining the layout (the saved layout's choice, not
    /// stored per variant)
    var floatsOthers = false

    /// How these places would be arranged in a mode, for its preview: `bsp` splits each new place off the last one,
    /// turning the split each time, `main` gives the first place half the area, `stacked` shows the first one
    static func preview(of places: [PlaceMatch], in mode: LayoutMode) -> LayoutPlan {
        switch mode {
        case .bsp:
            let tree = places.enumerated().reversed().reduce(nil as PlanNode?) { rest, entry in
                guard let rest else { return .place(entry.element) }
                let axis: SplitAxis = entry.offset.isMultiple(of: 2) ? .horizontal : .vertical
                return .split(axis: axis, ratio: 0.5, first: .place(entry.element), second: rest)
            }
            return LayoutPlan(mode: .bsp, tree: tree)
        case .main: return LayoutPlan(mode: .main, places: places, mainRatio: 0.5, mainCount: 1)
        case .scroll:
            return LayoutPlan(mode: .scroll, places: places, columns: places.map { _ in PlanColumn(count: 1, width: 0.5) })
        case .stacked, .off: return LayoutPlan(mode: mode, places: places)
        }
    }

    /// The places in reading order, the order windows are matched in
    var orderedPlaces: [PlaceMatch] { mode == .bsp ? tree?.places ?? [] : places }

    /// Replaces the place at a position of `orderedPlaces`
    mutating func replacePlace(at index: Int, with place: PlaceMatch) {
        if mode == .bsp {
            var remaining = index
            tree = tree.map { Self.replacing(in: $0, at: &remaining, with: place) }
        } else if places.indices.contains(index) {
            places[index] = place
        }
    }

    private static func replacing(in node: PlanNode, at remaining: inout Int, with place: PlaceMatch) -> PlanNode {
        switch node {
        case .place:
            defer { remaining -= 1 }
            return remaining == 0 ? .place(place) : node
        case .split(let axis, let ratio, let first, let second):
            let first = replacing(in: first, at: &remaining, with: place)
            return .split(axis: axis, ratio: ratio, first: first, second: replacing(in: second, at: &remaining, with: place))
        }
    }

    /// The plan of a live arrangement; a window `describe` knows nothing of leaves the plan, its split (or, in
    /// `scroll`, its place in the column) goes with it
    init(mode: LayoutMode, tree: LayoutNode?, order: [Int], row: ScrollLayout = ScrollLayout(), mainRatio: Double?,
         mainCount: Int?, describe: (Int) -> PlaceMatch?) {
        self.mode = mode
        if mode == .bsp {
            self.tree = tree.flatMap { Self.plan(of: $0, describe: describe) }
        } else if mode == .scroll {
            for column in row.columns {
                let described = column.windows.compactMap(describe)
                guard !described.isEmpty else { continue }
                places += described
                // Heights only while every window of the column is described: they belong to these windows
                let heights = column.heights.count == column.windows.count && described.count == column.windows.count ? column.heights : nil
                columns.append(PlanColumn(count: described.count, width: column.width, heights: heights,
                                          tabbed: column.tabbed && described.count > 1 ? true : nil))
            }
        } else {
            places = order.compactMap(describe)
            self.mainRatio = mode == .main ? mainRatio : nil
            self.mainCount = mode == .main ? mainCount : nil
        }
    }

    init(mode: LayoutMode, tree: PlanNode? = nil, places: [PlaceMatch] = [], mainRatio: Double? = nil, mainCount: Int? = nil,
         columns: [PlanColumn] = []) {
        self.mode = mode
        self.tree = tree
        self.places = places
        self.mainRatio = mainRatio
        self.mainCount = mainCount
        self.columns = columns
    }

    /// `scroll`: the plan's columns as places in order with their widths. Columns that do not add up to the places (a
    /// file edited by hand) give way to one column per place at half width.
    var placeColumns: [(places: Range<Int>, width: Double, heights: [Double], tabbed: Bool)] {
        guard columns.allSatisfy({ $0.count > 0 }), columns.map(\.count).reduce(0, +) == places.count, !columns.isEmpty else {
            return places.indices.map { ($0..<$0 + 1, 0.5, [], false) }
        }
        var start = 0
        return columns.map { column in
            defer { start += column.count }
            return (start..<start + column.count, column.width, column.heights ?? [], column.tabbed ?? false)
        }
    }

    private static func plan(of node: LayoutNode, describe: (Int) -> PlaceMatch?) -> PlanNode? {
        switch node {
        case .window(let id):
            return describe(id).map(PlanNode.place)
        case .split(let axis, let ratio, let first, let second):
            switch (plan(of: first, describe: describe), plan(of: second, describe: describe)) {
            case let (first?, second?): return .split(axis: axis, ratio: ratio, first: first, second: second)
            case let (only?, nil), let (nil, only?): return only
            case (nil, nil): return nil
            }
        }
    }
}

/// A saved layout: its variants in the order they are tried. The first whose condition holds for the display of the
/// space is used; a variant without condition holds everywhere.
nonisolated struct SavedLayout: Equatable {

    struct Variant: Equatable {
        /// The parts of a display condition as written after `when.` (`shape`, `builtin`); empty holds everywhere
        var when: [String: TOMLValue] = [:]
        var plan: LayoutPlan

        var condition: (condition: DisplayCondition, issues: [ConfigIssue]) {
            DisplayCondition.parse(when.sorted { $0.key < $1.key }.map { TOMLEntry(key: "when.\($0.key)", value: $0.value, line: 0) })
        }

        /// The display it is for, as its condition reads: "landscape", "built-in display", "every display"
        var title: String {
            guard !when.isEmpty else { return String(localized: "every display") }
            return when.sorted { $0.key < $1.key }.map { part in
                switch (part.key, part.value) {
                case ("shape", .string(let shape)): DisplayFacts.Shape(rawValue: shape)?.title ?? shape
                case ("builtin", .bool(true)): String(localized: "built-in display")
                case ("builtin", .bool(false)): String(localized: "external display")
                default: "\(part.key) \(ConfigWriter.serialize(part.value))"
                }
            }.joined(separator: ", ")
        }
    }

    /// The conditions a new variant can have (Settings > Saved Layouts): the built-in display, a shape or every
    /// display, each only while no variant has it
    var newVariantConditions: [[String: TOMLValue]] {
        let offered: [[String: TOMLValue]] = [["builtin": .bool(true)]]
            + DisplayFacts.Shape.allCases.map { ["shape": .string($0.rawValue)] } + [[:]]
        return offered.filter { when in !variants.contains { $0.when == when } }
    }

    /// Adds a variant for `when` with the places of the variant at `source` arranged in `mode`: in front of the
    /// variants without condition, or last for every display
    /// - Returns: the new variant's position
    @discardableResult
    mutating func addVariant(when: [String: TOMLValue], mode: LayoutMode, placesOf source: Int) -> Int {
        let variant = Variant(when: when, plan: LayoutPlan.preview(of: variants[source].plan.orderedPlaces, in: mode))
        let index = when.isEmpty ? variants.endIndex : variants.firstIndex { $0.when.isEmpty } ?? variants.endIndex
        variants.insert(variant, at: index)
        return index
    }

    var variants: [Variant]
    /// Applying the layout on purpose opens what its free places wait for
    var opensApps = false
    /// Windows that take no place float on the space while the layout arranges it
    var floatsOthers = false
    /// When TilingBud starts, every space that keeps the layout gets what its places miss opened
    var opensAtLaunch = false

    /// Rules that send a window of one of the layout's apps to a space of their own: applying the layout keeps that
    /// window in its place instead, so Settings and the command say so
    func rulesSendingAway(_ rules: [WindowRule]) -> [(rule: WindowRule, app: String)] {
        let apps = variants.flatMap { $0.plan.orderedPlaces.map(\.app) }
        return rules.compactMap { rule in
            guard rule.space != nil, rule.slot == nil,
                  let app = apps.first(where: { rule.matches(RuleContext(app: $0, bundleID: nil, title: "")) }) else { return nil }
            return (rule, app)
        }
    }

    /// The plan for a display while `setup` is connected; nil when no variant holds there
    func plan(for display: DisplayFacts, in setup: [DisplayFacts]) -> LayoutPlan? {
        guard let index = variantIndex(for: display, in: setup) else { return nil }
        var plan = variants[index].plan
        plan.floatsOthers = floatsOthers
        return plan
    }

    /// The position of the variant used on a display while `setup` is connected; nil when none holds there
    func variantIndex(for display: DisplayFacts, in setup: [DisplayFacts]) -> Int? {
        variants.firstIndex { $0.condition.condition.holds(for: display, in: setup) }
    }

    /// The layout with `plan` saved for a display: it replaces the variant that holds there; when none does, a new
    /// variant for the display's shape goes in front of the variants without condition, so the others stay
    func saving(_ plan: LayoutPlan, for display: DisplayFacts, in setup: [DisplayFacts]) -> SavedLayout {
        var saved = self
        if let index = variantIndex(for: display, in: setup) {
            saved.variants[index].plan = plan
        } else {
            let fallback = variants.firstIndex { $0.when.isEmpty } ?? variants.endIndex
            saved.variants.insert(Variant(when: ["shape": .string(display.shape.rawValue)], plan: plan), at: fallback)
        }
        return saved
    }
}

// MARK: - Matching

/// Assigns windows to the places of a plan: first every place with a document takes the matching window
/// that shows it, so two windows of one app keep their places; then the places in reading order, each taking the
/// matching window still free that had focus most recently; then a place whose title no window shows and that has no
/// document takes a window of its app still free; windows that match no place stay for the normal insertion
nonisolated enum PlaceMatching {

    /// Places read from the windows now, for saving over a layout: a place whose window shows no file or link at the
    /// moment (a welcome page, a diff) keeps the document, project and link an earlier place of its app had. Each
    /// earlier place lends once, and not when a window now shows its document already.
    static func keepingDetails(_ places: [PlaceMatch], from earlier: [PlaceMatch]) -> [PlaceMatch] {
        func sameApp(_ a: PlaceMatch, _ b: PlaceMatch) -> Bool {
            if let first = a.bundle, let second = b.bundle { return first == second }
            return a.app.caseInsensitiveCompare(b.app) == .orderedSame
        }
        func hasDetails(_ place: PlaceMatch) -> Bool { place.file != nil || place.project != nil || place.url != nil }
        func sameDetails(_ a: PlaceMatch, _ b: PlaceMatch) -> Bool { a.file == b.file && a.project == b.project && a.url == b.url }
        var lenders = earlier.filter { old in
            hasDetails(old) && !places.contains { hasDetails($0) && sameApp($0, old) && sameDetails($0, old) }
        }
        return places.map { place in
            guard !hasDetails(place), let index = lenders.firstIndex(where: { sameApp($0, place) }) else { return place }
            let old = lenders.remove(at: index)
            var kept = place
            kept.file = old.file
            kept.project = old.project
            kept.url = old.url
            return kept
        }
    }

    /// - Parameters:
    ///   - focusOrder: Window IDs, most recently focused first; windows not in it come after, in the given order
    /// - Returns: The window of every place (nil where none matches) and the windows left over, in the given order
    static func assign(_ places: [PlaceMatch], windows: [PlaceMatch.Candidate],
                       focusOrder: [Int]) -> (filled: [Int?], unmatched: [Int]) {
        let rank = Dictionary(focusOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let byFocus = windows.enumerated().sorted { a, b in
            (rank[a.element.id] ?? focusOrder.count + a.offset) < (rank[b.element.id] ?? focusOrder.count + b.offset)
        }.map(\.element)
        var taken: Set<Int> = []
        var filled = [Int?](repeating: nil, count: places.count)
        for (index, place) in places.enumerated() where place.opensDocument {
            guard let window = byFocus.first(where: { !taken.contains($0.id) && place.matches($0) && place.isShown(by: $0) }) else { continue }
            taken.insert(window.id)
            filled[index] = window.id
        }
        // A remembered place takes back the window with the title it had, so two windows of one app keep their sides
        // after a restart; the others follow by focus as before
        for (index, place) in places.enumerated() where filled[index] == nil && place.seenTitle != nil {
            guard let window = byFocus.first(where: { !taken.contains($0.id) && place.matches($0) && $0.title == place.seenTitle }) else { continue }
            taken.insert(window.id)
            filled[index] = window.id
        }
        for (index, place) in places.enumerated() where filled[index] == nil {
            guard let window = byFocus.first(where: { !taken.contains($0.id) && place.matches($0) }) else { continue }
            taken.insert(window.id)
            filled[index] = window.id
        }
        // A title without a document only prefers a window: what a Finder window or a terminal shows cannot be opened
        // again, so a window of the app that no place took fills it instead of a new one opened on every apply
        for (index, place) in places.enumerated() where filled[index] == nil && place.title != nil && !place.opensDocument {
            var anyTitle = place
            anyTitle.title = nil
            guard let window = byFocus.first(where: { !taken.contains($0.id) && anyTitle.matches($0) }) else { continue }
            taken.insert(window.id)
            filled[index] = window.id
        }
        return (filled, windows.map(\.id).filter { !taken.contains($0) })
    }
}

// MARK: - File format

/// `{"split": "h", "ratio": 0.5, "first": {...}, "second": {...}}`, a place `{"app": "Mail", "title": "^build"}`
nonisolated extension PlanNode: Codable {
    private enum Keys: String, CodingKey { case split, ratio, first, second }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        guard let axis = try container.decodeIfPresent(String.self, forKey: .split) else {
            self = .place(try PlaceMatch(from: decoder))
            return
        }
        guard axis == "h" || axis == "v" else {
            throw DecodingError.dataCorruptedError(forKey: .split, in: container, debugDescription: "split must be \"h\" or \"v\"")
        }
        self = .split(axis: axis == "h" ? .horizontal : .vertical, ratio: try container.decode(Double.self, forKey: .ratio),
                      first: try container.decode(PlanNode.self, forKey: .first),
                      second: try container.decode(PlanNode.self, forKey: .second))
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .place(let match):
            try match.encode(to: encoder)
        case .split(let axis, let ratio, let first, let second):
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(axis == .horizontal ? "h" : "v", forKey: .split)
            try container.encode(ratio, forKey: .ratio)
            try container.encode(first, forKey: .first)
            try container.encode(second, forKey: .second)
        }
    }
}

/// `{"variants": [{"when": {"shape": "ultrawide"}, "mode": "bsp", "tree": {...}}, {"mode": "stacked", "places": [...]},
/// {"mode": "scroll", "places": [...], "columns": [{"count": 2, "width": 0.5}]}]}`
nonisolated extension SavedLayout: Codable {
    private enum Keys: String, CodingKey { case variants, openApps, floatOthers, openAtLaunch }
    private enum VariantKeys: String, CodingKey { case when, mode, tree, places, mainRatio, mainCount, columns }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        opensApps = try root.decodeIfPresent(Bool.self, forKey: .openApps) ?? false
        floatsOthers = try root.decodeIfPresent(Bool.self, forKey: .floatOthers) ?? false
        opensAtLaunch = try root.decodeIfPresent(Bool.self, forKey: .openAtLaunch) ?? false
        var list = try root.nestedUnkeyedContainer(forKey: .variants)
        var variants: [Variant] = []
        while !list.isAtEnd {
            let variant = try list.nestedContainer(keyedBy: VariantKeys.self)
            let modeName = try variant.decode(String.self, forKey: .mode)
            guard let mode = LayoutMode(rawValue: modeName), mode != .off else {
                throw DecodingError.dataCorruptedError(forKey: .mode, in: variant, debugDescription: "unknown mode \"\(modeName)\"")
            }
            let when = try variant.decodeIfPresent([String: ConditionValue].self, forKey: .when) ?? [:]
            let plan = LayoutPlan(mode: mode, tree: try variant.decodeIfPresent(PlanNode.self, forKey: .tree),
                                  places: try variant.decodeIfPresent([PlaceMatch].self, forKey: .places) ?? [],
                                  mainRatio: try variant.decodeIfPresent(Double.self, forKey: .mainRatio),
                                  mainCount: try variant.decodeIfPresent(Int.self, forKey: .mainCount),
                                  columns: try variant.decodeIfPresent([PlanColumn].self, forKey: .columns) ?? [])
            variants.append(Variant(when: when.mapValues(\.value), plan: plan))
        }
        self.variants = variants
    }

    func encode(to encoder: Encoder) throws {
        var root = encoder.container(keyedBy: Keys.self)
        if opensApps { try root.encode(true, forKey: .openApps) }
        if floatsOthers { try root.encode(true, forKey: .floatOthers) }
        if opensAtLaunch { try root.encode(true, forKey: .openAtLaunch) }
        var list = root.nestedUnkeyedContainer(forKey: .variants)
        for variant in variants {
            var container = list.nestedContainer(keyedBy: VariantKeys.self)
            if !variant.when.isEmpty { try container.encode(variant.when.mapValues(ConditionValue.init), forKey: .when) }
            try container.encode(variant.plan.mode.rawValue, forKey: .mode)
            try container.encodeIfPresent(variant.plan.tree, forKey: .tree)
            if variant.plan.mode != .bsp { try container.encode(variant.plan.places, forKey: .places) }
            try container.encodeIfPresent(variant.plan.mainRatio, forKey: .mainRatio)
            try container.encodeIfPresent(variant.plan.mainCount, forKey: .mainCount)
            if variant.plan.mode == .scroll { try container.encode(variant.plan.columns, forKey: .columns) }
        }
    }

    /// The JSON values a condition part takes: text, number, true or false, a list of texts
    private struct ConditionValue: Codable {
        let value: TOMLValue

        init(_ value: TOMLValue) { self.value = value }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let bool = try? container.decode(Bool.self) {
                value = .bool(bool)
            } else if let whole = try? container.decode(Int.self) {
                value = .integer(whole)
            } else if let number = try? container.decode(Double.self) {
                value = .double(number)
            } else if let text = try? container.decode(String.self) {
                value = .string(text)
            } else {
                value = .array(try container.decode([String].self).map(TOMLValue.string))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch value {
            case .bool(let bool): try container.encode(bool)
            case .integer(let whole): try container.encode(whole)
            case .double(let number): try container.encode(number)
            case .string(let text): try container.encode(text)
            case .array(let items): try container.encode(items.compactMap(\.stringValue))
            case .table: try container.encodeNil()
            }
        }
    }
}
