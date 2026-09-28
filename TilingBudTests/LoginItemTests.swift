// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LoginItemTests.swift
//  TilingBudTests
//
//  "Launch at login" follows the system's login item; nothing is stored by TilingBud.
//

import XCTest
@testable import TilingBud

@MainActor
final class LoginItemTests: XCTestCase {

    private struct Failure: LocalizedError { var errorDescription: String? { "Operation not permitted" } }

    /// A login item service that records calls; `approval` makes a registration wait for the user
    private final class FakeSystem {
        var status = LoginItemService.Status.disabled
        var calls: [String] = []
        var approval = false
        var fails = false

        var service: LoginItemService {
            LoginItemService(
                status: { self.status },
                register: {
                    self.calls.append("register")
                    if self.fails { throw Failure() }
                    self.status = self.approval ? .requiresApproval : .enabled
                },
                unregister: {
                    self.calls.append("unregister")
                    self.status = .disabled
                },
                openApprovalSettings: { self.calls.append("open") })
        }
    }

    func testTurningOnRegistersAndOffUnregisters() {
        let system = FakeSystem()
        let model = LoginItemModel(service: system.service)
        XCTAssertFalse(model.isOn)
        model.set(true)
        XCTAssertTrue(model.isOn)
        model.set(false)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(system.calls, ["register", "unregister"])
    }

    func testARegistrationWaitingForApprovalStaysOnAndOffersSystemSettings() {
        let system = FakeSystem()
        system.approval = true
        let model = LoginItemModel(service: system.service)
        model.set(true)
        XCTAssertEqual(model.status, .requiresApproval)
        XCTAssertTrue(model.isOn)
        model.openApprovalSettings()
        XCTAssertEqual(system.calls, ["register", "open"])
    }

    func testAFailedRegistrationIsReportedAndTheSwitchShowsTheSystemState() {
        let system = FakeSystem()
        system.fails = true
        let model = LoginItemModel(service: system.service)
        model.set(true)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(model.problem, "Operation not permitted")
    }

    func testAChangeInSystemSettingsShowsAfterRefresh() {
        let system = FakeSystem()
        let model = LoginItemModel(service: system.service)
        system.status = .enabled
        model.refresh()
        XCTAssertTrue(model.isOn)
    }
}
