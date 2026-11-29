// SPDX-License-Identifier: GPL-3.0-or-later
//
//  KeyboardInterceptors.swift
//  TilingBud
//
//  Other programs that read the keyboard through an event tap which can drop key presses (skhd,
//  Hammerspoon, BetterTouchTool). Such a tap sees a key press before TilingBud's hot keys: a
//  registration succeeds, but the press may never arrive. The system's tap list is public API and
//  needs no permission; it tells who taps, not which keys the tap drops.
//

import AppKit
import CoreGraphics
import Darwin

/// A program holding an event tap that can intercept key presses.
nonisolated struct KeyboardInterceptor: Equatable, Hashable {
    let pid: pid_t
    let name: String
    /// The program's executable; nil when it cannot be read
    let path: String?
}

nonisolated enum KeyboardInterceptors {

    /// One entry of the system's event tap list, reduced to what decides whether it intercepts key presses.
    struct Tap: Equatable {
        let pid: pid_t
        /// Set for a tap on a single process's events
        let targetPID: pid_t
        let isListenOnly: Bool
        let isEnabled: Bool
        let eventsOfInterest: CGEventMask
    }

    private static let keyDownBit = CGEventMask(1) << CGEventType.keyDown.rawValue

    /// Processes whose taps can drop key presses before the hot keys, in the order of the list, each once
    static func interceptingPIDs(in taps: [Tap], ownPID: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        for tap in taps where tap.isEnabled && !tap.isListenOnly && tap.targetPID == 0 && tap.eventsOfInterest & keyDownBit != 0
            && tap.pid != ownPID && !result.contains(tap.pid) {
            result.append(tap.pid)
        }
        return result
    }

    /// Executables of macOS itself (Siri, accessibility services); their taps are not the user's tools
    static func isPartOfMacOS(_ path: String) -> Bool {
        (path.hasPrefix("/System/") || path.hasPrefix("/usr/")) && !path.hasPrefix("/usr/local/")
    }

    /// The programs that can intercept key presses right now.
    // macos-behavior: keyboard-tap-before-hot-keys
    static func current() -> [KeyboardInterceptor] {
        interceptingPIDs(in: tapList(), ownPID: getpid()).compactMap { pid in
            let path = executablePath(of: pid)
            if let path, isPartOfMacOS(path) { return nil }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ProcessLookup.name(of: pid)
                ?? path.map { ($0 as NSString).lastPathComponent } ?? "pid \(pid)"
            return KeyboardInterceptor(pid: pid, name: name, path: path)
        }
    }

    private static func tapList() -> [Tap] {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return [] }
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &list, &count) == .success else { return [] }
        return list.prefix(Int(count)).map {
            Tap(pid: $0.tappingProcess, targetPID: $0.processBeingTapped, isListenOnly: $0.options == .listenOnly,
                isEnabled: $0.enabled, eventsOfInterest: $0.eventsOfInterest)
        }
    }

    /// `proc_pidpath` fails for a process whose executable was replaced since it started; its arguments still name it
    private static func executablePath(of pid: pid_t) -> String? {
        ProcessLookup.executablePath(of: pid) ?? processArguments(of: pid)?.executable
    }

    /// The executable path and the arguments (without the program name) of a process of the same user.
    static func processArguments(of pid: pid_t) -> (executable: String, arguments: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        return parseProcessArguments(Array(buffer.prefix(size)))
    }

    /// Layout of `KERN_PROCARGS2`: argc (Int32), the executable path, padding zeros, then argv[0...argc-1] and the
    /// environment, each ending with a zero.
    static func parseProcessArguments(_ bytes: [UInt8]) -> (executable: String, arguments: [String])? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let strings = bytes[4...].split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard argc >= 1, strings.count >= 1 + argc else { return nil }
        return (strings[0], Array(strings[2..<(1 + argc)]))
    }
}
