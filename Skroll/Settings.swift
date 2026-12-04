//
//  Settings.swift
//  Skroll
//
//  The persisted configuration. Everything here is a plain value type so a
//  snapshot can be handed to the event thread without sharing mutable state.
//

import Foundation

/// The "default" behavior: every wheel step becomes a short animated glide.
nonisolated struct SmoothSettings: Codable, Equatable, Sendable {
    /// Distance covered by one wheel step, in points.
    var stepSize: Double = 60
    /// How long the scroll speed takes to build up after a step, in seconds.
    var rampUp: Double = 0.05
    /// Shape of the build-up. 1 is a straight ramp, above 1 starts gently, below 1 starts hard.
    var rampUpShape: Double = 1.0
    /// How long the scroll takes to coast to a stop, in seconds.
    var glide: Double = 0.32
    /// Shape of the slow-down. 1 is a straight ramp, above 1 brakes early and leaves a long soft tail.
    var glideShape: Double = 2.2
    /// Extra distance per step when the wheel is spun quickly. 0 keeps every step the same length.
    var fastScrollBoost: Double = 1.0
    /// Ask the wheel for its fine-grained (high resolution) steps while this behavior is active.
    var precisionScrolling: Bool = true

    static let stepSizeRange: ClosedRange<Double> = 10 ... 300
    static let rampUpRange: ClosedRange<Double> = 0 ... 0.4
    static let glideRange: ClosedRange<Double> = 0.02 ... 1.5
    static let shapeRange: ClosedRange<Double> = 0.3 ... 5
    static let boostRange: ClosedRange<Double> = 0 ... 4

    var curve: ScrollCurve {
        ScrollCurve(rampUp: rampUp, rampUpShape: rampUpShape, glide: glide, glideShape: glideShape)
    }
}

nonisolated extension SmoothSettings {
    struct Preset: Identifiable, Sendable {
        let id: String
        let name: LocalizedStringResource
        let rampUp: Double
        let rampUpShape: Double
        let glide: Double
        let glideShape: Double
    }

    static let presets: [Preset] = [
        .init(id: "balanced", name: "Balanced", rampUp: 0.05, rampUpShape: 1.0, glide: 0.32, glideShape: 2.2),
        .init(id: "snappy", name: "Snappy", rampUp: 0.02, rampUpShape: 0.7, glide: 0.16, glideShape: 1.6),
        .init(id: "soft", name: "Soft start", rampUp: 0.16, rampUpShape: 2.0, glide: 0.36, glideShape: 2.0),
        .init(id: "glide", name: "Long glide", rampUp: 0.06, rampUpShape: 1.0, glide: 0.8, glideShape: 3.2),
        .init(id: "linear", name: "Linear", rampUp: 0.08, rampUpShape: 1.0, glide: 0.24, glideShape: 1.0),
    ]

    /// The preset whose curve matches the current values, if any.
    var matchingPreset: Preset? {
        Self.presets.first {
            abs($0.rampUp - rampUp) < 0.0005 && abs($0.rampUpShape - rampUpShape) < 0.005
                && abs($0.glide - glide) < 0.0005 && abs($0.glideShape - glideShape) < 0.005
        }
    }

    mutating func apply(_ preset: Preset) {
        rampUp = preset.rampUp
        rampUpShape = preset.rampUpShape
        glide = preset.glide
        glideShape = preset.glideShape
    }
}

/// The "fallback" behavior: every wheel step scrolls by a fixed amount, with no animation.
nonisolated struct FixedSettings: Codable, Equatable, Sendable {
    enum Unit: String, Codable, CaseIterable, Identifiable, Sendable {
        case lines
        case pixels

        var id: Self { self }
    }

    var unit: Unit = .lines
    /// Lines scrolled per wheel step when `unit` is `.lines`.
    var lines: Int = 3
    /// Points scrolled per wheel step when `unit` is `.pixels`.
    var pixels: Double = 40
    /// Ask the wheel for its fine-grained (high resolution) steps while this behavior is active.
    var precisionScrolling: Bool = false

    static let linesRange: ClosedRange<Int> = 1 ... 20
    static let pixelsRange: ClosedRange<Double> = 1 ... 400
}

/// An app that uses the fallback behavior instead of the default one.
nonisolated struct FallbackApp: Codable, Equatable, Identifiable, Sendable {
    var bundleIdentifier: String
    var name: String

    var id: String { bundleIdentifier }
}

nonisolated struct SkrollSettings: Codable, Equatable, Sendable {
    var isEnabled: Bool = true
    var smooth = SmoothSettings()
    var fixed = FixedSettings()
    var fallbackApps: [FallbackApp] = []
    /// Scroll sideways while Shift is held.
    var shiftScrollsHorizontally: Bool = true
    /// Flip the up and down of mouse wheels. Trackpad gestures are never touched.
    var reversesDirection: Bool = false
    /// Show Skroll's icon in the Dock and its menus in the menu bar while it runs.
    var showsDockIcon: Bool = true
    /// Show Skroll's status item in the menu bar.
    var showsMenuBarIcon: Bool = true

    init() {}

    // Decode field by field so settings saved by an older build keep working
    // when a new field is added.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SkrollSettings()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        smooth = try container.decodeIfPresent(SmoothSettings.self, forKey: .smooth) ?? defaults.smooth
        fixed = try container.decodeIfPresent(FixedSettings.self, forKey: .fixed) ?? defaults.fixed
        fallbackApps = try container.decodeIfPresent([FallbackApp].self, forKey: .fallbackApps) ?? defaults.fallbackApps
        shiftScrollsHorizontally = try container.decodeIfPresent(Bool.self, forKey: .shiftScrollsHorizontally)
            ?? defaults.shiftScrollsHorizontally
        reversesDirection = try container.decodeIfPresent(Bool.self, forKey: .reversesDirection)
            ?? defaults.reversesDirection
        showsDockIcon = try container.decodeIfPresent(Bool.self, forKey: .showsDockIcon) ?? defaults.showsDockIcon
        showsMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showsMenuBarIcon)
            ?? defaults.showsMenuBarIcon
    }
}

/// Which of the two behaviors handles a scroll.
nonisolated enum ScrollBehavior: String, Sendable {
    case smooth
    case fixed
}

nonisolated extension SkrollSettings {
    func behavior(forBundleIdentifier bundleIdentifier: String?) -> ScrollBehavior {
        guard let bundleIdentifier,
              fallbackApps.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return .smooth
        }
        return .fixed
    }

    func wantsPrecisionScrolling(for behavior: ScrollBehavior) -> Bool {
        switch behavior {
        case .smooth: smooth.precisionScrolling
        case .fixed: fixed.precisionScrolling
        }
    }
}
