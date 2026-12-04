//
//  Diagnostics.swift
//  Skroll
//
//  A small rolling log of what the scroll pipeline saw and did, for the Event
//  Monitor. Nothing is recorded unless the monitor is open.
//

import Foundation

nonisolated struct DiagnosticEntry: Identifiable, Sendable {
    enum Kind: Sendable {
        /// A scroll event Skroll handled, and how.
        case handled(ScrollBehavior)
        /// A scroll event Skroll left alone, and why.
        case passedThrough(String)
        /// Wheel movement reported by the mouse itself over HID++.
        case wheel
    }

    let id: UInt64
    let time: TimeInterval
    let kind: Kind
    let summary: String
}

nonisolated final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    private static let capacity = 400

    private let lock = NSLock()
    private var entries: [DiagnosticEntry] = []
    private var nextID: UInt64 = 0
    private var recording = false
    private var lastExternalSmoothing: TimeInterval?

    /// Checked before building an entry, so an idle log costs one lock.
    var isRecording: Bool {
        get { lock.withLock { recording } }
        set { lock.withLock { recording = newValue } }
    }

    func record(_ kind: DiagnosticEntry.Kind, _ summary: @autoclosure () -> String) {
        guard isRecording else {
            return
        }
        let text = summary()
        lock.withLock {
            entries.append(DiagnosticEntry(
                id: nextID,
                time: ProcessInfo.processInfo.systemUptime,
                kind: kind,
                summary: text
            ))
            nextID += 1
            if entries.count > Self.capacity {
                entries.removeFirst(entries.count - Self.capacity)
            }
        }
    }

    func snapshot() -> [DiagnosticEntry] {
        lock.withLock { entries }
    }

    func clear() {
        lock.withLock { entries.removeAll() }
    }

    /// Remembers that another program posted already-smoothed wheel scrolling.
    func noteExternalSmoothing() {
        lock.withLock { lastExternalSmoothing = ProcessInfo.processInfo.systemUptime }
    }

    /// True if another program posted smoothed wheel scrolling in the last few seconds.
    var sawExternalSmoothingRecently: Bool {
        lock.withLock {
            guard let lastExternalSmoothing else {
                return false
            }
            return ProcessInfo.processInfo.systemUptime - lastExternalSmoothing < 10
        }
    }
}
