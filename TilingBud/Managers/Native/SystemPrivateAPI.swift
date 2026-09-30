// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SystemPrivateAPI.swift
//  TilingBud
//
//  Undocumented libSystem calls. Nothing else in the app looks these up.
//

import Foundation

/// Undocumented libSystem calls about the system's configuration
// macos-behavior: system-integrity-config
nonisolated enum SystemPrivateAPI {
    /// `int csr_get_active_config(csr_config_t *config)`: exported by libSystem, not in a public header
    private typealias GetActiveConfig = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32

    /// The SIP flags of the running system (`csr_get_active_config`); nil if the call is missing or failed
    static func activeIntegrityConfig() -> UInt32? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csr_get_active_config") else { return nil }
        var flags: UInt32 = 0
        return unsafeBitCast(address, to: GetActiveConfig.self)(&flags) == 0 ? flags : nil
    }
}
