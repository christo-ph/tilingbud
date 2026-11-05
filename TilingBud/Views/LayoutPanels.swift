// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutPanels.swift
//  TilingBud
//
//  The window that saves a space's arrangement under a name with the layout's choices
//  (`space --layout-save` without a name), opened by a shortcut, the layout menu or Settings. It stays in
//  front while apps are opened and follows the space: a sketch of the layout and an overlay that marks the place of
//  every window on the screen with its number; each place can be set up (title, document, parking) before it is saved.
//  It runs the command a shortcut runs, so it behaves as Settings > Saved Layouts does.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class LayoutPanels {

    /// Runs a command as a shortcut does, for saving, which shows what went wrong in its window
    var perform: (Command) async throws -> CommandResult = { _ in CommandResult() }
    /// A space as the save window shows it, read again whenever the desktop changes while the window is open
    var spaceToSave: (Space) async -> SpaceToSave? = { _ in nil }
    /// Fires when the windows on the desktop change
    var changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()
    /// The windows, for the apps' icons
    var windows: () -> [Window] = { [] }
    /// A window's frame now (window server coordinates), for the marks to follow it while it moves
    var currentFrame: (Int) -> CGRect? = { _ in nil }

    /// The space the save window is open for: rules leave the windows that open there, which are to join the layout
    private(set) var savingSpaceID: Int?

    private var panel: NSPanel?
    /// The marks of the places on the screen while saving
    private var overlay: NSPanel?
    /// Keeps the save window up to date while it is open
    private var following: AnyCancellable?
    /// What the save window and its marks show while it is open
    private var overlayModel: LayoutSaveModel?
    /// How long the desktop has to rest before the save window reads it again: the layout arranges a new window first
    private static let followDelay: RunLoop.SchedulerTimeType.Stride = .milliseconds(400)

    /// The save window, which stays in front while the user opens and arranges apps and follows what changes on the
    /// space: new windows join the list, the sketch and the marks on the screen
    func askToSave(_ space: Space) {
        let saving = LayoutSaving(name: "")
        let title = SavedLayoutsPage.title(of: space, config: ConfigStore.shared.config)
        Task { [weak self] in
            guard let self else { return }
            let model = LayoutSaveModel(await spaceToSave(space) ?? SpaceToSave(plan: LayoutPlan(mode: .bsp), windowIDs: [], frames: []))
            show(LayoutSaveView(spaceTitle: title, model: model, catalog: AppCatalog.current(windows: windows()), saving: saving,
                                save: { [weak self] saving in
                                    var request = saving
                                    request.space = space.index
                                    return await self?.save(request)
                                },
                                close: { [weak self] in self?.close() }))
            showOverlay(model)
            savingSpaceID = space.id
            following = changes.debounce(for: Self.followDelay, scheduler: RunLoop.main).sink { [weak self] in
                Task { await self?.follow(space, into: model) }
            }
        }
    }

    func close() {
        following = nil
        savingSpaceID = nil
        panel?.orderOut(nil)
        overlay?.orderOut(nil)
        overlay = nil
        overlayModel = nil
    }

    /// A window moved or changed size: its mark follows at once, as the border does
    func windowMoved(_ windowID: Int) {
        guard following != nil, let model = overlayModel, model.space.windowIDs.contains(windowID),
              let frame = currentFrame(windowID) else { return }
        model.move(windowID, to: frame)
        placeOverlay(model)
    }

    /// Reads the space again and shows it, keeping what was set up for windows still there
    private func follow(_ space: Space, into model: LayoutSaveModel) async {
        guard following != nil, let now = await spaceToSave(space) else { return }
        model.update(now)
        placeOverlay(model)
    }

    /// Saves and closes; returns why it failed
    private func save(_ request: LayoutSaving) async -> String? {
        do {
            _ = try await perform(.saveLayoutPreset(request))
            close()
            return nil
        } catch {
            return (error as? CommandFailure)?.message ?? error.localizedDescription
        }
    }

    /// Shows the save window in the middle of the screen
    private func show(_ view: some View) {
        close()
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        // The panel takes the size of its content and grows when a place opens or a window joins
        let content = NSHostingView(rootView: view)
        panel.contentView = content
        panel.placeInTheMiddle()
        // An app without a Dock icon has to come to the front for the panel to take the keys
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Marks the places over the windows, below the save window, on the space it was opened on
    private func showOverlay(_ model: LayoutSaveModel) {
        overlayModel = model
        let overlay = Self.makeOverlay()
        self.overlay = overlay
        overlay.contentView = NSHostingView(rootView: LayoutSaveOverlay(model: model, catalog: AppCatalog.current(windows: windows())))
        placeOverlay(model)
        panel?.orderFront(nil)
    }

    private func placeOverlay(_ model: LayoutSaveModel) {
        guard let overlay else { return }
        guard let bounds = model.bounds else {
            overlay.orderOut(nil)
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        overlay.setFrame(ControlBarController.cocoaFrame(bounds, primaryDisplayHeight: primaryHeight), display: true)
        overlay.orderFront(nil)
    }

    /// The marks only show; clicks go through to the windows below, which the user keeps working with
    private static func makeOverlay() -> NSPanel {
        let overlay = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        overlay.hidesOnDeactivate = false
        // Above the windows it marks, below the save window
        overlay.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        overlay.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        return overlay
    }

    /// Stays in front of other apps until it is closed with its buttons, so apps can be opened while it is shown
    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Opens on the space shown now, not on the space it was opened on last
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }
}

/// What the save window and the overlay share: the arrangement with the places as edited, and the window open in the
/// list and the one under the mouse
@MainActor
final class LayoutSaveModel: ObservableObject {
    @Published private(set) var space: SpaceToSave
    /// The window whose place is open in the list
    @Published var expanded: Int?
    /// The window whose place is under the mouse in the list
    @Published var hovered: Int?

    init(_ space: SpaceToSave) {
        self.space = space
    }

    var places: [PlaceMatch] { space.plan.orderedPlaces }

    /// The area all marks take (window server coordinates)
    var bounds: CGRect? { space.frames.reduce(nil) { $0?.union($1) ?? $1 } }

    func setPlace(_ place: PlaceMatch, at index: Int) {
        space.plan.replacePlace(at: index, with: place)
    }

    /// A window's frame now, while it moves
    func move(_ windowID: Int, to frame: CGRect) {
        guard let index = space.windowIDs.firstIndex(of: windowID), space.frames[index] != frame else { return }
        space.frames[index] = frame
    }

    /// Takes the space as it is now; a window still there keeps its place as set up
    func update(_ now: SpaceToSave) {
        var now = now
        for (index, id) in now.windowIDs.enumerated() {
            guard let before = space.windowIDs.firstIndex(of: id) else { continue }
            now.plan.replacePlace(at: index, with: places[before])
        }
        space = now
        if let expanded, !now.windowIDs.contains(expanded) { self.expanded = nil }
        if let hovered, !now.windowIDs.contains(hovered) { self.hovered = nil }
    }
}

/// The name, the places with their settings and the choices for saving a space's arrangement; an existing name is
/// replaced after saying so
struct LayoutSaveView: View {
    @ObservedObject var layouts = LayoutStore.shared
    let spaceTitle: String
    @ObservedObject var model: LayoutSaveModel
    let catalog: AppCatalog
    /// Saves; returns why it failed
    let save: (LayoutSaving) async -> String?
    let close: () -> Void

    @State private var saving: LayoutSaving

    init(layouts: LayoutStore = .shared, spaceTitle: String, model: LayoutSaveModel, catalog: AppCatalog,
         saving: LayoutSaving = LayoutSaving(name: ""), save: @escaping (LayoutSaving) async -> String?, close: @escaping () -> Void) {
        self.layouts = layouts
        self.spaceTitle = spaceTitle
        self.model = model
        self.catalog = catalog
        self.save = save
        self.close = close
        _saving = State(initialValue: saving)
    }
    @State private var problem: String?

    private var name: String { saving.name.trimmingCharacters(in: .whitespaces) }
    private var exists: Bool { layouts.layouts[name] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save \(spaceTitle) as a Layout").font(.headline)
            preview
            Form {
                LayoutNameField(saving: $saving)
            }
            .formStyle(.columns)
            if model.places.isEmpty {
                Text("No windows are arranged on this space yet. Open the apps for the layout; they appear here.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.space.windowIDs.enumerated()), id: \.element) { index, window in
                        placeRow(index, window: window)
                    }
                }
            }
            Form {
                LayoutSavingChoices(saving: $saving)
            }
            .formStyle(.columns)
            if exists {
                Text("A layout of this name exists; saving replaces its variant for the display of this space.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button(exists ? "Replace" : "Save") {
                    var request = saving
                    request.name = name
                    request.replace = exists
                    // The fields of each place hold what is kept, so the documents are read and taken from them
                    request.keepsDetails = true
                    request.places = model.places
                    guard SavedLayoutsPage.isValidName(request.name) else {
                        problem = String(localized: "A layout name cannot be empty, start with a dash or contain a dot or a slash.")
                        return
                    }
                    Task { problem = await save(request) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.places.isEmpty || name.isEmpty)
            }
        }
        // The title bar is see-through and already leaves room above the title
        .padding([.horizontal, .bottom], 20)
        .frame(width: 580)
    }

    /// The layout as it will be saved, across the width of the window in the shape of the space's windows
    private var preview: some View {
        let bounds = model.bounds ?? CGRect(x: 0, y: 0, width: 16, height: 10)
        let ratio = max(min(bounds.width / max(bounds.height, 1), 4), 0.5)
        return PlanSketch(plan: model.space.plan, icon: catalog.icon(for:))
            .frame(width: min(Self.previewWidth, Self.previewHeight * ratio), height: min(Self.previewHeight, Self.previewWidth / ratio))
            .frame(maxWidth: .infinity)
    }

    private static let previewWidth: CGFloat = 540
    private static let previewHeight: CGFloat = 170

    /// A place with its number as on the screen; open, its settings
    private func placeRow(_ index: Int, window: Int) -> some View {
        let isOpen = model.expanded == window
        let place = Binding(get: { model.places[index] }, set: { model.setPlace($0, at: index) })
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                model.expanded = isOpen ? nil : window
            } label: {
                HStack(spacing: 8) {
                    PlaceNumber(number: index + 1, isMarked: isOpen || model.hovered == window)
                    AppLabel(name: model.places[index].app, catalog: catalog)
                    if model.places[index].parks {
                        Image(systemName: "square.stack").foregroundStyle(.secondary).help("Parks other windows of the app")
                    }
                    Spacer()
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                Form {
                    PlaceFields(place: place, currentTitle: index < model.space.titles.count ? model.space.titles[index] : nil)
                }
                .formStyle(.columns)
                .padding(.leading, 30)
            }
        }
        .padding(6)
        .background(model.hovered == window ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { inside in model.hovered = inside ? window : (model.hovered == window ? nil : model.hovered) }
    }
}

/// The marks over the windows while saving: the area of each place with its number and app; the place under the
/// mouse in the list or open there stands out
struct LayoutSaveOverlay: View {
    @ObservedObject var model: LayoutSaveModel
    let catalog: AppCatalog

    var body: some View {
        let origin = model.bounds?.origin ?? .zero
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.space.windowIDs.enumerated()), id: \.element) { index, window in
                let frame = model.space.frames[index]
                let isMarked = model.hovered == window || model.expanded == window
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(isMarked ? 0.32 : 0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: isMarked ? 3 : 1.5))
                    .overlay {
                        HStack(spacing: 10) {
                            PlaceNumber(number: index + 1, isMarked: true)
                            AppLabel(name: model.places[index].app, catalog: catalog)
                            if model.places[index].parks { Image(systemName: "square.stack") }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                    }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX - origin.x, y: frame.minY - origin.y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The number of a place in a circle, as the overlay and the list show it
struct PlaceNumber: View {
    let number: Int
    let isMarked: Bool

    var body: some View {
        Text(verbatim: "\(number)")
            .font(.caption.weight(.bold).monospacedDigit())
            .frame(minWidth: 20, minHeight: 20)
            .background(Circle().fill(isMarked ? Color.accentColor : Color.secondary.opacity(0.25)))
            .foregroundStyle(isMarked ? Color.white : Color.primary)
    }
}

/// The name of a new layout, in Settings and in the window that saves a space
struct LayoutNameField: View {
    @Binding var saving: LayoutSaving

    var body: some View {
        TextField("Name", text: $saving.name, prompt: Text("For example Coding"))
    }
}

/// The choices of a new layout; each place keeps its document itself
struct LayoutSavingChoices: View {
    @Binding var saving: LayoutSaving

    var body: some View {
        Toggle("Use for this space", isOn: $saving.keepsForSpace)
        Toggle("Open what is missing when applied", isOn: $saving.opensApps)
        Toggle("Open its apps when TilingBud starts", isOn: $saving.opensAtLaunch)
        OtherWindowsPicker(floatsOthers: $saving.floatsOthers)
    }
}

/// What happens to windows of no place while a layout arranges the space: they join it (the default) or float
struct OtherWindowsPicker: View {
    @Binding var floatsOthers: Bool

    var body: some View {
        Picker("Windows of other apps", selection: $floatsOthers) {
            Text("Join the layout").tag(false)
            Text("Float over it").tag(true)
        }
        .pickerStyle(.segmented)
    }
}
