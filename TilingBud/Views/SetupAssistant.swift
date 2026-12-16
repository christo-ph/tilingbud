// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SetupAssistant.swift
//  TilingBud
//
//  The setup assistant of the first start: a welcome, the permissions, the recommended settings in
//  one step ("Use Recommended") or one by one with a preview each, and a last page with what to try. Every step can
//  be skipped; a skipped assistant leaves the defaults. It opens in place of the permission window at launch until it
//  was closed once (also when a start writes a new configuration file), and Settings > General opens it again.
//

import SwiftUI
import AppKit
import Combine

@MainActor
final class SetupAssistantModel: ObservableObject {

    enum Page: Hashable {
        case welcome
        case permissions
        case recommended
        case group(RecommendedSettings.Group)
        case done
    }

    @Published var page: Page = .welcome
    /// The groups offered here, in the order of their pages
    let groups: [RecommendedSettings.Group]
    /// The groups chosen one by one; all of them are on until the user turns one off, but the opt-in ones
    @Published var chosen: Set<RecommendedSettings.Group>
    /// What was written, for the last page
    @Published private(set) var applied: Set<RecommendedSettings.Group> = []
    /// The control bar as chosen on its page
    @Published var controlBarChoice = RecommendedSettings.ControlBarChoice()

    let requirements: RequirementsModel
    /// What the recommended settings depend on here (the Mac, the file); read again for every page and when applying
    private let readContext: () -> RecommendedSettings.Context
    /// Writes the chosen groups (into the configuration file in the app)
    private let write: (Set<RecommendedSettings.Group>, RecommendedSettings.Context) -> Void

    /// - Parameter workspacesRecommended: Offers the space mode: workspaces are recommended here and not in use yet
    init(requirements: RequirementsModel, workspacesRecommended: Bool = false,
         context: @escaping () -> RecommendedSettings.Context,
         write: @escaping (Set<RecommendedSettings.Group>, RecommendedSettings.Context) -> Void) {
        groups = RecommendedSettings.offered(workspacesRecommended: workspacesRecommended)
        chosen = RecommendedSettings.recommended(among: groups)
        self.requirements = requirements
        readContext = context
        self.write = write
    }

    /// The pages in order, the groups one by one only after "Choose One by One"
    var order: [Page] { [.welcome, .permissions, .recommended] + groups.map { .group($0) } + [.done] }

    /// Whether the written settings take effect only when TilingBud starts again (the space mode)
    var needsRestart: Bool { applied.contains(.spaces) }

    /// The dots at the bottom: welcome, permissions, the recommended settings (with their steps), done
    var progress: (index: Int, count: Int) {
        switch page {
        case .welcome: return (0, 4)
        case .permissions: return (1, 4)
        case .recommended, .group: return (2, 4)
        case .done: return (3, 4)
        }
    }

    func next() {
        guard let index = order.firstIndex(of: page), index + 1 < order.count else { return }
        if page == groups.last.map({ .group($0) }) {
            apply(chosen)
            page = .done
            return
        }
        page = order[index + 1]
    }

    func back() {
        guard let index = order.firstIndex(of: page), index > 0 else { return }
        page = order[index - 1]
    }

    func useRecommended() {
        controlBarChoice = RecommendedSettings.ControlBarChoice()
        apply(RecommendedSettings.recommended(among: groups))
        page = .done
    }

    func skipRecommended() {
        applied = []
        page = .done
    }

    func chooseOneByOne() {
        page = groups.first.map { .group($0) } ?? .done
    }

    /// What the recommended settings would change here, for the previews and the shortcuts page
    var context: RecommendedSettings.Context {
        var context = readContext()
        context.controlBar = controlBarChoice
        return context
    }

    var shortcutPlan: CommandCatalog.RecommendedPlan {
        CommandCatalog.recommendedPlan(existing: context.shortcuts)
    }

    private func apply(_ groups: Set<RecommendedSettings.Group>) {
        write(groups, context)
        applied = groups
    }
}

struct SetupAssistantView: View {
    @ObservedObject var model: SetupAssistantModel
    @ObservedObject var permissions: PermissionMonitor
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, 40)
                .padding(.top, 36)
                .id(model.page)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 640, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.spring(response: 0.45, dampingFraction: 0.9), value: model.page)
    }

    @ViewBuilder private var content: some View {
        switch model.page {
        case .welcome: WelcomePage()
        case .permissions: PermissionsPage(model: model, permissions: permissions)
        case .recommended: RecommendedPage(model: model)
        case .group(let group): GroupPage(group: group, model: model)
        case .done: DonePage(applied: model.applied)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            ProgressDots(index: model.progress.index, count: model.progress.count)
            Spacer()
            switch model.page {
            case .welcome:
                Button("Later", action: onClose)
                Button("Get Started") { model.next() }
                    .keyboardShortcut(.defaultAction)
            case .permissions:
                Button("Back") { model.back() }
                Button(permissions.isGranted(.accessibility) ? String(localized: "Continue") : String(localized: "Continue Without")) {
                    model.next()
                }
                .keyboardShortcut(.defaultAction)
            case .recommended:
                Button("Back") { model.back() }
                Button("Not Now") { model.skipRecommended() }
            case .group:
                Button("Back") { model.back() }
                Button("Continue") { model.next() }
                    .keyboardShortcut(.defaultAction)
            case .done:
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
    }
}

// MARK: - Pages

/// A page's picture on top, its title and one or two sentences, then what the page offers
private struct AssistantPage<Picture: View, Content: View>: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 18) {
            picture()
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                .background(Card())
            VStack(spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                Text(text)
                    .foregroundStyle(.primary.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
    }
}

private struct WelcomePage: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Welcome to TilingBud")
                .font(.largeTitle.weight(.semibold))
            Text("TilingBud arranges your windows as they open, shows your spaces in the menu bar and moves any window with one key. Two minutes, and it is set up.")
                .font(.title3)
                .foregroundStyle(.primary.opacity(0.75))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // The four layouts side by side, scaled to the page
            LayoutPreview(settings: LayoutSettings(), current: nil, drawnWidth: 116)
                .allowsHitTesting(false)
                .padding(.top, 8)
        }
        .padding(.top, 12)
    }
}

private struct PermissionsPage: View {
    @ObservedObject var model: SetupAssistantModel
    @ObservedObject var permissions: PermissionMonitor
    @ObservedObject private var requirements: RequirementsModel

    init(model: SetupAssistantModel, permissions: PermissionMonitor) {
        self.model = model
        self.permissions = permissions
        self.requirements = model.requirements
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("TilingBud needs your permission")
                .font(.title2.weight(.semibold))
            Text("Nothing happens until you click \"Request Access\": then macOS shows its dialog, or System Settings opens and TilingBud shows you the steps. This page updates by itself.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(requirements.statuses.filter(\.isPermission)) { status in
                        RequirementRow(status: status, permissions: permissions, model: requirements)
                    }
                }
            }
        }
        .onAppear { requirements.startPolling() }
        .onDisappear { requirements.stopPolling() }
    }
}

private struct RecommendedPage: View {
    @ObservedObject var model: SetupAssistantModel

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Make it yours in one click")
                    .font(.title2.weight(.semibold))
                Text("Recommended settings to start with. Each one can be changed later in Settings.")
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.groups.filter { !$0.isOptIn }, id: \.self) { group in
                    HStack(spacing: 14) {
                        Image(systemName: group.symbol)
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title).fontWeight(.medium)
                            Text(group.summary).font(.callout).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Card())
            Button("Use Recommended") { model.useRecommended() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            Button("Choose One by One") { model.chooseOneByOne() }
                .buttonStyle(.link)
        }
    }
}

private struct GroupPage: View {
    let group: RecommendedSettings.Group
    @ObservedObject var model: SetupAssistantModel

    var body: some View {
        AssistantPage(title: group.title, text: group.explanation) {
            picture
        } content: {
            VStack(spacing: 10) {
                if group == .spaces {
                    Label("Recommended on this Mac", systemImage: "star.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
                if group == .controlBar {
                    ControlBarChoiceControls(choice: $model.controlBarChoice)
                } else {
                    Toggle(isOn: Binding(get: { model.chosen.contains(group) },
                                         set: { on in if on { model.chosen.insert(group) } else { model.chosen.remove(group) } })) {
                        Text(group.choice)
                    }
                    .toggleStyle(.switch)
                }
                if group == .shortcuts { ShortcutList(plan: model.shortcutPlan) }
                if group == .layout, RecommendedSettings.swipeFingers(besides: model.context.spaceSwitchFingers) == nil {
                    Text("macOS switches spaces with three and four fingers, so the row scrolls only with ⌥ and the wheel.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var picture: some View {
        switch group {
        case .spaces:
            SpaceModePicture(mode: .virtual)
                .scaleEffect(1.6)
                .frame(width: 160, height: 72)
        case .keyboard:
            KeyboardPreview(config: { var keyboard = KeyboardConfig(); keyboard.capsLockControlEscape = true; return keyboard }())
                .allowsHitTesting(false)
        case .mouse:
            OptionDragPreview()
        case .shortcuts:
            ShortcutHighlights()
        case .layout:
            LayoutPreview(settings: { var settings = LayoutSettings(); settings.autoBalance = true; return settings }(), current: .bsp,
                          drawnWidth: 116)
                .allowsHitTesting(false)
        case .controlBar:
            ControlBarChoicePreview(choice: model.controlBarChoice)
        case .dock:
            HiddenDockPreview(hidden: model.chosen.contains(.dock))
        case .rules:
            FloatingAppsPreview()
        }
    }
}

/// The control bar's step: the bar or none, its edge, its actions; the group is always written
private struct ControlBarChoiceControls: View {
    @Binding var choice: RecommendedSettings.ControlBarChoice

    var body: some View {
        HStack(spacing: 20) {
            Toggle("Show the control bar", isOn: $choice.shows)
                .toggleStyle(.switch)
            ScreenEdgePicker(title: "Edge", edge: $choice.edge)
                .fixedSize()
                .disabled(!choice.shows)
            Toggle("Actions", isOn: $choice.actions)
                .disabled(!choice.shows)
        }
    }
}

/// A screen with arranged windows and the Dock at the bottom: shown it takes the windows' room, hidden it is dashed
/// and the windows reach the bottom edge
private struct HiddenDockPreview: View {
    let hidden: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.12))
            HStack(spacing: 6) {
                MiniWindow(isFront: true)
                VStack(spacing: 6) {
                    MiniWindow(isFront: false)
                    MiniWindow(isFront: false)
                }
            }
            .padding(8)
            .padding(.bottom, hidden ? 0 : 30)
            Capsule()
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: hidden ? [4, 3] : []))
                .background(Capsule().fill(Color.secondary.opacity(hidden ? 0 : 0.35)))
                .frame(width: 150, height: 22)
                .padding(.bottom, 6)
                .foregroundStyle(.secondary)
        }
        .frame(width: 260, height: 150)
        .animation(.easeInOut(duration: 0.3), value: hidden)
    }
}

/// The preview of the Control Bar page, drawn from the choice instead of the file
private struct ControlBarChoicePreview: View {
    let choice: RecommendedSettings.ControlBarChoice
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        let config = configuration.settingsConfig
        var bar = config.controlBar
        bar.show = choice.shows ? .docked : .off
        bar.edge = choice.edge
        if !choice.actions { bar.setSections(bar.sections(at: .end).filter { $0 != .actions }, at: .end) }
        return ControlBarScreenPreview(config: bar, borders: config.borders, settings: config.layoutSettings.withGaps(of: .bsp),
                                       drawnWidth: 360)
            .allowsHitTesting(false)
    }
}

private struct DonePage: View {
    let applied: Set<RecommendedSettings.Group>

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
            Text("You are all set")
                .font(.largeTitle.weight(.semibold))
            Text(applied.isEmpty
                 ? "TilingBud arranges your windows with its defaults. Settings has everything else."
                 : "TilingBud arranges your windows, with the recommended settings you chose.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if applied.contains(.spaces) {
                Label("TilingBud starts again when you click Done, with its workspaces.", systemImage: "arrow.clockwise")
                    .foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                tip("menubar.rectangle", "Your spaces are in the menu bar", "Click a space to go there, or press ⌃ and its number.")
                tip("sidebar.left", "The control bar is at the screen's edge", "It shows the space's layout and its windows; click to change them.")
                tip("keyboard", "Every shortcut on one page", "Settings > Shortcuts lists them, and the website has a cheat sheet.")
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Card())
            if let url = URL(string: "https://tilingbud.com/getting-started/shortcuts/") {
                Link("Open the Cheat Sheet", destination: url)
            }
        }
    }

    private func tip(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Parts

/// A rounded area in macOS's fill for grouped content, with a fine edge, clear in light and in dark
private struct Card: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.quaternary)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator))
    }
}

private struct ProgressDots: View {
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { each in
                Circle()
                    .fill(each == index ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Step \(index + 1) of \(count)"))
    }
}

/// The recommended shortcuts that would be added, the default ones they move to F1 to F4, and those left out because
/// their keys are in use
private struct ShortcutList: View {
    let plan: CommandCatalog.RecommendedPlan

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(Array(plan.add.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 8) {
                        KeyCaps(combo: entry.combo)
                        Text(entry.command.title).font(.caption).lineLimit(1)
                    }
                }
            }
            if !plan.remove.isEmpty {
                Text("Moved to F1 to F4: \(plan.remove.map(\.displayString).joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            if !plan.skipped.isEmpty {
                Text("Left out, the keys are in use: \(plan.skipped.map { $0.combo.displayString }.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(.top, 6)
            }
        }
        .frame(maxHeight: 110)
    }
}

/// Four shortcuts of the set as big keys
private struct ShortcutHighlights: View {
    private let examples: [(String, LocalizedStringKey)] = [
        ("lalt+h", "Focus left"), ("lalt+l", "Focus right"), ("ctrl+f1", "Space 7"), ("ctrl+alt+f2", "Send to space 8"),
    ]

    var body: some View {
        HStack(spacing: 34) {
            ForEach(Array(examples.enumerated()), id: \.offset) { _, example in
                if let combo = KeyCombo.parse(example.0) {
                    VStack(spacing: 10) {
                        KeyCaps(combo: combo)
                            .font(.title3)
                        Text(example.1).font(.callout).foregroundColor(.secondary)
                    }
                }
            }
        }
    }
}

/// A window moved from its middle with ⌥ held, back and forth
private struct OptionDragPreview: View {
    var body: some View {
        PlaysAFewTimes(steps: 2, interval: 1.1, animation: .spring(response: 0.6, dampingFraction: 0.8), key: 0) { step in
            HStack(spacing: 26) {
                Text("⌥")
                    .font(.system(size: 26, weight: .medium))
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 9).fill(step == 1 ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15)))
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12))
                    MiniWindow(isFront: true)
                        .frame(width: 96, height: 66)
                        .overlay(Image(systemName: "cursorarrow").font(.title3).offset(x: 6, y: 8))
                        .offset(x: step == 1 ? 110 : 18, y: step == 1 ? 46 : 14)
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                }
                .frame(width: 230, height: 130)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Arranged windows with a video call floating over them
private struct FloatingAppsPreview: View {
    var body: some View {
        ZStack {
            HStack(spacing: 4) {
                MiniWindow(isFront: false)
                VStack(spacing: 4) {
                    MiniWindow(isFront: false)
                    MiniWindow(isFront: false)
                }
            }
            .padding(6)
            .frame(width: 240, height: 140)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
            MiniWindow(isFront: true)
                .frame(width: 92, height: 64)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .overlay(Image(systemName: "video.fill").foregroundStyle(.white))
                .offset(x: 50, y: 22)
        }
        .allowsHitTesting(false)
    }
}

extension RequirementStatus {
    /// A permission of macOS, not a system setting or the command line tool
    fileprivate var isPermission: Bool {
        if case .permission = requirement { return true }
        return false
    }
}

// MARK: - Texts of the groups

extension RecommendedSettings.Group {
    var symbol: String {
        switch self {
        case .spaces: return "rectangle.3.group"
        case .keyboard: return "capslock"
        case .mouse: return "cursorarrow.motionlines"
        case .shortcuts: return "keyboard"
        case .layout: return "rectangle.split.2x2"
        case .controlBar: return "sidebar.left"
        case .dock: return "dock.rectangle"
        case .rules: return "macwindow.on.rectangle"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .spaces: return "Instant spaces, without Mission Control"
        case .keyboard: return "Caps Lock becomes Control"
        case .mouse: return "Move windows from anywhere"
        case .shortcuts: return "Shortcuts on the left Option key"
        case .layout: return "Equal sizes, rows that scroll"
        case .controlBar: return "The control bar"
        case .dock: return "Hide the Dock"
        case .rules: return "Calls and viewers float"
        }
    }

    /// One line for the overview
    var summary: LocalizedStringKey {
        switch self {
        case .spaces: return "Workspaces of TilingBud's own switch instantly; recommended on this macOS."
        case .keyboard: return "Held it is Control, tapped alone it is Escape."
        case .mouse: return "Hold ⌥ and drag inside a window to move it."
        case .shortcuts: return "Focus with ⌥ H J K L, spaces with ⌃ 1 to 6 and F1 to F4."
        case .layout: return "Windows share the space equally; swipe or ⌥ and the wheel scroll a row."
        case .controlBar: return "A strip on the left with the space's windows, its layout and actions."
        case .dock: return "Arranged windows get the Dock's height."
        case .rules: return "FaceTime, Photo Booth, VLC and Preview stay out of the layout."
        }
    }

    /// The sentences under the picture on the group's own page
    var explanation: LocalizedStringKey {
        switch self {
        case .spaces: return "On this macOS a window reaches another Mission Control space only by a visible drag. TilingBud's workspaces switch instantly and keep your spaces' names, layouts and rules. Afterwards, remove the other spaces in Mission Control."
        case .keyboard: return "Caps Lock is the left Control key, and Escape when you tap it alone. Escape becomes Caps Lock. It works in every app."
        case .mouse: return "Hold Option and drag anywhere inside a window to move it, not only at its title bar. Where you let go, the layout decides."
        case .shortcuts: return "Focus, swap and resize with the left Option key, so the right one still types special characters. Keys in use stay as they are."
        case .layout: return "When a window opens or closes, all windows share the space equally again. A scrolling row moves with a swipe, or with ⌥ and the wheel."
        case .controlBar: return "A strip along one edge shows the space, its layout and its windows, and actions like balancing them. The windows make room for it."
        case .dock: return "Arranged windows get the whole height of the screen. The Dock comes back when the pointer reaches the bottom edge. This changes the macOS setting \"Automatically hide and show the Dock\"."
        case .rules: return "Video calls, the camera, a player and the picture viewer float above the arranged windows. With several displays, a display's first spaces get stand-ins while it is away."
        }
    }

    /// The switch on the group's page
    var choice: LocalizedStringKey {
        switch self {
        case .spaces: return "Use TilingBud workspaces"
        case .keyboard: return "Use Caps Lock as Control and Escape"
        case .mouse: return "Move windows with ⌥ held"
        case .shortcuts: return "Add the recommended shortcuts"
        case .layout: return "Balance sizes and scroll rows"
        case .controlBar: return "Show the control bar"
        case .dock: return "Automatically hide and show the Dock"
        case .rules: return "Let these apps float"
        }
    }
}

/// Owns the assistant's window: at most one is shown
@MainActor
final class SetupAssistantController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let requirements: RequirementsModel
    /// Called with true when the assistant opens and with false when it closes
    var openChanged: (Bool) -> Void = { _ in }
    var isOpen: Bool { window != nil }
    private static let finishedKey = "setupAssistantFinished"
    private let defaults: UserDefaults

    init(requirements: RequirementsModel, defaults: UserDefaults = .standard) {
        self.requirements = requirements
        self.defaults = defaults
    }

    /// Opens at launch on the first start and on every later one until the user went through it to "Done"; "Later",
    /// the close button and quitting TilingBud leave it unfinished
    func opensAtLaunch(createdTheConfiguration: Bool) -> Bool {
        createdTheConfiguration || !defaults.bool(forKey: Self.finishedKey)
    }

    func finish() {
        defaults.set(true, forKey: Self.finishedKey)
    }

    /// - Parameter page: where it starts; a launch that brings an unfinished assistant back starts at the permissions,
    ///   since macOS quits and reopens TilingBud after a permission was granted there
    func show(at page: SetupAssistantModel.Page = .welcome) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let configuration = ConfigStore.shared
        let model = SetupAssistantModel(requirements: requirements,
                                        workspacesRecommended: SpaceMode.recommended() == .virtual && configuration.config.spaces == .native,
                                        context: {
            RecommendedSettings.Context(spaceSwitchFingers: TrackpadGestures.spaceSwitchFingers,
                                        displayCount: NSScreen.screens.count,
                                        shortcuts: configuration.config.shortcuts,
                                        appsWithRules: Set(configuration.config.rules.compactMap(\.app)))
        }, write: { groups, context in
            RecommendedSettings.apply(groups, in: context, to: configuration)
            if groups.contains(.dock), !SystemSetting.dockHidden.isSet { DockState.hide() }
        })
        model.page = page
        let view = SetupAssistantView(model: model, permissions: requirements.permissions) { [weak self, weak model] in
            if model?.page == .done { self?.finish() }
            self?.close()
            // The space mode applies from the next start
            if model?.page == .done, model?.needsRestart == true { PermissionGuidePanel.reopenTilingBud() }
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = String(localized: "TilingBud Setup")
        window.isReleasedWhenClosed = false
        // On every space until it is done, in the middle of the screen in use. Normal level: macOS's permission dialog
        // and System Settings, which its pages open, have to come in front of it
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.placeInTheMiddle()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        openChanged(true)
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosed() }
        }
    }

    func close() {
        window?.close()
    }

    private func windowClosed() {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        window = nil
        openChanged(false)
    }
}
