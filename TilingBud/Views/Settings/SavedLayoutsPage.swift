// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SavedLayoutsPage.swift
//  TilingBud
//
//  Settings > Saved Layouts: the preview pinned on top with the variants of the layout clicked, else
//  the arrangement of the shown space; every saved layout as a row to apply, change and remove; saving the shown space
//  opens the save window the menu and the control bar open. Saving and applying run the commands a shortcut runs. A
//  space keeps a layout in its popover on the Spaces page, and applying one sets it there.
//

import SwiftUI

struct SavedLayoutsPage: View {
    @ObservedObject var layouts = LayoutStore.shared
    @ObservedObject var configuration = ConfigStore.shared
    @ObservedObject var store: SpaceStore
    var layoutManager: LayoutManager?
    /// Runs a command as a shortcut does
    var perform: (Command) async throws -> CommandResult = { _ in CommandResult() }
    /// Brings the layout menu's request to edit one layout
    @ObservedObject var navigation = SettingsNavigation()

    /// The layout the preview shows; nil shows the shown space
    @State private var selected: String?
    @State private var catalog = AppCatalog(urls: [:])
    /// The layout whose editor is open
    @State private var editing: String?
    /// The space whose layout menu opened the editor, whose windows it offers to take
    @State private var editingFrom: Int?
    @State private var removing: String?
    @State private var problem: String?

    /// The spaces a layout can arrange or be saved from
    private var spaces: [Space] { store.snapshot.spaces.filter { $0.type != .fullscreen }.sorted { $0.index < $1.index } }

    private var shownSpace: Space? { spaces.first(where: \.hasFocus) ?? spaces.first }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPreviewHeader {
                preview.allowsHitTesting(false)
            }
            Form {
                Section {
                    if layouts.layouts.isEmpty {
                        Text("No layouts yet. Arrange the windows of a space, then save it below.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ForEach(layouts.layouts.keys.sorted(), id: \.self) { name in
                        if let layout = layouts.layouts[name] { row(name, layout) }
                    }
                    ForEach(layouts.problems, id: \.file) { problem in
                        Label("\(problem.file): \(problem.message)", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Your Layouts")
                } footer: {
                    Text("A place whose window is missing stays free until it opens. A space keeps a layout in its popover on the Spaces page, a rule sends windows into a place (slot). Each layout is a file in layouts/ next to the configuration file.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                newLayoutSection
            }
            .formStyle(.grouped)
        }
        .onAppear {
            catalog = AppCatalog.current(windows: store.snapshot.windows)
            takeEditRequest()
        }
        .onChange(of: navigation.layoutToEdit) { takeEditRequest() }
        .confirmationDialog("Remove the layout \"\(removing ?? "")\"?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let removing { remove(removing) }
                removing = nil
            }
        } message: {
            Text(removalMessage(removing ?? ""))
        }
        .alert("The Layout Could Not Be Changed", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(verbatim: problem ?? "")
        }
    }

    // MARK: - Preview

    /// The variants of the chosen layout, else the arrangement of the shown space
    @ViewBuilder private var preview: some View {
        if let name = selected, let layout = layouts.layouts[name] {
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(layout.variants.enumerated()), id: \.offset) { _, variant in
                    screen(variant.plan, ratio: Self.ratio(of: variant), caption: "\(name) · \(variant.title)")
                }
            }
        } else if let space = shownSpace {
            let ratio = display(of: space).map { $0.usableSize.width / max($0.usableSize.height, 1) } ?? 1.6
            screen(layoutManager?.plan(ofSpace: space) ?? LayoutPlan(mode: .bsp), ratio: ratio, caption: title(of: space))
        }
    }

    private func screen(_ plan: LayoutPlan, ratio: CGFloat, caption: String) -> some View {
        VStack(spacing: 6) {
            PlanSketch(plan: plan, icon: catalog.icon(for:))
                .frame(width: min(100 * ratio, 300), height: min(100, 300 / ratio))
            Text(verbatim: caption).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Rows

    /// A small sketch, the name, the apps and where the layout is used, and buttons to apply, change and remove it
    private func row(_ name: String, _ layout: SavedLayout) -> some View {
        let variant = layout.variants.first
        return HStack(spacing: 10) {
            PlanSketch(plan: variant?.plan ?? LayoutPlan(mode: .bsp), icon: catalog.icon(for:))
                .frame(width: min(40 * Self.ratio(of: variant), 96), height: min(40, 96 / Self.ratio(of: variant)))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .foregroundStyle(selected == name ? Color.accentColor : .primary)
                Text(verbatim: summary(of: name, layout))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                ForEach(layout.rulesSendingAway(configuration.config.rules), id: \.rule.line) { conflict in
                    Label("The rule in line \(conflict.rule.line) sends \(conflict.app) to space \(conflict.rule.space?.text ?? ""); this layout keeps it in its place when applied.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Menu("Apply") {
                ForEach(spaces, id: \.id) { space in
                    Button(title(of: space)) { run(.applyLayoutPreset(name, space: space.index)) }
                }
            }
            .fixedSize()
            Button {
                editing = name
            } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Change this layout")
                .sheet(isPresented: Binding(get: { editing == name }, set: { if !$0 { editing = nil } })) {
                    SavedLayoutEditor(name: name, layout: layout, catalog: catalog, from: editingSpace.map { takingWindows(of: $0) }) { newName, changed in
                        save(changed, as: newName, replacing: name)
                    } cancel: {
                        editing = nil
                    }
                    .onDisappear { editingFrom = nil }
                }
            Button(role: .destructive) {
                removing = name
            } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Remove this layout")
        }
        .contentShape(Rectangle())
        .onTapGesture { selected = selected == name ? nil : name }
    }

    // MARK: - New layout

    /// Saving opens the window the menu and the control bar open: the places marked on the screen, each set up
    private var newLayoutSection: some View {
        Section {
            HStack {
                Text("Arrange the windows of the shown space, then save them with their places.")
                    .foregroundColor(.secondary)
                Spacer()
                Button("Save This Space…") { run(.askToSaveLayoutPreset) }
            }
        } header: {
            Text("New Layout")
        }
    }

    // MARK: - Texts

    private func title(of space: Space) -> String { Self.title(of: space, config: configuration.config) }

    /// "Space 3", or "Space 3 (Mail)" for a space with a name
    static func title(of space: Space, config: AppConfig) -> String {
        let name = config.name(of: space).map { space.icon?.prefixing($0) ?? $0 }
        return name.map { String(localized: "Space \(space.index) (\($0))") } ?? String(localized: "Space \(space.index)")
    }

    /// The width to height of the display a variant is for: its shape, else a common display
    static func ratio(of variant: SavedLayout.Variant?) -> CGFloat {
        switch variant?.when["shape"]?.stringValue.flatMap(DisplayFacts.Shape.init(rawValue:)) {
        case .superwide: return 32 / 9
        case .ultrawide: return 21 / 9
        case .square: return 1
        case .portrait: return 10 / 16
        case .tall: return 9 / 21
        case .landscape, nil: return 16 / 10
        }
    }

    /// The apps of the first variant, the displays of the variants, the choices, the spaces that keep the layout and
    /// the number of rules that name it
    private func summary(of name: String, _ layout: SavedLayout) -> String {
        var parts = [(layout.variants.first?.plan.orderedPlaces.map(\.app) ?? []).joined(separator: ", "),
                     layout.variants.map(\.title).joined(separator: "; ")]
        if layout.opensApps { parts.append(String(localized: "opens what is missing")) }
        if layout.opensAtLaunch { parts.append(String(localized: "opens its apps at launch")) }
        if layout.floatsOthers { parts.append(String(localized: "others float")) }
        let keeping = keepingSpaces(name)
        if !keeping.isEmpty { parts.append(String(localized: "kept by space \(keeping.map { "\($0.index)" }.joined(separator: ", "))")) }
        let rules = configuration.config.rules.filter { $0.slot?.layout == name }.count
        if rules > 0 { parts.append(String(localized: "rules: \(rules)")) }
        return parts.joined(separator: " · ")
    }

    /// Opens the editor of the layout the layout menu asked for
    private func takeEditRequest() {
        guard let request = navigation.layoutToEdit else { return }
        navigation.layoutToEdit = nil
        guard layouts.layouts[request.name] != nil else { return }
        selected = request.name
        editingFrom = request.space
        editing = request.name
    }

    private var editingSpace: Space? { editingFrom.flatMap { index in spaces.first { $0.index == index } } }

    /// The editor's way to read a space's windows as places, in their arrangement now
    private func takingWindows(of space: Space) -> SavedLayoutEditor.Source {
        SavedLayoutEditor.Source(space: space.index) { [layoutManager] in await layoutManager?.spaceToSave(space)?.plan }
    }

    private func keepingSpaces(_ name: String) -> [Space] {
        spaces.filter { configuration.config.keptLayout(of: $0) == name }
    }

    private func removalMessage(_ name: String) -> String {
        let keeping = keepingSpaces(name)
        let rules = configuration.config.rules.filter { $0.slot?.layout == name }
        var text = String(localized: "The file layouts/\(name).json is deleted.")
        if !keeping.isEmpty {
            text += " " + String(localized: "Space \(keeping.map { "\($0.index)" }.joined(separator: ", ")) no longer keeps it.")
        }
        if !rules.isEmpty {
            text += " " + String(localized: "The slot of the rules in lines \(rules.map { "\($0.line)" }.joined(separator: ", ")) is removed.")
        }
        return text
    }

    // MARK: - Actions

    private func display(of space: Space) -> DisplayFacts? {
        DisplayFacts.of(space, in: DisplayFacts.connected())
    }

    /// Runs a command and shows what went wrong
    private func run(_ command: Command, then done: @escaping () -> Void = {}) {
        Task {
            do {
                _ = try await perform(command)
                done()
            } catch {
                problem = (error as? CommandFailure)?.message ?? error.localizedDescription
            }
        }
    }

    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(".") && !name.contains("/") && !name.hasPrefix("-")
    }

    /// Writes a changed layout, under a new name when it was renamed
    private func save(_ layout: SavedLayout, as name: String, replacing oldName: String) {
        guard Self.isValidName(name) else {
            problem = String(localized: "A layout name cannot be empty, start with a dash or contain a dot or a slash.")
            return
        }
        guard name == oldName || layouts.layouts[name] == nil else {
            problem = String(localized: "A layout \"\(name)\" exists already.")
            return
        }
        do {
            if name != oldName {
                try layouts.rename(oldName, to: name)
                configuration.renameLayoutPresetReferences(from: oldName, to: name)
                if selected == oldName { selected = name }
            }
            try layouts.save(layout, named: name)
            editing = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func remove(_ name: String) {
        do {
            try layouts.remove(named: name)
            configuration.removeLayoutPresetReferences(to: name)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The editor of a saved layout: its name and choices, and for every place of every variant the title its window
/// has to match and how the window is opened when it is missing
struct SavedLayoutEditor: View {
    /// A space whose windows can replace the places of the shown variant
    struct Source {
        let space: Int
        let plan: () async -> LayoutPlan?
    }

    let catalog: AppCatalog
    let source: Source?
    let save: (String, SavedLayout) -> Void
    let cancel: () -> Void
    @State private var name: String
    @State private var layout: SavedLayout
    @State private var variant = 0
    @State private var place = 0
    @State private var addingVariant = false

    init(name: String, layout: SavedLayout, catalog: AppCatalog, from source: Source? = nil,
         save: @escaping (String, SavedLayout) -> Void, cancel: @escaping () -> Void) {
        self.catalog = catalog
        self.source = source
        self.save = save
        self.cancel = cancel
        _name = State(initialValue: name)
        _layout = State(initialValue: layout)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name)
                    Toggle("Open what is missing when applied", isOn: $layout.opensApps)
                    Toggle("Open its apps when TilingBud starts", isOn: $layout.opensAtLaunch)
                    OtherWindowsPicker(floatsOthers: $layout.floatsOthers)
                }
                Section {
                    HStack {
                        if layout.variants.count > 1 {
                            Picker("Display", selection: $variant) {
                                ForEach(layout.variants.indices, id: \.self) { index in
                                    Text(verbatim: layout.variants[index].title).tag(index)
                                }
                            }
                        } else if let only = layout.variants.first {
                            LabeledContent("Display") { Text(verbatim: only.title) }
                        }
                        Button("Add Variant…") { addingVariant = true }
                            .disabled(layout.newVariantConditions.isEmpty)
                            .popover(isPresented: $addingVariant, arrowEdge: .bottom) {
                                NewVariantForm(layout: layout, source: variant, cancel: { addingVariant = false }) { when, mode in
                                    variant = layout.addVariant(when: when, mode: mode, placesOf: variant)
                                    addingVariant = false
                                }
                            }
                    }
                    placeChoice
                    if let source {
                        Button("Take Windows from Space \(source.space)") { Task { await take(from: source) } }
                            .help("The windows of the space and their arrangement replace the places of this variant; a folder or file a window does not show now is kept")
                    }
                    if layout.variants.count > 1 {
                        Button("Remove Variant", role: .destructive) {
                            layout.variants.remove(at: variant)
                            variant = min(variant, layout.variants.count - 1)
                        }
                    }
                }
                if let plan = shownPlan, plan.orderedPlaces.indices.contains(place) {
                    Section { placeFields(variant: variant, index: place) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Cancel", role: .cancel) { cancel() }
                Spacer()
                Button("Save") { save(name.trimmingCharacters(in: .whitespaces), layout) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 460, height: 520)
    }

    /// Replaces the shown variant's places by the space's windows; nothing is saved before "Save"
    private func take(from source: Source) async {
        guard layout.variants.indices.contains(variant), var plan = await source.plan(), !plan.orderedPlaces.isEmpty else { return }
        let earlier = layout.variants[variant].plan.orderedPlaces
        for (index, place) in PlaceMatching.keepingDetails(plan.orderedPlaces, from: earlier).enumerated() {
            plan.replacePlace(at: index, with: place)
        }
        layout.variants[variant].plan = plan
        place = 0
    }

    private var shownPlan: LayoutPlan? {
        layout.variants.indices.contains(variant) ? layout.variants[variant].plan : nil
    }

    /// The place whose fields are shown, chosen on the sketch of the screen; a stack draws one window for all its places,
    /// so they are chosen by app there
    @ViewBuilder private var placeChoice: some View {
        if let plan = shownPlan {
            if PlanSketch.cells(of: plan, in: CGRect(x: 0, y: 0, width: 1, height: 1)).count == plan.orderedPlaces.count {
                PlanSketch(plan: plan, icon: catalog.icon(for:), selected: place) { place = $0 }
                    .frame(height: 130)
                    .onChange(of: variant) { place = 0 }
            } else {
                Picker("Place", selection: $place) {
                    ForEach(plan.orderedPlaces.indices, id: \.self) { index in
                        Text(verbatim: plan.orderedPlaces[index].app).tag(index)
                    }
                }
                .onChange(of: variant) { place = 0 }
            }
        }
    }

    @ViewBuilder private func placeFields(variant: Int, index: Int) -> some View {
        let place = Binding(get: { layout.variants[variant].plan.orderedPlaces[index] },
                            set: { layout.variants[variant].plan.replacePlace(at: index, with: $0) })
        AppLabel(name: place.wrappedValue.app, catalog: catalog)
        PlaceFields(place: place)
    }
}

/// A new variant of a saved layout: the display it is for and how it arranges the places of the variant it starts from
private struct NewVariantForm: View {
    let layout: SavedLayout
    let source: Int
    let cancel: () -> Void
    let add: ([String: TOMLValue], LayoutMode) -> Void
    @State private var when: [String: TOMLValue]
    @State private var mode: LayoutMode

    init(layout: SavedLayout, source: Int, cancel: @escaping () -> Void, add: @escaping ([String: TOMLValue], LayoutMode) -> Void) {
        self.layout = layout
        self.source = source
        self.cancel = cancel
        self.add = add
        _when = State(initialValue: layout.newVariantConditions.first ?? [:])
        _mode = State(initialValue: .stacked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Variant").font(.headline)
            Picker("For", selection: $when) {
                ForEach(layout.newVariantConditions, id: \.self) { condition in
                    Text(verbatim: SavedLayout.Variant(when: condition, plan: LayoutPlan(mode: .bsp)).title).tag(condition)
                }
            }
            Picker("Arrangement", selection: $mode) {
                ForEach(LayoutMode.allCases.filter { $0 != .off }, id: \.self) { mode in
                    Text(verbatim: mode.shortName).tag(mode)
                }
            }
            Text("Windows as in “\(layout.variants[source].title)”").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }
                Button("Add") { add(when, mode) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 280)
    }
}

/// What a place of a saved layout matches and opens, and whether it parks: in the editor of Settings and in the
/// window that saves a space
struct PlaceFields: View {
    @Binding var place: PlaceMatch
    /// The title of the place's window now, while a space is saved; taken as the pattern with one click
    var currentTitle: String?

    var body: some View {
        // Short labels, the hint inside the field: the save window is narrow
        LabeledContent("Window title") {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    TextField("Window title", text: optional(\.title), prompt: Text("Optional, regular expression"))
                        .labelsHidden()
                    if let currentTitle, !currentTitle.isEmpty {
                        Button("Use Current") { place.title = Self.pattern(matching: currentTitle) }
                            .help("Matches exactly the title the window has now")
                    }
                }
                if let currentTitle, !currentTitle.isEmpty {
                    Text("Now: \(currentTitle)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        LabeledContent("Project") {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    TextField("Project", text: optional(\.project), prompt: Text("Optional, a folder opened first"))
                        .labelsHidden()
                    Button("Choose…") { choose(\.project, folders: true) }
                }
                if isProjectFromTitle {
                    Label("Found in the window title", systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        LabeledContent("File or folder") {
            HStack {
                TextField("File or folder", text: optional(\.file), prompt: Text("Optional, opened with the app"))
                    .labelsHidden()
                Button("Choose…") { choose(\.file, folders: false) }
            }
        }
        TextField("Link", text: optional(\.url), prompt: Text("Optional, opened with the app"))
        TextField("Start arguments", text: Binding(
            get: { (place.arguments ?? []).joined(separator: " ") },
            set: { text in
                let words = text.split(separator: " ").map(String.init)
                place.arguments = words.isEmpty ? nil : words
            }), prompt: Text("Optional, separated by spaces"))
        Toggle(isOn: $place.parks) {
            Text("Park other windows of the app here")
            Text("A new window takes the place and the one there is minimized; back from the Dock, it swaps again")
        }
    }

    /// A pattern that matches this title and no other: the title with the characters of patterns taken literally
    static func pattern(matching title: String) -> String {
        "^" + NSRegularExpression.escapedPattern(for: title) + "$"
    }

    /// Whether the project is the one the window's title names, as saving found it
    private var isProjectFromTitle: Bool {
        guard let project = place.project, let file = place.file, let currentTitle else { return false }
        return PlaceMatch.project(of: file, title: currentTitle) == project
    }

    /// A file or folder from the macOS open panel, written as the field shows paths (with "~"), as a sheet of the window
    /// the place is edited in; only folders for a project
    private func choose(_ key: WritableKeyPath<PlaceMatch, String?>, folders: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            place[keyPath: key] = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    /// An optional text as a field: an empty field is no value
    private func optional(_ key: WritableKeyPath<PlaceMatch, String?>) -> Binding<String> {
        Binding(get: { place[keyPath: key] ?? "" },
                set: { place[keyPath: key] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })
    }
}

/// The places of a plan on a screen drawn as the Layout page draws its screens: a window per place with the icon
/// of its app (or the app's first letters without one)
struct PlanSketch: View {
    let plan: LayoutPlan
    var icon: ((String) -> NSImage)?
    /// The place drawn as chosen, and what a click on a place does (nothing without it, the click goes to the view
    /// around the sketch)
    var selected: Int?
    var select: ((Int) -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let gap = max(min(geometry.size.width, geometry.size.height) / 30, 1.5)
            ForEach(Array(Self.cells(of: plan, in: CGRect(origin: .zero, size: geometry.size).insetBy(dx: gap / 2, dy: gap / 2))
                .enumerated()), id: \.offset) { index, cell in
                let frame = cell.frame.insetBy(dx: gap / 2, dy: gap / 2)
                let size = min(frame.width, frame.height) * 0.45
                MiniWindow(isFront: index == selected)
                    .overlay {
                        if index == selected {
                            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
                    .overlay {
                        if let icon {
                            Image(nsImage: icon(cell.place.app)).resizable().frame(width: size, height: size)
                        } else {
                            Text(verbatim: String(cell.place.app.prefix(2))).font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if cell.place.parks {
                            Image(systemName: "square.stack").font(.system(size: max(size * 0.45, 6))).padding(2)
                                .help("Parks other windows of the app")
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let project = cell.place.project {
                            Image(systemName: "folder.fill").font(.system(size: max(size * 0.45, 6))).padding(2)
                                .foregroundStyle(.secondary)
                                .help(Text("Opens the project \((project as NSString).lastPathComponent)"))
                        }
                    }
                    .frame(width: max(frame.width, 1), height: max(frame.height, 1))
                    .contentShape(Rectangle())
                    .onTapGesture { select?(index) }
                    .allowsHitTesting(select != nil)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }

    /// The area of every place: the tree's splits for `bsp`, the main area beside the others for `main`, one box
    /// for a stack
    static func cells(of plan: LayoutPlan, in area: CGRect) -> [(frame: CGRect, place: PlaceMatch)] {
        switch plan.mode {
        case .bsp:
            return plan.tree.map { cells(of: $0, in: area) } ?? []
        case .main:
            let places = plan.places
            let count = min(max(1, plan.mainCount ?? 1), places.count)
            guard places.count > count else { return column(places, in: area) }
            let width = area.width * (plan.mainRatio ?? 0.5)
            let (main, rest) = area.divided(atDistance: width, from: .minXEdge)
            return column(Array(places.prefix(count)), in: main) + column(Array(places.dropFirst(count)), in: rest)
        case .scroll:
            // The columns side by side by their widths, the whole row shrunk to the area; each column split for its places
            let columns = plan.placeColumns
            let total = columns.map(\.width).reduce(0, +)
            var x = area.minX
            return columns.flatMap { column in
                let width = total > 0 ? area.width * column.width / total : 0
                defer { x += width }
                return Self.column(Array(plan.places[column.places]), in: CGRect(x: x, y: area.minY, width: width, height: area.height))
            }
        case .stacked, .off:
            return plan.places.first.map { [(area, $0)] } ?? []
        }
    }

    private static func cells(of node: PlanNode, in area: CGRect) -> [(frame: CGRect, place: PlaceMatch)] {
        switch node {
        case .place(let match):
            return [(area, match)]
        case .split(let axis, let ratio, let first, let second):
            let (a, b) = axis == .horizontal
                ? area.divided(atDistance: area.width * ratio, from: .minXEdge)
                : area.divided(atDistance: area.height * ratio, from: .minYEdge)
            return cells(of: first, in: a) + cells(of: second, in: b)
        }
    }

    private static func column(_ places: [PlaceMatch], in area: CGRect) -> [(frame: CGRect, place: PlaceMatch)] {
        let height = area.height / CGFloat(max(places.count, 1))
        return places.enumerated().map { index, place in
            (CGRect(x: area.minX, y: area.minY + height * CGFloat(index), width: area.width, height: height), place)
        }
    }
}
