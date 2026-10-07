// SPDX-License-Identifier: GPL-3.0-or-later
//
//  ControlBarChoices.swift
//  TilingBud
//
//  The menu of a choice beside the control bar: the entries of the Layout section or of an
//  action under their headings, the current ones checked, a line between the groups.
//

import AppKit

enum ControlBarChoicesMenu {

    static func make(_ groups: [ControlBarChoiceGroup], symbolSize: CGFloat,
                     choose: @escaping (Command) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for group in groups {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if let title = group.title { menu.addItem(.sectionHeader(title: title)) }
            for choice in group.choices {
                menu.addItem(ControlBarChoiceItem(choice, symbolSize: symbolSize, choose: choose))
            }
        }
        return menu
    }
}

/// A menu entry of a choice: checked while it is the current value, disabled with the reason as its help
final class ControlBarChoiceItem: NSMenuItem {
    let choice: ControlBarChoice
    private let choose: (Command) -> Void

    init(_ choice: ControlBarChoice, symbolSize: CGFloat, choose: @escaping (Command) -> Void) {
        self.choice = choice
        self.choose = choose
        super.init(title: choice.title, action: #selector(chosen), keyEquivalent: "")
        target = self
        if choice.showsSymbol {
            image = ControlBarView.image(for: choice.command, description: choice.title, size: symbolSize)
        }
        state = choice.isSelected ? .on : .off
        isEnabled = choice.disabledReason == nil
        let help = choice.command.title
        toolTip = choice.disabledReason.map { "\(help): \($0)" } ?? help
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func chosen() { choose(choice.command) }
}
