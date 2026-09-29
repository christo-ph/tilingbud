// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayConfigurations.swift
//  TilingBud
//
//  The configuration that applies on each connected display: the file's values with the matching display
//  profiles applied. Worked out once per display and kept until the file or the displays change.
//

import AppKit

@MainActor
final class DisplayConfigurations {

    private let store: ConfigStore
    private let readDisplays: () -> [DisplayFacts]
    /// The connected displays, main display first
    private(set) var displays: [DisplayFacts]
    /// Configuration and applied profiles by display UUID, worked out from the store's configuration `resolvedRevision`
    private var resolved: [String: (config: AppConfig, applied: [String])] = [:]
    private var resolvedRevision = -1
    private var screenObserver: NSObjectProtocol?

    /// - Parameters:
    ///   - readDisplays: The connected displays; nil reads them from the screens
    ///   - onDisplaysChanged: Called after displays were connected, disconnected or rearranged, or the lid or
    ///     the resolution changed, once the values were worked out again
    init(store: ConfigStore, readDisplays: (() -> [DisplayFacts])? = nil, onDisplaysChanged: (() -> Void)? = nil) {
        self.store = store
        self.readDisplays = readDisplays ?? { DisplayFacts.connected() }
        displays = self.readDisplays()
        guard let onDisplaysChanged else { return }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displaysChanged()
                onDisplaysChanged()
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// The configuration on the display with this UUID; the file's own for an unknown display or without profiles
    func config(forDisplay identifier: String?) -> AppConfig {
        entry(forDisplay: identifier)?.config ?? store.config
    }

    /// The display a space is on, with the displays connected with it: the one place that answers it, for the variant
    /// of a saved layout, the arrangement memory and the commands
    func display(of space: Space) -> (display: DisplayFacts, setup: [DisplayFacts])? {
        DisplayFacts.of(space, in: displays).map { ($0, displays) }
    }

    /// Names of the profiles that apply on a display, in file order
    func appliedProfiles(forDisplay identifier: String?) -> [String] {
        entry(forDisplay: identifier)?.applied ?? []
    }

    func displaysChanged() {
        displays = readDisplays()
        resolved.removeAll()
    }

    private func entry(forDisplay identifier: String?) -> (config: AppConfig, applied: [String])? {
        // The file changed: every display's values are worked out again
        if resolvedRevision != store.revision {
            resolved.removeAll()
            resolvedRevision = store.revision
        }
        guard !store.config.displayProfiles.isEmpty, let identifier,
              let display = displays.first(where: { $0.uuid.caseInsensitiveCompare(identifier) == .orderedSame }) else { return nil }
        if let known = resolved[display.uuid] { return known }
        let result = store.resolved(for: display, in: displays)
        resolved[display.uuid] = result
        return result
    }
}
