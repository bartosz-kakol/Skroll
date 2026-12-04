//
//  ContentView.swift
//  Skroll
//
//  Created by Bartosz Kąkol on 03/12/2026.
//

import SwiftUI

struct ContentView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case smooth
        case fixed
        case apps
        case general
        case monitor

        var id: Self { self }

        var title: String {
            switch self {
            case .smooth: String(localized: "Default", comment: "Pane for the default (smooth) scrolling behavior")
            case .fixed: String(localized: "Fallback", comment: "Pane for the fallback (fixed step) scrolling behavior")
            case .apps: String(localized: "Fallback Apps", comment: "Pane listing the apps that use the fallback behavior")
            case .general: String(localized: "General")
            case .monitor: String(localized: "Event Monitor")
            }
        }

        var symbol: String {
            switch self {
            case .smooth: "water.waves"
            case .fixed: "ruler"
            case .apps: "macwindow.on.rectangle"
            case .general: "gearshape"
            case .monitor: "waveform.path.ecg"
            }
        }
    }

    @Environment(ScrollService.self) private var service
    @State private var pane: Pane? = .smooth

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section("Behaviors") {
                    row(.smooth)
                    row(.fixed)
                    row(.apps)
                }
                Section("Skroll") {
                    row(.general)
                    row(.monitor)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                if !service.hasAccessibilityAccess {
                    AccessBanner()
                }
                switch pane ?? .smooth {
                case .smooth: SmoothSettingsView()
                case .fixed: FixedSettingsView()
                case .apps: FallbackAppsView()
                case .general: GeneralSettingsView()
                case .monitor: EventMonitorView()
                }
            }
            .navigationTitle((pane ?? .smooth).title)
        }
        .frame(minWidth: 720, idealWidth: 860, minHeight: 480, idealHeight: 640)
    }

    private func row(_ pane: Pane) -> some View {
        Label(pane.title, systemImage: pane.symbol)
            .tag(pane)
    }
}

/// Shown across the top of every pane until Skroll may intercept events.
private struct AccessBanner: View {
    @Environment(ScrollService.self) private var service

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .imageScale(.large)
            VStack(alignment: .leading, spacing: 2) {
                Text("Skroll needs Accessibility access")
                    .font(.headline)
                // No fixedSize here: inside a split view's detail column it makes
                // the whole column grow to the full height of its content.
                Text("macOS only lets apps with this permission change how scrolling behaves. Nothing is altered until you allow it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("Grant Access…") {
                service.requestAccessibilityAccess()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

#Preview {
    ContentView()
        .environment(ScrollService.shared)
}
