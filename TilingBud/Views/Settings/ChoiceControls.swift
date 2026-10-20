// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ChoiceControls.swift
//  TilingBud
//
//  Controls that show what they set: the preview pinned above a page's options, tiles with a small picture per
//  choice, and rows for an ordered list (dragged to change the order, switched on or off).
//

import SwiftUI

/// A page's preview above its form, so it stays in view while the options below scroll.
struct SettingsPreviewHeader<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 20)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// One tile per choice with a small picture of it; the chosen tile is marked with the accent color.
struct TilePicker<Value: Hashable, Picture: View>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> Text
    @ViewBuilder let picture: (Value) -> Picture

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let isChosen = option == selection
                Button {
                    selection = option
                } label: {
                    VStack(spacing: 4) {
                        picture(option)
                            .frame(width: 52, height: 20)
                        title(option)
                            .font(.caption)
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(isChosen ? .primary : .secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 7).fill(isChosen ? Color.accentColor.opacity(0.18) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(isChosen ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isChosen ? 1.5 : 1))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}

/// The items of an ordered list as rows, one above the other: the ones in the list first, in their order, moved by
/// dragging (the system's list reordering, with its animation); then the others. The switch adds or removes an item,
/// as long as the list keeps `minimum` items.
struct OrderRows<Item: Hashable & RawRepresentable>: View where Item.RawValue == String {
    let items: [Item]
    let available: [Item]
    var minimum = 1
    let title: (Item) -> Text
    var explanation: ((Item) -> Text)?
    var icon: ((Item) -> Image?)?
    let write: ([Item]) -> Void

    /// Room above and below a row's content, as the grouped form gives its rows
    private let rowPadding: CGFloat = 10
    /// The measured height of each row's content: the list is as tall as its rows, which size to their text
    @State private var contentHeights: [Item: CGFloat] = [:]

    var body: some View {
        let others = available.filter { !items.contains($0) }
        // A list of its own: inside a form the system does not reorder rows. The items not in use are rows of the same
        // list, so all rows look alike; only the ones in use can be dragged.
        List {
            ForEach(items, id: \.self) { item in
                listRow(item, isIn: true)
            }
            .onMove { from, to in
                var reordered = items
                reordered.move(fromOffsets: from, toOffset: to)
                write(reordered)
            }
            ForEach(others, id: \.self) { item in
                listRow(item, isIn: false)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .frame(height: (items + others).reduce(0) { $0 + (contentHeights[$1] ?? 0) + 2 * rowPadding })
    }

    private func listRow(_ item: Item, isIn: Bool) -> some View {
        row(item, isIn: isIn)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeights[item] = $0 }
            .listRowInsets(EdgeInsets(top: rowPadding, leading: 4, bottom: rowPadding, trailing: 10))
            .listRowSeparator(.visible)
    }

    private func row(_ item: Item, isIn: Bool) -> some View {
        SettingRow(title: title(item), explanation: explanation?(item)) {
            Toggle(isOn: Binding(
                get: { isIn },
                set: { write($0 ? items + [item] : items.filter { $0 != item }) })) { title(item) }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isIn && items.count <= minimum)
        }
        // The handle and icon before the title; the place stays for items not in the list, so the titles line up
        .padding(.leading, icon == nil ? 26 : 50)
        .overlay(alignment: .leading) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .opacity(isIn ? 1 : 0)
                if let image = icon?(item) { image }
            }
        }
    }
}

/// A pill of the theme's corners: the picture on the theme tiles
struct ThemePicture: View {
    let theme: MenuBarConfig.Theme
    var block: MenuBarConfig.LabelBlock = .none

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let radius: CGFloat = switch theme {
            case .soft: height / 4
            case .square: 2
            case .rounded: height / 2
            }
            let shape = RoundedRectangle(cornerRadius: radius)
            ZStack(alignment: .leading) {
                shape.fill(Color.secondary.opacity(0.25))
                Rectangle()
                    .fill(Color.primary.opacity(0.75))
                    .frame(width: geometry.size.width * blockShare)
            }
            .clipShape(shape)
        }
    }

    /// How much of the pill the block covers
    private var blockShare: CGFloat {
        switch block {
        case .none: return 0
        case .first: return 0.25
        case .label: return 0.55
        case .pill: return 1
        }
    }
}

extension MenuBarConfig.LabelBlock {
    var title: LocalizedStringResource {
        switch self {
        case .none: return "None"
        case .first: return "First part"
        case .label: return "Whole label"
        case .pill: return "Whole pill"
        }
    }
}

/// The color of a solid block: following the look, the system accent color, or a color of its own chosen at its swatch
struct BlockColorPicker: View {
    let color: MenuBarConfig.BlockColor
    let write: (MenuBarConfig.BlockColor) -> Void

    private enum Kind: CaseIterable { case auto, accent, custom }

    /// The color a block gets when "Custom" is chosen
    private static let firstCustom = HexColor(red: 1, green: 0.62, blue: 0.04)

    private var kind: Kind {
        switch color {
        case .auto: return .auto
        case .accent: return .accent
        case .custom: return .custom
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if case .custom(let custom) = color {
                PaintField(paint: .solid(custom), allowsGradient: false) { write(.custom($0.colors.topLeft)) }
            }
            TilePicker(options: Kind.allCases, selection: Binding(get: { kind }, set: { choice in
                switch choice {
                case .auto: write(.auto)
                case .accent: write(.accent)
                case .custom: write(.custom(Self.firstCustom))
                }
            }), title: { choice in
                switch choice {
                case .auto: return Text("Automatic")
                case .accent: return Text("Accent")
                case .custom: return Text("Custom")
                }
            }) { choice in
                let shape = RoundedRectangle(cornerRadius: 5)
                switch choice {
                case .auto:
                    // Light in the light look, dark in the dark one
                    shape.fill(LinearGradient(stops: [.init(color: .white, location: 0.5), .init(color: .black, location: 0.5)],
                                              startPoint: .leading, endPoint: .trailing))
                        .overlay(shape.strokeBorder(Color.secondary.opacity(0.4), lineWidth: 0.5))
                case .accent:
                    shape.fill(Color.accentColor)
                case .custom:
                    if case .custom(let custom) = color {
                        shape.fill(custom.color)
                    } else {
                        shape.fill(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center))
                    }
                }
            }
        }
    }
}
