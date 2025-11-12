// SPDX-License-Identifier: GPL-3.0-or-later
//
//  SpaceGestureEvents.swift
//  TilingBud
//
//  Synthetic Dock swipe events that make macOS switch to the neighboring space, the same
//  gesture as a three-finger swipe on a trackpad.
//
//  Ported from InstantSpaceSwitcher (MIT, Copyright (c) 2026 jurplel), branch macos-27,
//  commit bf32cf9732c706119e8307d2d70ae795b2b11c1c (Sources/ISS/event_serialize.c and
//  Sources/ISS/ISS.c). See THIRD_PARTY_NOTICES.md for the license text.
//
//  macOS 27 ignores the public gesture fields of the event unless the raw IOHID payload of the
//  gesture is appended to the event data as field 4205.
//

import Foundation
import CoreGraphics
import Darwin

nonisolated enum SwipeDirection {
    case left
    case right
}

nonisolated enum SpaceGestureEvents {

    // MARK: - Event field numbers and values (window server internals)

    static let eventTypeField = CGEventField(rawValue: 55)!
    static let hidTypeField = CGEventField(rawValue: 110)!
    static let motionField = CGEventField(rawValue: 123)!
    static let progressField = CGEventField(rawValue: 124)!
    static let positionXField = CGEventField(rawValue: 125)!
    static let positionYField = CGEventField(rawValue: 126)!
    static let velocityXField = CGEventField(rawValue: 129)!
    static let velocityYField = CGEventField(rawValue: 130)!
    static let phaseField = CGEventField(rawValue: 132)!
    static let phaseAliasField = CGEventField(rawValue: 134)!
    static let swipeMaskField = CGEventField(rawValue: 115)!
    static let zoomDeltaYField = CGEventField(rawValue: 138)!
    static let processIDAliasField = CGEventField(rawValue: 169)!

    static let dockControlEventType: Int64 = 30
    static let dockSwipeHIDType: Int64 = 23
    static let horizontalMotion: Int64 = 1
    // macos-behavior: dock-swipe-iohid-payload
    static let payloadFieldID: UInt16 = 4205

    enum Phase: Int64 {
        case began = 1
        case changed = 2
        case ended = 4
    }

    // MARK: - Payload

    /// The raw IOHID payload for a swipe event: a queue element header, a fluid touch gesture
    /// event and (for the ended phase or when a velocity is set) a velocity event. All
    /// multi-byte values are little endian; numbers with fractions are 16.16 fixed point.
    static func iohidPayload(
        phase: Int64, motion: Int64, progress: Double, positionX: Double, positionY: Double,
        velocityX: Double, velocityY: Double, swipeMask: Int64, timestamp: UInt64
    ) -> [UInt8] {
        let includeVelocity = velocityX != 0 || velocityY != 0 || phase == Phase.ended.rawValue
        var bytes: [UInt8] = []

        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }

        // IOHIDSystemQueueElementHeader
        append(timestamp)                                   // timestamp
        append(UInt64(0))                                   // sender ID
        append(UInt32(0))                                   // options
        append(UInt32(0))                                   // attribute length
        append(UInt32(includeVelocity ? 2 : 1))             // event count

        // IOHIDFluidTouchGestureData
        append(UInt32(40))                                  // size
        append(UInt32(23))                                  // type: fluid touch gesture
        append(UInt32(truncatingIfNeeded: (phase & 0xFF) << 24))   // options carry the phase
        bytes.append(0)                                     // depth
        bytes.append(contentsOf: [0, 0, 0])                 // reserved
        append(fixed1616(positionX))
        append(fixed1616(positionY))
        append(Int32(0))                                    // position z
        append(UInt32(truncatingIfNeeded: swipeMask))
        append(UInt16(truncatingIfNeeded: motion))
        append(UInt16(3))                                   // flavor: dock primary
        append(fixed1616(progress))

        if includeVelocity {
            // IOHIDVelocityEventData
            append(UInt32(28))                              // size
            append(UInt32(9))                               // type: velocity
            append(UInt32(0))                               // options
            bytes.append(1)                                 // depth
            bytes.append(contentsOf: [0, 0, 0])             // reserved
            append(fixed1616(velocityX))
            append(fixed1616(velocityY))
            append(Int32(0))                                // velocity z
        }
        return bytes
    }

    /// 16.16 fixed point; a value that is not zero never rounds to zero.
    static func fixed1616(_ value: Double) -> Int32 {
        let fixed = Int32(truncatingIfNeeded: Int64(value * 65536))
        if fixed == 0 && value != 0 { return value > 0 ? 1 : -1 }
        return fixed
    }

    /// Appends the payload to the event data: a tag (payload length, then field ID, both big
    /// endian) followed by the payload. The event data must be format version 2.
    static func appendPayload(_ payload: [UInt8], toEventData data: [UInt8]) -> [UInt8]? {
        guard data.count >= 4, data[0] == 0, data[1] == 0, data[2] == 0, data[3] == 2 else { return nil }
        var result = data
        result.append(UInt8((payload.count >> 8) & 0xFF))
        result.append(UInt8(payload.count & 0xFF))
        result.append(UInt8((payloadFieldID >> 8) & 0xFF))
        result.append(UInt8(payloadFieldID & 0xFF))
        result.append(contentsOf: payload)
        return result
    }

    // MARK: - Events

    /// Progress value of a swipe phase. `invertDirection` flips the sign for systems where the
    /// Dock interprets positive and negative progress the other way round.
    static func progress(direction: SwipeDirection, augmented: Bool, invertDirection: Bool) -> Double {
        let toRight = (direction == .right) != invertDirection
        if augmented {
            return toRight ? -0.000016 : 0.000016
        }
        return toRight ? Double(Float.leastNonzeroMagnitude) : -Double(Float.leastNonzeroMagnitude)
    }

    /// Builds one swipe event.
    ///
    /// - Parameters:
    ///   - augmented: Whether to append the IOHID payload (macOS 27 and later)
    ///   - invertDirection: Flip the swipe direction
    /// - Returns: nil if the event cannot be built
    static func makeEvent(
        phase: Phase, direction: SwipeDirection, velocity: Double, augmented: Bool, invertDirection: Bool
    ) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        let toRight = (direction == .right) != invertDirection
        let progress = progress(direction: direction, augmented: augmented, invertDirection: invertDirection)

        event.setIntegerValueField(eventTypeField, value: dockControlEventType)
        event.setIntegerValueField(hidTypeField, value: dockSwipeHIDType)
        event.setIntegerValueField(phaseField, value: phase.rawValue)
        event.setDoubleValueField(progressField, value: progress)
        event.setIntegerValueField(motionField, value: horizontalMotion)

        guard augmented else {
            let signed = toRight ? velocity : -velocity
            event.setDoubleValueField(velocityXField, value: signed)
            event.setDoubleValueField(velocityYField, value: signed)
            return event
        }

        event.setIntegerValueField(phaseAliasField, value: phase.rawValue)
        event.setDoubleValueField(zoomDeltaYField, value: 3.0)
        event.setDoubleValueField(processIDAliasField, value: Double(mach_absolute_time()))
        event.setDoubleValueField(positionXField, value: 0.1)
        // Only the ended event carries a velocity
        let signedVelocity = toRight ? -velocity : velocity
        if phase == .ended { event.setDoubleValueField(velocityXField, value: signedVelocity) }
        return augment(event)
    }

    /// Returns a copy of the event that carries the IOHID payload, or nil on failure.
    static func augment(_ event: CGEvent) -> CGEvent? {
        guard let data = event.data as Data? else { return nil }
        let payload = iohidPayload(
            phase: event.getIntegerValueField(phaseField),
            motion: event.getIntegerValueField(motionField),
            progress: event.getDoubleValueField(progressField),
            positionX: event.getDoubleValueField(positionXField),
            positionY: event.getDoubleValueField(positionYField),
            velocityX: event.getDoubleValueField(velocityXField),
            velocityY: event.getDoubleValueField(velocityYField),
            swipeMask: event.getIntegerValueField(swipeMaskField),
            timestamp: event.timestamp == 0 ? mach_absolute_time() : event.timestamp)
        guard let extended = appendPayload(payload, toEventData: [UInt8](data)) else { return nil }
        return CGEvent(withDataAllocator: nil, data: Data(extended) as CFData)
    }

    /// Whether the running system needs the IOHID payload (set per version in `MacOSVersionProfile`).
    static func requiresAugmentation(profile: MacOSVersionProfile = .current) -> Bool {
        profile.swipeCarriesIOHIDPayload
    }
}
