// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarSectionBoard.swift
//  TilingBud
//
//  The control bar's sections in boxes for its three places (start, middle and end) and a box for the hidden ones. A section is
//  dragged into a box (before the section it is dropped on, or at the box's end) or moved by its context menu.
//

import SwiftUI

struct ControlBarSectionBoard: View {
    let bar: ControlBarConfig
    let write: (ControlBarConfig) -> Void

    private enum Area: Hashable {
        case placed(ControlBarConfig.Placement)
        case hidden

        static let all = ControlBarConfig.Placement.allCases.map(Area.placed) + [.hidden]

        var placement: ControlBarConfig.Placement? {
            if case .placed(let placement) = self { return placement }
            return nil
        }
    }

    /// The box a drag is over
    @State private var target: Area?

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(ControlBarConfig.Placement.allCases, id: \.self) { placement in
                    box(.placed(placement), sections: bar.sections(at: placement))
                }
            }
            box(.hidden, sections: ControlBarConfig.Section.allCases.filter { bar.placement(of: $0) == nil })
        }
        .padding(.vertical, 4)
    }

    private func box(_ area: Area, sections: [ControlBarConfig.Section]) -> some View {
        let isTarget = target == area
        let shape = RoundedRectangle(cornerRadius: 8)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title(of: area))
                .font(.caption)
                .foregroundStyle(.secondary)
            if sections.isEmpty {
                Text("Drag a section here")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 26)
            } else if area == .hidden {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 4)], spacing: 4) {
                    chips(sections, in: area)
                }
            } else {
                chips(sections, in: area)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(isTarget ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06)))
        .overlay(shape.strokeBorder(isTarget ? Color.accentColor : Color.secondary.opacity(0.3),
                                    style: StrokeStyle(lineWidth: 1, dash: sections.isEmpty ? [4] : [])))
        .dropDestination(for: String.self) { names, _ in
            move(names, to: area, before: nil)
        } isTargeted: { marks(area, $0) }
    }

    private func chips(_ sections: [ControlBarConfig.Section], in area: Area) -> some View {
        ForEach(sections, id: \.self) { section in
            chip(section, in: area)
        }
    }

    private func chip(_ section: ControlBarConfig.Section, in area: Area) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
            Text(ControlBarPage.title(of: section))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(shape.strokeBorder(Color.secondary.opacity(0.3)))
        .contentShape(shape)
        .draggable(section.rawValue)
        // Dropped on a placed section: before it; the hidden ones have no order. The box stays marked meanwhile.
        .dropDestination(for: String.self) { names, _ in
            move(names, to: area, before: area == .hidden ? nil : section)
        } isTargeted: { marks(area, $0) }
        .contextMenu {
            ForEach(Area.all.filter { $0 != area }, id: \.self) { other in
                Button(String(localized: title(of: other))) { _ = move([section.rawValue], to: other, before: nil) }
            }
        }
    }

    private func title(of area: Area) -> LocalizedStringResource {
        switch area {
        case .placed(.start): return "Start"
        case .placed(.center): return "Middle"
        case .placed(.end): return "End"
        case .hidden: return "Hidden"
        }
    }

    /// Marks the box a drag is over
    private func marks(_ area: Area, _ isOver: Bool) {
        if isOver { target = area } else if target == area { target = nil }
    }

    /// Moves the dragged section; false for anything else dropped, and when the bar would be left without a section
    private func move(_ names: [String], to area: Area, before successor: ControlBarConfig.Section?) -> Bool {
        guard let section = names.first.flatMap(ControlBarConfig.Section.init(rawValue:)),
              let placed = bar.placing(section, at: area.placement, before: successor) else { return false }
        write(placed)
        return true
    }
}
