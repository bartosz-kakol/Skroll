//
//  GeneralSettingsView.swift
//  Skroll
//
//  App-wide switches and a summary of what Skroll is currently doing.
//

import SwiftUI

struct GeneralSettingsView: View {
    @Environment(ScrollService.self) private var service

    var body: some View {
        @Bindable var service = service

        Form {
            Section {
                Toggle("Enable Skroll", isOn: $service.settings.isEnabled)
                Toggle("Open at login", isOn: Binding {
                    service.launchesAtLogin
                } set: {
                    service.setLaunchesAtLogin($0)
                })
                Toggle(isOn: $service.settings.shiftScrollsHorizontally) {
                    Text("Hold Shift to scroll sideways")
                    Text("Turns the wheel's up and down into left and right while Shift is held.")
                }
                Toggle(isOn: $service.settings.reversesDirection) {
                    Text("Reverse mouse wheel direction")
                    Text("Only affects mouse wheels. The trackpad keeps following the macOS scroll direction setting.")
                }
            }

            Section {
                Toggle("Show in the Dock", isOn: $service.settings.showsDockIcon)
                Toggle("Show in the menu bar", isOn: $service.settings.showsMenuBarIcon)
            } header: {
                Text("App icon")
            } footer: {
                Text("Skroll keeps working with both turned off. To come back to these settings, open Skroll again from Finder, Spotlight or Launchpad.")
            }

            Section("Status") {
                LabeledContent("Scrolling") {
                    StatusLabel(text: scrollingStatus.text, isGood: scrollingStatus.isGood)
                }
                LabeledContent("Accessibility access") {
                    HStack {
                        StatusLabel(
                            text: service.hasAccessibilityAccess ? "Granted" : "Not granted",
                            isGood: service.hasAccessibilityAccess
                        )
                        if !service.hasAccessibilityAccess {
                            Button("Open Settings…") {
                                service.openAccessibilitySettings()
                            }
                        }
                    }
                }
            }

            Section {
                let status = service.wheelStatus
                LabeledContent("Mouse", value: status.deviceName ?? String(localized: "No supported Logitech wheel connected"))
                if status.isSupported {
                    LabeledContent("Wheel mode", value: wheelMode(status))
                    LabeledContent("Wheel input", value: wheelInput(status))
                }
            } header: {
                Text("Logitech wheel")
            } footer: {
                Text("While Skroll is on it reads the wheel itself, so the wheel settings in Logi Options+ (speed, direction, smooth scrolling) have no effect. Buttons, gestures and everything else stay with Logi Options+. The wheel is handed back when Skroll is turned off or quits.")
            }

            UpdatesSection()

            if service.seesExternalSmoothing {
                Section {
                    Label {
                        Text("Another app is already smoothing the wheel")
                        Text("Skroll leaves scrolling that arrives pre-smoothed untouched. Quit the other scrolling utility so Skroll can take over.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var scrollingStatus: (text: LocalizedStringKey, isGood: Bool) {
        if !service.settings.isEnabled {
            return ("Turned off", false)
        }
        if !service.hasAccessibilityAccess {
            return ("Waiting for Accessibility access", false)
        }
        return service.isIntercepting ? ("Active", true) : ("Could not start", false)
    }

    private func wheelInput(_ status: WheelStatus) -> String {
        if status.isDiverted {
            return String(localized: "Handled by Logi Options+")
        }
        return status.isManaged ? String(localized: "Read by Skroll") : String(localized: "Sent straight to macOS")
    }

    private func wheelMode(_ status: WheelStatus) -> String {
        switch status.isHighResolution {
        case true?: String(localized: "Precision (\(status.multiplier) reports per step)")
        case false?: String(localized: "Standard (1 report per step)")
        case nil: String(localized: "Unknown")
        }
    }
}

private struct UpdatesSection: View {
    @Environment(UpdateController.self) private var updates

    var body: some View {
        @Bindable var updates = updates

        Section {
            LabeledContent("Version") {
                Text(verbatim: updates.currentVersion)
            }
            switch updates.unavailability {
            case nil:
                Toggle("Check for updates automatically", isOn: $updates.automaticallyChecksForUpdates)
                Toggle("Download and install updates automatically", isOn: $updates.automaticallyDownloadsUpdates)
                    .disabled(!updates.automaticallyChecksForUpdates)
                LabeledContent {
                    Button("Check for Updates…") {
                        updates.checkForUpdates()
                    }
                    .disabled(!updates.canCheckForUpdates && updates.pendingUpdateVersion == nil)
                } label: {
                    if let version = updates.pendingUpdateVersion {
                        Text("Skroll \(version) is available")
                    }
                }
            case .developmentBuild:
                Text("Development builds do not look for updates.")
                    .foregroundStyle(.secondary)
            case .missingPublicKey:
                Text("This copy was built without an update signing key, so it cannot look for updates.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("A check only downloads the list of releases from GitHub. Nothing about your Mac is sent.")
        }
    }
}

private struct StatusLabel: View {
    let text: LocalizedStringKey
    let isGood: Bool

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: isGood ? "checkmark.circle.fill" : "minus.circle.fill")
                .foregroundStyle(isGood ? .green : .secondary)
        }
    }
}
