//
//  SettingsComponents.swift
//  Skroll
//
//  Building blocks shared by the settings panes.
//

import SwiftUI

/// A labelled slider that shows its current value, with optional captions under each end.
struct SliderRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    var lowLabel: LocalizedStringKey?
    var highLabel: LocalizedStringKey?
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            // Snapping is done here rather than with the slider's own `step`,
            // which would draw a tick mark for every position.
            Slider(value: snappedValue, in: range)
                .labelsHidden()
            if lowLabel != nil || highLabel != nil {
                HStack {
                    if let lowLabel {
                        Text(lowLabel)
                    }
                    Spacer()
                    if let highLabel {
                        Text(highLabel)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
    }

    private var snappedValue: Binding<Double> {
        Binding {
            value
        } set: { newValue in
            guard let step else {
                value = newValue
                return
            }
            let snapped = (newValue / step).rounded() * step
            value = min(max(snapped, range.lowerBound), range.upperBound)
        }
    }
}

/// The per-behavior precision scrolling switch, with a line about the connected mouse.
struct PrecisionScrollingSection: View {
    @Environment(ScrollService.self) private var service
    @Binding var isOn: Bool
    /// What turning it on means for this particular behavior.
    let explanation: LocalizedStringKey

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                Text("Precision scrolling")
                Text(explanation)
            }
            LabeledContent("Mouse") {
                Text(mouseSummary)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Logitech wheel")
        } footer: {
            Text("Precision scrolling is remembered separately for the default and the fallback behavior. Skroll switches the wheel as you move between apps.")
        }
    }

    private var mouseSummary: String {
        let status = service.wheelStatus
        guard let name = status.deviceName else {
            return String(localized: "No supported Logitech wheel connected")
        }
        let mode = switch status.isHighResolution {
        case true?: String(localized: "precision mode, \(status.multiplier) reports per step")
        case false?: String(localized: "standard mode, 1 report per step")
        case nil: String(localized: "mode unknown")
        }
        return "\(name) — \(mode)"
    }
}

extension Double {
    /// "320 ms"
    var millisecondsText: String {
        "\(Int((self * 1000).rounded())) ms"
    }

    /// "2.2", with the decimal separator of the user's locale.
    var oneDecimalText: String {
        formatted(.number.precision(.fractionLength(1)))
    }
}
