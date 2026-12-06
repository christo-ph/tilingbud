// SPDX-License-Identifier: GPL-3.0-or-later
//
//  AppsPage.swift
//  TilingBud
//
//  Apps: everything set per app in one place, as window rules (never arranged, no border, space, all spaces, on top):
//  the preview pinned on top, a new rule, then the rules of the file, then the apps TilingBud cannot control and the
//  windows TilingBud leaves out.
//

import SwiftUI

struct AppsPage: View {
    /// The spaces and windows; nil before the first read
    var store: SpaceStore?
    var ruleEngine: RuleEngine?
    /// The windows TilingBud leaves out for their level or tags
    var unlistedWindows: () -> [UnlistedWindow] = { [] }
    /// Lists and arranges one of them until it closes
    var arrangeAnyway: (Int) -> Void = { _ in }
    /// The apps whose windows TilingBud cannot arrange because they refuse Accessibility
    var refusingApps: () -> [RefusingApp] = { [] }
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        VStack(spacing: 0) {
            SettingsPreviewHeader {
                RulePreview().allowsHitTesting(false)
            }
            Form {
                RulesSections(navigation: navigation, engine: ruleEngine, windows: store?.snapshot.windows ?? [], spaces: store?.snapshot.spaces ?? [])
                if let store {
                    RefusingAppsSection(read: refusingApps, store: store)
                    LeftOutWindowsSection(read: unlistedWindows, arrange: arrangeAnyway, store: store)
                }
            }
            .formStyle(.grouped)
            .scrollsToSettingsAnchor(navigation)
        }
    }
}
