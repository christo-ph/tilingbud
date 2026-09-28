// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LoginItem.swift
//  TilingBud
//
//  "Launch at login" is the system's login item for TilingBud (`SMAppService.mainApp`), not a stored
//  setting: the switch shows what the system has registered and changes it there.
//

import Foundation
import Combine
import ServiceManagement
import os

/// The system calls, replaceable in tests.
struct LoginItemService {
    enum Status: Equatable { case enabled, disabled, requiresApproval }

    var status: () -> Status
    var register: () throws -> Void
    var unregister: () throws -> Void
    /// Opens Login Items in System Settings, where a registration waiting for approval is allowed
    var openApprovalSettings: () -> Void

    static let system = LoginItemService(
        status: {
            switch SMAppService.mainApp.status {
            case .enabled: return .enabled
            case .requiresApproval: return .requiresApproval
            default: return .disabled
            }
        },
        register: { try SMAppService.mainApp.register() },
        unregister: { try SMAppService.mainApp.unregister() },
        openApprovalSettings: { SMAppService.openSystemSettingsLoginItems() })
}

@MainActor
final class LoginItemModel: ObservableObject {
    @Published private(set) var status: LoginItemService.Status
    /// Why the last change failed, for the Settings row
    @Published private(set) var problem: String?

    private let service: LoginItemService
    private static let logger = Logger(subsystem: "com.quantor.TilingBud", category: "login-item")

    init(service: LoginItemService? = nil) {
        let service = service ?? .system
        self.service = service
        status = service.status()
    }

    /// On while registered, also while the registration waits for approval in System Settings
    var isOn: Bool { status != .disabled }

    func set(_ on: Bool) {
        do {
            if on { try service.register() } else { try service.unregister() }
            problem = nil
        } catch {
            problem = error.localizedDescription
            Self.logger.error("login item \(on ? "register" : "unregister", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    /// Reads the system's state again (it can be changed in System Settings)
    func refresh() {
        status = service.status()
    }

    func openApprovalSettings() {
        service.openApprovalSettings()
    }
}
