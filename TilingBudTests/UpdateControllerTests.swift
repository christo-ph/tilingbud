// SPDX-License-Identifier: GPL-3.0-or-later
//
//  UpdateControllerTests.swift
//  TilingBudTests
//
//  The updater behind the menu, Settings and `tilingbud update`: `[updates]` read and handed to
//  the updater, the results of a check, a skipped version, Homebrew copies and builds from source.
//

import XCTest
@testable import TilingBud

@MainActor
final class UpdateControllerTests: XCTestCase {

    /// Stands in for Sparkle; `onInformationCheck` answers a check without a window as the updater would
    private final class FakeEngine: UpdateEngine {
        var automaticallyChecksForUpdates = false
        var automaticallyDownloadsUpdates = false
        var updateCheckInterval: TimeInterval = 0
        var lastUpdateCheckDate: Date?
        var sessionInProgress = false
        var windowChecks = 0
        var onInformationCheck: () -> Void = {}
        func checkForUpdates() { windowChecks += 1 }
        func checkForUpdateInformation() { onInformationCheck() }
        var backgroundChecks = 0
        func checkForUpdatesInBackground() { backgroundChecks += 1 }
    }

    private func controller(_ engine: FakeEngine?, homebrew: Bool = false) -> UpdateController {
        UpdateController(engine: engine, installedWithHomebrew: homebrew, installedVersion: "1.3.2")
    }

    func testTheTableIsReadAndBadValuesKeepTheDefaults() throws {
        let read = UpdatesConfig.parse(TOMLLite.parse("[updates]\ncheck = false\ninstall = \"automatic\"").table("updates"))
        XCTAssertEqual(read.config, UpdatesConfig(check: false, install: .automatic))
        let bad = UpdatesConfig.parse(TOMLLite.parse("[updates]\ncheck = 1\ninstall = \"always\"\nchannel = \"beta\"").table("updates"))
        XCTAssertEqual(bad.config, UpdatesConfig())
        XCTAssertEqual(bad.issues.map(\.line), [2, 3, 4])
    }

    func testTheSettingsReachTheUpdater() {
        let engine = FakeEngine()
        controller(engine).apply(UpdatesConfig(check: true, install: .automatic))
        XCTAssertTrue(engine.automaticallyChecksForUpdates)
        XCTAssertTrue(engine.automaticallyDownloadsUpdates)
        XCTAssertEqual(engine.updateCheckInterval, 24 * 60 * 60)
        controller(engine).apply(UpdatesConfig(check: false, install: .ask))
        XCTAssertFalse(engine.automaticallyChecksForUpdates)
        XCTAssertFalse(engine.automaticallyDownloadsUpdates)
    }

    func testAHomebrewCopyNeverDownloadsAndCannotInstall() {
        let engine = FakeEngine()
        let updates = controller(engine, homebrew: true)
        updates.apply(UpdatesConfig(check: true, install: .automatic))
        XCTAssertFalse(engine.automaticallyDownloadsUpdates)
        XCTAssertThrowsError(try updates.installCommand()) { error in
            XCTAssertEqual((error as? CommandFailure)?.message, "installed with Homebrew: run brew upgrade --cask tilingbud")
        }
        updates.showAvailable()
        XCTAssertEqual(engine.windowChecks, 0)
    }

    func testTheCheckCommandAnswersWithTheResult() async throws {
        let engine = FakeEngine()
        let updates = controller(engine)
        engine.onInformationCheck = { updates.found(version: "1.4.0") }
        let available = try await updates.checkCommand()
        XCTAssertEqual(available, "1.4.0 available (installed 1.3.2)")
        XCTAssertEqual(updates.available, "1.4.0")
        engine.onInformationCheck = { updates.notFound() }
        let current = try await updates.checkCommand()
        XCTAssertEqual(current, "TilingBud 1.3.2 is current")
        XCTAssertNil(updates.available)
        engine.onInformationCheck = { updates.failed(reason: "the server could not be reached") }
        do {
            _ = try await updates.checkCommand()
            XCTFail("a failed check must fail the command")
        } catch {
            XCTAssertEqual((error as? CommandFailure)?.message, "the check failed: the server could not be reached")
        }
        XCTAssertEqual(updates.result, .failed(reason: "the server could not be reached"))
        XCTAssertNotNil(updates.lastCheck)
    }

    func testTheCheckAfterLaunchIsTheBackgroundCheckAndFollowsCheck() {
        let engine = FakeEngine()
        let updates = controller(engine)
        updates.checkAfterLaunch(UpdatesConfig(check: false, install: .automatic))
        updates.checkAfterLaunch(UpdatesConfig(check: true, install: .automatic))
        let waited = expectation(description: "the check 10 s after launch")
        DispatchQueue.main.asyncAfter(deadline: .now() + UpdateController.firstCheckDelay + 0.5) { waited.fulfill() }
        wait(for: [waited], timeout: UpdateController.firstCheckDelay + 5)
        XCTAssertEqual(engine.backgroundChecks, 1)
    }

    func testASkippedVersionIsNoLongerAnnounced() {
        let updates = controller(FakeEngine())
        updates.found(version: "1.4.0")
        updates.skipped(version: "1.4.0")
        XCTAssertNil(updates.available)
        updates.found(version: "1.4.1")
        updates.skipped(version: "1.4.0")
        XCTAssertEqual(updates.available, "1.4.1")
    }

    func testABuildFromSourceHasNoUpdater() async {
        let updates = controller(nil)
        XCTAssertFalse(updates.isAvailable)
        updates.apply(UpdatesConfig())
        XCTAssertThrowsError(try updates.installCommand())
        do {
            _ = try await updates.checkCommand()
            XCTFail("a build without a feed must not check")
        } catch {}
    }

    func testHomebrewCopiesAreFoundByCaskroomOrReceipt() {
        let none: (String) -> Bool = { _ in false }
        XCTAssertTrue(UpdateController.isHomebrewCopy(bundle: URL(fileURLWithPath: "/opt/homebrew/Caskroom/tilingbud/1.3.2/TilingBud.app"), fileExists: none))
        XCTAssertTrue(UpdateController.isHomebrewCopy(bundle: URL(fileURLWithPath: "/Applications/TilingBud.app"),
                                                      fileExists: { $0 == "/usr/local/Caskroom/tilingbud/.metadata" }))
        XCTAssertFalse(UpdateController.isHomebrewCopy(bundle: URL(fileURLWithPath: "/Applications/TilingBud.app"), fileExists: none))
    }

    func testTheUpdateCommandsParse() throws {
        XCTAssertEqual(try CommandParser.parse("update --check"), .checkForUpdate)
        XCTAssertEqual(try CommandParser.parse("update"), .installUpdate)
        XCTAssertThrowsError(try CommandParser.parse("update --now"))
        XCTAssertEqual(Command.checkForUpdate.text, "update --check")
    }
}
