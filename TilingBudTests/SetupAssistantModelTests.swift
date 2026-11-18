// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SetupAssistantModelTests.swift
//  TilingBudTests
//
//  The setup assistant's steps: forward and back through the pages, "Use Recommended" writing every
//  group, one by one writing only the groups left on, and "Not Now" writing nothing.
//

import XCTest
@testable import TilingBud

@MainActor
final class SetupAssistantModelTests: XCTestCase {

    private var written: [Set<RecommendedSettings.Group>] = []
    private var writtenBars: [RecommendedSettings.ControlBarChoice] = []

    private func model() -> SetupAssistantModel {
        let requirements = RequirementsModel(permissions: PermissionMonitor.shared, needs: { [] })
        let context = RecommendedSettings.Context(spaceSwitchFingers: [], displayCount: 1, shortcuts: [], appsWithRules: [])
        return SetupAssistantModel(requirements: requirements, context: { context }, write: { [weak self] groups, context in
            self?.written.append(groups)
            self?.writtenBars.append(context.controlBar)
        })
    }

    func testThePagesGoForwardAndBack() {
        let assistant = model()
        XCTAssertEqual(assistant.page, .welcome)
        assistant.next()
        XCTAssertEqual(assistant.page, .permissions)
        assistant.next()
        XCTAssertEqual(assistant.page, .recommended)
        assistant.back()
        XCTAssertEqual(assistant.page, .permissions)
        XCTAssertTrue(written.isEmpty)
    }

    func testUseRecommendedWritesEveryGroup() {
        let assistant = model()
        assistant.page = .recommended
        assistant.useRecommended()
        XCTAssertEqual(written, [Set(RecommendedSettings.Group.allCases).subtracting([.dock])], "the Dock is left alone")
        XCTAssertEqual(assistant.page, .done)
        XCTAssertEqual(assistant.applied, RecommendedSettings.recommended)
    }

    func testOneByOneWritesOnlyTheGroupsLeftOnAtTheEnd() {
        let assistant = model()
        assistant.page = .recommended
        assistant.chooseOneByOne()
        XCTAssertEqual(assistant.page, .group(.keyboard))
        assistant.chosen.remove(.keyboard)
        for _ in RecommendedSettings.Group.allCases.dropLast() { assistant.next() }
        XCTAssertTrue(written.isEmpty, "nothing is written before the last step")
        XCTAssertEqual(assistant.page, .group(.rules))
        assistant.next()
        XCTAssertEqual(written, [Set(RecommendedSettings.Group.allCases).subtracting([.keyboard, .dock])],
                       "the Dock's switch starts off")
        XCTAssertEqual(assistant.page, .done)
    }

    func testTheControlBarIsWrittenAsChosenAndUseRecommendedTakesTheDefault() {
        let assistant = model()
        assistant.chooseOneByOne()
        assistant.controlBarChoice.edge = .right
        assistant.controlBarChoice.actions = false
        for _ in RecommendedSettings.Group.allCases { assistant.next() }
        XCTAssertEqual(writtenBars.last, RecommendedSettings.ControlBarChoice(shows: true, edge: .right, actions: false))

        let recommended = model()
        recommended.controlBarChoice.shows = false
        recommended.useRecommended()
        XCTAssertEqual(writtenBars.last, RecommendedSettings.ControlBarChoice(), "the docked bar on the left with its actions")
    }

    func testTheDockIsHiddenOnlyWhenItsSwitchIsTurnedOn() {
        let assistant = model()
        assistant.chooseOneByOne()
        assistant.chosen.insert(.dock)
        for _ in RecommendedSettings.Group.allCases { assistant.next() }
        XCTAssertEqual(written.last?.contains(.dock), true)
    }

    func testNotNowWritesNothing() {
        let assistant = model()
        assistant.page = .recommended
        assistant.skipRecommended()
        XCTAssertTrue(written.isEmpty)
        XCTAssertEqual(assistant.page, .done)
        XCTAssertTrue(assistant.applied.isEmpty)
    }

    func testTheAssistantOpensAtLaunchUntilItWasClosedOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TilingBudTests-\(UUID().uuidString)"))
        let controller = SetupAssistantController(
            requirements: RequirementsModel(permissions: PermissionMonitor.shared, needs: { [] }), defaults: defaults)
        // Quit during the assistant: the file is there, but the assistant was never closed
        XCTAssertTrue(controller.opensAtLaunch(createdTheConfiguration: false))
        controller.finish()
        XCTAssertFalse(controller.opensAtLaunch(createdTheConfiguration: false))
        // A deleted configuration file starts over
        XCTAssertTrue(controller.opensAtLaunch(createdTheConfiguration: true))
    }
}
