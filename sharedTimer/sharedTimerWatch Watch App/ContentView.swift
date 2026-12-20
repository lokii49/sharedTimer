//
//  ContentView.swift
//  sharedTimerWatch Watch App
//
//  Native watchOS list — no Sky gradient system here yet, deliberately (see CLAUDE.md's
//  Phase 3 watch plan): the gradient system is a reasonable future polish pass, not core
//  functionality for a first watch surface.
//

import SwiftUI

struct ContentView: View {
    @ObservedObject private var sync = WatchSyncController.shared

    @State private var path: [String] = []

    /// Unfinished timers, soonest first (paused ones by their frozen time left, not
    /// their stale end). Read at the tick's date, so a timer that finishes while the list
    /// is open leaves it instead of sitting at 00:00 until the next phone update.
    private func active(at date: Date) -> [TimerPayload] {
        sync.timers.map { $0.current(at: date) }.filter { $0.isPaused || $0.endDate > date }
            .sorted { ($0.pausedRemaining ?? $0.endDate.timeIntervalSince(date)) < ($1.pausedRemaining ?? $1.endDate.timeIntervalSince(date)) }
    }

    private var endSchedule: [Date] {
        let now = Date()
        return [now] + sync.timers.flatMap(\.ends).filter { $0 > now }.sorted()
    }

    var body: some View {
        NavigationStack(path: $path) {
            // Redrawn at each running timer's end (and whenever the phone sends a new
            // snapshot), not every second — the rows' digits tick on their own.
            TimelineView(.explicit(endSchedule)) { context in
                let active = active(at: context.date)
                if active.isEmpty {
                    emptyState
                } else {
                    List(active) { payload in
                        NavigationLink(value: payload.id) {
                            row(payload)
                        }
                    }
                }
            }
            .navigationTitle("Timers")
            .navigationDestination(for: String.self) { id in
                if let payload = sync.timers.first(where: { $0.id == id }) {
                    TimerDetailView(payload: payload)
                } else {
                    Text("Timer unavailable").foregroundStyle(.secondary)
                }
            }
        }
        .onOpenURL { url in
            if let id = WatchTimerLink.id(from: url) { path = [id] }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "timer")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("No Timers")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func row(_ payload: TimerPayload) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(payload.label)
                .font(.headline)
                .lineLimit(1)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                // Paused shows its frozen time too, so +1:00 while paused visibly lands.
                HStack(spacing: 4) {
                    Text(TimeFormat.display(payload.remaining(at: context.date), at: context.date))
                        .monospacedDigit()
                    if payload.isPaused { Text("Paused") }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct TimerDetailView: View {
    @ObservedObject private var sync = WatchSyncController.shared
    let payloadID: String
    @State private var lastKnown: TimerPayload

    init(payload: TimerPayload) {
        self.payloadID = payload.id
        self._lastKnown = State(initialValue: payload)
    }

    private var stored: TimerPayload {
        sync.timers.first(where: { $0.id == payloadID }) ?? lastKnown
    }

    /// Not in the phone's last context, and not left out of it for its size only.
    private var gone: Bool { !sync.timers.contains { $0.id == payloadID } && !sync.omittedIDs.contains(payloadID) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let payload = stored.current(at: context.date)
            let remaining = payload.remaining(at: context.date)
            let done = payload.isExpired(at: context.date)

            VStack(spacing: 10) {
                Text(payload.label)
                    .font(.headline)
                    .lineLimit(1)

                Text(TimeFormat.display(remaining, at: context.date))
                    .font(.system(size: 34, weight: .semibold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                if payload.isPaused {
                    Text("Paused").font(.footnote).foregroundStyle(.secondary)
                }
                // Deleted on the phone while open here: the copy is stale and a tap did
                // nothing (audit, Watch #3), so say so instead of offering controls.
                if gone {
                    Text("Removed on iPhone").font(.footnote).foregroundStyle(.secondary)
                }

                if !done && !gone {
                    HStack(spacing: 6) {
                        Button(payload.isPaused ? String(localized: "Resume") : String(localized: "Pause")) {
                            sync.send(id: payload.id, op: payload.isPaused ? "resume" : "pause")
                        }
                        // N3 (owner's pick A on the phone): a round "−" beside +1:00;
                        // hidden for repeating countdowns, disabled with ≤ 1 min left.
                        if !payload.repeats {
                            Button {
                                sync.send(id: payload.id, op: "shorten")
                            } label: {
                                Image(systemName: "minus")
                            }
                            .disabled(!payload.canShorten(by: 60, at: context.date))
                            .accessibilityLabel(String(localized: "Remove 1 minute"))
                        }
                        Button("+1:00") {
                            sync.send(id: payload.id, op: "extend")
                        }
                    }
                    .buttonStyle(.bordered)
                    // Shared with the phone as view only: same as the phone, shown but
                    // disabled (the phone would refuse the change anyway).
                    .disabled(payload.readOnly)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
