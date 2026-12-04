//
//  AppResolver.swift
//  Skroll
//
//  Works out what a scroll is aimed at: the topmost normal window under the
//  pointer and the app that owns it, since that is where macOS delivers the
//  scroll.
//  The window lookup follows LinearMouse's WindowInfoCache.
//
//  Used from the event thread only.
//

import AppKit
import CoreGraphics

nonisolated struct AppResolver {
    /// Where a scroll at some point on screen ends up.
    struct Target {
        var bundleIdentifier: String?
        /// Nil when there is no ordinary window there (the desktop, for one).
        var window: Window?
    }

    struct Window {
        var id: CGWindowID
        var ownerPid: pid_t
        /// The window's top left corner, in global display coordinates.
        var origin: CGPoint
    }

    private struct WindowInfo {
        let id: CGWindowID
        let ownerPid: pid_t
        let bounds: CGRect
    }

    private static let windowCacheLifetime: TimeInterval = 0.05
    private static let nameCacheLifetime: TimeInterval = 10

    private var windows: [WindowInfo] = []
    private var windowsCachedAt: TimeInterval = -.infinity
    private var bundleIdentifiers: [pid_t: (identifier: String?, cachedAt: TimeInterval)] = [:]

    /// The window and app under `point` (in global display coordinates).
    mutating func target(at point: CGPoint) -> Target {
        let now = ProcessInfo.processInfo.systemUptime
        if now - windowsCachedAt > Self.windowCacheLifetime {
            windows = Self.copyWindowList()
            windowsCachedAt = now
        }

        let window = windows.first { $0.bounds.contains(point) }
        let pid = window?.ownerPid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        return Target(
            bundleIdentifier: pid.flatMap { bundleIdentifier(forPid: $0, now: now) },
            window: window.map { Window(id: $0.id, ownerPid: $0.ownerPid, origin: $0.bounds.origin) }
        )
    }

    /// Whether a process belongs to Logitech's mouse software (Logi Options+ or
    /// the older Logitech Options), which posts the scroll events of a wheel
    /// it has diverted.
    mutating func isLogitechSoftware(pid: pid_t) -> Bool {
        guard let identifier = bundleIdentifier(forPid: pid, now: ProcessInfo.processInfo.systemUptime) else {
            return false
        }
        return identifier.hasPrefix("com.logi.") || identifier.hasPrefix("com.logitech.")
    }

    private mutating func bundleIdentifier(forPid pid: pid_t, now: TimeInterval) -> String? {
        if let cached = bundleIdentifiers[pid], now - cached.cachedAt < Self.nameCacheLifetime {
            return cached.identifier
        }
        if bundleIdentifiers.count > 256 {
            bundleIdentifiers.removeAll(keepingCapacity: true)
        }
        let identifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundleIdentifiers[pid] = (identifier, now)
        return identifier
    }

    /// On-screen windows, front to back.
    private static func copyWindowList() -> [WindowInfo] {
        let options: CGWindowListOption = [.excludeDesktopElements, .optionOnScreenOnly]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        return list.compactMap { info in
            // Layer 0 holds ordinary app windows. Skipping the rest keeps the
            // menu bar, the Dock and floating overlays from claiming the scroll.
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let ownerPid = info[kCGWindowOwnerPID as String] as? pid_t else {
                return nil
            }
            return WindowInfo(id: id, ownerPid: ownerPid, bounds: bounds)
        }
    }
}
