// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SystemRequirement.swift
//  TilingBud
//
//  Things outside the app that features depend on: permissions in Privacy & Security,
//  system keyboard shortcuts, and system settings TilingBud recommends. Mechanisms declare what
//  they need; the requirements overview lists what is missing, which features depend on it,
//  and whether it is required, optional or recommended.
//

import Foundation
import AppKit

/// Pages and sheets of System Settings that TilingBud opens. The anchors after `?` are undocumented; which of them
/// reach their target is measured per build in docs/macos-compatibility.md. Desktop & Dock has no anchor for its
/// Mission Control section, so that link opens the top of the page.
// macos-behavior: system-settings-anchors
nonisolated enum SystemSettingsLink {
    static let accessibility = url("com.apple.preference.security?Privacy_Accessibility")
    static let screenRecording = url("com.apple.preference.security?Privacy_ScreenCapture")
    static let inputMonitoring = url("com.apple.preference.security?Privacy_ListenEvent")
    static let privacy = url("com.apple.preference.security?Privacy")
    /// The Keyboard Shortcuts sheet, on the page it showed last
    static let keyboardShortcuts = url("com.apple.Keyboard-Settings.extension?Shortcuts")
    static let functionKeys = url("com.apple.Keyboard-Settings.extension?FunctionKeys")
    static let modifierKeys = url("com.apple.Keyboard-Settings.extension?ModifierKeys")
    static let desktopAndDock = url("com.apple.Desktop-Settings.extension")
    static let trackpad = url("com.apple.Trackpad-Settings.extension")

    private static func url(_ path: String) -> URL? { URL(string: "x-apple.systempreferences:" + path) }
}

extension Permission {
    /// The list of Privacy & Security that holds the permission, as System Settings names it on a macOS of `profile`
    nonisolated func listName(on profile: MacOSVersionProfile = .current) -> LocalizedStringResource {
        switch self {
        case .accessibility:
            switch profile.accessibilityList {
            case .accessibility: return "Accessibility"
            case .deviceControlAndDataAccess: return "Device Control and Data Access"
            case .systemAndAppProtectionOverride: return "System & App Protection Override"
            }
        case .screenRecording: return "Screen & System Audio Recording"
        case .inputMonitoring: return "Input Monitoring"
        }
    }
}

/// A system setting that makes TilingBud work better; never required.
nonisolated internal enum SystemSetting: Hashable, CaseIterable {
    /// Desktop & Dock > "Automatically rearrange Spaces based on most recent use" switched off,
    /// so space numbers (shortcuts, labels, rules) keep pointing at the same space
    case fixedSpaceOrder
    /// Keyboard > Keyboard Shortcuts > Function Keys: "Use F1, F2, etc. keys as standard function keys" on, so
    /// shortcuts on F1 to F12 work without Fn
    case standardFunctionKeys
    /// Desktop & Dock > "Automatically hide and show the Dock" on, so arranged windows get the Dock's room
    case dockHidden

    /// Whether the setting is as TilingBud recommends on this system.
    var isSet: Bool {
        switch self {
        case .fixedSpaceOrder:
            // macOS ships with rearranging on, so a missing value means "on"
            // macos-behavior: dock-mru-spaces-pref
            let value = CFPreferencesCopyAppValue("mru-spaces" as CFString, "com.apple.dock" as CFString)
            return Self.isOn(value, whenMissing: true) == false
        case .standardFunctionKeys:
            return KeyboardConflicts.standardFunctionKeys()
        case .dockHidden:
            // macOS ships with the Dock shown, so a missing value means "off"
            // macos-behavior: dock-autohide-pref
            return Self.isOn(CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString), whenMissing: false)
        }
    }

    /// A Boolean preference as macOS stores it (a Boolean or a number), with its default when it is missing
    static func isOn(_ value: CFPropertyList?, whenMissing: Bool) -> Bool {
        (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? whenMissing
    }
}

/// A permission or system setting a feature depends on.
internal enum SystemRequirement: Hashable {
    case permission(Permission)

    /// A system keyboard shortcut (symbolic hot key ID) that has to stay enabled
    case systemShortcut(id: Int)

    /// A system setting TilingBud recommends
    case systemSetting(SystemSetting)

    /// The `tilingbud` command on the PATH speaks a protocol this TilingBud still answers
    case currentCommandLineTool

    /// macOS does not switch spaces with a swipe of this many fingers, which scrolls `scroll` rows
    /// (`[tiling] scroll_swipe_fingers`)
    case swipeFingersFree(Int)

    /// True for settings that only improve the experience
    var isRecommendation: Bool {
        switch self {
        case .systemSetting, .currentCommandLineTool, .swipeFingersFree: return true
        case .permission, .systemShortcut: return false
        }
    }

    var displayName: String {
        switch self {
        case .permission(let permission):
            return permission.displayName
        case .systemShortcut(let id):
            let name = SymbolicHotKeys.knownNames[id] ?? String(localized: "system shortcut \(id)")
            return String(localized: "Keyboard shortcut \"\(name)\"")
        case .systemSetting(.fixedSpaceOrder):
            return String(localized: "Keep spaces in their order")
        case .systemSetting(.standardFunctionKeys):
            return String(localized: "F1 to F12 as standard function keys")
        case .systemSetting(.dockHidden):
            return String(localized: "Automatically hide and show the Dock")
        case .currentCommandLineTool:
            return String(localized: "Update the tilingbud command")
        case .swipeFingersFree(let fingers):
            return String(localized: "Swiping with \(fingers) fingers left to TilingBud")
        }
    }

    /// Why TilingBud needs it, in the user's terms.
    var purpose: String {
        switch self {
        case .permission(.accessibility):
            return String(localized: "Lets TilingBud read where the windows of other apps are, move, resize and focus them, and switch spaces. TilingBud does not read what is inside the windows.")
        case .permission(.screenRecording):
            return String(localized: "Lets TilingBud read the titles of other apps' windows directly from macOS. Without it the titles are read through Accessibility instead, which is slower: titles of windows on other spaces appear with a delay. TilingBud only reads the titles to show them; it never records the screen.")
        case .permission(.inputMonitoring):
            return String(localized: "Lets TilingBud receive global keyboard shortcuts.")
        case .systemShortcut:
            return String(localized: "When macOS does not move a window directly, TilingBud carries it to the other space by holding it and pressing this shortcut.")
        case .systemSetting(.fixedSpaceOrder):
            return String(localized: "If macOS rearranges spaces by recent use, space numbers change all the time: shortcuts, space names and window rules would point at different spaces.")
        case .systemSetting(.standardFunctionKeys):
            return String(localized: "Otherwise F1 to F12 control brightness, volume and media, and a shortcut on one of them works only with Fn held.")
        case .systemSetting(.dockHidden):
            return String(localized: "A Dock that stays on screen takes its height from every arranged space. Hidden, it comes back when the pointer reaches its edge.")
        case .swipeFingersFree(let fingers):
            return String(localized: "TilingBud scrolls the rows of scroll spaces with a \(fingers)-finger swipe. If macOS switches spaces with the same swipe, both happen at once.")
        case .currentCommandLineTool:
            return String(localized: "The tilingbud command on your PATH belongs to an older or removed TilingBud, and this TilingBud no longer understands it: scripts and shortcut tools that call it (skhd, Karabiner-Elements, Hammerspoon, BetterTouchTool, Raycast, Keyboard Maestro and the like) fail.")
        }
    }

    /// Whether TilingBud can ask macOS to show its permission dialog for it.
    var canBeRequested: Bool {
        if case .permission(let permission) = self { return permission != .inputMonitoring }
        return false
    }

    /// Where the user grants or enables it, on the running macOS.
    var instructions: String { instructions(on: .current) }

    /// Where the user grants or enables it, with the list names and the way "Request Access" asks on a macOS of
    /// `profile`: no text promises a dialog where TilingBud starts with the guided grant.
    func instructions(on profile: MacOSVersionProfile) -> String {
        switch self {
        case .permission(let permission):
            let list = String(localized: permission.listName(on: profile))
            let place = permission == .accessibility && profile.accessibilityList == .systemAndAppProtectionOverride
                ? String(localized: "Privacy & Security > \"\(list)\": TilingBud has to be listed with \"Override System Protections\".")
                : String(localized: "Privacy & Security > \"\(list)\": TilingBud has to be on.")
            guard canBeRequested else { return place }
            switch profile.permissionRequestOrder.first {
            case .guidedGrant:
                return place + " " + String(localized: "Click Request Access: System Settings opens and TilingBud shows you the steps.")
            case .systemDialog, nil:
                return place + " " + String(localized: "Click Request Access and macOS shows its dialog.")
            }
        case .systemShortcut:
            let name = SymbolicHotKeys.knownNames[shortcutID] ?? String(localized: "the shortcut")
            return String(localized: "Keyboard > Keyboard Shortcuts > Mission Control: \"\(name)\" has to be on.")
        case .systemSetting(.fixedSpaceOrder):
            return String(localized: "Desktop & Dock, section Mission Control near the end of the page: \"Automatically rearrange Spaces based on most recent use\" has to be off.")
        case .systemSetting(.standardFunctionKeys):
            return String(localized: "Keyboard > Keyboard Shortcuts > Function Keys: \"Use F1, F2, etc. keys as standard function keys\" has to be on.")
        case .systemSetting(.dockHidden):
            return String(localized: "Desktop & Dock: \"Automatically hide and show the Dock\" has to be on.")
        case .currentCommandLineTool:
            return String(localized: "Update links the command to this TilingBud (the same as Install Command Line Tool… in the menu).")
        case .swipeFingersFree(let fingers):
            // The names System Settings shows (27.0.1, its Trackpad extension's English and German texts)
            return fingers == 4
                ? String(localized: "In System Settings > Trackpad, tab \"More Gestures\": set \"Swipe between full-screen applications\" to \"Swipe Left or Right with Three Fingers\". Then four fingers scroll the row and three fingers switch spaces.")
                : String(localized: "In System Settings > Trackpad, tab \"More Gestures\": set \"Swipe between full-screen applications\" to \"Swipe Left or Right with Four Fingers\". Then three fingers scroll the row and four fingers switch spaces.")
        }
    }

    /// Page of System Settings that holds it.
    var settingsURL: URL? {
        switch self {
        case .permission(.accessibility):
            return SystemSettingsLink.accessibility
        case .permission(.screenRecording):
            return SystemSettingsLink.screenRecording
        case .permission(.inputMonitoring):
            return SystemSettingsLink.inputMonitoring
        case .systemShortcut:
            return SystemSettingsLink.keyboardShortcuts
        case .systemSetting(.fixedSpaceOrder), .systemSetting(.dockHidden):
            return SystemSettingsLink.desktopAndDock
        case .systemSetting(.standardFunctionKeys):
            return SystemSettingsLink.functionKeys
        case .swipeFingersFree:
            return SystemSettingsLink.trackpad
        case .currentCommandLineTool:
            return nil
        }
    }

    private var shortcutID: Int {
        if case .systemShortcut(let id) = self { return id }
        return 0
    }
}

/// A requirement with whether it is met and what depends on it.
internal struct RequirementStatus: Equatable, Identifiable {
    let requirement: SystemRequirement

    /// True if the permission is granted or the setting is enabled
    let isMet: Bool

    /// True if a feature cannot work at all without it; false if it only adds to a feature
    let isRequired: Bool

    /// Names of the features that depend on it
    let dependentFeatures: [String]

    /// True for a permission granted for some apps only ("Choose Apps"): met, but the windows of the other apps stay
    /// as they are
    var isLimited = false

    var id: SystemRequirement { requirement }

    /// Missing, or granted for some apps only: the overview window lists it
    var needsAttention: Bool { !isMet || isLimited }

    /// What a permission granted for some apps only means and what to choose instead
    static let limitedExplanation = String(localized: "TilingBud may control only the apps chosen under \"Choose Apps\": the windows of the other apps stay as they are. Choose \"Override System Protections\" for TilingBud, since it arranges the windows of every app.")
}

/// Which features need which requirements, and which of them are missing.
internal enum SystemRequirements {

    /// One feature's dependency on a requirement.
    struct Need: Equatable {
        let requirement: SystemRequirement
        let feature: String
        let isRequired: Bool
    }

    /// Needs of the features that use only fixed mechanisms. Window move adds the needs of its
    /// strategies at runtime (see `NativeManager.requirementNeeds`).
    static let fixedNeeds: [Need] = [
        Need(requirement: .permission(.accessibility), feature: Capability.focus.displayName, isRequired: true),
        Need(requirement: .permission(.accessibility), feature: Capability.tiling.displayName, isRequired: true),
        Need(requirement: .permission(.accessibility), feature: Capability.spaceSwitching.displayName, isRequired: true),
        Need(requirement: .permission(.accessibility), feature: Capability.spaceManagement.displayName, isRequired: true),
        Need(requirement: .permission(.accessibility), feature: String(localized: "Window rules"), isRequired: true),
        Need(requirement: .permission(.screenRecording), feature: String(localized: "Window titles without delay (otherwise read through Accessibility)"), isRequired: false),
        Need(requirement: .systemSetting(.fixedSpaceOrder), feature: String(localized: "Space numbers in shortcuts, names and rules"), isRequired: false),
        Need(requirement: .systemSetting(.standardFunctionKeys), feature: String(localized: "Shortcuts on F1 to F12"), isRequired: false),
        Need(requirement: .systemSetting(.dockHidden), feature: String(localized: "The whole height for arranged windows"), isRequired: false),
        Need(requirement: .currentCommandLineTool, feature: String(localized: "Scripts and shortcut tools that call tilingbud"), isRequired: false)
    ]

    /// Groups the needs by requirement. A requirement counts as required if any feature cannot
    /// work without it.
    ///
    /// - Parameters:
    ///   - needs: All needs of all features
    ///   - isLimited: Whether a met permission holds for some apps only
    ///   - isMet: Whether a requirement is met on this system
    /// - Returns: Required requirements first, then optional ones, each in the order of `needs`
    static func statuses(from needs: [Need], isLimited: (SystemRequirement) -> Bool = { _ in false },
                         isMet: (SystemRequirement) -> Bool) -> [RequirementStatus] {
        var order: [SystemRequirement] = []
        var features: [SystemRequirement: [String]] = [:]
        var required: [SystemRequirement: Bool] = [:]
        for need in needs {
            if features[need.requirement] == nil { order.append(need.requirement) }
            if features[need.requirement]?.contains(need.feature) != true {
                features[need.requirement, default: []].append(need.feature)
            }
            required[need.requirement] = (required[need.requirement] ?? false) || need.isRequired
        }
        let all = order.map { requirement in
            let met = isMet(requirement)
            return RequirementStatus(requirement: requirement, isMet: met, isRequired: required[requirement] ?? false,
                                     dependentFeatures: features[requirement] ?? [], isLimited: met && isLimited(requirement))
        }
        return all.filter(\.isRequired) + all.filter { !$0.isRequired }
    }

    /// The requirements that are not met, required ones first.
    static func missing(from needs: [Need], isMet: (SystemRequirement) -> Bool) -> [RequirementStatus] {
        statuses(from: needs, isMet: isMet).filter { !$0.isMet }
    }
}
