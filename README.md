<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="branding/logo%20full%20-%20light.png">
  <img src="branding/logo%20full%20-%20dark.png" width="450" alt="Skroll">
</picture>

**Smooth, precise mouse wheel scrolling for macOS.**

Built to get along with Logitech mice and Logi Options+.

[Download the latest release](https://github.com/bartosz-kakol/Skroll/releases/latest) · macOS 14 Sonoma or later

</div>

---

macOS scrolls a mouse wheel in coarse, jumpy steps. Skroll turns every notch into a short, smooth glide you can shape to taste. In the apps where you'd rather have plain, predictable jumps, it gives you those instead.

Skroll lives in your menu bar, changes only the mouse wheel, and leaves your trackpad alone.

## Features

---

### Smooth scrolling

Each wheel step becomes an animated glide. You set how far one step goes, how quickly it gets up to speed, and how long it coasts. Start from a preset (Balanced, Snappy, Soft start, Long glide, Linear) or fine-tune the curve yourself.

---

### Fast scroll boost

Spin the wheel quickly and each step covers more ground, so long pages go by fast without making slow scrolling twitchy.

---

### Fixed steps where you want them

Choose apps that should scroll a set number of lines or pixels per step, with no animation. Everything else stays smooth.

---

### Precision scrolling for Logitech wheels

Skroll can switch a Logitech wheel into high resolution mode, for finer and quieter control. You turn it on or off separately for each of the two behaviors.

---

### Works alongside Logi Options+

Your buttons, gestures and everything else stay with Logi Options+. Skroll only takes the wheel, and gives it back when you turn Skroll off or quit.

---

### Extras

Hold Shift to scroll sideways, or reverse the wheel direction without changing it for the trackpad.

---

### Doesn't bother you or create clutter

Hide the Dock icon, the menu bar icon, or both.

---

## Installation

1. Download `Skroll-<version>.dmg` from the [latest release](../../releases/latest) and open it.
2. Drag **Skroll** onto the **Applications** folder, then open it from there.
3. When asked, allow Skroll in **System Settings › Privacy & Security › Accessibility**.

Skroll and its disk image are signed with a Developer ID and notarized by Apple, so it opens without Gatekeeper warnings.

### Why Accessibility access?

macOS lets an app change how scrolling behaves only if it has this permission. The same permission is needed to talk to the mouse itself. Until you grant it, Skroll changes nothing.

## Using Skroll

Click the Skroll icon in the menu bar to turn it on or off, or to open **Settings…**. The settings window has five panes:

| Pane | What it does |
| --- | --- |
| **Default** | The smooth behavior: step size, speed curve, fast scroll boost and precision scrolling. |
| **Fallback** | The fixed behavior: lines or pixels per step, and precision scrolling. |
| **Fallback Apps** | The apps that use the fallback behavior instead of the default. |
| **General** | Open at login, Shift for sideways scrolling, direction, icons, updates, and the status of the mouse and permissions. |
| **Event Monitor** | A live log of what Skroll sees and does. Handy to attach to a bug report. |

The menu bar icon shows Skroll's state at a glance: active, turned off, or waiting for Accessibility access.

## Logitech mice and Logi Options+

When Logi Options+ is running, it takes over the wheel. The mouse reports scrolling to Options+ instead of to macOS, and Options+ produces its own, already accelerated scrolling. It also doesn't notice when the wheel switches to high resolution mode, which makes scrolling far too fast.

So while Skroll is on, it asks the mouse to send wheel movement straight to macOS again, and it puts the wheel back exactly as it found it when you turn Skroll off or quit. As a result, the wheel settings in Logi Options+ (speed, direction, smooth scrolling) have no effect while Skroll is running. Everything else in Options+ keeps working as usual.

Skroll has been developed and tested with the **MX Anywhere 3S**. Other Logitech mice with a high resolution wheel should work too. Other mice get the same smooth and fixed scrolling, without precision mode.

## Updates

Skroll checks for a new version once a day. It downloads only the list of releases from this repository and sends nothing about your Mac. An update found in the background never interrupts you. It shows up as **Update to Skroll x.y…** in the menu bar menu. You can turn automatic checks off, or let updates install themselves, in **General › Updates**.

## Building from source

You need Xcode 27.2 or later.

```bash
git clone <this repository>
cd Skroll
xcodebuild -scheme Skroll -configuration Debug -derivedDataPath build/DerivedData build
open -n build/DerivedData/Build/Products/Debug/Skroll.app
```

Or open `Skroll.xcodeproj` in Xcode and press Run. Xcode fetches the only dependency, [Sparkle](https://sparkle-project.org), on its own. Debug builds never look for updates.

A newly launched copy quits any running copy first, so two copies never fight over the wheel. macOS ties Accessibility access to the app's signature, so a build signed differently from the one you allowed may need to be allowed again.

## Contributing

Bug reports and pull requests are welcome. For scrolling problems, please include:

- your mouse model, and whether Logi Options+ is running
- the app you were scrolling in
- a few lines from the **Event Monitor** while you scroll

Developer notes on the architecture, the measurements behind it, and the release process are in [CLAUDE.md](CLAUDE.md).

## Acknowledgements

Skroll is inspired by [LinearMouse](https://github.com/linearmouse/linearmouse) and [Mos](https://github.com/Caldis/Mos). Updates are powered by [Sparkle](https://sparkle-project.org).
