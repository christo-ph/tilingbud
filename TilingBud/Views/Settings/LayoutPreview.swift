// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LayoutPreview.swift
//  TilingBud
//
//  The top of the Layout page, pinned while the form scrolls: the choice of the default layout and a small screen per
//  layout mode with the windows where the layout itself would put them (the same `LayoutTree` and `StackedLayout` that
//  arrange the spaces), with the gaps, shares and margins as set. The mode whose options are on screen below is marked.
//  Windows join one after another, as they would open, a few times when the page shows and after every change.
//

import SwiftUI

/// Pinned above the page's form, so a change further down shows while it is made; it also chooses the default layout
struct LayoutPreviewHeader: View {
    @ObservedObject private var configuration = ConfigStore.shared
    /// The layout whose options are on screen below, marked
    let current: LayoutMode?

    var body: some View {
        SettingsPreviewHeader {
            HStack {
                Text("Default layout")
                Picker("Default layout", selection: Binding(
                    get: { configuration.settingsConfig.layout },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "layout", inTable: "tiling") }
                )) {
                    ForEach(LayoutMode.allCases, id: \.self) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("For every space without its own layout; Off leaves their windows where they are")
            }
            LayoutPreview(settings: configuration.settingsConfig.layoutSettings, current: current)
                .allowsHitTesting(false)
        }
    }
}

struct LayoutPreview: View {
    let settings: LayoutSettings
    let current: LayoutMode?

    /// The example screen the layouts arrange, in points; drawn scaled down
    static let screen = CGRect(x: 0, y: 0, width: 960, height: 600)
    /// How wide each example screen is drawn; the names under them keep their size
    var drawnWidth: CGFloat = 170
    private static let modes = LayoutMode.arranging

    var body: some View {
        // 1, 2, 3, 4 windows, as they would open
        PlaysAFewTimes(steps: 4, interval: 0.6, animation: .spring(response: 0.45, dampingFraction: 0.85), key: settings) { step in
            screens(windowCount: step + 1)
        }
    }

    private func screens(windowCount: Int) -> some View {
        HStack(spacing: 16) {
            ForEach(Self.modes, id: \.self) { mode in
                VStack(spacing: 6) {
                    screen(mode, windowCount: windowCount)
                    Text(verbatim: mode.shortName)
                        .font(.caption.weight(mode == current ? .semibold : .regular))
                        .foregroundStyle(mode == current ? Color.accentColor : .secondary)
                }
            }
        }
    }

    private func screen(_ mode: LayoutMode, windowCount: Int) -> some View {
        let scale = drawnWidth / Self.screen.width
        let frames = Self.frames(mode, windowCount: windowCount, settings: settings)
        return ZStack(alignment: .topLeading) {
            if mode == .stacked, let bar = StackedLayout.barFrame(in: Self.screen, margin: settings.withGaps(of: .stacked).outerGap, bar: settings.stackBar) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(.regularMaterial)
                    .frame(width: bar.width * scale, height: bar.height * scale)
                    .offset(x: bar.minX * scale, y: bar.minY * scale)
            }
            ForEach(frames.indices, id: \.self) { index in
                let frame = frames[index]
                MiniWindow(isFront: index == frames.count - 1)
                    .frame(width: max(frame.width * scale, 4), height: max(frame.height * scale, 4))
                    .offset(x: frame.minX * scale, y: frame.minY * scale)
                    .transition(.scale(scale: 0.6, anchor: .center).combined(with: .opacity))
            }
        }
        .frame(width: drawnWidth, height: Self.screen.height * scale, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(mode == current ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: mode == current ? 2 : 0.5)
        )
    }

    /// Frames of the example windows, in the order they opened. `stacked` puts every window on one frame; the preview
    /// moves each one a little so the stack shows.
    static func frames(_ mode: LayoutMode, windowCount: Int, settings: LayoutSettings) -> [CGRect] {
        let settings = settings.withGaps(of: mode)
        let ids = Array(0..<windowCount)
        let solution: [Int: CGRect]
        switch mode {
        case .bsp:
            return splitFrames(windowCount: windowCount, settings: settings, in: screen)
        case .main:
            solution = LayoutTree(main: ids, count: settings.mainCount, ratio: settings.mainRatio, position: settings.mainPosition, in: screen)
                .solve(in: screen, innerGap: settings.innerGap, outerGap: settings.outerGap).frames
        case .stacked:
            let frame = StackedLayout.windowFrame(in: screen, margin: settings.outerGap, bar: settings.stackBar, gap: settings.innerGap)
            // Shrunk by the steps, so the moved windows stay inside the frame
            let step: CGFloat = 14
            let room = step * CGFloat(max(windowCount - 1, 0))
            let shown = CGRect(x: frame.minX, y: frame.minY, width: frame.width - room, height: frame.height - room)
            return ids.map { shown.offsetBy(dx: CGFloat($0) * step, dy: CGFloat($0) * step) }
        case .scroll:
            // The row as it runs on past the right edge, where the preview cuts it off; nothing is parked
            let content = settings.outerGap.inset(screen)
            solution = ScrollLayout(windows: ids, width: settings.scrollWidth)
                .frames(in: content, gap: settings.innerGap, screen: content.insetBy(dx: -content.width * 10, dy: 0), neighbours: [])
        case .off:
            return []
        }
        return ids.compactMap { solution[$0] }
    }
}

extension LayoutPreview {
    /// Frames of windows opened one after another on a split space, each taking the focus, placed as the layout
    /// places a new window: it splits the neighbor of the focused window used longest ago, with the split ratio, the
    /// placement and the side-by-side rule as set, balanced afterwards with `auto_balance`.
    static func splitFrames(windowCount: Int, settings: LayoutSettings, in area: CGRect) -> [CGRect] {
        var tree = LayoutTree()
        tree.splitWidthMultiplier = settings.splitWidthMultiplier
        var recency: [Int] = []
        for id in 0..<windowCount {
            let frames = tree.solve(in: area, innerGap: 0, outerGap: 0).frames
            let target = InsertionTarget.window(toSplitBeside: recency.first, frames: frames, recency: recency)
            tree.insert(id, near: target, placement: settings.newWindowPlacement, ratio: settings.splitRatio,
                        toward: recency.first, in: area)
            if settings.autoBalance { tree.balance() }
            recency.insert(id, at: 0)
        }
        let solution = tree.solve(in: area, innerGap: settings.innerGap, outerGap: settings.outerGap).frames
        return (0..<windowCount).compactMap { solution[$0] }
    }
}

/// A window drawn tiny, in the style of the Borders page's example window: the three title bar buttons (colored on the
/// window in front), a few lines of content, a hairline and a soft shadow. Buttons and lines shrink with the window
/// and are left out where they would not fit.
struct MiniWindow: View {
    let isFront: Bool

    private static let lines: [CGFloat] = [0.7, 0.5, 0.6]

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let unit = max(min(size.width / 40, size.height / 28, 1), 0.25)
            let shape = RoundedRectangle(cornerRadius: max(2, 6 * unit), style: .continuous)
            VStack(alignment: .leading, spacing: 3 * unit) {
                if size.width >= 24, size.height >= 16 {
                    HStack(spacing: 2.5 * unit) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { color in
                            Circle().fill(isFront ? color.opacity(0.85) : Color.secondary.opacity(0.35))
                                .frame(width: 4 * unit, height: 4 * unit)
                        }
                    }
                    .frame(height: 9 * unit)
                    if size.height >= 30 {
                        ForEach(Self.lines.indices, id: \.self) { line in
                            Capsule()
                                .fill(Color.primary.opacity(0.1))
                                .frame(width: max(size.width - 10 * unit, 0) * Self.lines[line], height: 3 * unit)
                        }
                    }
                }
            }
            .padding(.horizontal, 5 * unit)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(isFront ? 0.2 : 0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(isFront ? 0.28 : 0.14), radius: isFront ? 4 : 2, y: isFront ? 2 : 1)
        }
    }
}

/// One step of a preview that moves windows on the example screen: the windows drawn by `window` at their frames, the
/// ones in `order` later on top, on the screen's gradient, with the step's caption under it
struct MiniScreen<Window: View>: View {
    let frames: [Int: CGRect]
    let order: [Int]
    let caption: LocalizedStringKey
    var drawnWidth: CGFloat = 220
    @ViewBuilder let window: (Int) -> Window

    var body: some View {
        let scale = drawnWidth / LayoutPreview.screen.width
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                ForEach(order, id: \.self) { id in
                    let frame = frames[id] ?? .zero
                    window(id)
                        .frame(width: max(frame.width * scale, 4), height: max(frame.height * scale, 4))
                        .offset(x: frame.minX * scale, y: frame.minY * scale)
                }
            }
            .frame(width: drawnWidth, height: LayoutPreview.screen.height * scale, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Steps through an animation five times, when it shows, whenever `key` changes and when the window becomes active
/// again, and then rests on the last step: an endless loop would make the window redraw all the time (about half a
/// core with Settings open). In an inactive window and with Reduce Motion only the last step shows.
struct PlaysAFewTimes<Key: Equatable, Content: View>: View {
    let steps: Int
    let interval: Double
    let animation: Animation
    let key: Key
    @ViewBuilder let content: (Int) -> Content
    @State private var step: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    private static var rounds: Int { 5 }

    /// The step to draw: the one playing, else the last. A change of `key` can shorten the steps before the task
    /// starts over, so the step playing then may lie past the new last one
    static func shown(_ step: Int?, of steps: Int) -> Int {
        min(step ?? steps - 1, steps - 1)
    }

    private struct Start: Equatable {
        let key: Key
        let active: Bool
    }

    var body: some View {
        content(Self.shown(step, of: steps))
            .animation(animation, value: step)
            .task(id: Start(key: key, active: appearsActive)) {
                step = nil
                guard appearsActive, !reduceMotion else { return }
                for _ in 0..<Self.rounds {
                    for next in 0..<steps {
                        step = next
                        try? await Task.sleep(for: .seconds(next == steps - 1 ? interval * 2 : interval))
                        if Task.isCancelled { return }
                    }
                }
                step = nil
            }
    }
}
