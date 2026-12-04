//
//  ScrollEvent.swift
//  Skroll
//
//  Reading and writing the fields of a scroll wheel CGEvent, plus the logic
//  that works out how many wheel steps an event stands for. The step counting
//  follows LinearMouse's LogitechHighResolutionWheelUnitReader.
//

import CoreGraphics
import Foundation

/// A thin wrapper over a scroll wheel CGEvent.
nonisolated struct ScrollEvent {
    /// Written into `eventSourceUserData` of every event Skroll posts, so the
    /// tap can recognise its own output. ("Skrl" in ASCII.)
    static let syntheticMarker: Int64 = 0x536B_726C

    let event: CGEvent

    init(_ event: CGEvent) {
        self.event = event
    }

    var isSynthetic: Bool {
        event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker
    }

    /// The process that posted the event, or nil when it came from hardware.
    var sourcePid: pid_t? {
        let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        return pid > 0 ? pid : nil
    }

    /// True for pixel-precise events (trackpads, Magic Mouse, software smooth scrolling).
    var isContinuous: Bool {
        get { event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 }
        nonmutating set { event.setIntegerValueField(.scrollWheelEventIsContinuous, value: newValue ? 1 : 0) }
    }

    /// Non-zero while a finger gesture is in progress.
    var scrollPhase: Int64 {
        event.getIntegerValueField(.scrollWheelEventScrollPhase)
    }

    /// Non-zero while the system is coasting after a finger gesture.
    var momentumPhase: Int64 {
        event.getIntegerValueField(.scrollWheelEventMomentumPhase)
    }

    /// True for trackpad-style gestures, which already scroll smoothly.
    var isGesture: Bool {
        scrollPhase != 0 || momentumPhase != 0
    }

    // Axis 1 is vertical, axis 2 is horizontal.

    var lineDeltaY: Int64 {
        get { event.getIntegerValueField(.scrollWheelEventDeltaAxis1) }
        nonmutating set { event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: newValue) }
    }

    var lineDeltaX: Int64 {
        get { event.getIntegerValueField(.scrollWheelEventDeltaAxis2) }
        nonmutating set { event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: newValue) }
    }

    var fixedDeltaY: Double {
        get { event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) }
        nonmutating set { event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: newValue) }
    }

    var fixedDeltaX: Double {
        get { event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) }
        nonmutating set { event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: newValue) }
    }

    var pointDeltaY: Double {
        get { event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) }
        nonmutating set { event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: newValue) }
    }

    var pointDeltaX: Double {
        get { event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2) }
        nonmutating set { event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: newValue) }
    }

    /// The raw wheel counts as the HID driver reported them, before the system's own scaling.
    var rawDelta: (x: Double, y: Double) {
        HIDEventAccess.scrollDelta(of: event)
    }

    /// +1, -1 or 0: the direction of travel on each axis.
    var directionY: Double {
        Self.direction(line: lineDeltaY, fixed: fixedDeltaY, point: pointDeltaY)
    }

    var directionX: Double {
        Self.direction(line: lineDeltaX, fixed: fixedDeltaX, point: pointDeltaX)
    }

    var hasVerticalMovement: Bool {
        directionY != 0
    }

    var hasHorizontalMovement: Bool {
        directionX != 0
    }

    private static func direction(line: Int64, fixed: Double, point: Double) -> Double {
        if line != 0 {
            return line > 0 ? 1 : -1
        }
        if fixed != 0 {
            return fixed > 0 ? 1 : -1
        }
        if point != 0 {
            return point > 0 ? 1 : -1
        }
        return 0
    }

    func clearVertical() {
        lineDeltaY = 0
        fixedDeltaY = 0
        pointDeltaY = 0
    }

    func clearHorizontal() {
        lineDeltaX = 0
        fixedDeltaX = 0
        pointDeltaX = 0
    }
}

// MARK: - Counting wheel steps

nonisolated extension ScrollEvent {
    /// How many wheel steps the vertical movement of this event stands for, signed.
    ///
    /// - Parameter multiplier: How many reports the wheel sends per step. 1 for an
    ///   ordinary wheel; a Logitech wheel in high resolution mode sends several
    ///   (15 on an MX Anywhere 3S), so each event is only a fraction of a step.
    func verticalSteps(multiplier: Int) -> Double {
        let direction = directionY
        guard direction != 0 else {
            return 0
        }
        guard multiplier > 1 else {
            // An ordinary wheel sends one event per step, or a few steps in one
            // when it is spun fast; the driver's raw count says how many. The
            // line count is already scaled by the system's acceleration, so it
            // says nothing reliable about how far the wheel physically turned.
            return direction * max(1, min(abs(rawDelta.y).rounded(), Self.mostStepsPerEvent))
        }

        let units = Self.highResolutionUnits(
            raw: rawDelta.y,
            line: lineDeltaY,
            fixed: fixedDeltaY,
            point: pointDeltaY,
            multiplier: multiplier
        )
        return direction * units / Double(multiplier)
    }

    /// A sanity limit on the raw count of a single event of an ordinary wheel.
    private static let mostStepsPerEvent = 8.0

    /// The number of high resolution wheel units in an event, always positive.
    static func highResolutionUnits(
        raw: Double,
        line: Int64,
        fixed: Double,
        point: Double,
        multiplier: Int
    ) -> Double {
        // The driver's own count is the most trustworthy source.
        if abs(raw) >= 0.5 {
            return abs(raw)
        }

        // Otherwise work back from the scaled deltas: in high resolution mode
        // one unit is 1/multiplier of a line.
        let multiplier = Double(multiplier)
        let fromFixed = abs(fixed) * multiplier
        if fromFixed >= 0.5 {
            return fromFixed
        }
        let fromPoints = abs(point) * multiplier / 10
        if fromPoints >= 0.5 {
            return fromPoints
        }
        if line != 0 {
            return abs(Double(line))
        }
        return 1
    }
}

/// Collects fractions of a step from a high resolution wheel and releases
/// whole steps, for output that can only move in whole steps (lines).
nonisolated struct WholeStepCounter {
    private static let resetInterval: TimeInterval = 1

    private var remainder = 0.0
    private var isForward = true
    private var lastTime: TimeInterval?

    /// Adds `steps` and returns how many whole steps are now due (possibly 0).
    mutating func consume(steps: Double, at time: TimeInterval) -> Int {
        guard steps != 0 else {
            return 0
        }

        // Leftovers from an old gesture, or from the other direction, would
        // make the next step fire at the wrong moment.
        if let lastTime, time - lastTime > Self.resetInterval {
            remainder = 0
        }
        if isForward != (steps > 0) {
            remainder = 0
        }
        isForward = steps > 0
        lastTime = time
        remainder += steps

        // Fire at the half-way point so a step lands where the wheel clicks.
        guard abs(remainder) >= 0.5 else {
            return 0
        }
        let whole = remainder.rounded(.toNearestOrAwayFromZero)
        remainder -= whole
        return Int(whole)
    }

    mutating func reset() {
        remainder = 0
        lastTime = nil
    }
}

// MARK: - Private HID event access

/// Reads the IOHIDEvent behind a CGEvent. These functions are not in the public
/// SDK, so they are looked up at run time; if a future macOS drops them the
/// reads simply return zero and the callers fall back to the public fields.
nonisolated enum HIDEventAccess {
    private typealias CopyHIDEvent = @convention(c) (UnsafeRawPointer) -> UnsafeMutableRawPointer?
    private typealias GetFloatValue = @convention(c) (UnsafeRawPointer, UInt32) -> Double

    // kIOHIDEventTypeScroll (6) << 16, then the axis index.
    private static let scrollXField: UInt32 = 6 << 16
    private static let scrollYField: UInt32 = 6 << 16 | 1

    private static let copyHIDEvent: CopyHIDEvent? = lookup("CGEventCopyIOHIDEvent")
    private static let getFloatValue: GetFloatValue? = lookup("IOHIDEventGetFloatValue")

    static func lookup<T>(_ name: String) -> T? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {
            return nil
        }
        return unsafeBitCast(symbol, to: T.self)
    }

    static func scrollDelta(of event: CGEvent) -> (x: Double, y: Double) {
        guard let copyHIDEvent, let getFloatValue,
              let hidEvent = copyHIDEvent(Unmanaged.passUnretained(event).toOpaque()) else {
            return (0, 0)
        }
        defer { Unmanaged<AnyObject>.fromOpaque(hidEvent).release() }
        return (getFloatValue(hidEvent, scrollXField), getFloatValue(hidEvent, scrollYField))
    }
}

// MARK: - Delivering to a chosen window

/// Sends a scroll event to one particular window, wherever the pointer is.
///
/// macOS normally gives a scroll to the window under the pointer. Putting a
/// different position on the event does redirect it, but drags the pointer
/// along. What works without side effects is what the window server itself
/// does when it routes an event: name the window on the event, give the
/// position inside that window, and hand it to the owning app directly.
/// Neither of those two settings is in the public SDK; without them
/// `isAvailable` is false and callers keep to ordinary delivery.
nonisolated enum WindowDelivery {
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    /// The event field holding the number of the window an event is for.
    private static let windowField = CGEventField(rawValue: 51)
    private static let setWindowLocation: SetWindowLocation? = HIDEventAccess.lookup("CGEventSetWindowLocation")

    static var isAvailable: Bool {
        windowField != nil && setWindowLocation != nil
    }

    /// - Parameters:
    ///   - location: Where the scroll should land, in global display coordinates.
    ///   - locationInWindow: The same place measured from the window's top left corner.
    static func post(
        _ event: CGEvent,
        to window: CGWindowID,
        ownedBy pid: pid_t,
        location: CGPoint,
        locationInWindow: CGPoint
    ) {
        guard let windowField, let setWindowLocation else {
            return
        }
        event.location = location
        event.setIntegerValueField(windowField, value: Int64(window))
        setWindowLocation(event, locationInWindow)
        event.postToPid(pid)
    }
}
