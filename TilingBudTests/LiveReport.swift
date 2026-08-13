// SPDX-License-Identifier: GPL-3.0-or-later
//
//  LiveReport.swift
//  TilingBudTests
//
//  Output files of the opt-in live tests. Every report starts with the macOS version, build,
//  SIP state and version profile, so a run can be entered into the compatibility matrix
//  (docs/macos-compatibility.md).
//

import Foundation
@testable import TilingBud

enum LiveReport {

    /// First line of every live report.
    static var systemLine: String {
        "macOS \(MacOSVersion.current.description), SIP \(SystemIntegrity.current.description), "
            + "profile \(MacOSVersionProfile.profile(for: .current).name)"
            + (isVirtualMachine ? ", virtual machine" : "")
    }

    /// Whether macOS runs as a guest of a hypervisor (UTM, Parallels, VMware): `kern.hv_vmm_present` is 1 there.
    /// Results from a virtual machine do not count for real hardware.
    static var isVirtualMachine: Bool {
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
    }

    /// Writes the report with the system line in front.
    static func write(_ text: String, to path: String) throws {
        try (systemLine + "\n" + text).write(toFile: path, atomically: true, encoding: .utf8)
    }
}
