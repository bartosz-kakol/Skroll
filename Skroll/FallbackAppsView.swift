//
//  FallbackAppsView.swift
//  Skroll
//
//  The list of apps that use the fallback behavior.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FallbackAppsView: View {
    @Environment(ScrollService.self) private var service
    @State private var selection: FallbackApp.ID?

    var body: some View {
        VStack(spacing: 0) {
            if service.settings.fallbackApps.isEmpty {
                ContentUnavailableView {
                    Label("No fallback apps", systemImage: "macwindow.on.rectangle")
                } description: {
                    Text("Every app scrolls with the default behavior. Add the ones that misbehave with smooth scrolling, such as games, remote desktops or apps that animate scrolling themselves.")
                } actions: {
                    addMenu
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(service.settings.fallbackApps) { app in
                        AppRow(app: app)
                            .tag(app.id)
                            .contextMenu {
                                Button("Remove", role: .destructive) {
                                    remove(app.id)
                                }
                            }
                    }
                    .onDelete { offsets in
                        service.settings.fallbackApps.remove(atOffsets: offsets)
                    }
                }
                .onDeleteCommand {
                    if let selection {
                        remove(selection)
                    }
                }

                Divider()
                HStack {
                    addMenu
                        .fixedSize()
                    Button("Remove") {
                        if let selection {
                            remove(selection)
                        }
                    }
                    .disabled(selection == nil)
                    Spacer()
                    Text("These apps scroll by a fixed amount per step.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
        }
    }

    private var addMenu: some View {
        Menu("Add App") {
            let candidates = runningCandidates
            if !candidates.isEmpty {
                Section("Open now") {
                    ForEach(candidates, id: \.bundleIdentifier) { candidate in
                        Button(candidate.name) {
                            add(candidate)
                        }
                    }
                }
            }
            Button("Choose from Applications…") {
                chooseApp()
            }
        }
    }

    /// Apps with a Dock icon that are running and not in the list yet.
    private var runningCandidates: [FallbackApp] {
        let existing = Set(service.settings.fallbackApps.map(\.bundleIdentifier))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> FallbackApp? in
                guard let identifier = app.bundleIdentifier, !existing.contains(identifier) else {
                    return nil
                }
                return FallbackApp(bundleIdentifier: identifier, name: app.localizedName ?? identifier)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = String(localized: "Add", comment: "Confirm button of the panel for choosing fallback apps")
        guard panel.runModal() == .OK else {
            return
        }

        for url in panel.urls {
            guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else {
                continue
            }
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            add(FallbackApp(bundleIdentifier: identifier, name: name))
        }
    }

    private func add(_ app: FallbackApp) {
        guard !service.settings.fallbackApps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) else {
            return
        }
        service.settings.fallbackApps.append(app)
        service.settings.fallbackApps.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func remove(_ id: FallbackApp.ID) {
        service.settings.fallbackApps.removeAll { $0.id == id }
        if selection == id {
            selection = nil
        }
    }
}

private struct AppRow: View {
    let app: FallbackApp

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                Text(app.bundleIdentifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }
}
