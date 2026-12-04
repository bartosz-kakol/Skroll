# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Skroll is a macOS menu bar app that rewrites mouse wheel scrolling system-wide, in the spirit of LinearMouse and Mos, with a focus on Logitech mice that are also managed by Logi Options+. It offers two behaviors and a per-app choice between them:

- **Default ("smooth")**: each wheel step becomes an animated glide along a configurable ramp-up/glide curve.
- **Fallback ("fixed")**: each wheel step jumps a fixed number of lines or pixels, with no animation.
- Apps listed under Fallback Apps use the fallback; everything else uses the default.
- Each behavior has its own "precision scrolling" setting, which switches a Logitech wheel into high resolution mode.

Trackpad gestures are never touched.

## Commands

There is one target and one scheme (`Skroll`), no test target and no linter. The only package dependency is Sparkle, for updates (see [Releasing](#releasing)).

```bash
xcodebuild -scheme Skroll -configuration Debug -derivedDataPath <dir> build
```

Launch the result with `open -n <dir>/Build/Products/Debug/Skroll.app`. A newly launched copy asks any running copy to quit first, so relaunching replaces the old one.

`branding/` holds images for outside the app. The README header shows the full logo through a `<picture>` element: `logo full - dark.png` (dark lettering) for GitHub's light theme, `logo full - light.png` (light lettering) for its dark theme. `icon.png` is exported from the Icon Composer document; redo it after changing the icon:

```bash
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" Skroll/AppIcon.icon --export-image --output-file branding/icon.png --platform macOS --rendition Default --width 256 --height 256 --scale 2
```

Logs: `log show --last 1m --predicate 'subsystem == "pl.bartekk.Skroll"' --style compact`.

### Testing without a test target

The non-UI sources have no SwiftUI dependencies, so a throwaway command-line harness can be compiled straight from them:

```bash
swiftc -O -swift-version 5 main.swift Skroll/{Settings,ScrollCurve,SmoothScrollEngine,ScrollEvent,LogitechWheel,AppResolver,Diagnostics,ScrollPipeline}.swift -o harness
```

A harness can start `ScrollPipeline.shared`, post fake wheel events at `.cghidEventTap`, and catch what Skroll posts with its own tap at `.cgSessionEventTap` (Skroll's output carries `ScrollEvent.syntheticMarker` in `eventSourceUserData`). Quit any running Skroll first, or both will handle the events. Keep such harnesses outside the repo.

What cannot be done from a shell: granting Accessibility access to the app, and physically turning the wheel. Real-wheel behavior is checked by recording events with a listen-only tap while the user scrolls.

## Project setup that affects how code is written

- The project file is `Skroll.xcodeproj/project.xcproj` (JSON-style) with a synchronized `Skroll/` folder: new source files are picked up automatically, no project edits needed.
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. Everything that runs off the main thread (pipeline, engine, wheel controller, event wrappers, settings types) is explicitly marked `nonisolated`, and classes shared between threads are `@unchecked Sendable` with their own locking. New non-UI types need the same treatment.
- `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY` is on: import every module whose members you use (for example `import Combine` for `autoconnect()`).
- The UI is localized in English and Polish through `Skroll/Localizable.xcstrings`. Every new user-facing string needs a Polish entry (with plural variations when it carries a count). Strings that are not literals in a SwiftUI initializer must be made localizable explicitly: `LocalizedStringKey` for view parameters, `String(localized:)` for computed text, `Text(verbatim:)` for numbers and units that need no translation. To check coverage, sync a copy of the catalog (the file must keep the name `Localizable.xcstrings`) with `xcrun xcstringstool sync <copy> --stringsdata <the build's arm64 *.stringsdata>` and diff it against the original. The Event Monitor's entries stay in English on purpose: they are diagnostics meant to be copied into bug reports.
- Swift packages are declared in `project.xcproj` like this (found by trial against Xcode's own error messages; unknown keys are silently ignored, so check the built app):
  - top level: `"packages": [ { "kind": "remote", "repository": "<url>", "version": { "up-to-next-major-version": "2.10.0" } } ]`
  - in the target: `"package-product-members": [ { "package": "<name>", "product-name": "<product>", "build-phase": { "build-phase": "frameworks" } } ]`, which links the product and also embeds a dynamic binary framework. Do not add the product to a `copy` phase as well; that fails with a missing `<name>-product` file.
- `Info.plist` at the repository root (outside the synchronized folder, so it is not copied as a resource) holds only the keys Xcode cannot generate: Sparkle's feed URL, public key and check settings. The feed URL comes from the `SKROLL_GITHUB_REPOSITORY` build setting.
- App Sandbox is off on purpose. Event taps and raw HID access do not work inside it.
- Deployment target is macOS 14.0 (`@Observable`, `ContentUnavailableView` and `NSApp.activate()` set the floor; `MenuBarExtra`, the `Window` scene and `SMAppService` would hold it at 13 anyway). Anything newer needs an `#available` check. The behaviors under [Things that were measured](#things-that-were-measured-and-are-easy-to-get-wrong) were measured on macOS 27 only.

## Architecture

Three threads, each owning its own state:

- **Main thread**: `ScrollService` (`@Observable`, in the SwiftUI environment) owns the settings, saves them to `UserDefaults` (key `settings`, JSON) on every change, polls Accessibility access, and starts or stops the pipeline. The UI (`ContentView` and the `*SettingsView` files) only reads and writes `service.settings`.
- **Event thread**: `ScrollPipeline` runs a `CGEventTap` at `.cghidEventTap` plus a 120 Hz timer for animation frames. `handle(_:)` decides per event: pass through, rewrite in place (fixed behavior), or swallow and feed `SmoothScrollEngine` (smooth behavior), whose frames are posted as pixel scroll events at `.cgSessionEventTap`.
- **HID thread**: `LogitechWheelController` talks HID++ 2.0 to the mouse (feature 0x2121 "HiResWheel"). Requests are synchronous: send, then spin the thread's run loop until the reply arrives. Callbacks therefore never do work directly; they append a `Job`, and jobs run strictly one at a time.

The pipeline gets settings through `update(_:)` (a locked copy) and tells the wheel controller which mode it wants through `setDesiredHighResolution(_:)`; the controller publishes `activeMultiplier` and `status` back under a lock.

### How a wheel step is counted

`ScrollEvent.verticalSteps(multiplier:)` turns an event into signed wheel steps. The count comes from the raw IOHID value behind the event (private `CGEventCopyIOHIDEvent`, looked up with `dlsym`), not from the line/fixed/point fields, which already carry macOS acceleration. In high resolution mode the raw value is a unit count and `multiplier` units make one step (15 on an MX Anywhere 3S). `WholeStepCounter` collects fractions for output that can only move in whole steps.

### Updates

`UpdateController` wraps Sparkle's `SPUStandardUpdaterController`. It never starts in Debug builds, or while `SUPublicEDKey` is still the placeholder (Sparkle would show an error alert on every launch). It uses gentle reminders: an update found in the background becomes a menu item (`pendingUpdateVersion`) instead of a window, unless the menu bar item is hidden. Sparkle installs by quitting the app normally, so `applicationWillTerminate` hands the wheel back first. Releases are made with `scripts/release.sh`; see [Releasing](#releasing).

### Smooth engine

Each step starts a pulse whose distance is released along `ScrollCurve`; pulses add up, a reversal cancels what is pending, and `StepRateEstimator` scales distance up when steps arrive quickly ("fast scroll boost"). The curve is integrated analytically, so the distance delivered is exact.

## Releasing

Installed copies download `appcast.xml` from the repository's default branch (`HEAD` in the URL, so `master` today) once a day. When it lists a newer build, they download the disk image from the GitHub release, check its EdDSA signature and install the app from it. A release is a signed and notarized disk image (`Skroll-1.1.dmg`) holding the notarized app, attached to a GitHub release named after its tag (`v1.1`), plus a new entry in `appcast.xml`. The same file serves people installing by hand and Sparkle. The user makes tags and GitHub releases by hand; `scripts/release.sh` does the Sparkle part.

### One-time setup

1. **Repository name.** `SKROLL_GITHUB_REPOSITORY` in the target's build settings is `<owner>/<repo>`. `Info.plist` builds the feed URL from it (`https://raw.githubusercontent.com/<owner>/<repo>/HEAD/appcast.xml`), and the release script reads the URL back from the app. It ships inside every build, so it must not change after the first release.
2. **Signing key.** `"$(scripts/release.sh --sparkle-bin)/generate_keys"` creates the key, keeps the private half in the login Keychain, and prints the public half, which goes in `Info.plist` under `SUPublicEDKey`. This is the user's to run; never create or replace the key yourself.
3. **Back up the private key** with `generate_keys -x <file>`. If it is lost, installed copies can never be updated again.
4. **Notarization credentials** for the disk image: `xcrun notarytool store-credentials Skroll` saves them in the Keychain under the name `Skroll` (another name goes in `SKROLL_NOTARY_PROFILE`). It asks for an Apple ID with an app-specific password, or an App Store Connect API key. Also the user's to run.

Until step 2 is done, release builds show "built without an update signing key" in General settings and never contact the network.

### Each release

1. Raise `MARKETING_VERSION` (what users see, such as `1.1`) and `CURRENT_PROJECT_VERSION` (a whole number that must go up with every release, because Sparkle compares it). Commit.
2. In Xcode: **Product › Archive**, then in the Organizer **Distribute App › Direct Distribution**. Wait for notarization, then export `Skroll.app`.
3. Optionally write release notes as a Markdown file; they are embedded in the appcast and shown in the update window.
4. `scripts/release.sh <exported Skroll.app> [notes.md]` checks that the app is signed with a Developer ID, notarized, carries the Keychain's update key and has a new build number. It writes `build/release/v<version>/Skroll-<version>.dmg`, signs it with the app's Developer ID, notarizes and staples it (a few minutes), and adds it to `appcast.xml`.
5. Tag `v<version>`, push the tag, and create the GitHub release with that disk image attached **under exactly that name**. Never rebuild or re-staple it: the appcast's signature covers those exact bytes.
6. `scripts/release.sh --verify` checks that the newest download in `appcast.xml` is live and has the signed size.
7. Commit and push `appcast.xml` to the default branch. This is what offers the update to everyone, so it comes last.

To pull a broken release, revert the `appcast.xml` commit; copies that already updated stay updated.

How the script uses `generate_appcast` (checked with a throwaway key): it works in a folder holding only the new disk image, any notes and a copy of the current `appcast.xml`. Existing entries keep their own download URLs, which matters because each GitHub release has its own URL prefix, and no delta updates are made. The appcast keeps the newest three releases (Sparkle's default), so older copies update straight to the newest. `generate_appcast` also refuses archives whose code signature does not verify, and it leaves an entry unsigned, silently, when the app's `SUPublicEDKey` is not the signing key; the script fails in that case. Sparkle's tools come from the resolved package in `build/SourcePackages` (`--sparkle-bin`), so they always match the version the app links.

### The disk image

`dmgbuild` (Python, pinned in `release.sh`, installed on first use into `build/dmgbuild`) writes the window layout into the image's `.DS_Store` directly, so nothing scripts Finder. The layout is `scripts/dmg-settings.py`; the background is `branding/dmg-background.tiff` (1x and 2x), drawn from the full logo by `swift scripts/dmg-background.swift`. The two must agree on the window size and icon positions. `scripts/release.sh --dmg <Skroll.app>` builds an unsigned preview and opens it.

Measured in Finder: `window_rect`'s height includes the 32 pt title bar, so a 640×360 background needs a 640×392 window. Finder draws icon labels black in light mode and white in dark mode and the background cannot follow, so the labels sit on a teal band of middle brightness (about 4.5:1 against either colour).

## Things that were measured and are easy to get wrong

**Logi Options+ diverts the wheel.** With Options+ running, the mouse reports wheel movement to Options+ over HID++ instead of to macOS, and Options+ posts its own scroll events: pixel events without gesture phases, already accelerated, from bundle id `com.logi.cp-dev-mgr`. Step counts cannot be recovered from them, and in high resolution mode Options+ scrolls about 15 times too far because it does not notice the mode change. HID++ wheel notifications are not a substitute either: other HID clients receive them only intermittently.

So while Skroll is intercepting, it clears the wheel's "diverted" bit so macOS gets plain hardware events (mode 0x00 standard, 0x02 high resolution), and restores the original mode byte when it is disabled or quits. The original is persisted in `UserDefaults` (`wheelOriginalMode.<device name>`) so a killed process can still restore it on the next launch. Buttons and gestures stay with Options+; its wheel settings have no effect while Skroll is on. If Options+ events still show up, the pipeline treats each as one step and asks the controller to re-apply the mode.

**Two copies of Skroll fight over the wheel mode.** Hence the single-instance handover in `AppDelegate.replaceOtherInstances()`.

**Opening the mouse needs input access.** `IOHIDDeviceOpen` fails until Accessibility is granted; devices wait in `waitingDevices` and are retried when access appears.

**Never set `location` on a posted scroll event.** macOS does route a posted scroll by the event's own position, but it also moves the real pointer there. To keep a glide in the window it started in after the pointer has moved to another window, `WindowDelivery` sets the target window on the event (private field 51), sets the in-window position (private `CGEventSetWindowLocation`), and uses `postToPid`. This path is used only for frames whose pointer is over a different window; everything else is posted the ordinary way.

**Direction.** macOS natural scrolling applies to hardware wheel events, so the wheel follows the system setting. "Reverse mouse wheel direction" flips wheel steps only.

**Both icons can be hidden.** With no Dock icon and no menu bar item, the only way back is opening the app again: that sends a reopen event to the running copy, and SwiftUI shows the `Window` scene itself and brings it to the front (checked with the app as `.accessory`). There is no `applicationShouldHandleReopen` on purpose. The Dock icon shows while the setting is on or the settings window is open (`ScrollService.isSettingsWindowOpen`, set from the window's `onAppear`/`onDisappear`), so opening the window from a hidden state adds the icon and closing it removes it again. A launch as a login item opens no window: SwiftUI skips it on its own when the launch event carries `keyAELaunchedAsLogInItem` (checked by launching with that event through `NSWorkspace.OpenConfiguration.appleEvent`). Reading that event from Swift to decide anything at scene setup does not work, because the scene body is built before the event arrives.

**SwiftUI layout.** `.fixedSize(horizontal: false, vertical: true)` on text inside the detail column made the whole `NavigationSplitView` grow to its full content height and pushed content off screen. A conditional view inside a grouped `Form` that renders nothing (for example a `TimelineView`) still shows as an empty section; put the condition outside the `Section`.
