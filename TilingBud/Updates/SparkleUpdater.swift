// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SparkleUpdater.swift
//  TilingBud
//
//  Sparkle behind `UpdateController`: the standard updater with its window for release notes and
//  progress, gentle reminders so a background check opens no window by itself (TilingBud announces in its menu), and
//  its results passed on to the controller. Sparkle checks every archive's EdDSA signature against `SUPublicEDKey` and
//  the new app's Developer ID before it replaces anything. Only a build with a feed and a key gets an updater.
//

import Foundation
import Sparkle

extension SPUUpdater: UpdateEngine {}

extension UpdateController {
    /// The app's updater: Sparkle in a release build with a feed, none in a build from source
    static let shared: UpdateController = {
        let sparkle = SparkleUpdater.current
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let controller = UpdateController(engine: sparkle?.engine, installedWithHomebrew: isHomebrewCopy(bundle: Bundle.main.bundleURL),
                                          installedVersion: version)
        sparkle?.start(reportingTo: controller)
        return controller
    }()
}

@MainActor
final class SparkleUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var standard: SPUStandardUpdaterController!
    private weak var controller: UpdateController?

    /// The updater of this build, or nil without `SUFeedURL` and `SUPublicEDKey` (every build from source)
    static let current = make()

    private static func make() -> SparkleUpdater? {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        guard URL(string: feed)?.scheme == "https", !key.isEmpty else { return nil }
        return SparkleUpdater()
    }

    private override init() {
        super.init()
        standard = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    }

    var engine: UpdateEngine { standard.updater }

    /// Starts the updater once the controller listens
    func start(reportingTo controller: UpdateController) {
        self.controller = controller
        standard.startUpdater()
    }

    // MARK: - SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { controller?.found(version: version) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        MainActor.assumeIsolated { controller?.notFound() }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        // "No update" also ends a check with an error; it is reported as not found above
        guard (error as NSError).code != Int(SUError.noUpdateError.rawValue) else { return }
        let reason = error.localizedDescription
        MainActor.assumeIsolated { controller?.failed(reason: reason) }
    }

    nonisolated func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .skip else { return }
        let version = updateItem.displayVersionString
        MainActor.assumeIsolated { controller?.skipped(version: version) }
    }

    // MARK: - SPUStandardUserDriverDelegate

    /// A menu bar app announces in its menu instead of opening a window for a scheduled check
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }
}
