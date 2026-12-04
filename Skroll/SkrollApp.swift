//
//  SkrollApp.swift
//  Skroll
//
//  Created by Bartosz Kąkol on 03/12/2026.
//

import SwiftUI

@main
struct SkrollApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var service = ScrollService.shared
    @State private var updates = UpdateController.shared

    var body: some Scene {
        Window("Skroll", id: "settings") {
            ContentView()
                .environment(service)
                .environment(updates)
                .onAppear {
                    service.isSettingsWindowOpen = true
                }
                .onDisappear {
                    service.isSettingsWindowOpen = false
                }
        }
        .defaultSize(width: 860, height: 640)

        MenuBarExtra(isInserted: $service.settings.showsMenuBarIcon) {
            MenuBarMenu()
                .environment(service)
                .environment(updates)
        } label: {
            MenuBarGlyph()
                .environment(service)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminationSignals: [DispatchSourceSignal] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        ScrollService.shared.applyDockIcon()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        replaceOtherInstances()
        ScrollService.shared.start()
        UpdateController.shared.start()

        // Being asked to stop from outside (kill, logout scripts) should still
        // go through the normal quit path so the wheel gets handed back.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                NSApp.terminate(nil)
            }
            source.resume()
            terminationSignals.append(source)
        }
    }

    /// Two copies would both rewrite every scroll and fight over the wheel's
    /// mode, so a newly launched copy asks any other to quit first, and waits
    /// for it to hand the wheel back.
    private func replaceOtherInstances() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            return
        }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0 != .current }
        guard !others.isEmpty else {
            return
        }
        others.forEach { $0.terminate() }

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, others.contains(where: { !$0.isTerminated }) {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        for other in others where !other.isTerminated {
            other.forceTerminate()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Hand the wheel back in the state it was found.
        ScrollService.shared.shutDown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Skroll keeps working with its window closed, even with no Dock icon
        // and no menu bar item. Opening the app again (Finder, Spotlight,
        // Launchpad) sends a reopen event, and SwiftUI shows the settings
        // window again on its own.
        false
    }
}

/// The menu bar icon, which shows whether Skroll is working: active, turned off
/// by the user, or waiting for Accessibility access.
private struct MenuBarGlyph: View {
    @Environment(ScrollService.self) private var service

    var body: some View {
        if !service.hasAccessibilityAccess {
            Image(.skrollAttention)
                .accessibilityLabel("Skroll needs Accessibility access")
        } else if !service.settings.isEnabled {
            Image(.skrollPaused)
                .accessibilityLabel("Skroll is turned off")
        } else {
            Image(.skrollActive)
                .accessibilityLabel("Skroll")
        }
    }
}

private struct MenuBarMenu: View {
    @Environment(ScrollService.self) private var service
    @Environment(UpdateController.self) private var updates
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var service = service

        Toggle("Enable Skroll", isOn: $service.settings.isEnabled)
        if !service.hasAccessibilityAccess {
            Button("Grant Accessibility Access…") {
                service.requestAccessibilityAccess()
            }
        }
        Divider()
        if let version = updates.pendingUpdateVersion {
            Button("Update to Skroll \(version)…") {
                updates.checkForUpdates()
            }
        } else if updates.unavailability == nil {
            Button("Check for Updates…") {
                updates.checkForUpdates()
            }
            .disabled(!updates.canCheckForUpdates)
        }
        Button("Settings…") {
            openWindow(id: "settings")
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Skroll") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

