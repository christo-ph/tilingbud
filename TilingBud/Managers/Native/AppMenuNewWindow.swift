// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppMenuNewWindow.swift
//  TilingBud
//
//  Opens a new window of a running app through its menu bar by Accessibility, without bringing the app to the front:
//  bringing it to the front shows the space its windows are on, and ⌘N means something else in many apps (a reminder
//  in Reminders, a message in Mail). The entry is the one in the File menu (the menu after the app's own) whose title
//  holds the title of the app's Window menu (the menu before Help, "Window" or "Fenster" in the app's language) and
//  whose key is N: "New Window", "New Finder Window", "Neues Viewer-Fenster". An app without one gets no new window.
//

import ApplicationServices

nonisolated enum AppMenuNewWindow {

    /// The menu entry that opens a new window, nil when the app has none
    static func entry(ofApp pid: pid_t) -> AXUIElement? {
        guard let bar: AXUIElement = AXWindowAccess.attribute(kAXMenuBarAttribute, of: AXUIElementCreateApplication(pid)),
              let menus: [AXUIElement] = AXWindowAccess.attribute(kAXChildrenAttribute, of: bar), menus.count >= 4,
              let windowWord: String = AXWindowAccess.attribute(kAXTitleAttribute, of: menus[menus.count - 2]), !windowWord.isEmpty
        else { return nil }
        // The Apple menu and the app's own menu come first: the File menu is the third
        return items(of: menus[2]).first { item in
            let title: String? = AXWindowAccess.attribute(kAXTitleAttribute, of: item)
            let key: String? = AXWindowAccess.attribute(kAXMenuItemCmdCharAttribute, of: item)
            let enabled: Bool? = AXWindowAccess.attribute(kAXEnabledAttribute, of: item)
            return enabled != false && key?.uppercased() == "N" && title?.localizedCaseInsensitiveContains(windowWord) == true
        }
    }

    /// Chooses the entry; false when the app has none or Accessibility refused
    // macos-behavior: menu-new-window-in-background
    static func open(ofApp pid: pid_t) -> Bool {
        guard let entry = entry(ofApp: pid) else { return false }
        return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
    }

    /// The entries of a menu bar item: its menu's children
    private static func items(of menuBarItem: AXUIElement) -> [AXUIElement] {
        guard let menus: [AXUIElement] = AXWindowAccess.attribute(kAXChildrenAttribute, of: menuBarItem),
              let menu = menus.first,
              let items: [AXUIElement] = AXWindowAccess.attribute(kAXChildrenAttribute, of: menu) else { return [] }
        return items
    }
}
