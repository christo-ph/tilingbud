// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BorderPreview.swift
//  TilingBud
//
//  The top of the Borders page: two example windows with the borders as set, the focus moving between them every two
//  seconds (standing still with Reduce Motion). Width, corners, colors, gradient and order are drawn as the overlays
//  draw them: the line lies outside the window, behind it (its innermost point under macOS's outline) or in front of it.
//

import SwiftUI

struct BorderPreviewHeader: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        SettingsPreviewHeader {
            BorderPreview(config: configuration.settingsConfig.borders)
                .allowsHitTesting(false)
            Text(configuration.settingsConfig.borders.unfocusedColor == nil
                 ? "The window with the focus has a border; the others have none."
                 : "The window with the focus has the focused color, the others the unfocused one.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

struct BorderPreview: View {
    let config: BorderConfig

    private let windowSize = CGSize(width: 190, height: 120)
    private static let widestLine = CGFloat(BorderConfig.widthRange.upperBound)

    var body: some View {
        // The focus moves from the left window to the right one
        PlaysAFewTimes(steps: 2, interval: 1, animation: .easeInOut(duration: 0.35), key: config) { step in
            desk(focusOnRight: step == 1)
        }
    }

    private func desk(focusOnRight: Bool) -> some View {
        ZStack {
            window(focused: !focusOnRight).offset(x: -70, y: -14).zIndex(focusOnRight ? 0 : 1)
            window(focused: focusOnRight).offset(x: 70, y: 14).zIndex(focusOnRight ? 1 : 0)
        }
        // Sized for the widest line, so the page below does not move when the width changes
        .frame(width: windowSize.width + 140 + 2 * (Self.widestLine + 8), height: windowSize.height + 28 + 2 * (Self.widestLine + 8))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
    }

    private func window(focused: Bool) -> some View {
        let radius = config.radius ?? BorderController.fallbackRadius
        let paint = focused ? config.focusedColor : config.unfocusedColor
        let width = CGFloat(config.width)
        // Outside the window's edge in both orders, as the overlay reaches `width` beyond it; behind the window, the
        // window's shadow falls on the line (macOS's 1 pt outline is not drawn here)
        return ZStack {
            if let paint, config.order == .below {
                border(paint, radius: radius + width, width: width).padding(-width)
            }
            ExampleWindow(radius: radius, focused: focused)
            if let paint, config.order == .above {
                border(paint, radius: radius + width, width: width).padding(-width)
            }
        }
        .frame(width: windowSize.width, height: windowSize.height)
    }

    private func border(_ paint: BorderPaint, radius: Double, width: CGFloat) -> some View {
        let colors = paint.colors
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(LinearGradient(colors: [Color(nsColor: colors.topLeft.nsColor), Color(nsColor: colors.bottomRight.nsColor)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: width)
    }
}

/// A window drawn small: title bar with the three buttons and a few lines of content
private struct ExampleWindow: View {
    let radius: Double
    let focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach([Color.red, .yellow, .green], id: \.self) { color in
                    Circle().fill(focused ? color.opacity(0.85) : Color.secondary.opacity(0.35)).frame(width: 8, height: 8)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            VStack(alignment: .leading, spacing: 6) {
                ForEach([0.8, 0.6, 0.7, 0.4], id: \.self) { share in
                    Capsule().fill(Color.primary.opacity(0.1)).frame(width: 150 * share, height: 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(focused ? 0.3 : 0.15), radius: focused ? 10 : 5, y: focused ? 5 : 2)
    }
}
