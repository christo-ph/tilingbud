// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowInspector.swift
//  TilingBud
//
//  Answers `query --window`: what TilingBud sees of a window (Accessibility role and subrole, the
//  window server's kind) and the decisions made from it (floats or tiled and why, matching rules, the layout).
//

import AppKit

@MainActor
struct WindowInspector {
    let manager: NativeManager
    let store: SpaceStore
    /// The layout of the managed spaces; nil while it is not set up
    let layout: () -> LayoutManager?
    /// The window rules; nil before they are loaded
    let rules: () -> RuleEngine?

    func inspect(_ window: Window) async -> CommandJSON.WindowInspection {
        let attributes = await manager.windowAttributes([window])[window.id]
        let space = store.snapshot.spaces.first { $0.id == window.space }
        let outcome = rules()?.outcome(for: window, attributes: attributes) ?? RuleOutcome()
        let properties = WindowServerProperties.read(windowID: window.id, api: .system)
        let layout = layoutPart(of: window, space: space, attributes: attributes)

        return CommandJSON.WindowInspection(
            window: CommandJSON.windowDocument(window, isArranged: { _ in layout.arranged }),
            bundle: NSRunningApplication(processIdentifier: pid_t(window.pid))?.bundleIdentifier,
            spaceIndex: space?.index,
            accessibility: attributes.map {
                .init(role: $0.role, subrole: $0.subrole, minimized: $0.isMinimized, fullScreen: $0.isFullScreen)
            },
            windowServer: properties.map { .init(documentWindow: $0.isDocumentWindow, cornerRadius: $0.cornerRadius) },
            layout: layout,
            rules: .init(lines: outcome.matchedLines, floating: outcome.floating, space: outcome.space,
                         allSpaces: outcome.allSpaces, alwaysOnTop: outcome.alwaysOnTop))
    }

    private func layoutPart(of window: Window, space: Space?, attributes: WindowAttributes?) -> CommandJSON.WindowInspection.Layout {
        guard let layout = layout(), let space else {
            return .init(mode: LayoutMode.off.rawValue, arranged: false, reason: "no managed layout is running")
        }
        let mode = layout.mode(space)
        if mode == .off {
            return .init(mode: mode.rawValue, arranged: false, reason: "the layout of space \(space.index) is off: TilingBud leaves its windows alone")
        }
        if let report = layout.reports.first(where: { $0.windowID == window.id }) {
            return .init(mode: mode.rawValue, arranged: false, reason: "floats: \(Self.text(of: report.reason))")
        }
        if let refusal = layout.refusal(of: window.pid) {
            return .init(mode: mode.rawValue, arranged: false, reason: "floats: \(refusal.logText)")
        }
        let decision = manager.floatingPolicy.decision(for: window, attributes: attributes)
        let arranged = layout.manages(window)
        guard !arranged, !decision.floats else { return .init(mode: mode.rawValue, arranged: arranged, reason: decision.explanation) }
        let reason: String
        if window.isMinimized {
            reason = "left alone: minimized"
        } else if attributes == nil {
            reason = "left alone: Accessibility cannot read this window (hidden, or not a window of its own)"
        } else if let leftOut = layout.leftOut(window, current: attributes) {
            reason = Self.text(of: leftOut)
        } else {
            reason = "not arranged yet: the layout places it on its next pass"
        }
        return .init(mode: mode.rawValue, arranged: false, reason: reason)
    }

    private static func text(of reason: LayoutReport.Reason) -> String {
        switch reason {
        case .doesNotFit: "the minimum sizes of the windows do not fit"
        case .keepsResizing: "the window changes its own size after every placement"
        case .fixedSize: "the window cannot grow to its place (it has a maximum or fixed size)"
        }
    }

    private static func text(of leftOut: LayoutManager.LeftOut) -> String {
        switch leftOut {
        case .floated(let reason):
            "floats until it closes: \(text(of: reason))"
        case .strangerToSavedLayout:
            "floats: the saved layout of this space lets windows without a place float (`window --toggle float` takes it in)"
        case .describedAsFloatingWhenItAppeared(let subrole):
            "floats until it closes: it reported the subrole \(subrole ?? "none") when it appeared, which floats"
        case .arriving:
            "not arranged yet: it just moved to this space and joins on the next pass"
        case .waitingForDescription:
            "not arranged yet: its Accessibility description is still missing, the layout asks again"
        case .spaceHidden:
            "not arranged yet: its space is hidden, the layout arranges it when the space is shown"
        }
    }
}
