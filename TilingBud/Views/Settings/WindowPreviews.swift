// SPDX-License-Identifier: GPL-3.0-or-later
//
//  WindowPreviews.swift
//  TilingBud
//
//  Previews of the Spaces and Apps pages. Spaces: a window moving from space 1 to space 2, once moved alone (space 1
//  stays shown) and once moved and followed (space 2 is shown). Apps: what a rule does to a window: floating above the
//  arranged ones, docked at an edge, on every space. Both stand still with Reduce Motion.
//

import SwiftUI

struct MovingWindowPreviewSection: View {
    /// Opens the Shortcuts page
    let openShortcuts: () -> Void

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 24) {
                example("Move Window to", follows: false)
                example("Move Window and Follow to", follows: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .allowsHitTesting(false)
            Button("All Shortcuts", action: openShortcuts)
                .buttonStyle(.link)
        } header: {
            Text("Moving Windows")
        } footer: {
            Text("Moved alone, the window goes to its space and you stay where you are; moved and followed, its space is shown and the window keeps the focus. The window menu offers both; a space's details and Shortcuts set a shortcut for each.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func example(_ title: LocalizedStringKey, follows: Bool) -> some View {
        VStack(spacing: 8) {
            MovingWindowPreview(follows: follows)
            Text(title).font(.caption.weight(.semibold))
        }
    }
}

struct MovingWindowPreview: View {
    let follows: Bool

    private let spaceSize = CGSize(width: 90, height: 56)

    var body: some View {
        // Before the move, then after it
        PlaysAFewTimes(steps: 2, interval: 1, animation: .spring(response: 0.6, dampingFraction: 0.85), key: follows) { step in
            spaces(moved: step == 1)
        }
    }

    private func spaces(moved: Bool) -> some View {
        let shownSecond = moved && follows
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 12) {
                space(number: 1, isShown: !shownSecond)
                space(number: 2, isShown: shownSecond)
            }
            MiniWindow(isFront: true)
                .frame(width: 38, height: 26)
                .offset(x: (moved ? spaceSize.width + 12 : 0) + 26, y: 16)
        }
    }

    private func space(number: Int, isShown: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                MiniWindow(isFront: false).frame(width: 30, height: 20).padding(5)
            }
            .frame(width: spaceSize.width, height: spaceSize.height)
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isShown ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isShown ? 2 : 0.5))
            Text("Space \(number)")
                .font(.caption.weight(isShown ? .semibold : .regular))
                .foregroundStyle(isShown ? Color.accentColor : .secondary)
        }
    }
}

struct RulePreview: View {
    private let screen = CGSize(width: 140, height: 88)

    var body: some View {
        HStack(spacing: 16) {
            example("Floats") {
                arranged(columns: 2)
                MiniWindow(isFront: true).frame(width: 60, height: 42).offset(x: 40, y: 24)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            }
            example("Docked to an edge") {
                HStack(spacing: 3) {
                    arranged(columns: 2).padding(.trailing, 0)
                    MiniWindow(isFront: true).frame(width: 34)
                }
                .padding(4)
            }
            example("On all spaces") {
                ZStack {
                    ForEach(0..<3, id: \.self) { layer in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.06 + 0.03 * Double(layer)))
                            .frame(width: screen.width - 30, height: screen.height - 26)
                            .offset(x: CGFloat(layer - 1) * 8, y: CGFloat(1 - layer) * 6)
                    }
                    MiniWindow(isFront: true).frame(width: 54, height: 38).offset(x: 8)
                }
            }
        }
    }

    private func example(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) { content() }
                .frame(width: screen.width, height: screen.height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [Color.accentColor.opacity(0.16), Color.purple.opacity(0.10)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Windows arranged side by side, as a layout keeps them
    private func arranged(columns: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<columns, id: \.self) { _ in MiniWindow(isFront: false) }
        }
        .padding(4)
    }
}
