//
//  LogitechWheel.swift
//  Skroll
//
//  Talks to Logitech mice over HID++ 2.0 to read and switch the wheel's mode
//  (feature 0x2121, "HiResWheel"). The protocol details follow LinearMouse's
//  HIDPP module.
//
//  Logi Options+ "diverts" the wheel: the mouse then reports movement to
//  Options+ instead of to macOS, and Options+ posts scroll events of its own,
//  already accelerated and with no reliable step count (in high resolution
//  mode it scrolls about fifteen times too far). So while Skroll is handling
//  scrolling it switches the wheel back to reporting straight to macOS, and
//  hands it back to Options+ in its original mode afterwards.
//
//  Everything runs on one private thread. A request is sent and then the
//  thread's run loop is spun until the matching reply arrives, so replies and
//  device removals can interrupt a wait. To keep that re-entrancy harmless,
//  callbacks never do work themselves: they queue a job, and jobs run strictly
//  one after another.
//

import ApplicationServices
import Foundation
import IOKit
import IOKit.hid
import os

/// What Skroll knows about the connected wheel. Safe to pass between threads.
nonisolated struct WheelStatus: Equatable, Sendable {
    /// Name of the mouse whose wheel is being managed, if one was found.
    var deviceName: String?
    /// Wheel reports per physical step while in high resolution mode.
    var multiplier = 1
    /// Whether the wheel is currently in high resolution mode. Nil when unknown.
    var isHighResolution: Bool?
    /// True when the mouse sends wheel movement to listening software (Logi Options+)
    /// instead of straight to macOS.
    var isDiverted = false
    /// True while Skroll is keeping the wheel in a mode of its own choosing.
    var isManaged = false

    var isSupported: Bool {
        deviceName != nil
    }
}

/// One wheel movement as the mouse itself reported it (only visible while diverted).
nonisolated struct WheelMovement: Sendable {
    var delta: Int
    var isHighResolution: Bool
}

nonisolated final class LogitechWheelController: @unchecked Sendable {
    static let shared = LogitechWheelController()

    private static let log = Logger(subsystem: "pl.bartekk.Skroll", category: "LogitechWheel")

    private enum HIDPP {
        static let vendorID = 0x046D
        static let softwareID: UInt8 = 0x05
        static let shortReportID: UInt8 = 0x10
        static let longReportID: UInt8 = 0x11
        static let shortReportLength = 7
        static let longReportLength = 20
        static let directIndex: UInt8 = 0xFF
        static let hiResWheelFeature: [UInt8] = [0x21, 0x21]
        static let getCapabilities: UInt8 = 0x00
        static let getMode: UInt8 = 0x01
        static let setMode: UInt8 = 0x02
        static let divertedBit: UInt8 = 0x01
        static let highResolutionBit: UInt8 = 0x02
        static let requestTimeout: TimeInterval = 1.0
        /// Sent by a receiver when one of its devices connects or wakes up.
        static let deviceConnection: UInt8 = 0x41
    }

    private final class Device {
        let hidDevice: IOHIDDevice
        let name: String
        let reportID: UInt8
        let reportLength: Int
        let isReceiverRouted: Bool
        let buffer: UnsafeMutablePointer<UInt8>
        static let bufferLength = 64

        var deviceIndex = HIDPP.directIndex
        var featureIndex: UInt8 = 0
        var multiplier = 1
        var mode: UInt8?
        /// The mode the wheel was in before Skroll first changed it.
        var originalMode: UInt8?
        var isRemoved = false
        var lastReassert: TimeInterval = 0

        init(hidDevice: IOHIDDevice, name: String, reportID: UInt8, reportLength: Int, isReceiverRouted: Bool) {
            self.hidDevice = hidDevice
            self.name = name
            self.reportID = reportID
            self.reportLength = reportLength
            self.isReceiverRouted = isReceiverRouted
            buffer = .allocate(capacity: Self.bufferLength)
        }

        deinit {
            buffer.deallocate()
        }

        var hasWheel: Bool {
            featureIndex != 0
        }

        var isHighResolution: Bool? {
            mode.map { $0 & HIDPP.highResolutionBit != 0 }
        }

        var baselineKey: String {
            "wheelOriginalMode.\(name)"
        }
    }

    private enum Job {
        case attach(IOHIDDevice)
        case detach(UnsafeMutableRawPointer)
        case probe(UnsafeMutableRawPointer)
        case retryWaiting
        case apply
        case finish(DispatchSemaphore)
    }

    // Touched only on the HID thread.
    private var manager: IOHIDManager?
    private var devices: [UnsafeMutableRawPointer: Device] = [:]
    /// Matched devices that could not be opened yet, because macOS has not
    /// granted Skroll access to input devices.
    private var waitingDevices: [UnsafeMutableRawPointer: IOHIDDevice] = [:]
    private var jobs: [Job] = []
    private var isRunningJobs = false
    private var replies: [[UInt8]] = []
    private var isAwaitingReply = false
    private var verifyTimer: CFRunLoopTimer?

    // Shared with other threads, guarded by `lock`.
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var desiredHighResolution: Bool?
    private var publishedStatus = WheelStatus()
    private var publishedMultiplier = 1
    private var statusHandler: (@Sendable (WheelStatus) -> Void)?
    private var movementHandler: (@Sendable (WheelMovement) -> Void)?
    private var lastRecheckRequest: TimeInterval = 0

    // MARK: - Thread-safe interface

    /// Wheel reports per physical step right now: the hardware multiplier while a
    /// wheel is confirmed to be in high resolution mode, otherwise 1.
    var activeMultiplier: Int {
        lock.withLock { publishedMultiplier }
    }

    var status: WheelStatus {
        lock.withLock { publishedStatus }
    }

    /// Called on an arbitrary thread whenever `status` changes.
    func onStatusChange(_ handler: (@Sendable (WheelStatus) -> Void)?) {
        lock.withLock { statusHandler = handler }
    }

    /// Called on an arbitrary thread for every wheel movement the mouse reports directly.
    func onWheelMovement(_ handler: (@Sendable (WheelMovement) -> Void)?) {
        lock.withLock { movementHandler = handler }
    }

    func start() {
        lock.lock()
        guard thread == nil else {
            lock.unlock()
            return
        }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            lock.withLock { runLoop = CFRunLoopGetCurrent() }
            setUpManager()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "pl.bartekk.Skroll.hid"
        thread.qualityOfService = .userInitiated
        self.thread = thread
        lock.unlock()

        thread.start()
        ready.wait()
    }

    /// Sets the wheel mode Skroll should keep the hardware in: reporting
    /// straight to macOS, in high resolution or in whole steps.
    /// Pass nil to stop managing it and put back the mode that was there before.
    func setDesiredHighResolution(_ desired: Bool?) {
        let changed = lock.withLock {
            guard desiredHighResolution != desired else {
                return false
            }
            desiredHighResolution = desired
            return true
        }
        if changed {
            enqueue(.apply)
        }
    }

    /// Call when scroll events show up that Logi Options+ posted: it has taken
    /// the wheel back, so the mode needs applying again. Cheap to call often.
    func recheckSoon() {
        let now = ProcessInfo.processInfo.systemUptime
        let isDue = lock.withLock {
            guard desiredHighResolution != nil, now - lastRecheckRequest > 1 else {
                return false
            }
            lastRecheckRequest = now
            return true
        }
        if isDue {
            enqueue(.apply)
        }
    }

    /// Tries again to open mice that were refused earlier. Call once the user
    /// has granted Accessibility access.
    func retryWaitingDevices() {
        enqueue(.retryWaiting)
    }

    /// Puts the wheel back the way it was found. Blocks briefly; call before quitting.
    func restoreAndWait(timeout: TimeInterval = 1.5) {
        guard lock.withLock({ thread != nil }) else {
            return
        }
        lock.withLock { desiredHighResolution = nil }
        let done = DispatchSemaphore(value: 0)
        enqueue(.apply)
        enqueue(.finish(done))
        _ = done.wait(timeout: .now() + timeout)
    }

    private func enqueue(_ job: Job) {
        guard let runLoop = lock.withLock({ runLoop }) else {
            return
        }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            jobs.append(job)
            runJobs()
        }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - HID thread: device discovery

    private func setUpManager() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        // Mice, plus the vendor-specific HID++ interface of USB receivers.
        // Keyboards are deliberately left out: opening one needs Input Monitoring.
        let matches: [[String: Any]] = [
            [kIOHIDVendorIDKey: HIDPP.vendorID, kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
             kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
            [kIOHIDVendorIDKey: HIDPP.vendorID, kIOHIDDeviceUsagePageKey: 0xFF00],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            let controller = Unmanaged<LogitechWheelController>.fromOpaque(context).takeUnretainedValue()
            controller.jobs.append(.attach(device))
            controller.runJobs()
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let controller = Unmanaged<LogitechWheelController>.fromOpaque(context).takeUnretainedValue()
            let key = Unmanaged.passUnretained(device).toOpaque()
            // Mark it now so a request that is waiting on this device gives up at once.
            controller.devices[key]?.isRemoved = true
            controller.waitingDevices[key] = nil
            controller.jobs.append(.detach(key))
            controller.runJobs()
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

        // The mouse can be switched back behind our back (by Logi Options+, or by
        // waking from sleep), so check now and then while a mode is being kept.
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 15, 15, 0, 0) {
            [weak self] _ in
            guard let self, lock.withLock({ self.desiredHighResolution }) != nil,
                  devices.values.contains(where: \.hasWheel) else {
                return
            }
            jobs.append(.apply)
            runJobs()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .defaultMode)
        verifyTimer = timer
    }

    private func runJobs() {
        guard !isRunningJobs else {
            return
        }
        isRunningJobs = true
        defer { isRunningJobs = false }

        while !jobs.isEmpty {
            switch jobs.removeFirst() {
            case let .attach(hidDevice):
                attach(hidDevice)
            case let .detach(key):
                detach(key)
            case let .probe(key):
                if let device = devices[key], !device.isRemoved, !device.hasWheel {
                    findWheel(on: device)
                    publish()
                }
            case .retryWaiting:
                let waiting = Array(waitingDevices.values)
                waitingDevices.removeAll()
                waiting.forEach(attach)
            case .apply:
                // Several requests may have piled up; one pass covers them all.
                jobs.removeAll { if case .apply = $0 { true } else { false } }
                applyDesiredMode()
            case let .finish(semaphore):
                semaphore.signal()
            }
        }
    }

    private func attach(_ hidDevice: IOHIDDevice) {
        let key = Unmanaged.passUnretained(hidDevice).toOpaque()
        guard devices[key] == nil else {
            return
        }

        func property<T>(_ name: String) -> T? {
            IOHIDDeviceGetProperty(hidDevice, name as CFString) as? T
        }

        let usagePage: Int = property(kIOHIDPrimaryUsagePageKey) ?? 0
        let usage: Int = property(kIOHIDPrimaryUsageKey) ?? 0
        let isKeyboard = usagePage == kHIDPage_GenericDesktop
            && (usage == kHIDUsage_GD_Keyboard || usage == kHIDUsage_GD_Keypad)
        let maxOutput: Int = property(kIOHIDMaxOutputReportSizeKey) ?? 0
        guard !isKeyboard, maxOutput >= HIDPP.shortReportLength else {
            return
        }

        let name: String = property(kIOHIDProductKey) ?? "Logitech mouse"
        let transport: String = property(kIOHIDTransportKey) ?? ""
        let usesLongReports = maxOutput >= HIDPP.longReportLength
        let device = Device(
            hidDevice: hidDevice,
            name: name,
            reportID: usesLongReports ? HIDPP.longReportID : HIDPP.shortReportID,
            reportLength: usesLongReports ? HIDPP.longReportLength : HIDPP.shortReportLength,
            isReceiverRouted: !transport.localizedCaseInsensitiveContains("bluetooth")
        )

        // macOS refuses to open input devices for apps without Input Monitoring
        // or Accessibility access. Asking too early would also put up a second,
        // confusing permission prompt, so wait for the Accessibility grant.
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted || AXIsProcessTrusted() else {
            waitingDevices[key] = hidDevice
            Self.log.notice("Waiting for input access before opening \(name, privacy: .public)")
            return
        }
        let openResult = IOHIDDeviceOpen(hidDevice, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            waitingDevices[key] = hidDevice
            Self.log.error(
                "Could not open \(name, privacy: .public): 0x\(String(UInt32(bitPattern: openResult), radix: 16), privacy: .public)"
            )
            return
        }
        devices[key] = device

        IOHIDDeviceRegisterInputReportCallback(
            hidDevice,
            device.buffer,
            Device.bufferLength,
            { context, _, sender, _, reportID, report, length in
                guard let context, let sender else { return }
                let controller = Unmanaged<LogitechWheelController>.fromOpaque(context).takeUnretainedValue()
                var bytes = Array(UnsafeBufferPointer(start: report, count: length))
                // Some transports strip the report ID from the front; put it back.
                let id = UInt8(truncatingIfNeeded: reportID)
                if bytes.first != id {
                    bytes.insert(id, at: 0)
                }
                controller.handleReport(bytes, from: sender)
            },
            Unmanaged.passUnretained(self).toOpaque()
        )
        IOHIDDeviceScheduleWithRunLoop(hidDevice, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

        findWheel(on: device)
        if device.hasWheel {
            Self.log.notice(
                "Found wheel on \(name, privacy: .public): multiplier \(device.multiplier), mode \(device.mode ?? 0)"
            )
            applyDesiredMode()
        } else if !device.isReceiverRouted {
            // A directly connected device without the feature will never grow one.
            close(device)
            devices[key] = nil
        }
        publish()
    }

    private func detach(_ key: UnsafeMutableRawPointer) {
        guard let device = devices.removeValue(forKey: key) else {
            return
        }
        close(device)
        publish()
    }

    private func close(_ device: Device) {
        IOHIDDeviceRegisterInputReportCallback(device.hidDevice, device.buffer, Device.bufferLength, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device.hidDevice, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device.hidDevice, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Looks for the HiResWheel feature on the device itself and, for a receiver,
    /// on each of the devices paired with it.
    private func findWheel(on device: Device) {
        let indices: [UInt8] = device.isReceiverRouted ? [HIDPP.directIndex, 1, 2, 3, 4, 5, 6] : [HIDPP.directIndex]

        for index in indices {
            guard !device.isRemoved else {
                return
            }
            device.deviceIndex = index
            // Asking the root feature (index 0) where a feature lives.
            guard let root = request(device, feature: 0x00, function: 0x00, parameters: HIDPP.hiResWheelFeature,
                                     timeout: index == HIDPP.directIndex ? HIDPP.requestTimeout : 0.4),
                  let featureIndex = root.first, featureIndex != 0 else {
                continue
            }
            device.featureIndex = featureIndex

            guard let capabilities = request(device, feature: featureIndex, function: HIDPP.getCapabilities),
                  let multiplier = capabilities.first, multiplier > 0,
                  let mode = readMode(device) else {
                device.featureIndex = 0
                continue
            }
            device.multiplier = Int(multiplier)
            device.mode = mode

            // If an earlier run changed the mode and never got to put it back,
            // the mode found now is ours, not the original.
            if let saved = UserDefaults.standard.object(forKey: device.baselineKey) as? Int {
                device.originalMode = UInt8(truncatingIfNeeded: saved)
            }
            return
        }
        device.deviceIndex = HIDPP.directIndex
    }

    // MARK: - HID thread: mode control

    private func readMode(_ device: Device) -> UInt8? {
        request(device, feature: device.featureIndex, function: HIDPP.getMode)?.first
    }

    private func applyDesiredMode() {
        let desired = lock.withLock { desiredHighResolution }

        for device in devices.values where device.hasWheel && !device.isRemoved {
            guard let mode = readMode(device) else {
                continue
            }
            device.mode = mode

            let target: UInt8
            if let desired {
                // Reporting straight to macOS, in the wanted resolution. The
                // remaining bits (direction) stay as they were found.
                let managedBits = HIDPP.divertedBit | HIDPP.highResolutionBit
                target = (mode & ~managedBits) | (desired ? HIDPP.highResolutionBit : 0)
            } else if let original = device.originalMode {
                target = original
            } else {
                continue
            }

            guard target != mode else {
                if desired == nil {
                    forgetBaseline(of: device)
                }
                continue
            }

            if device.originalMode == nil {
                device.originalMode = mode
                UserDefaults.standard.set(Int(mode), forKey: device.baselineKey)
            }

            guard request(device, feature: device.featureIndex, function: HIDPP.setMode, parameters: [target]) != nil
            else {
                Self.log.error("Could not set wheel mode on \(device.name, privacy: .public)")
                continue
            }

            // The reply to a write only acknowledges it; read back what the mouse settled on.
            device.mode = readMode(device) ?? target
            Self.log.notice("Wheel mode on \(device.name, privacy: .public) is now \(device.mode ?? 0)")

            if desired == nil, device.mode == device.originalMode {
                forgetBaseline(of: device)
            }
        }
        publish()
    }

    private func forgetBaseline(of device: Device) {
        guard device.originalMode != nil else {
            return
        }
        device.originalMode = nil
        UserDefaults.standard.removeObject(forKey: device.baselineKey)
    }

    private func publish() {
        var status = WheelStatus()
        if let device = devices.values.first(where: { $0.hasWheel && !$0.isRemoved }) {
            status.deviceName = device.name
            status.multiplier = device.multiplier
            status.isHighResolution = device.isHighResolution
            status.isDiverted = (device.mode ?? 0) & HIDPP.divertedBit != 0
            status.isManaged = device.originalMode != nil
        }
        let multiplier = status.isHighResolution == true ? status.multiplier : 1

        let handler: (@Sendable (WheelStatus) -> Void)? = lock.withLock {
            publishedMultiplier = multiplier
            guard publishedStatus != status else {
                return nil
            }
            publishedStatus = status
            return statusHandler
        }
        handler?(status)
    }

    // MARK: - HID thread: reports

    private func handleReport(_ bytes: [UInt8], from sender: UnsafeMutableRawPointer) {
        guard bytes.count >= HIDPP.shortReportLength,
              bytes[0] == HIDPP.shortReportID || bytes[0] == HIDPP.longReportID else {
            return
        }
        if isAwaitingReply {
            replies.append(bytes)
        }
        guard let device = devices[sender] else {
            return
        }

        if device.isReceiverRouted, !device.hasWheel, bytes[2] == HIDPP.deviceConnection {
            // A mouse on this receiver just woke up; it may be the one with the wheel.
            jobs.append(.probe(sender))
            runJobs()
            return
        }

        // Wheel movement broadcast: event 0 of the HiResWheel feature, software ID 0.
        guard device.hasWheel, bytes[2] == device.featureIndex, bytes[3] == 0x00,
              bytes[1] == device.deviceIndex || (device.deviceIndex == HIDPP.directIndex && bytes[1] == 0x00) else {
            return
        }
        let isHighResolution = bytes[4] & 0x10 != 0
        let delta = Int(Int16(bitPattern: UInt16(bytes[5]) << 8 | UInt16(bytes[6])))

        if let handler = lock.withLock({ movementHandler }) {
            handler(WheelMovement(delta: delta, isHighResolution: isHighResolution))
        }

        // The movement itself says which mode the wheel is in: diverted, or we
        // would not be told, and in the resolution it names. If that is not
        // what we believed, correct our view straight away and re-apply.
        if let mode = device.mode {
            let seen = (mode & ~HIDPP.highResolutionBit) | HIDPP.divertedBit
                | (isHighResolution ? HIDPP.highResolutionBit : 0)
            guard seen != mode else {
                return
            }
            device.mode = seen
            publish()
            let now = ProcessInfo.processInfo.systemUptime
            if now - device.lastReassert > 2 {
                device.lastReassert = now
                jobs.append(.apply)
                // If this arrived while another request is waiting, the job
                // runs as soon as that request returns.
                runJobs()
            }
        }
    }

    /// Sends one HID++ request and waits for its reply. Returns the reply's payload.
    private func request(
        _ device: Device,
        feature: UInt8,
        function: UInt8,
        parameters: [UInt8] = [],
        timeout: TimeInterval = HIDPP.requestTimeout
    ) -> [UInt8]? {
        guard !device.isRemoved, parameters.count <= device.reportLength - 4 else {
            return nil
        }

        let address = function << 4 | HIDPP.softwareID
        var report = [UInt8](repeating: 0, count: device.reportLength)
        report[0] = device.reportID
        report[1] = device.deviceIndex
        report[2] = feature
        report[3] = address
        report.replaceSubrange(4 ..< 4 + parameters.count, with: parameters)

        replies.removeAll(keepingCapacity: true)
        isAwaitingReply = true
        defer {
            isAwaitingReply = false
            replies.removeAll(keepingCapacity: true)
        }

        guard IOHIDDeviceSetReport(
            device.hidDevice, kIOHIDReportTypeOutput, CFIndex(device.reportID), report, report.count
        ) == kIOReturnSuccess else {
            return nil
        }

        let acceptedIndices: Set<UInt8> = device.deviceIndex == HIDPP.directIndex ? [0x00, 0xFF] : [device.deviceIndex]
        let deadline = ProcessInfo.processInfo.systemUptime + timeout

        while !device.isRemoved, ProcessInfo.processInfo.systemUptime < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, true)

            for reply in replies where acceptedIndices.contains(reply[1]) {
                // 0xFF (HID++ 2.0) and 0x8F (HID++ 1.0) mark an error reply to our request.
                if reply[2] == 0xFF || reply[2] == 0x8F {
                    if reply[3] == feature, reply[4] == address {
                        return nil
                    }
                    continue
                }
                if reply[2] == feature, reply[3] == address {
                    return Array(reply.dropFirst(4))
                }
            }
            replies.removeAll(keepingCapacity: true)
        }
        return nil
    }
}
