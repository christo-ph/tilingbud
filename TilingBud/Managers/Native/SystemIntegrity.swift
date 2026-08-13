// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SystemIntegrity.swift
//  TilingBud
//
//  Reads the System Integrity Protection configuration for logs and the compatibility
//  matrix. Private window-server behavior can differ between SIP on and a custom SIP
//  configuration, so every verification result is recorded together with this state.
//  It is never used to choose a mechanism.
//

import Foundation

nonisolated enum SystemIntegrity: Equatable {
    /// All protections active
    case enabled

    /// The protections that `csrutil disable` turns off are all off
    case disabled

    /// Some protections are off; the raw flag bits are kept for the record
    case custom(flags: UInt32)

    /// The configuration could not be read
    case unknown

    /// `csr_get_active_config` flag bits (xnu `bsd/sys/csr.h`)
    static let allowUntrustedKexts: UInt32 = 0x1
    static let allowUnrestrictedFilesystem: UInt32 = 0x2
    static let allowTaskForPid: UInt32 = 0x4
    static let allowKernelDebugger: UInt32 = 0x8
    static let allowUnrestrictedDTrace: UInt32 = 0x20
    static let allowUnrestrictedNVRAM: UInt32 = 0x40

    /// The protections that a full `csrutil disable` switches off
    static let disabledByCsrutil: UInt32 = allowUntrustedKexts | allowUnrestrictedFilesystem | allowTaskForPid
        | allowKernelDebugger | allowUnrestrictedDTrace | allowUnrestrictedNVRAM

    /// Classifies raw configuration flags.
    ///
    /// - Parameter flags: Value from `csr_get_active_config`, nil if the call failed
    static func from(flags: UInt32?) -> SystemIntegrity {
        guard let flags else { return .unknown }
        if flags == 0 { return .enabled }
        if flags & disabledByCsrutil == disabledByCsrutil { return .disabled }
        return .custom(flags: flags)
    }

    /// Text for logs and the matrix, e.g. "on", "off", "custom (0x6e)".
    var description: String {
        switch self {
        case .enabled: return "on"
        case .disabled: return "off"
        case .custom(let flags): return "custom (0x\(String(flags, radix: 16)))"
        case .unknown: return "unknown"
        }
    }

    /// The configuration of the running system.
    static let current = from(flags: SystemPrivateAPI.activeIntegrityConfig())
}
