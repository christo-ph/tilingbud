// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StatusMenu.swift
//  TilingBud
//
//  The menu of the menu bar item (a right click, and the control bar's right click): Settings, "Layout of This Space"
//  (`LayoutMenu`, as everywhere), applying the rules, the entries that ask for something to be done, Quit. It
//  is not assigned to the status item (that makes it full width); the item pops it up.
//

import AppKit

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {

    /// Runs a command of the command language, showing why it failed
    var run: (Command) -> Void = { _ in }
    /// Opens Settings at a section; nil opens the page shown last
    var openSettings: (SettingsAnchor?) -> Void = { _ in }
    var installCommandLineTool: () -> Void = {}
    var leaveMode: () -> Void = {}
    /// What the focused space offers for its layout; nil where it cannot be arranged
    var layoutChoices: () -> SpaceLayoutChoices? = { nil }
    /// The layout menu of the focused space (`LayoutMenu`)
    var layoutMenu: () -> NSMenu? = { nil }
    /// The number of features that do not work, for the entry that opens Settings at them
    var unavailableFeatures: () -> Int = { 0 }

    let menu = NSMenu()
    private let leaveModeItem = NSMenuItem(title: "", action: #selector(leaveShortcutMode), keyEquivalent: "")
    /// The layout menu of the shown space, named after the saved layout it keeps
    private let layoutItem = NSMenuItem(title: String(localized: "Layout of This Space"), action: nil, keyEquivalent: "")
    /// Entries that open Settings where something needs the user; rebuilt each time the menu opens
    private var attentionItems: [NSMenuItem] = []
    /// "Install Command Line Tool…", shown while no current `tilingbud` is on the PATH
    private let commandLineToolItem = NSMenuItem(title: String(localized: "Install Command Line Tool…"),
                                                 action: #selector(installTool), keyEquivalent: "")
    /// "TilingBud X is available…" while a newer version is published and not skipped (auto-update)
    private let availableUpdateItem = NSMenuItem(title: "", action: #selector(showAvailableUpdate), keyEquivalent: "")
    private let checkForUpdatesItem = NSMenuItem(title: String(localized: "Check for Updates…"),
                                                 action: #selector(checkForUpdates), keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: String(localized: "Set Up Missing Permissions…"),
                                            action: #selector(openPermissions), keyEquivalent: "")

    override init() {
        super.init()
        leaveModeItem.isHidden = true
        add(leaveModeItem)
        add(NSMenuItem(title: String(localized: "Settings…"), action: #selector(openSettingsPage), keyEquivalent: ""))
        menu.addItem(layoutItem)
        add(NSMenuItem(title: String(localized: "Apply Window Rules Now"), action: #selector(applyRulesNow), keyEquivalent: ""))
        menu.addItem(.separator())
        // Entries that ask for something to be done; each only while it is needed
        commandLineToolItem.isHidden = true
        commandLineToolItem.subtitle = String(localized: "For scripts and shortcut tools such as skhd, Hammerspoon or Raycast")
        add(commandLineToolItem)
        add(permissionItem)
        menu.delegate = self
        menu.addItem(.separator())
        let sponsorItem = NSMenuItem(title: String(localized: "Support TilingBud…"), action: #selector(openSponsors), keyEquivalent: "")
        sponsorItem.image = Self.symbol("heart.fill", color: .systemPink)
        add(sponsorItem)
        menu.addItem(.separator())
        add(availableUpdateItem)
        add(checkForUpdatesItem)
        menu.addItem(NSMenuItem(title: String(localized: "Quit TilingBud"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }

    /// The shortcut mode that is on; its entry leaves it
    func show(mode: String?) {
        leaveModeItem.title = mode.map { String(localized: "Leave Mode \"\($0)\"") } ?? ""
        leaveModeItem.isHidden = mode == nil
    }

    /// Shows "Install Command Line Tool…" while no current `tilingbud` is on the PATH
    func showsCommandLineTool(_ shows: Bool) { commandLineToolItem.isHidden = !shows }

    /// Shows "Set Up Missing Permissions…" while a required permission is missing
    func showsPermissions(_ shows: Bool) { permissionItem.isHidden = !shows }

    /// An SF Symbol in its own color for a menu entry
    private static func symbol(_ name: String, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
    }

    /// A build from source has no updater and no entries; a Homebrew copy names the brew command instead of installing
    private func updateUpdateItems() {
        let updates = UpdateController.shared
        checkForUpdatesItem.isHidden = !updates.isAvailable
        availableUpdateItem.isHidden = updates.available == nil
        guard let version = updates.available else { return }
        availableUpdateItem.title = String(localized: "TilingBud \(version) is available…")
        availableUpdateItem.image = Self.symbol("arrow.down.circle.fill", color: .controlAccentColor)
        availableUpdateItem.subtitle = updates.installedWithHomebrew ? String(localized: "Update with: \(UpdateController.homebrewCommand)") : nil
        availableUpdateItem.action = updates.installedWithHomebrew ? nil : #selector(showAvailableUpdate)
    }

    @objc private func showAvailableUpdate() { UpdateController.shared.showAvailable() }
    @objc private func checkForUpdates() { UpdateController.shared.checkNow() }

    private func add(_ item: NSMenuItem) {
        item.target = self
        menu.addItem(item)
    }

    // MARK: Updating

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateUpdateItems()
        guard menu === self.menu else { return }
        // Names the saved layout the shown space keeps, so it is seen without opening the submenu
        let choices = layoutChoices()
        layoutItem.title = choices?.active.map { String(localized: "Layout: \($0)") } ?? String(localized: "Layout of This Space")
        layoutItem.submenu = layoutMenu()
        layoutItem.isHidden = layoutItem.submenu == nil
        attentionItems.forEach(menu.removeItem)
        attentionItems = SettingsAnchor.attention(problems: ConfigStore.shared.issues.count, unavailableFeatures: unavailableFeatures())
            .map { entry in
                let item = NSMenuItem(title: entry.title, action: #selector(openSettingsAtAnchor(_:)), keyEquivalent: "")
                item.representedObject = entry.anchor.rawValue
                item.target = self
                return item
            }
        // After the permissions entry, before "Quit TilingBud"
        let position = menu.items.lastIndex { $0.isSeparatorItem } ?? menu.numberOfItems
        for (offset, item) in attentionItems.enumerated() { menu.insertItem(item, at: position + offset) }
        showShortcuts(in: menu.items)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(applyRulesNow):
            return !ConfigStore.shared.config.rules.isEmpty
        default:
            return true
        }
    }

    /// The keys the user bound to an entry's command, and no others
    private func showShortcuts(in items: [NSMenuItem]) {
        let shortcuts = ConfigStore.shared.config.shortcuts
        for item in items {
            let command: Command? = switch item.action {
            case #selector(applyRulesNow): .applyRules
            default: nil
            }
            let combo = command.flatMap { command in shortcuts.first { $0.command == command }?.combo }
            item.keyEquivalent = combo?.menuKey ?? ""
            item.keyEquivalentModifierMask = combo?.menuModifiers ?? []
        }
    }

    // MARK: Actions

    @objc private func leaveShortcutMode() { leaveMode() }

    @objc private func openSettingsPage() { openSettings(nil) }

    @objc private func openSettingsAtAnchor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let anchor = SettingsAnchor(rawValue: raw) else { return }
        openSettings(anchor)
    }

    @objc private func openPermissions() { openSettings(.permissions) }

    @objc private func installTool() { installCommandLineTool() }

    @objc private func applyRulesNow() { run(.applyRules) }

    /// Donations go through GitHub Sponsors; nothing in TilingBud depends on them
    static let sponsorsURL = URL(string: "https://github.com/sponsors/christo-ph")!

    @objc private func openSponsors() { NSWorkspace.shared.open(Self.sponsorsURL) }
}
