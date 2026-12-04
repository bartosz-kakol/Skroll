//
//  FixedSettingsView.swift
//  Skroll
//
//  Settings for the fallback behavior: a fixed jump for every wheel step.
//

import SwiftUI

struct FixedSettingsView: View {
    @Environment(ScrollService.self) private var service

    var body: some View {
        @Bindable var service = service
        let fixed = $service.settings.fixed

        Form {
            Section {
                Picker("Scroll by", selection: fixed.unit) {
                    Text("Lines").tag(FixedSettings.Unit.lines)
                    Text("Pixels").tag(FixedSettings.Unit.pixels)
                }
                .pickerStyle(.segmented)

                switch service.settings.fixed.unit {
                case .lines:
                    LabeledContent("Lines per step") {
                        Stepper(value: fixed.lines, in: FixedSettings.linesRange) {
                            Text(verbatim: "\(service.settings.fixed.lines)")
                                .monospacedDigit()
                        }
                    }
                case .pixels:
                    SliderRow(
                        title: "Pixels per step",
                        value: fixed.pixels,
                        range: FixedSettings.pixelsRange,
                        step: 1
                    ) { "\(Int($0)) px" }
                }
            } header: {
                Text("One wheel step")
            } footer: {
                Text(unitFooter)
            }

            PrecisionScrollingSection(
                isOn: fixed.precisionScrolling,
                explanation: precisionExplanation
            )

            Section {
                LabeledContent("Used by") {
                    Text(appCountText)
                }
            } footer: {
                Text("Apps listed under Fallback Apps scroll this way. Everything else uses the default behavior.")
            }
        }
        .formStyle(.grouped)
    }

    private var unitFooter: LocalizedStringKey {
        switch service.settings.fixed.unit {
        case .lines:
            "Each step jumps this many lines, with no animation and no speed-up. How tall a line is is up to the app being scrolled."
        case .pixels:
            "Each step jumps exactly this far, with no animation and no speed-up."
        }
    }

    private var precisionExplanation: LocalizedStringKey {
        switch service.settings.fixed.unit {
        case .lines:
            "Reads the wheel's fine movements and scrolls once they add up to a full step."
        case .pixels:
            "Reads the wheel's fine movements, so the jump is spread across the step instead of landing at once."
        }
    }

    private var appCountText: String {
        String(localized: "\(service.settings.fallbackApps.count) apps")
    }
}
