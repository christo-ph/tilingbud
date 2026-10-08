// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarPreview.swift
//  TilingBud
//
//  The top of the Control Bar page: a small screen with the bar at its edge in its form and three windows where the
//  layout would put them (docked: beside the bar; floating: under it), drawn by the bar's own view and the same frame
//  calculations the bar and the layout use, with the current options.
//

import SwiftUI

struct ControlBarPreviewHeader: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        let config = configuration.settingsConfig
        var bar = config.controlBar
        // Off, it shows what turning the bar on gives
        if bar.show == .off { bar.show = ControlBarConfig().show }
        return SettingsPreviewHeader {
            ControlBarScreenPreview(config: bar, borders: config.borders, settings: config.layoutSettings.withGaps(of: .bsp))
                .allowsHitTesting(false)
            Text("An example space 1 \"Dev\" with the Split layout and three windows, the first in front: where the bar sits and how the windows make room.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

/// A small screen with the bar in its form at its edge and three windows arranged as the layout would arrange them
struct ControlBarScreenPreview: View {
    let config: ControlBarConfig
    let borders: BorderConfig
    let settings: LayoutSettings

    /// The example screen in points; drawn scaled down
    static let screen = CGRect(x: 0, y: 0, width: 960, height: 440)
    var drawnWidth: CGFloat = 480

    var body: some View {
        let scale = drawnWidth / Self.screen.width
        let model = ControlBarPreview.model(config: config, borders: borders, area: Self.screen, outerGap: settings.outerGap)
        let windows = Self.windowFrames(config: config, settings: settings)
        ZStack(alignment: .topLeading) {
            ForEach(windows.indices, id: \.self) { index in
                let frame = windows[index]
                MiniWindow(isFront: index == 0)
                    .frame(width: frame.width * scale, height: frame.height * scale)
                    .offset(x: frame.minX * scale, y: frame.minY * scale)
            }
            if config.show == .hover {
                hoverHandle(scale: scale)
            }
            // The bar's own view at its real size, scaled with the screen; no bar when no section has anything to show
            if let model {
                ControlBarPreview(model: model)
                    .frame(width: model.frame.width, height: model.frame.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: model.frame.width * scale, height: model.frame.height * scale, alignment: .topLeading)
                    .offset(x: model.frame.minX * scale, y: model.frame.minY * scale)
                    .opacity(config.show == .hover ? 0.85 : 1)
            }
        }
        .frame(width: drawnWidth, height: Self.screen.height * scale, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
    }

    /// The handle of the hover trigger in the middle of the bar's edge
    private func hoverHandle(scale: CGFloat) -> some View {
        let vertical = config.edge == .left || config.edge == .right
        let long: CGFloat = 44 * scale * 2, short: CGFloat = 3
        let size = vertical ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
        let screen = Self.screen.applying(CGAffineTransform(scaleX: scale, y: scale))
        let origin: CGPoint
        switch config.edge {
        case .left: origin = CGPoint(x: 0, y: screen.midY - long / 2)
        case .right: origin = CGPoint(x: screen.maxX - short, y: screen.midY - long / 2)
        case .top: origin = CGPoint(x: screen.midX - long / 2, y: 0)
        case .bottom: origin = CGPoint(x: screen.midX - long / 2, y: screen.maxY - short)
        }
        return Capsule().fill(Color.gray.opacity(0.7))
            .frame(width: size.width, height: size.height)
            .offset(x: origin.x, y: origin.y)
    }

    /// Three windows of a split space: in the area beside a docked bar, which keeps its room as the layout does, or in
    /// the whole screen under a floating bar
    static func windowFrames(config: ControlBarConfig, settings: LayoutSettings) -> [CGRect] {
        var area = screen
        if let reserved = ControlBarModel.reservedThickness(config: config, toggled: nil, outerGap: settings.outerGap) {
            area = LayoutManager.area(screen, without: (config.edge, reserved + settings.innerGap - settings.outerGap[config.edge]))
        }
        return LayoutPreview.splitFrames(windowCount: 3, settings: settings, in: area)
    }
}

/// The bar's own view with an example space, so the preview is exactly what the bar draws
struct ControlBarPreview: NSViewRepresentable {
    let model: ControlBarModel

    /// The example windows' apps, by made-up process: three arranged windows and a floating one
    private static let apps = ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app",
                               "/System/Applications/Utilities/Terminal.app", "/System/Applications/Notes.app"]

    func makeNSView(context: Context) -> ControlBarView {
        ControlBarView(request: { _ in }, iconForPid: { pid in
            Self.apps.indices.contains(pid) ? NSWorkspace.shared.icon(forFile: Self.apps[pid]) : nil
        })
    }

    func updateNSView(_ view: ControlBarView, context: Context) {
        view.frame.size = model.frame.size
        view.update(model, spaceIndex: 1)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ControlBarView, context: Context) -> CGSize? {
        model.frame.size
    }

    /// The example space's bar in the area, made by the bar's own model (`ControlBarModel.make`) from example windows:
    /// a `bsp` space with three arranged windows and a floating one, shown as if toggled on, in the mode "resize"
    static func model(config: ControlBarConfig, borders: BorderConfig, area: CGRect, outerGap: EdgeGaps) -> ControlBarModel? {
        let space = Space(id: 1, index: 1, label: "Dev", icon: .symbol("hammer"), type: .bsp, display: 1,
                          hasFocus: true, isVisible: true)
        let windows = Dictionary(uniqueKeysWithValues: apps.indices.map { index in
            (index + 1, Window(id: index + 1, pid: index, app: "", title: "", space: 1, frame: Window.WindowFrame(x: 0, y: 0, w: 300, h: 300),
                               hasFocus: index == 0, state: .shown, isSticky: false))
        })
        return ControlBarModel.make(ControlBarModel.Input(
            space: space, windows: windows, state: SpaceBarState(mode: .bsp), arranged: [1, 2, 3], floating: [4], covered: [],
            config: config, area: area, outerGap: outerGap, toggled: true, shortcut: KeyCombo.parse("ctrl+1"),
            focusMark: ControlBarFocusMark(color: borders.focusedColor.colors.topLeft.nsColor.cgColor, borderWidth: borders.width),
            mode: "resize"))
    }
}
