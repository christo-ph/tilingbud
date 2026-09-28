// SPDX-License-Identifier: GPL-3.0-or-later
//
//  BorderSections.swift
//  TilingBud
//
//  Settings for the window borders. Every change is written into the configuration file.
//

import SwiftUI

struct BorderSections: View {
    @ObservedObject private var configuration = ConfigStore.shared

    private var borders: BorderConfig { configuration.settingsConfig.borders }

    var body: some View {
        Section {
            SettingStepper(title: "Line width", explanation: nil,
                           value: Binding(
                               get: { borders.width },
                               set: { configuration.setValue(.double($0), forKey: "width", inTable: "borders") }),
                           range: BorderConfig.widthRange, step: 1, unit: .points,
                           reset: reset("width", borders.width, defaults.width))

            paintEditor("Focused window", paint: borders.focusedColor, key: "focused_color",
                        reset: reset("focused_color", borders.focusedColor, defaults.focusedColor))

            SettingToggle(title: "Also draw a border around other windows", explanation: nil,
                          isOn: Binding(
                              get: { borders.unfocusedColor != nil },
                              set: { on in
                                  if on { configuration.setValue(.string("#80808080"), forKey: "unfocused_color", inTable: "borders") }
                                  else { configuration.removeValue(forKey: "unfocused_color", inTable: "borders") }
                              }),
                          reset: reset("unfocused_color", borders.unfocusedColor, defaults.unfocusedColor))
            if let unfocused = borders.unfocusedColor {
                paintEditor("Other windows", paint: unfocused, key: "unfocused_color", reset: nil)
            }
        } header: {
            Text("Window Borders")
        } footer: {
            Text("A border is a transparent, click-through window next to its window on the same space. It is not part of screenshots.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsAnchor(.borders)

        Section {
            SettingStepper(title: "Corner radius", explanation: borders.radius == nil ? "Each window's own radius" : nil,
                           value: Binding(
                               get: { borders.radius ?? BorderController.fallbackRadius },
                               set: { configuration.setValue(.double($0), forKey: "radius", inTable: "borders") }),
                           range: BorderConfig.radiusRange, step: 1, unit: .points, isAutomatic: borders.radius == nil,
                           reset: reset("radius", borders.radius, defaults.radius))

            SettingRow(title: "Border lies", explanation: "Behind the window, macOS's dark outline around the window covers the line's innermost point, so 1 pt less of it shows, and the window's shadow makes the rest look darker; in front, it shows at full width and in its own colors",
                       reset: reset("order", borders.order, defaults.order)) {
                Picker("Border lies", selection: Binding(
                    get: { borders.order },
                    set: { configuration.setValue(.string($0.rawValue), forKey: "order", inTable: "borders") }
                )) {
                    Text("Behind the window").tag(BorderOrder.below)
                    Text("In front of the window").tag(BorderOrder.above)
                }
                .labelsHidden()
                .fixedSize()
            }

            SettingToggle(title: "Follow windows without move events",
                          explanation: "Borders follow the move events macOS sends. If a border stays behind after a macOS update, this also checks the windows on a timer, which costs some energy.",
                          isOn: Binding(
                              get: { borders.followWithoutEvents },
                              set: { configuration.setValue(.bool($0), forKey: "follow_without_events", inTable: "borders") }),
                          reset: reset("follow_without_events", borders.followWithoutEvents, defaults.followWithoutEvents))
        } header: {
            Text("Advanced")
        }
    }

    private let defaults = BorderConfig()

    private func reset<Value: Equatable>(_ key: String, _ value: Value, _ defaultValue: Value) -> SettingReset {
        configuration.reset(key, inTable: "borders", value: value, default: defaultValue)
    }

    /// One color or a gradient, chosen in a popover at the field
    private func paintEditor(_ title: LocalizedStringKey, paint: BorderPaint, key: String, reset: SettingReset?) -> some View {
        SettingRow(title: title, reset: reset) {
            PaintField(paint: paint) { write($0, key: key) }
        }
    }

    private func write(_ paint: BorderPaint, key: String) {
        configuration.setValue(paint.tomlValue, forKey: key, inTable: "borders")
    }
}
