//
//  ScrollService.swift
//  Skroll
//
//  The main-thread owner of everything: loads and saves the settings, starts
//  the scroll pipeline once Accessibility access is granted, and publishes
//  status for the UI.
//

import AppKit
import ApplicationServices
import Observation
import ServiceManagement

@Observable
final class ScrollService {
    static let shared = ScrollService()

    private static let settingsKey = "settings"

    /// The user's configuration. Every change is saved and applied at once.
    var settings: SkrollSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            save()
            apply()
            if settings.showsDockIcon != oldValue.showsDockIcon {
                applyDockIcon()
            }
        }
    }

    /// Whether the settings window is open. The Dock icon shows while it is,
    /// whatever the setting says, so the window can be found and switched to.
    var isSettingsWindowOpen = false {
        didSet {
            if isSettingsWindowOpen != oldValue {
                applyDockIcon()
            }
        }
    }

    /// Whether macOS lets Skroll intercept events.
    private(set) var hasAccessibilityAccess = false
    /// Whether scroll events are currently being intercepted.
    private(set) var isIntercepting = false
    private(set) var wheelStatus = WheelStatus()
    private(set) var launchesAtLogin = false
    /// Whether another program was recently seen posting pre-smoothed wheel scrolling.
    private(set) var seesExternalSmoothing = false

    @ObservationIgnored private let pipeline = ScrollPipeline.shared
    @ObservationIgnored private let wheel = LogitechWheelController.shared
    @ObservationIgnored private var permissionTimer: Timer?
    @ObservationIgnored private var hasStarted = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(SkrollSettings.self, from: data) {
            settings = saved
        } else {
            settings = SkrollSettings()
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !hasStarted else {
            return
        }
        hasStarted = true

        launchesAtLogin = SMAppService.mainApp.status == .enabled
        pipeline.update(settings)

        wheel.onStatusChange { status in
            Task { @MainActor in
                ScrollService.shared.wheelStatus = status
            }
        }
        wheel.onWheelMovement { movement in
            DiagnosticsLog.shared.record(
                .wheel,
                "wheel moved \(movement.delta) (\(movement.isHighResolution ? "high resolution" : "whole steps"))"
            )
        }
        wheel.start()

        // Scrolling mostly happens in the frontmost app, so switch the wheel mode
        // as soon as that app changes instead of on the first scroll.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleIdentifier = app?.bundleIdentifier
            MainActor.assumeIsolated {
                ScrollService.shared.prepareWheel(forBundleIdentifier: bundleIdentifier)
            }
        }

        hasAccessibilityAccess = AXIsProcessTrusted()
        apply()
        // There is no notification for the permission changing, so look again
        // every second or so. The checks are cheap local calls.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                ScrollService.shared.refreshAccess()
            }
        }
    }

    /// Stops intercepting and puts the mouse back the way it was. Call before quitting.
    func shutDown() {
        permissionTimer?.invalidate()
        pipeline.stop()
        wheel.restoreAndWait()
    }

    // MARK: - Accessibility access

    /// Shows the system prompt that leads to the Accessibility settings.
    func requestAccessibilityAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func refreshAccess() {
        // Set from the event thread, so it is picked up here rather than observed.
        let seesSmoothing = DiagnosticsLog.shared.sawExternalSmoothingRecently
        if seesSmoothing != seesExternalSmoothing {
            seesExternalSmoothing = seesSmoothing
        }

        let hasAccess = AXIsProcessTrusted()
        if hasAccess != hasAccessibilityAccess {
            hasAccessibilityAccess = hasAccess
            if hasAccess {
                // The same grant lets Skroll talk to the mouse, which macOS refused until now.
                wheel.retryWaitingDevices()
            }
            apply()
        } else if hasAccess, settings.isEnabled, !pipeline.isRunning {
            // Access is there but the tap did not come up last time; try again.
            apply()
        }
    }

    // MARK: - Applying settings

    private func apply() {
        pipeline.update(settings)

        let shouldIntercept = settings.isEnabled && hasAccessibilityAccess
        if shouldIntercept, !pipeline.isRunning {
            pipeline.start()
        } else if !shouldIntercept, pipeline.isRunning {
            pipeline.stop()
        }
        isIntercepting = pipeline.isRunning

        prepareWheel(forBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func prepareWheel(forBundleIdentifier bundleIdentifier: String?) {
        // Only keep the wheel in a special mode while Skroll is actually handling
        // its events; otherwise a high resolution wheel would scroll wildly.
        guard isIntercepting else {
            wheel.setDesiredHighResolution(nil)
            return
        }
        let behavior = settings.behavior(forBundleIdentifier: bundleIdentifier)
        wheel.setDesiredHighResolution(settings.wantsPrecisionScrolling(for: behavior))
    }

    /// Shows or hides the Dock icon: shown when the setting asks for it or the
    /// settings window is open. Called once before launch finishes, so a hidden
    /// icon does not flash up, and again whenever either of the two changes.
    func applyDockIcon() {
        let showsIcon = settings.showsDockIcon || isSettingsWindowOpen
        let policy: NSApplication.ActivationPolicy = showsIcon ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else {
            return
        }
        let hadVisibleWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        NSApp.setActivationPolicy(policy)
        // Changing the policy deactivates the app: hiding the icon sends the
        // settings window behind other apps, and showing it leaves the menu bar
        // belonging to whichever app was active. Coming back to the front fixes both.
        if hadVisibleWindow {
            DispatchQueue.main.async {
                NSApp.activate()
                NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    // MARK: - Launch at login

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Skroll: could not change the login item: \(error.localizedDescription)")
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }
}
