// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DiagnosticReport.swift
//  TilingBud
//
//  The answer to `tilingbud doctor`: what a support ticket needs, in English. Features are listed with their
//  `DiagnosticCode`, which the user cannot read but support can look up.
//

import Foundation

enum DiagnosticReport {

    static func text(capabilities: [Capability: CapabilityStatus], configIssues: [ConfigIssue],
                     responsiveness: [String], tested: TestedBuilds = .current) -> String {
        var lines = [
            "TilingBud \(AppVersion.text)",
            "macOS \(MacOSVersion.current.description), SIP \(SystemIntegrity.current.description), profile \(MacOSVersionProfile.current.name)"
        ]
        lines += tested.lines(runningBuild: MacOSVersion.current.build)
        lines.append("features:")
        for capability in Capability.allCases {
            let status = capabilities[capability].map { "\($0.isAvailable ? "available" : "unavailable") \($0.summary)" }
                ?? "not reported"
            lines.append("  \(capability.rawValue): \(status)")
        }
        lines.append("configuration: \(configIssues.isEmpty ? "no problems" : "\(configIssues.count) problems")")
        for issue in configIssues {
            lines.append("  " + (issue.line.map { "line \($0): " } ?? "") + issue.text.english)
        }
        lines += responsiveness
        return lines.joined(separator: "\n")
    }
}

/// The macOS builds a release was tested on: the release workflow writes them into Info.plist
/// (`TBTestedOn`, separated by semicolons) from the release runs of `docs/macos-compatibility.md`; a development build
/// has none
struct TestedBuilds {
    /// Each as the record names it, such as "27.0.1 (26A434), SIP on"
    let entries: [String]

    static var current: TestedBuilds { TestedBuilds(infoValue: Bundle.main.object(forInfoDictionaryKey: "TBTestedOn") as? String) }

    init(infoValue: String?) {
        entries = (infoValue ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The report's lines, with a warning when the running macOS build is not among the tested ones
    func lines(runningBuild: String?) -> [String] {
        guard !entries.isEmpty else { return ["tested on: no release runs recorded (development build)"] }
        var lines = ["tested on: " + entries.joined(separator: "; ")]
        if let runningBuild, !entries.contains(where: { $0.contains("(\(runningBuild))") }) {
            lines.append("this macOS build (\(runningBuild)) was not tested for this release")
        }
        return lines
    }
}
