//
//  ScrollCurve.swift
//  Skroll
//
//  The speed profile of a single wheel step: speed climbs from zero to its
//  peak over `rampUp` seconds, then falls back to zero over `glide` seconds.
//
//      speed
//        |      /\
//        |     /  `-.
//        |    /      `--.__
//        +---+----+--------+--> time
//            0  rampUp   rampUp + glide
//
//  The climb follows u^rampUpShape and the fall follows (1 - u)^glideShape.
//  The area under the curve is always the full step distance, so changing the
//  shape changes the feel but never how far a step scrolls.
//

import Foundation

nonisolated struct ScrollCurve: Equatable, Sendable {
    var rampUp: Double
    var rampUpShape: Double
    var glide: Double
    var glideShape: Double

    init(rampUp: Double, rampUpShape: Double, glide: Double, glideShape: Double) {
        self.rampUp = max(rampUp, 0)
        self.rampUpShape = max(rampUpShape, 0.05)
        self.glide = max(glide, 0)
        self.glideShape = max(glideShape, 0.05)
    }

    /// Total time one step keeps scrolling.
    var duration: Double {
        rampUp + glide
    }

    /// Area under the un-normalised speed curve (peak speed 1).
    private var area: Double {
        rampUp / (rampUpShape + 1) + glide / (glideShape + 1)
    }

    /// Fraction of the step's distance covered `time` seconds after the step, from 0 to 1.
    func progress(at time: Double) -> Double {
        guard time > 0 else {
            return 0
        }
        let area = area
        guard area > 0, time < duration else {
            return 1
        }

        if time <= rampUp {
            let u = time / rampUp
            return rampUp * pow(u, rampUpShape + 1) / (rampUpShape + 1) / area
        }

        let u = (time - rampUp) / glide
        let rampArea = rampUp / (rampUpShape + 1)
        let glideArea = glide * (1 - pow(1 - u, glideShape + 1)) / (glideShape + 1)
        return min((rampArea + glideArea) / area, 1)
    }

    /// Scroll speed `time` seconds after the step, as a fraction of the step distance per second.
    func speed(at time: Double) -> Double {
        let area = area
        guard area > 0, time >= 0, time <= duration else {
            return 0
        }

        if time < rampUp {
            return pow(time / rampUp, rampUpShape) / area
        }
        guard glide > 0 else {
            return 0
        }
        return pow(1 - (time - rampUp) / glide, glideShape) / area
    }

    /// Highest speed reached, as a fraction of the step distance per second.
    var peakSpeed: Double {
        let area = area
        return area > 0 ? 1 / area : 0
    }
}
