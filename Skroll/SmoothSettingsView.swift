//
//  SmoothSettingsView.swift
//  Skroll
//
//  Settings for the default behavior: an animated glide for every wheel step.
//

import SwiftUI

struct SmoothSettingsView: View {
    @Environment(ScrollService.self) private var service
    /// The part of the curve whose controls the pointer is over, shown highlighted in the plot.
    @State private var highlight: CurvePart?

    var body: some View {
        @Bindable var service = service
        let smooth = $service.settings.smooth

        VStack(spacing: 0) {
            // The plot and the test area stay put while the controls below scroll,
            // so every change can be seen and felt right away.
            header
            Divider()

            Form {
                Section {
                    HStack(alignment: .top, spacing: 24) {
                        ControlColumn(title: "Speeding up", part: .rampUp, highlight: $highlight) {
                            SliderRow(
                                title: "Time",
                                value: smooth.rampUp,
                                range: SmoothSettings.rampUpRange,
                                step: 0.005,
                                format: \.millisecondsText
                            )
                            SliderRow(
                                title: "Curve",
                                value: smooth.rampUpShape,
                                range: SmoothSettings.shapeRange,
                                lowLabel: "Hard start",
                                highLabel: "Gentle start",
                                format: \.oneDecimalText
                            )
                        }
                        ControlColumn(title: "Slowing down", part: .glide, highlight: $highlight) {
                            SliderRow(
                                title: "Glide time",
                                value: smooth.glide,
                                range: SmoothSettings.glideRange,
                                step: 0.01,
                                format: \.millisecondsText
                            )
                            SliderRow(
                                title: "Curve",
                                value: smooth.glideShape,
                                range: SmoothSettings.shapeRange,
                                lowLabel: "Holds speed",
                                highLabel: "Long soft tail",
                                format: \.oneDecimalText
                            )
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Curve")
                } footer: {
                    Text("The plot shows how fast the page moves over time after one step. The dashed line is where speeding up turns into slowing down. Steps that follow each other blend into one continuous motion.")
                }

                Section {
                    HStack(alignment: .top, spacing: 24) {
                        ControlColumn(part: .distance, highlight: $highlight) {
                            SliderRow(
                                title: "Step distance",
                                value: smooth.stepSize,
                                range: SmoothSettings.stepSizeRange,
                                step: 5
                            ) { "\(Int($0)) px" }
                        }
                        ControlColumn(part: nil, highlight: $highlight) {
                            SliderRow(
                                title: "Fast-scroll boost",
                                value: smooth.fastScrollBoost,
                                range: SmoothSettings.boostRange,
                                step: 0.1,
                                lowLabel: "Off",
                                highLabel: "Strong"
                            ) { $0 == 0 ? String(localized: "Off") : "\($0.oneDecimalText)×" }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Distance")
                } footer: {
                    Text("Step distance is the area under the curve. The boost makes each step travel further the faster you spin the wheel; slow scrolling always moves exactly the step distance.")
                }

                PrecisionScrollingSection(
                    isOn: smooth.precisionScrolling,
                    explanation: "Reads the wheel's fine movements, so the page starts to follow before a full step clicks in."
                )
            }
            .formStyle(.grouped)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("One wheel step")
                        .font(.headline)
                    Spacer()
                    Picker("Preset", selection: presetBinding) {
                        ForEach(SmoothSettings.presets) { preset in
                            Text(preset.name).tag(preset.id)
                        }
                        if service.settings.smooth.matchingPreset == nil {
                            Divider()
                            Text("Custom").tag(Self.customPresetID)
                        }
                    }
                    .fixedSize()
                }
                .frame(height: Self.headerRowHeight)

                CurvePreview(
                    curve: service.settings.smooth.curve,
                    stepSize: service.settings.smooth.stepSize,
                    highlight: highlight
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Try it")
                    .font(.headline)
                    .frame(height: Self.headerRowHeight)
                ScrollRuler()
                    .help("Scroll here to feel the current settings. The marks are 10 px apart.")
            }
            .frame(width: 150)
        }
        .frame(height: 170)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private static let headerRowHeight = 22.0
    private static let customPresetID = "custom"

    private var presetBinding: Binding<String> {
        Binding {
            service.settings.smooth.matchingPreset?.id ?? Self.customPresetID
        } set: { id in
            if let preset = SmoothSettings.presets.first(where: { $0.id == id }) {
                service.settings.smooth.apply(preset)
            }
        }
    }
}

/// A part of the curve that a group of controls shapes.
private enum CurvePart {
    case rampUp
    case glide
    /// The area under the whole curve.
    case distance
}

/// A column of controls that highlights its part of the curve while the pointer is over it.
private struct ControlColumn<Content: View>: View {
    var title: LocalizedStringKey?
    let part: CurvePart?
    @Binding var highlight: CurvePart?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onHover { hovering in
            guard let part else {
                return
            }
            if hovering {
                highlight = part
            } else if highlight == part {
                highlight = nil
            }
        }
    }
}

// MARK: - Curve preview

/// Plots scroll speed against time for a single wheel step.
private struct CurvePreview: View {
    let curve: ScrollCurve
    let stepSize: Double
    var highlight: CurvePart?

    /// The time axis stays this wide for short curves, so lengthening the glide visibly stretches the plot.
    private static let minimumSpan = 0.6

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .accessibilityHidden(true)

            HStack {
                Text(verbatim: "0 ms")
                Spacer()
                Text("Peak \(Int((curve.peakSpeed * stepSize).rounded())) px/s · done after \(curve.duration.millisecondsText)")
                Spacer()
                Text(verbatim: span.millisecondsText)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Speed curve of one wheel step")
    }

    private var span: Double {
        max(Self.minimumSpan, (curve.duration * 1.1 / 0.2).rounded(.up) * 0.2)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let span = span
        let peak = max(curve.peakSpeed, .leastNonzeroMagnitude)
        let top = 6.0
        let height = size.height - top - 1

        func point(at time: Double) -> CGPoint {
            CGPoint(
                x: time / span * size.width,
                y: top + height * (1 - curve.speed(at: time) / peak)
            )
        }

        // Baseline.
        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
        baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
        context.stroke(baseline, with: .color(.secondary.opacity(0.4)), lineWidth: 1)

        guard curve.duration > 0 else {
            return
        }

        // Where speeding up hands over to slowing down.
        if curve.rampUp > 0 {
            var divider = Path()
            let x = curve.rampUp / span * size.width
            divider.move(to: CGPoint(x: x, y: top))
            divider.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(
                divider,
                with: .color(.secondary.opacity(0.5)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        }

        var line = Path()
        line.move(to: CGPoint(x: 0, y: size.height - 1))
        let samples = max(Int(size.width), 2)
        for sample in 0 ... samples {
            let time = curve.duration * Double(sample) / Double(samples)
            line.addLine(to: point(at: time))
        }
        line.addLine(to: CGPoint(x: curve.duration / span * size.width, y: size.height - 1))

        var area = line
        area.closeSubpath()

        // The part of the curve the pointed-at controls shape: a band across the
        // plot (so a very short ramp-up is still visible) and a darker fill.
        let rampUpX = curve.rampUp / span * size.width
        let endX = curve.duration / span * size.width
        let highlightRect: CGRect? = switch highlight {
        case .rampUp: CGRect(x: 0, y: 0, width: rampUpX, height: size.height)
        case .glide: CGRect(x: rampUpX, y: 0, width: endX - rampUpX, height: size.height)
        case .distance: CGRect(origin: .zero, size: size)
        case nil: nil
        }
        if let highlightRect, highlight != .distance {
            context.fill(Path(highlightRect.insetBy(dx: -2, dy: 0)), with: .color(.accentColor.opacity(0.08)))
        }

        context.fill(area, with: .color(.accentColor.opacity(0.18)))
        if let highlightRect {
            context.drawLayer { layer in
                layer.clip(to: Path(highlightRect))
                layer.fill(area, with: .color(.accentColor.opacity(0.3)))
            }
        }
        context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }
}

// MARK: - Test area

/// A scrollable ruler for trying out the settings and checking distances.
private struct ScrollRuler: View {
    private static let markSpacing = 10.0
    private static let markCount = 600

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0 ..< Self.markCount, id: \.self) { index in
                    // The label is an overlay so it never changes the row's layout:
                    // as an HStack sibling its height pushed the tick down, which
                    // made the gaps around every labelled mark uneven.
                    Rectangle()
                        .fill(.secondary)
                        .frame(width: index.isMultiple(of: 10) ? 28 : index.isMultiple(of: 5) ? 18 : 10, height: 1)
                        .overlay(alignment: .leading) {
                            if index.isMultiple(of: 10) {
                                Text(verbatim: "\(index * Int(Self.markSpacing)) px")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .fixedSize()
                                    .offset(x: 36)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .frame(height: Self.markSpacing)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .accessibilityLabel("Scroll test area")
    }
}
