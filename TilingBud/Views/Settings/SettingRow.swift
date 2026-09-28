// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SettingRow.swift
//  TilingBud
//
//  The one row style of the Settings pages, as in System Settings: the title, the control on the right and, where a
//  row needs it, a short explanation or a value the row reports (a path, a state) as a gray second line. A changed
//  value is reset with the arrow at the row's end or from its context menu, which removes the entry so the default
//  applies again. While Settings edit one display, a dot before the control marks a value of that display's own, and
//  the arrow takes it back. Numbers are typed or stepped (`NumberField`).
//

import SwiftUI

/// Title and explanation are localized texts (`LocalizedStringKey`); a row that shows a name from macOS or the
/// configuration passes `Text(verbatim:)` instead.
struct SettingRow<Control: View>: View {
    let title: Text
    /// What the option does, where the title alone does not say it; a gray second line
    var explanation: Text?
    /// A value the row reports, shown under the title
    var detail: Text?
    /// The configuration key the row edits and the way back to its default
    var reset: SettingReset?
    @ViewBuilder let control: () -> Control
    @ObservedObject private var configuration = ConfigStore.shared

    init(title: Text, explanation: Text? = nil, detail: Text? = nil, reset: SettingReset? = nil,
         @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.explanation = explanation
        self.detail = detail
        self.reset = reset
        self.control = control
    }

    init(title: LocalizedStringKey, explanation: LocalizedStringKey? = nil, reset: SettingReset? = nil,
         @ViewBuilder control: @escaping () -> Control) {
        self.init(title: Text(title), explanation: explanation.map { Text($0) }, reset: reset, control: control)
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                if displaySetsValue == true {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 6))
                        .foregroundStyle(.tint)
                        .help("This display has a value of its own")
                }
                control()
                // A changed value shows the way back, as the reset arrow; the place stays when there is none
                Button {
                    resetAction?()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .help(resetTitle)
                .accessibilityLabel(resetTitle)
                .opacity(resetAction == nil ? 0 : 1)
                .disabled(resetAction == nil)
            }
        } label: {
            title
            if let explanation { explanation }
            if let detail { detail }
        }
        .contextMenu {
            if let resetAction {
                Button(action: resetAction) { resetTitle }
            }
        }
    }

    private var resetAction: (() -> Void)? { reset?.action }

    /// Whether the display Settings edit has its own value; nil while they edit all displays or for a value no
    /// display can have on its own
    private var displaySetsValue: Bool? { reset.flatMap { configuration.editedDisplaySets($0.key) } }

    private var resetTitle: Text {
        displaySetsValue == nil ? Text("Reset to Default") : Text("Use the Value of All Displays")
    }
}

/// What a row edits in the configuration file: its key, to tell whether one display can have its own value, and the
/// way back to the default
struct SettingReset {
    /// `table.key` (`tiling.inner_gap`), the root table without a prefix
    let key: String
    /// Removes the entry so the default applies; nil while the value is the default
    let action: (() -> Void)?
}

/// On/off setting in the row style.
struct SettingToggle: View {
    let title: LocalizedStringKey
    var explanation: LocalizedStringKey?
    @Binding var isOn: Bool
    var reset: SettingReset?

    var body: some View {
        SettingRow(title: title, explanation: explanation, reset: reset) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// How a setting's number is shown and typed: the unit after the field, and the factor between the stored and the shown
/// value (a share of 0.6 is typed as 60 %)
struct NumberUnit {
    let symbol: String?
    var factor: Double = 1

    static let points = NumberUnit(symbol: "pt")
    static let pixels = NumberUnit(symbol: "px")
    static let percent = NumberUnit(symbol: "%", factor: 100)
    static let seconds = NumberUnit(symbol: "s")
    static let milliseconds = NumberUnit(symbol: "ms")
    static let count = NumberUnit(symbol: nil)
    /// A multiple (1.5 ×)
    static let factor = NumberUnit(symbol: "×")
}

/// A number typed on the keyboard, as System Settings' number fields: Return or leaving the field writes it, kept in
/// its range and to the places its step needs
struct NumberField: View {
    /// Nil shows the placeholder (an option that is "automatic" until set)
    let value: Double?
    let range: ClosedRange<Double>
    let step: Double
    let unit: NumberUnit
    var placeholder: LocalizedStringKey?
    let commit: (Double) -> Void

    var body: some View {
        HStack(spacing: 4) {
            TextField("", value: Binding(
                get: { value.map { $0 * unit.factor } },
                set: { typed in if let typed { commit(Self.clamped(typed / unit.factor, to: range, places: places + Self.places(of: unit.factor))) } }
            ), format: .number.precision(.fractionLength(0...places)), prompt: placeholder.map { Text($0) })
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 52)
            if let symbol = unit.symbol { Text(verbatim: symbol).foregroundStyle(.secondary) }
        }
    }

    /// Decimal places of the shown value that the step needs (0.25 s: two, 5 %: none)
    private var places: Int { Self.places(of: step * unit.factor) }

    static func places(of number: Double) -> Int {
        (0...3).first { abs((number * pow(10, Double($0))).rounded() - number * pow(10, Double($0))) < 1e-9 } ?? 3
    }

    /// The typed value inside the range, rounded to the places shown
    static func clamped(_ value: Double, to range: ClosedRange<Double>, places: Int) -> Double {
        let factor = pow(10, Double(places))
        return min(max((value * factor).rounded() / factor, range.lowerBound), range.upperBound)
    }
}

/// Number changed by typing or in steps, in the row style; every step is written (a step is one click).
struct SettingStepper: View {
    let title: LocalizedStringKey
    var explanation: LocalizedStringKey?
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: NumberUnit
    /// The option has no value of its own yet: the field shows "automatic", a step starts from `value`
    var isAutomatic = false
    var reset: SettingReset?

    init(title: LocalizedStringKey, explanation: LocalizedStringKey?, value: Binding<Double>, range: ClosedRange<Double>,
         step: Double, unit: NumberUnit, isAutomatic: Bool = false, reset: SettingReset? = nil) {
        self.title = title
        self.explanation = explanation
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.isAutomatic = isAutomatic
        self.reset = reset
    }

    /// A whole number
    init(title: LocalizedStringKey, explanation: LocalizedStringKey?, value: Binding<Int>, range: ClosedRange<Int>,
         step: Int, unit: NumberUnit, reset: SettingReset? = nil) {
        self.init(title: title, explanation: explanation,
                  value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                  range: Double(range.lowerBound)...Double(range.upperBound), step: Double(step), unit: unit, reset: reset)
    }

    var body: some View {
        SettingRow(title: title, explanation: explanation, reset: reset) {
            NumberField(value: isAutomatic ? nil : value, range: range, step: step, unit: unit,
                        placeholder: isAutomatic ? "automatic" : nil) { value = $0 }
            Stepper(title, value: $value, in: range, step: step).labelsHidden()
        }
    }
}

/// Slider that shows every step while dragging but reports the value only when released; the number next to it can be
/// typed as well.
struct ReleaseSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: NumberUnit
    let commit: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        HStack {
            Slider(value: Binding(get: { draft ?? value }, set: { draft = $0 }), in: range, step: step) { editing in
                if !editing, let draft {
                    commit(ReleaseSlider.rounded(draft, step: step))
                    self.draft = nil
                }
            }
            .frame(width: 140)
            NumberField(value: draft ?? value, range: range, step: step, unit: unit, commit: commit)
        }
    }

    /// The slider's value on the step grid (a drag ends between steps as binary fractions)
    static func rounded(_ value: Double, step: Double) -> Double {
        ((value / step).rounded() * step * 1000).rounded() / 1000
    }
}

extension ConfigStore {

    /// The row's key and the removal of its entry so the default applies; no removal while the value is the default.
    /// While Settings edit one display, the removal takes back that display's own value, if it has one.
    func reset<Value: Equatable>(_ key: String, inTable table: String = "", value: Value, default defaultValue: Value) -> SettingReset {
        let qualified = table.isEmpty ? key : "\(table).\(key)"
        let isChanged = editedDisplaySets(qualified) ?? (value != defaultValue)
        return SettingReset(key: qualified, action: isChanged ? { [weak self] in self?.removeValue(forKey: key, inTable: table) } : nil)
    }
}

extension ConfigStore {

    /// A binding to a `[menu_bar]` value that writes the file on every change (toggles and pickers).
    func menuBarBinding<Value>(_ key: String, _ value: Value, _ toml: @escaping (Value) -> TOMLValue) -> Binding<Value> {
        Binding(get: { value }, set: { [weak self] in self?.setValue(toml($0), forKey: key, inTable: "menu_bar") })
    }
}

/// The first section of every page, as the panes of System Settings start (Wi-Fi, Bluetooth): one row with the page's
/// icon, its title and what the page is for, and at its right end the switch that turns the page's feature on or off
/// where there is one (borders, the layout, the control bar), or a choice of more than on and off (the menu bar)
struct SettingsPageHeader<Choice: View>: View {
    let page: SettingsPage
    var isOn: Binding<Bool>?
    @ViewBuilder var choice: () -> Choice

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                SettingsIcon(page: page, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: page.title)
                    Text(page.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if let isOn {
                    Toggle(page.title, isOn: isOn).labelsHidden().toggleStyle(.switch)
                }
                choice()
            }
            .padding(.vertical, 2)
        }
    }
}

extension SettingsPageHeader where Choice == EmptyView {
    init(page: SettingsPage, isOn: Binding<Bool>? = nil) {
        self.init(page: page, isOn: isOn) { EmptyView() }
    }
}
