//
//  EventMonitorView.swift
//  Skroll
//
//  A live view of the scroll events Skroll receives and what it makes of them.
//  Recording only runs while this pane is on screen.
//

import AppKit
import Combine
import SwiftUI

struct EventMonitorView: View {
    @State private var entries: [DiagnosticEntry] = []
    @State private var isPaused = false

    private let refresh = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if entries.isEmpty {
                ContentUnavailableView {
                    Label("Waiting for scroll events", systemImage: "waveform.path.ecg")
                } description: {
                    Text("Scroll anywhere with this pane open. Each line shows where an event came from, the numbers it carried, and how many wheel steps Skroll read from it.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(entries) { entry in
                        EntryRow(entry: entry, startTime: entries.first?.time ?? entry.time)
                            .id(entry.id)
                            .listRowSeparator(.hidden)
                    }
                    .onChange(of: entries.last?.id) { _, last in
                        if let last {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Toggle("Pause", isOn: $isPaused)
                    .toggleStyle(.button)
                Button("Clear") {
                    DiagnosticsLog.shared.clear()
                    entries = []
                }
                Button("Copy All") {
                    copyAll()
                }
                .disabled(entries.isEmpty)
                Spacer()
                Text("\(entries.count) events")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(12)
        }
        .onAppear {
            DiagnosticsLog.shared.isRecording = true
        }
        .onDisappear {
            DiagnosticsLog.shared.isRecording = false
        }
        .onChange(of: isPaused) { _, paused in
            DiagnosticsLog.shared.isRecording = !paused
        }
        .onReceive(refresh) { _ in
            guard !isPaused else {
                return
            }
            let latest = DiagnosticsLog.shared.snapshot()
            if latest.last?.id != entries.last?.id || latest.count != entries.count {
                entries = latest
            }
        }
    }

    private func copyAll() {
        let start = entries.first?.time ?? 0
        let text = entries
            .map { "\(String(format: "%8.3f", $0.time - start))  \($0.label)  \($0.summary)" }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct EntryRow: View {
    let entry: DiagnosticEntry
    let startTime: TimeInterval

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(format: "%.3f", entry.time - startTime))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
            Text(entry.label)
                .foregroundStyle(entry.tint)
                .frame(width: 96, alignment: .leading)
            Text(entry.summary)
                .textSelection(.enabled)
        }
        .font(.system(.caption, design: .monospaced))
    }
}

private extension DiagnosticEntry {
    var label: String {
        switch kind {
        case .handled(.smooth): "smoothed"
        case .handled(.fixed): "fixed"
        case let .passedThrough(reason): reason
        case .wheel: "mouse"
        }
    }

    var tint: Color {
        switch kind {
        case .handled: .primary
        case .passedThrough: .secondary
        case .wheel: .accentColor
        }
    }
}
