//
//  SmoothScrollEngine.swift
//  Skroll
//
//  Turns wheel steps into per-frame scroll distances.
//
//  Every step starts a "pulse" that releases its distance along the
//  ScrollCurve. Pulses simply add up, so a slow single click gives one clean
//  glide and a fast spin blends into continuous motion. Because each pulse
//  hands out exactly its own distance, total travel never drifts however the
//  frames happen to be timed.
//
//  The engine is pure logic with no system calls; the event thread owns it.
//

import Foundation

nonisolated struct SmoothScrollEngine {
    struct Frame: Equatable {
        /// Whole points to scroll this frame.
        var x: Int
        var y: Int

        var isEmpty: Bool {
            x == 0 && y == 0
        }
    }

    private struct Pulse {
        var start: TimeInterval
        var dx: Double
        var dy: Double
        /// Fraction of the pulse already handed out.
        var emitted = 0.0
    }

    private var pulses: [Pulse] = []
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var stepRate = StepRateEstimator()

    /// True while there is distance left to deliver.
    var isActive: Bool {
        !pulses.isEmpty
    }

    /// Adds wheel movement measured in steps (one step = one click of the wheel).
    /// Fractions are fine; a high resolution wheel reports many small ones.
    mutating func addSteps(x: Double, y: Double, at time: TimeInterval, settings: SmoothSettings) {
        guard x != 0 || y != 0 else {
            return
        }
        let gain = stepRate.gain(forSteps: max(abs(x), abs(y)), at: time, boost: settings.fastScrollBoost)
        addDistance(x: x * settings.stepSize * gain, y: y * settings.stepSize * gain, at: time)
    }

    /// Adds movement that is already a distance in points.
    mutating func addDistance(x: Double, y: Double, at time: TimeInterval) {
        guard x != 0 || y != 0 else {
            return
        }

        // Reversing direction should stop the old glide instead of fighting it.
        if x != 0, opposes(x, pendingDistance(\.dx)) {
            for index in pulses.indices { pulses[index].dx = 0 }
            remainderX = 0
        }
        if y != 0, opposes(y, pendingDistance(\.dy)) {
            for index in pulses.indices { pulses[index].dy = 0 }
            remainderY = 0
        }

        // Movement that arrives before the next frame joins the newest pulse.
        if let last = pulses.indices.last, pulses[last].emitted == 0, time - pulses[last].start < 0.002 {
            pulses[last].dx += x
            pulses[last].dy += y
        } else {
            pulses.append(Pulse(start: time, dx: x, dy: y))
        }
    }

    /// Advances to `time` and returns the distance to scroll for this frame,
    /// or nil when nothing is animating.
    mutating func advance(to time: TimeInterval, curve: ScrollCurve) -> Frame? {
        guard !pulses.isEmpty else {
            return nil
        }

        var deltaX = remainderX
        var deltaY = remainderY

        for index in pulses.indices {
            let progress = max(curve.progress(at: time - pulses[index].start), pulses[index].emitted)
            let share = progress - pulses[index].emitted
            deltaX += pulses[index].dx * share
            deltaY += pulses[index].dy * share
            pulses[index].emitted = progress
        }
        pulses.removeAll { $0.emitted >= 1 || ($0.dx == 0 && $0.dy == 0) }

        // Scroll events carry whole points; carry the fraction into the next frame.
        // Rounding (rather than cutting off) lets the last point land while the
        // glide is still moving instead of trailing in at the very end.
        let finished = pulses.isEmpty
        let wholeX = deltaX.rounded()
        let wholeY = deltaY.rounded()
        remainderX = finished ? 0 : deltaX - wholeX
        remainderY = finished ? 0 : deltaY - wholeY

        return Frame(x: Int(wholeX), y: Int(wholeY))
    }

    mutating func reset() {
        pulses.removeAll(keepingCapacity: true)
        remainderX = 0
        remainderY = 0
        stepRate.reset()
    }

    private func pendingDistance(_ axis: KeyPath<Pulse, Double>) -> Double {
        pulses.reduce(0) { $0 + $1[keyPath: axis] * (1 - $1.emitted) }
    }

    private func opposes(_ input: Double, _ pending: Double) -> Bool {
        pending != 0 && (input < 0) != (pending < 0)
    }
}

/// Tracks how fast the wheel is turning, in steps per second, and turns that
/// into the fast-scroll boost.
nonisolated struct StepRateEstimator {
    /// Below this rate every step travels exactly the configured distance.
    static let boostStartRate = 6.0
    /// The rate at which the boost adds one full `boost` on top of the base distance.
    static let boostFullRate = 30.0
    /// The boost stops growing past this multiple of `boost`.
    static let maximumBoostMultiple = 4.0

    private static let newGestureGap: TimeInterval = 0.3
    private static let smoothingTime: TimeInterval = 0.08

    private var rate = 0.0
    private var lastTime: TimeInterval?

    /// The current estimate, in steps per second.
    var currentRate: Double {
        rate
    }

    mutating func gain(forSteps steps: Double, at time: TimeInterval, boost: Double) -> Double {
        update(steps: steps, at: time)
        return Self.gain(forRate: rate, boost: boost)
    }

    static func gain(forRate rate: Double, boost: Double) -> Double {
        guard boost > 0, rate > boostStartRate else {
            return 1
        }
        let span = boostFullRate - boostStartRate
        let level = min(pow((rate - boostStartRate) / span, 1.3), maximumBoostMultiple)
        return 1 + boost * level
    }

    mutating func reset() {
        rate = 0
        lastTime = nil
    }

    private mutating func update(steps: Double, at time: TimeInterval) {
        defer { lastTime = time }

        guard let lastTime, time - lastTime < Self.newGestureGap else {
            rate = 0
            return
        }

        let dt = max(time - lastTime, 0.001)
        let instantRate = abs(steps) / dt
        rate += (instantRate - rate) * (1 - exp(-dt / Self.smoothingTime))
    }
}
