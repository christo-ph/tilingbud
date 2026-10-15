// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardPreview.swift
//  TilingBud
//
//  The top of the Keyboard page: the left corner of a Mac keyboard, drawn like the illustrations of System Settings,
//  with the keys as `[keyboard]` sets them. With Caps Lock as Control it plays in a loop what a tap and a hold do;
//  with Reduce Motion it stands still.
//

import SwiftUI

struct KeyboardPreviewHeader: View {
    @ObservedObject private var configuration = ConfigStore.shared

    var body: some View {
        SettingsPreviewHeader {
            KeyboardPreview(config: configuration.config.keyboard)
                .allowsHitTesting(false)
            Text(Self.caption(configuration.config.keyboard))
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    static func caption(_ config: KeyboardConfig) -> LocalizedStringResource {
        config.capsLockControlEscape
            ? "Caps Lock tapped alone is Escape, held with another key it is Control."
            : "The keys act as macOS has them."
    }
}

/// One step of the loop: which keys are down and what the app receives
enum KeyboardPreviewStep: CaseIterable {
    case rest
    case tapDown
    case tapResult
    case holdDown
    case holdWithKey
    case holdResult

    /// The steps for the setting; one step, standing still, while the keys are as macOS has them
    static func steps(changed: Bool) -> [KeyboardPreviewStep] {
        changed ? allCases : [.rest]
    }

    var capsLockDown: Bool { [.tapDown, .holdDown, .holdWithKey, .holdResult].contains(self) }
    var letterDown: Bool { self == .holdWithKey || self == .holdResult }

    /// What the app receives at this step
    var result: String? {
        switch self {
        case .tapResult: return "esc"
        case .holdResult: return "⌃C"
        default: return nil
        }
    }

    /// How long the step stays before the next one
    var pause: Double {
        switch self {
        case .rest: return 1.0
        case .tapDown: return 0.12
        case .tapResult, .holdResult: return 1.1
        case .holdDown: return 0.35
        case .holdWithKey: return 0.25
        }
    }
}

struct KeyboardPreview: View {
    let config: KeyboardConfig
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Width of a letter key; the others are multiples of it
    private let unit: CGFloat = 34
    private let gap: CGFloat = 5

    var body: some View {
        let steps = reduceMotion ? [.rest] : KeyboardPreviewStep.steps(changed: config.capsLockControlEscape)
        PhaseAnimator(steps) { step in
            HStack(spacing: 18) {
                deck(step)
                resultBubble(step.result)
                    .frame(width: 70)
            }
        } animation: { step in
            .easeInOut(duration: 0.12).delay(step.pause)
        }
    }

    private func deck(_ step: KeyboardPreviewStep) -> some View {
        VStack(alignment: .leading, spacing: gap) {
            HStack(spacing: gap) {
                KeyCap(width: unit * 1.5, height: unit * 0.7, top: config.capsLockControlEscape ? "⇪" : nil,
                       bottom: config.capsLockControlEscape ? nil : "esc", remapped: config.capsLockControlEscape)
                ForEach(1...4, id: \.self) { KeyCap(width: unit, height: unit * 0.7, bottom: "F\($0)") }
            }
            HStack(spacing: gap) {
                KeyCap(width: unit * 1.5, height: unit, bottom: "⇥")
                ForEach(["Q", "W", "E", "R"], id: \.self) { KeyCap(width: unit, height: unit, center: $0) }
            }
            HStack(spacing: gap) {
                capsLock(step)
                ForEach(["A", "S", "D", "F"], id: \.self) { KeyCap(width: unit, height: unit, center: $0) }
            }
            HStack(spacing: gap) {
                KeyCap(width: unit * 2.3, height: unit, bottom: "⇧")
                ForEach(["X", "C", "V"], id: \.self) { letter in
                    KeyCap(width: unit, height: unit, center: letter, isDown: letter == "C" && step.letterDown)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color.primary.opacity(0.10), Color.primary.opacity(0.16)],
                                     startPoint: .top, endPoint: .bottom))
        )
        // A corner of the keyboard: it fades out to the right
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }

    private func capsLock(_ step: KeyboardPreviewStep) -> some View {
        config.capsLockControlEscape
            ? KeyCap(width: unit * 1.8, height: unit, top: "⌃", bottom: "esc", remapped: true, isDown: step.capsLockDown)
            : KeyCap(width: unit * 1.8, height: unit, bottom: "⇪")
    }

    @ViewBuilder
    private func resultBubble(_ result: String?) -> some View {
        if let result {
            Text(result)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
                .transition(.scale(scale: 0.8).combined(with: .opacity))
        } else {
            Color.clear.frame(height: 30)
        }
    }
}

/// A key as on a Mac keyboard: a rounded cap with a soft shadow, a symbol at the top right, a word at the bottom left
/// or a letter in the middle. A key TilingBud changes has its labels in the accent color; a key down sinks a little.
struct KeyCap: View {
    let width: CGFloat
    let height: CGFloat
    var top: String?
    var bottom: String?
    var center: String?
    var remapped = false
    var isDown = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let face: Color = colorScheme == .dark ? Color(white: isDown ? 0.16 : 0.22) : Color(white: isDown ? 0.88 : 0.99)
        ZStack {
            shape.fill(face)
            shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            labels
                .foregroundStyle(remapped ? Color.accentColor : Color.primary.opacity(0.75))
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(isDown ? 0.10 : 0.25), radius: isDown ? 0.5 : 1, y: isDown ? 0.5 : 1.5)
        .offset(y: isDown ? 1 : 0)
        .scaleEffect(isDown ? 0.97 : 1)
    }

    private var labels: some View {
        ZStack {
            if let center {
                Text(center).font(.system(size: 13, weight: .regular))
            }
            if let top {
                Text(top).font(.system(size: 11)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if let bottom {
                Text(bottom).font(.system(size: 9)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .padding(5)
    }
}
