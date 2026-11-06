// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceIconPicker.swift
//  TilingBud
//
//  Chooses the symbol of a space (`[[space]] icon`) on its card in Settings > Spaces: SF Symbols with a search, an
//  emoji through the macOS character viewer, or none.
//

import SwiftUI

/// The space's symbol as Settings shows it: an SF Symbol in the text's color, an emoji in its own colors
struct SpaceIconView: View {
    let icon: SpaceIcon

    var body: some View {
        switch icon {
        case .symbol(let name): Image(systemName: name)
        case .emoji(let emoji): Text(verbatim: emoji)
        }
    }
}

struct SpaceIconPicker: View {
    @Binding var icon: SpaceIcon?
    @State private var isOpen = false
    @State private var search = ""
    @State private var emoji = ""
    @FocusState private var emojiFocused: Bool

    /// Symbols a space is often named after; any other SF Symbol is found by typing its name
    static let suggestions = [
        "house", "briefcase", "building.2", "hammer", "wrench.and.screwdriver", "terminal", "chevron.left.forwardslash.chevron.right",
        "curlybraces", "ladybug", "server.rack", "cpu", "externaldrive", "network", "globe", "safari", "envelope", "tray",
        "bubble.left.and.bubble.right", "phone", "video", "calendar", "clock", "checklist", "list.bullet", "note.text",
        "book", "books.vertical", "graduationcap", "pencil", "paintbrush", "paintpalette", "photo", "camera", "film", "music.note",
        "headphones", "gamecontroller", "cart", "creditcard", "briefcase", "dollarsign.circle", "chart.line.uptrend.xyaxis",
        "chart.pie", "banknote", "building.columns", "doc.text", "folder", "archivebox", "person", "person.2", "heart",
        "star", "flag", "bolt", "flame", "leaf", "sun.max", "moon", "cloud", "airplane", "car", "bicycle", "figure.run",
        "cross.case", "pawprint", "lightbulb", "gearshape", "lock", "key", "shield", "bell", "megaphone", "map", "mappin",
    ]

    /// Emojis to click, so none has to come through the character viewer, which can close the space's card
    static let emojis = [
        "💼", "🏠", "💻", "🖥️", "⌨️", "🛠️", "🔧", "🧪", "🐞", "🚀", "📈", "💶", "💰", "🏦", "🧾", "📊",
        "📧", "💬", "📞", "📅", "📝", "📚", "🎓", "🎨", "🎵", "🎬", "📷", "🎮", "🛒", "✈️", "🚗", "🏃",
        "❤️", "⭐", "🔥", "⚡", "🌱", "☀️", "🌙", "🔒", "🔔", "📌", "🧠", "🤖", "🐶", "☕",
    ]

    private var symbols: [String] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return Self.suggestions }
        var found = Self.suggestions.filter { $0.contains(query) }
        // A name typed in full that is not among the suggestions
        if !found.contains(query), case .symbol? = SpaceIcon(query) { found.insert(query, at: 0) }
        return found
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            // Inline, not in a popover of its own: the space's card is a popover already
            HStack {
                if let icon { SpaceIconView(icon: icon).frame(minWidth: 18) }
                Button(isOpen ? "Done" : (icon == nil ? "Choose…" : "Change…")) { isOpen.toggle() }
                if icon != nil { Button("None") { choose(nil) } }
            }
            if isOpen {
                TextField("Search symbols", text: $search, prompt: Text("Search symbols, e.g. hammer"))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                        ForEach(symbols, id: \.self) { name in
                            Button {
                                choose(.symbol(name))
                            } label: {
                                Image(systemName: name).frame(width: 26, height: 26)
                                    .background(icon == .symbol(name) ? Color.accentColor.opacity(0.25) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(name)
                        }
                    }
                }
                .frame(width: 252, height: 150)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                    ForEach(Self.emojis, id: \.self) { emoji in
                        Button {
                            choose(SpaceIcon(emoji))
                        } label: {
                            Text(verbatim: emoji).frame(width: 26, height: 26)
                                .background(icon == .emoji(emoji) ? Color.accentColor.opacity(0.25) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 252)
                HStack {
                    TextField("Emoji", text: $emoji, prompt: Text("Emoji"))
                        .labelsHidden()
                        .frame(width: 60)
                        .focused($emojiFocused)
                        .onChange(of: emoji) { _, typed in
                            if case .emoji? = SpaceIcon(typed) { choose(SpaceIcon(typed)) }
                        }
                    Button("Emoji…") {
                        emojiFocused = true
                        NSApp.orderFrontCharacterPalette(nil)
                    }
                }
            }
        }
    }

    private func choose(_ chosen: SpaceIcon?) {
        icon = chosen
        emoji = ""
        isOpen = false
    }
}
