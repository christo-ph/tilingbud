// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceLayoutChoices.swift
//  TilingBud
//
//  What every surface offers for the layout of one space: its modes, the
//  saved layouts with their variant for its display, and what can be done with them, each with the command it runs.
//  "Layout of This Space" in the menu bar item's menu, "Layout of Space N" in the window menu, the control bar's Layout
//  and Presets buttons and `space --layout-choose` show it as one menu (`LayoutMenu`); the menu and the control bar
//  name the active layout from it. Nothing else lists modes or layouts.
//

import Foundation

nonisolated struct SpaceLayoutChoices: Equatable {

    struct Mode: Equatable {
        let mode: LayoutMode
        let isCurrent: Bool
        /// The space's windows as the mode would arrange them
        let preview: LayoutPlan?
    }

    struct Saved: Equatable {
        let name: String
        /// The variant for the space's display; nil when the layout has none there, so it cannot be applied
        let plan: LayoutPlan?
        let isActive: Bool
        /// Which of its variants is used, "landscape · 1 of 2"; nil when the layout has one variant or none is used
        let variant: String?
    }

    enum Action: Equatable {
        /// Shows every window of the space to scale (`space --overview`)
        case overview
        /// Writes the mode chosen by command into the configuration as the space's own
        case keepMode
        /// Back to the mode saved for the space
        case backToSaved(LayoutMode)
        /// Opens the save window
        case save
        /// Opens the editor of the saved layout arranging the space
        case editActive(String)
        /// Ends the saved layout arranging the space
        case stop(String)
        /// Opens Settings > Saved Layouts
        case edit
        /// Opens the layout settings
        case settings

        var title: String {
            switch self {
            case .overview: String(localized: "Overview of This Space")
            case .keepMode: String(localized: "Save for This Space")
            case .backToSaved(let mode): String(localized: "Back to Saved (\(mode.shortName))")
            case .save: String(localized: "Save Layout…")
            case .editActive(let name): String(localized: "Edit “\(name)”…")
            case .stop(let name): String(localized: "Stop Using “\(name)”")
            case .edit: String(localized: "Edit Saved Layouts…")
            case .settings: String(localized: "Layout Settings…")
            }
        }
    }

    /// A window an action opens, for the space
    enum Window: Equatable {
        case save, savedLayouts, settings
        /// The editor of one saved layout
        case editor(String)
    }

    /// What an entry does: a command, or a window to open
    enum Choice: Equatable {
        case run(Command)
        case open(Window)
    }

    let modes: [Mode]
    /// Saving the chosen mode for the space or going back
    let modeActions: [Action]
    /// By name
    let saved: [Saved]
    /// Saving, editing and stopping the active layout, editing all, the layout settings
    let actions: [Action]
    /// The space the commands act on; nil for the focused one, so they match the user's shortcuts
    let target: Int?

    /// The saved layout arranging the space
    var active: String? { saved.first(where: \.isActive)?.name }

    /// - Parameters:
    ///   - state: the space's mode, and the one saved for it while another is chosen
    ///   - kept: the saved layout the space keeps (`layout_preset`)
    ///   - variant: the position of a saved layout's variant for the space's display
    ///   - now: the space's arrangement now, which is the preview of its mode
    ///   - windows: the space's shown windows as places, which the other modes' previews arrange
    ///   - target: the space's index, nil for the focused space
    static func make(state: SpaceBarState, layouts: [String: SavedLayout], kept: String?,
                     variant: (SavedLayout) -> Int?, now: LayoutPlan? = nil, windows: [PlaceMatch] = [],
                     target: Int?) -> SpaceLayoutChoices {
        let places = now?.orderedPlaces ?? windows
        var previews = Dictionary(uniqueKeysWithValues: LayoutMode.allCases.map { ($0, LayoutPlan.preview(of: places, in: $0)) })
        if let now { previews[now.mode] = now }
        let modeActions: [Action] = state.saved.map { [.keepMode, .backToSaved($0)] } ?? []
        var actions: [Action] = [.overview, .save]
        if let kept { actions += [.editActive(kept), .stop(kept)] }
        actions += [.edit, .settings]
        return SpaceLayoutChoices(
            modes: LayoutMode.allCases.map { Mode(mode: $0, isCurrent: $0 == state.mode, preview: previews[$0]) },
            modeActions: modeActions,
            saved: layouts.sorted { $0.key < $1.key }.map { name, layout in
                let index = variant(layout)
                return Saved(name: name, plan: index.map { layout.variants[$0].plan }, isActive: name == kept,
                             variant: index.flatMap { index in
                                 layout.variants.count > 1
                                     ? String(localized: "\(layout.variants[index].title) · \(index + 1) of \(layout.variants.count)")
                                     : nil
                             })
            },
            actions: actions,
            target: target)
    }

    func command(for mode: LayoutMode) -> Command { .setLayout(.mode(mode), space: target) }

    func command(for saved: Saved) -> Command { .applyLayoutPreset(saved.name, space: target) }

    /// What an action does; the chooser and the save window open for this space, which need not be the focused one
    func choice(for action: Action) -> Choice {
        switch action {
        case .overview: .run(.showOverview(space: target))
        case .keepMode: .run(.setLayout(.save, space: target))
        case .backToSaved: .run(.setLayout(.reset, space: target))
        case .stop: .run(.clearLayoutPreset(space: target))
        case .save: .open(.save)
        case .editActive(let name): .open(.editor(name))
        case .edit: .open(.savedLayouts)
        case .settings: .open(.settings)
        }
    }
}
