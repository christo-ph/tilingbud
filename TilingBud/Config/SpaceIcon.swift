// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceIcon.swift
//  TilingBud
//
//  The symbol of a space (`[[space]] icon`): an SF Symbol drawn in the label's color, or one emoji in its own colors.
//

import AppKit

nonisolated enum SpaceIcon: Equatable {
    /// An SF Symbol by its name, e.g. "briefcase"
    case symbol(String)
    /// One emoji, e.g. "💶"
    case emoji(String)

    static let invalidMessage: LocalizedStringResource = "icon must be the name of an SF Symbol or one emoji"

    /// The value of an `icon` entry; nil for anything that is neither one emoji nor a symbol macOS has
    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if Self.isOneEmoji(text) {
            self = .emoji(text)
        } else if !text.isEmpty, NSImage(systemSymbolName: text, accessibilityDescription: nil) != nil {
            self = .symbol(text)
        } else {
            return nil
        }
    }

    /// The text in the configuration file
    var text: String {
        switch self {
        case .symbol(let name), .emoji(let name): return name
        }
    }

    /// The name with the emoji before it, for texts that cannot show an image; a symbol shows as an image there
    func prefixing(_ name: String) -> String {
        guard case .emoji(let emoji) = self else { return name }
        return "\(emoji) \(name)"
    }

    /// The symbol as a template image in the given size; nil for an emoji, which is drawn as text
    func image(size: CGFloat) -> NSImage? {
        guard case .symbol(let name) = self,
              let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium)) else { return nil }
        image.isTemplate = true
        return image
    }

    /// One character that is shown as an emoji: a picture by default (💶) or made one by its variation selector or by
    /// joined scalars (👨‍💻); digits and "#", emoji only with a keycap, are not
    private static func isOneEmoji(_ text: String) -> Bool {
        guard text.count == 1, let first = text.unicodeScalars.first, first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || text.unicodeScalars.count > 1
    }
}
