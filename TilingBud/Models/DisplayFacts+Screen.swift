// SPDX-License-Identifier: GPL-3.0-or-later
//
//  DisplayFacts+Screen.swift
//  TilingBud
//
//  Reads what `DisplayFacts` describes from the connected screens: name, kind, identifier, sizes and scale.
//

import AppKit

extension DisplayFacts {

    /// The connected displays, main display first, then as `NSScreen` lists them
    static func connected() -> [DisplayFacts] {
        NSScreen.screens.compactMap(Self.init(screen:))
    }

    /// The display of `displays` a space is on
    static func of(_ space: Space, in displays: [DisplayFacts]) -> DisplayFacts? {
        displays.first { $0.uuid.caseInsensitiveCompare(space.displayIdentifier ?? "") == .orderedSame }
    }

    init?(screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        let millimeters = CGDisplayScreenSize(id)
        let diagonalMillimeters = (millimeters.width * millimeters.width + millimeters.height * millimeters.height).squareRoot()
        self.init(
            name: screen.localizedName,
            kind: Self.kind(builtin: CGDisplayIsBuiltin(id) != 0, vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                            name: screen.localizedName),
            uuid: CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "",
            usableSize: screen.visibleFrame.size,
            pixelWidth: CGDisplayCopyDisplayMode(id)?.pixelWidth ?? Int(screen.frame.width * screen.backingScaleFactor),
            scale: screen.backingScaleFactor,
            diagonal: diagonalMillimeters > 0 ? diagonalMillimeters / 25.4 : nil)
    }

    /// Four-character codes a Sidecar display reports as vendor and model ("aapl", "iPad"; measured on 26.6.2)
    static let sidecarVendor = fourCharacterCode("aapl")
    static let sidecarModel = fourCharacterCode("iPad")

    /// The kind of a display. A Sidecar display is recognized by its vendor and model codes; another AirPlay receiver
    /// by the "(AirPlay)" macOS adds to its name.
    // macos-behavior: sidecar-display-identity
    static func kind(builtin: Bool, vendor: UInt32, model: UInt32, name: String) -> Kind {
        if builtin { return .builtin }
        if vendor == sidecarVendor && model == sidecarModel { return .sidecar }
        if name.hasSuffix("(AirPlay)") { return .airplay }
        return .external
    }

    private static func fourCharacterCode(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
