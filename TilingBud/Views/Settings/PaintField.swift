// SPDX-License-Identifier: GPL-3.0-or-later
//
//  PaintField.swift
//  TilingBud
//
//  A border paint chosen in a popover at its field, instead of the system color panel (a floating window at the
//  bottom left of the screen): one color or a gradient, from swatches in the macOS colors or gradient presets, with a
//  hue and an opacity slider and a hex field for any other color. A drag on a slider writes once it pauses, as each
//  write rewrites the configuration file.
//

import SwiftUI
import AppKit

struct PaintField: View {
    let paint: BorderPaint
    /// Off, only one color can be chosen
    var allowsGradient = true
    let write: (BorderPaint) -> Void

    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            PaintSwatch(paint: paint).frame(width: 52, height: 22)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            PaintEditor(paint: paint, allowsGradient: allowsGradient, write: write)
        }
        .accessibilityLabel(Text("Color"))
    }
}

/// A paint drawn as a rounded swatch: one color, or the gradient from left to right
struct PaintSwatch: View {
    let paint: BorderPaint

    var body: some View {
        let colors = paint.colors
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(LinearGradient(colors: [colors.topLeft.color, colors.bottomRight.color], startPoint: .leading, endPoint: .trailing))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
    }
}

struct PaintEditor: View {
    let paint: BorderPaint
    var allowsGradient = true
    let write: (BorderPaint) -> Void

    /// Which color of a gradient the color controls change
    @State private var editsSecond = false

    private var isGradient: Bool { if case .gradient = paint { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if allowsGradient { gradientPicker }
            if isGradient { gradientControls }
            ColorControls(color: editedColor) { set($0) }
        }
        .padding(16)
        .frame(width: 280)
    }

    private var gradientPicker: some View {
            Picker("", selection: Binding(
                get: { isGradient },
                set: { gradient in
                    let colors = paint.colors
                    write(gradient ? .gradient(topLeft: colors.topLeft, bottomRight: Self.partner(for: colors.topLeft)) : .solid(colors.topLeft))
                    editsSecond = false
                })) {
                Text("Color").tag(false)
                Text("Gradient").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
    }

    private var editedColor: HexColor { editsSecond ? paint.colors.bottomRight : paint.colors.topLeft }

    private func set(_ color: HexColor) {
        let colors = paint.colors
        guard isGradient else { return write(.solid(color)) }
        write(editsSecond ? .gradient(topLeft: colors.topLeft, bottomRight: color) : .gradient(topLeft: color, bottomRight: colors.bottomRight))
    }

    private var gradientControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(56), spacing: 8), count: 4), spacing: 8) {
                ForEach(Self.gradients.indices, id: \.self) { index in
                    let preset = Self.gradients[index]
                    Button { write(preset) } label: {
                        PaintSwatch(paint: preset).frame(height: 20)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: preset == paint ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                stop(paint.colors.topLeft, isEdited: !editsSecond) { editsSecond = false }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                stop(paint.colors.bottomRight, isEdited: editsSecond) { editsSecond = true }
                Spacer()
                Button {
                    let colors = paint.colors
                    write(.gradient(topLeft: colors.bottomRight, bottomRight: colors.topLeft))
                } label: { Image(systemName: "arrow.left.arrow.right") }
                .help(Text("Swap the colors"))
            }
            Text("From the top left to the bottom right corner").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func stop(_ color: HexColor, isEdited: Bool, select: @escaping () -> Void) -> some View {
        Button(action: select) {
            Circle().fill(color.color).frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().strokeBorder(isEdited ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    /// A second color for a new gradient: the hue turned by a third
    private static func partner(for color: HexColor) -> HexColor {
        var hsb = color.hsb
        hsb.hue = (hsb.hue + 0.33).truncatingRemainder(dividingBy: 1)
        return HexColor(hue: hsb.hue, saturation: max(hsb.saturation, 0.5), brightness: max(hsb.brightness, 0.6), alpha: color.alpha)
    }

    static let gradients: [BorderPaint] = [
        ("#FF7E5F", "#FEB47B"), ("#F12711", "#F5AF19"), ("#EC008C", "#FC6767"), ("#8E2DE2", "#4A00E0"),
        ("#2193B0", "#6DD5ED"), ("#13547A", "#80D0C7"), ("#96C93D", "#00B09B"), ("#BDC3C7", "#2C3E50"),
    ].compactMap { pair in
        guard let first = HexColor.parse(pair.0), let second = HexColor.parse(pair.1) else { return nil }
        return .gradient(topLeft: first, bottomRight: second)
    }
}

/// Swatches in the macOS colors, a hue and an opacity slider, and a hex field, for one color
private struct ColorControls: View {
    let color: HexColor
    let write: (HexColor) -> Void

    /// The color while a slider is dragged; written once the drag pauses
    @State private var draft: HexColor?
    @State private var pendingWrite: Task<Void, Never>?
    @State private var hexText = ""

    private var shown: HexColor { draft ?? color }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 8), spacing: 8) {
                ForEach(Self.swatches.indices, id: \.self) { index in
                    let swatch = Self.swatches[index]
                    let selected = swatch.sameColor(as: shown)
                    Button { commit(swatch.with(alpha: shown.alpha)) } label: {
                        Circle().fill(swatch.color).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                            .padding(2)
                            .overlay(Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
            slider(title: "Hue", track: LinearGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 0.85, brightness: 0.95) },
                                                       startPoint: .leading, endPoint: .trailing),
                   value: shown.hsb.hue) { hue in
                let hsb = shown.hsb
                return HexColor(hue: hue, saturation: max(hsb.saturation, 0.35), brightness: max(hsb.brightness, 0.45), alpha: shown.alpha)
            }
            slider(title: "Opacity", track: LinearGradient(colors: [shown.with(alpha: 0).color, shown.with(alpha: 1).color],
                                                           startPoint: .leading, endPoint: .trailing),
                   value: shown.alpha) { shown.with(alpha: max($0, 0.05)) }
            HStack {
                Text("Hex").foregroundStyle(.secondary)
                TextField("#RRGGBB", text: $hexText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit { if let parsed = HexColor.parse(hexText) { commit(parsed) } else { hexText = color.text } }
            }
        }
        .onAppear { hexText = color.text }
        .onChange(of: color) { _, new in hexText = new.text }
    }

    /// A slider on a colored track; `make` turns its value (0 to 1) into the color
    private func slider(title: LocalizedStringKey, track: LinearGradient, value: Double, make: @escaping (Double) -> HexColor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(track).overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    Circle().fill(.white).frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                        .offset(x: (geometry.size.width - 16) * value)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = min(max((drag.location.x - 8) / max(geometry.size.width - 16, 1), 0), 1)
                    preview(make(fraction))
                })
            }
            .frame(height: 16)
        }
    }

    private func commit(_ new: HexColor) {
        pendingWrite?.cancel()
        draft = nil
        write(new)
    }

    private func preview(_ new: HexColor) {
        draft = new
        pendingWrite?.cancel()
        pendingWrite = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            write(new)
            draft = nil
        }
    }

    /// The macOS colors (system blue, purple, pink, red, orange, yellow, green, graphite) and a few more
    private static let swatches: [HexColor] = [
        "#007AFF", "#AF52DE", "#FF2D55", "#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#8E8E93",
        "#5856D6", "#32ADE6", "#00C7BE", "#A2845E", "#FFFFFF", "#C7C7CC", "#48484A", "#000000",
    ].compactMap { HexColor.parse($0) }
}

extension HexColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    func with(alpha: Double) -> HexColor { HexColor(red: red, green: green, blue: blue, alpha: alpha) }

    /// The same color whatever its opacity, as the hex text shows it
    func sameColor(as other: HexColor) -> Bool { with(alpha: 1).text == other.with(alpha: 1).text }

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let color = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        return (Double(color.hueComponent), Double(color.saturationComponent), Double(color.brightnessComponent))
    }

    init(hue: Double, saturation: Double, brightness: Double, alpha: Double) {
        let color = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: alpha).usingColorSpace(.sRGB)
            ?? NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: alpha)
        self.init(red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent), alpha: alpha)
    }
}
