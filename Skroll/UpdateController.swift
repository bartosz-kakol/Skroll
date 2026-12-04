//
//  UpdateController.swift
//  Skroll
//
//  Looks for new versions with Sparkle. Releases and the appcast that lists
//  them live on GitHub; see "Releasing" in CLAUDE.md.
//

import AppKit
import Observation
import Sparkle

@Observable
final class UpdateController: NSObject {
    static let shared = UpdateController()

    /// Why updates are not available in this copy, or nil when they are.
    enum Unavailability {
        /// Debug builds would offer to replace themselves with the released app.
        case developmentBuild
        /// Info.plist still has the placeholder instead of the real public key.
        case missingPublicKey
    }

    let unavailability: Unavailability?

    /// Whether a check can start now (false while one is already running).
    private(set) var canCheckForUpdates = false

    /// The version of an update found by a scheduled check that is waiting
    /// for the user to look at it, shown as a menu item instead of a window.
    private(set) var pendingUpdateVersion: String?

    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return controller.updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                controller.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get {
            access(keyPath: \.automaticallyDownloadsUpdates)
            return controller.updater.automaticallyDownloadsUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyDownloadsUpdates) {
                controller.updater.automaticallyDownloadsUpdates = newValue
            }
        }
    }

    var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    private override init() {
        #if DEBUG
        unavailability = .developmentBuild
        #else
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        // A real key is 32 bytes in base64. Starting Sparkle without one makes
        // it show an error alert on every launch.
        unavailability = Data(base64Encoded: key)?.count == 32 ? nil : .missingPublicKey
        #endif
        super.init()

        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
    }

    /// Starts scheduled checks. Call once, after launch finishes.
    func start() {
        guard unavailability == nil else {
            return
        }
        controller.startUpdater()
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { updater, _ in
            let canCheck = updater.canCheckForUpdates
            Task { @MainActor in
                UpdateController.shared.canCheckForUpdates = canCheck
            }
        }
    }

    /// Checks now and shows the result, or the update a scheduled check found.
    func checkForUpdates() {
        guard unavailability == nil else {
            return
        }
        // Skroll often has no Dock icon, which leaves Sparkle's window behind
        // whatever app is in front.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }
}

// MARK: - Gentle reminders

// Skroll runs in the background, so a scheduled check that finds an update
// does not throw a window in front of the user's work. Sparkle shows it right
// away only when Skroll is already in front; otherwise the menu bar menu and
// the settings window offer it until the user looks.
extension UpdateController: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // With no menu bar item there is nowhere quiet to offer it.
        immediateFocus || !ScrollService.shared.settings.showsMenuBarIcon
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated else {
            return
        }
        pendingUpdateVersion = update.displayVersionString
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingUpdateVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingUpdateVersion = nil
    }
}
