//
//  ScrollPipeline.swift
//  Skroll
//
//  Intercepts scroll wheel events system-wide and rewrites them according to
//  the active behavior. The event tap and the timing follow LinearMouse's
//  EventTap / EventThread / SmoothedScrollingTransformer.
//
//  A dedicated thread runs the tap and the animation timer, so scrolling stays
//  smooth even when the main thread is busy. All state below marked "event
//  thread" is touched only there.
//

import AppKit
import CoreGraphics
import Foundation
import os

nonisolated final class ScrollPipeline: @unchecked Sendable {
    static let shared = ScrollPipeline()

    private static let log = Logger(subsystem: "pl.bartekk.Skroll", category: "ScrollPipeline")
    private static let frameInterval: TimeInterval = 1.0 / 120.0
    /// Points per "line" in the events Skroll posts, for apps that read whole lines.
    private static let pointsPerLine = 12.0
    /// Points macOS itself assigns to one line of an ordinary wheel event.
    private static let systemPointsPerLine = 10.0
    /// High resolution units in one scroll event that Logi Options+ posts for
    /// a wheel it has diverted. Its events do not say; 2 to 4 were measured.
    private static let unitsPerLogitechEvent = 3.0

    private let wheel = LogitechWheelController.shared
    private let diagnostics = DiagnosticsLog.shared

    // Shared with the main thread.
    private let settings = OSAllocatedUnfairLock(initialState: SkrollSettings())
    private let threadLock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    // Event thread.
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var healthTimer: CFRunLoopTimer?
    private var frameTimer: CFRunLoopTimer?
    private var engine = SmoothScrollEngine()
    private var lineCounter = WholeStepCounter()
    private var pixelRemainder = 0.0
    private var resolver = AppResolver()
    private var outputFlags: CGEventFlags = []
    /// The window the current glide started in, and where the pointer was then.
    private var glideWindow: AppResolver.Window?
    private var glideLocation = CGPoint.zero
    /// Where the pointer was last seen during the glide, and the window there.
    private var pointerLocation = CGPoint.zero
    private var pointerWindow: CGWindowID?

    // MARK: - Control (any thread)

    var isRunning: Bool {
        threadLock.withLock { thread != nil }
    }

    func update(_ newSettings: SkrollSettings) {
        settings.withLock { $0 = newSettings }
    }

    /// Starts intercepting scroll events. Returns false when the event tap could
    /// not be created, which means Accessibility access has not been granted.
    @discardableResult
    func start() -> Bool {
        threadLock.lock()
        defer { threadLock.unlock() }
        guard thread == nil else {
            return true
        }

        let ready = DispatchSemaphore(value: 0)
        let started = OSAllocatedUnfairLock(initialState: false)
        let thread = Thread { [self] in
            let created = createTap()
            started.withLock { $0 = created }
            if created {
                runLoop = CFRunLoopGetCurrent()
            }
            ready.signal()
            if created {
                CFRunLoopRun()
            }
        }
        thread.name = "pl.bartekk.Skroll.events"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()

        guard started.withLock({ $0 }) else {
            return false
        }
        self.thread = thread
        return true
    }

    func stop() {
        threadLock.lock()
        defer { threadLock.unlock() }
        guard thread != nil, let runLoop else {
            return
        }

        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            tearDownTap()
            CFRunLoopStop(CFRunLoopGetCurrent())
            done.signal()
        }
        CFRunLoopWakeUp(runLoop)
        done.wait()
        thread = nil
        self.runLoop = nil
    }

    // MARK: - Event tap (event thread)

    private func createTap() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else {
                return Unmanaged.passUnretained(event)
            }
            let pipeline = Unmanaged<ScrollPipeline>.fromOpaque(context).takeUnretainedValue()

            // The system switches a tap off if it is slow to answer; switch it back on.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = pipeline.tap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            guard type == .scrollWheel else {
                return Unmanaged.passUnretained(event)
            }
            guard let result = pipeline.handle(event) else {
                return nil
            }
            return Unmanaged.passUnretained(result)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source

        // A tap can also end up disabled without a notification; check now and then.
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 5, 5, 0, 0) {
            [weak self] _ in
            guard let tap = self?.tap, CFMachPortIsValid(tap), !CGEvent.tapIsEnabled(tap: tap) else {
                return
            }
            Self.log.error("Event tap found disabled; re-enabling")
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        healthTimer = timer
        return true
    }

    private func tearDownTap() {
        stopFrameTimer()
        if let healthTimer {
            CFRunLoopTimerInvalidate(healthTimer)
        }
        healthTimer = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource {
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), tapSource, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        engine.reset()
        lineCounter.reset()
        pixelRemainder = 0
    }

    // MARK: - Handling one event (event thread)

    /// Returns the event to deliver, or nil to swallow it.
    private func handle(_ event: CGEvent) -> CGEvent? {
        let settings = settings.withLock { $0 }
        guard settings.isEnabled else {
            return event
        }

        let scroll = ScrollEvent(event)
        if scroll.isSynthetic {
            return event
        }

        // Trackpads and the Magic Mouse scroll in pixels with gesture phases and
        // are smooth already.
        if scroll.isGesture {
            diagnostics.record(.passedThrough("trackpad gesture"), describe(scroll, steps: nil, multiplier: nil, app: nil))
            return event
        }

        // Logi Options+ posts the scrolling of a wheel it has diverted. Skroll
        // normally takes the wheel away from it, so these only show up in the
        // moment before that happens, or when the mouse cannot be reached.
        let isFromLogitech = scroll.sourcePid.map { resolver.isLogitechSoftware(pid: $0) } ?? false
        if isFromLogitech {
            wheel.recheckSoon()
        }

        // Other pixel events without phases come from another program doing
        // its own smoothing; reshaping those would smooth twice. The same goes
        // for sideways scrolling by Options+ (a thumb wheel), which has no steps.
        if scroll.isContinuous, !isFromLogitech || scroll.hasHorizontalMovement {
            if !isFromLogitech, scroll.sourcePid != nil {
                diagnostics.noteExternalSmoothing()
            }
            diagnostics.record(.passedThrough("already smoothed"), describe(scroll, steps: nil, multiplier: nil, app: nil))
            return event
        }

        let target = resolver.target(at: event.location)
        let app = target.bundleIdentifier
        let behavior = settings.behavior(forBundleIdentifier: app)

        // Ask for the wheel mode this behavior wants. The switch takes a moment,
        // so steps are always counted with the mode the wheel is in right now.
        wheel.setDesiredHighResolution(settings.wantsPrecisionScrolling(for: behavior))
        let multiplier = wheel.activeMultiplier

        let now = ProcessInfo.processInfo.systemUptime
        var steps: Double
        if isFromLogitech {
            // Options+ applies its own acceleration, so only the direction of
            // its events can be trusted: one event per wheel report.
            steps = scroll.directionY * (multiplier > 1 ? Self.unitsPerLogitechEvent / Double(multiplier) : 1)
        } else {
            steps = scroll.verticalSteps(multiplier: multiplier)
        }
        if settings.reversesDirection {
            steps = -steps
        }
        let shiftToHorizontal = settings.shiftScrollsHorizontally
            && event.flags.contains(.maskShift)
            && !scroll.hasHorizontalMovement

        diagnostics.record(.handled(behavior), describe(scroll, steps: steps, multiplier: multiplier, app: app))

        switch behavior {
        case .smooth:
            return handleSmooth(scroll, steps: steps, shiftToHorizontal: shiftToHorizontal, settings: settings.smooth,
                                window: target.window, now: now)
        case .fixed:
            return handleFixed(scroll, steps: steps, shiftToHorizontal: shiftToHorizontal, settings: settings.fixed,
                               now: now)
        }
    }

    private func handleSmooth(
        _ scroll: ScrollEvent,
        steps: Double,
        shiftToHorizontal: Bool,
        settings: SmoothSettings,
        window: AppResolver.Window?,
        now: TimeInterval
    ) -> CGEvent? {
        // A glide belongs to the window it started in, the way a trackpad's
        // does (see `post`). Scrolling a different window starts afresh
        // rather than inheriting what is left of the old glide.
        if engine.isActive, window?.id != glideWindow?.id {
            engine.reset()
        }
        glideWindow = window
        glideLocation = scroll.event.location
        pointerLocation = glideLocation
        pointerWindow = window?.id

        // A side-scrolling wheel has no high resolution mode: one event, one step.
        let horizontalSteps = scroll.directionX

        if shiftToHorizontal {
            engine.addSteps(x: steps, y: 0, at: now, settings: settings)
        } else {
            engine.addSteps(x: horizontalSteps, y: steps, at: now, settings: settings)
        }

        // Keep modifier keys on the output so Command-scroll and friends still
        // work, except the Shift that has just been spent on turning sideways.
        outputFlags = scroll.event.flags
        if shiftToHorizontal {
            outputFlags.remove(.maskShift)
        }

        startFrameTimer()
        return nil
    }

    private func handleFixed(
        _ scroll: ScrollEvent,
        steps: Double,
        shiftToHorizontal: Bool,
        settings: FixedSettings,
        now: TimeInterval
    ) -> CGEvent? {
        guard scroll.hasVerticalMovement else {
            // Purely horizontal: nothing to fix, leave it as it is.
            return scroll.event
        }

        switch settings.unit {
        case .lines:
            // Line events can only carry whole steps; a high resolution wheel
            // has to add up to one first.
            let wholeSteps = lineCounter.consume(steps: steps, at: now)
            guard wholeSteps != 0 else {
                guard scroll.hasHorizontalMovement else {
                    return nil
                }
                scroll.clearVertical()
                return scroll.event
            }
            // The whole-line field goes first because setting it overwrites
            // the other two. Shift is left alone: macOS already turns a
            // Shift-held line scroll sideways.
            let lines = wholeSteps * settings.lines
            scroll.isContinuous = false
            scroll.lineDeltaY = Int64(lines)
            scroll.fixedDeltaY = Double(lines)
            scroll.pointDeltaY = Double(lines) * Self.systemPointsPerLine
            return scroll.event

        case .pixels:
            let distance = steps * settings.pixels + pixelRemainder
            let whole = distance.rounded(.towardZero)
            pixelRemainder = distance - whole
            guard whole != 0 else {
                return nil
            }

            scroll.isContinuous = true
            scroll.clearVertical()
            scroll.clearHorizontal()
            if shiftToHorizontal {
                Self.setPoints(x: whole, y: 0, on: scroll)
                scroll.event.flags.remove(.maskShift)
            } else {
                Self.setPoints(x: 0, y: whole, on: scroll)
            }
            return scroll.event
        }
    }

    // MARK: - Animation frames (event thread)

    private func startFrameTimer() {
        guard frameTimer == nil else {
            return
        }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent(), Self.frameInterval, 0, 0
        ) { [weak self] _ in
            self?.frame()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        frameTimer = timer
    }

    private func stopFrameTimer() {
        if let frameTimer {
            CFRunLoopTimerInvalidate(frameTimer)
        }
        frameTimer = nil
    }

    private func frame() {
        let curve = settings.withLock { $0.smooth.curve }
        let now = ProcessInfo.processInfo.systemUptime

        guard let frame = engine.advance(to: now, curve: curve) else {
            stopFrameTimer()
            return
        }
        if !frame.isEmpty {
            post(frame)
        }
        if !engine.isActive {
            stopFrameTimer()
        }
    }

    private func post(_ frame: SmoothScrollEngine.Frame) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: 0,
            wheel3: 0
        ) else {
            return
        }

        let scroll = ScrollEvent(event)
        scroll.isContinuous = true
        Self.setPoints(x: Double(frame.x), y: Double(frame.y), on: scroll)
        event.setIntegerValueField(.eventSourceUserData, value: ScrollEvent.syntheticMarker)
        event.flags = outputFlags

        // macOS would give this to whatever is under the pointer now. If the
        // pointer has since moved on to another window, finish the glide in
        // the window it started in instead.
        if let glideWindow, WindowDelivery.isAvailable, pointerHasLeft(glideWindow) {
            WindowDelivery.post(
                event,
                to: glideWindow.id,
                ownedBy: glideWindow.ownerPid,
                location: glideLocation,
                locationInWindow: CGPoint(
                    x: glideLocation.x - glideWindow.origin.x,
                    y: glideLocation.y - glideWindow.origin.y
                )
            )
            return
        }
        // Posted after the tap's own position, so it is not intercepted again.
        event.post(tap: .cgSessionEventTap)
    }

    private func pointerHasLeft(_ window: AppResolver.Window) -> Bool {
        // Looking up the window under the pointer is the costly part, so it
        // is only done when the pointer has actually moved.
        if let location = CGEvent(source: nil)?.location, location != pointerLocation {
            pointerLocation = location
            pointerWindow = resolver.target(at: location).window?.id
        }
        return pointerWindow != window.id
    }

    /// Writes a pixel distance into a continuous scroll event. The whole-line
    /// field goes first because setting it overwrites the other two.
    private static func setPoints(x: Double, y: Double, on scroll: ScrollEvent) {
        scroll.lineDeltaY = Int64((y / pointsPerLine).rounded(.towardZero))
        scroll.lineDeltaX = Int64((x / pointsPerLine).rounded(.towardZero))
        scroll.pointDeltaY = y
        scroll.pointDeltaX = x
        scroll.fixedDeltaY = y
        scroll.fixedDeltaX = x
    }

    // MARK: - Diagnostics

    private func describe(_ scroll: ScrollEvent, steps: Double?, multiplier: Int?, app: String?) -> String {
        let raw = scroll.rawDelta
        var parts = [
            "from \(scroll.sourcePid.map { "pid \($0)" } ?? "hardware")",
            scroll.isContinuous ? "pixels" : "lines",
            "Y line \(scroll.lineDeltaY) fixed \(Self.format(scroll.fixedDeltaY)) point \(Self.format(scroll.pointDeltaY)) raw \(Self.format(raw.y))",
        ]
        if scroll.hasHorizontalMovement {
            parts.append("X line \(scroll.lineDeltaX) fixed \(Self.format(scroll.fixedDeltaX)) raw \(Self.format(raw.x))")
        }
        if scroll.isGesture {
            parts.append("phase \(scroll.scrollPhase)/\(scroll.momentumPhase)")
        }
        if let steps, let multiplier {
            parts.append("→ \(Self.format(steps)) step (÷\(multiplier))")
        }
        if let app {
            parts.append(app)
        }
        return parts.joined(separator: " · ")
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.3f", value)
    }
}
