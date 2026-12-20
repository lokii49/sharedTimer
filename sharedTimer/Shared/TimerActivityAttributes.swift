//
//  TimerActivityAttributes.swift
//  Shared
//

import ActivityKit
import Foundation

struct TimerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var endDate: Date
        var pausedRemaining: TimeInterval?
        // The attributes below are fixed when the activity is requested, so anything
        // that can change on a running activity travels here instead: the current
        // phase's (or an edited timer's) label and kind, and a sequence's next quiet
        // phases. All optional, so an activity started by an older build still decodes.
        var label: String? = nil
        var kind: TimerKind? = nil
        var upcoming: [Phase]? = nil
        /// True for sequences and yearly/repeating countdowns, which never count
        /// overtime (TimerPayload.overtime(at:)); the card would otherwise show "+0:07"
        /// after a phase or occurrence ended with the app closed. nil (older builds) =
        /// plain timer behavior.
        var noOvertime: Bool? = nil
        /// Length of the current run (duration + extends), so the narrow Dynamic Island
        /// can draw a draining ring (`ringStart`). nil from older builds: digits instead.
        var span: TimeInterval? = nil
        /// True for a celebration, so the card shows sparkles. nil otherwise and from
        /// older builds (the kind's symbol).
        var celebration: Bool? = nil

        /// When the current run started, for the ring: `endDate - span`.
        var ringStart: Date? { span.map { endDate.addingTimeInterval(-$0) } }
    }

    /// A later sequence phase the card can switch to on its own when the current one
    /// ends while the app isn't running (see `ContentState.current(at:)`).
    struct Phase: Codable, Hashable {
        var label: String
        var kind: TimerKind
        var endDate: Date
    }

    var timerID: String
    var label: String
    var kind: TimerKind
}

extension TimerActivityAttributes.ContentState {
    /// What the card should show at `date`. With the app closed, a custom Live Activity
    /// only re-renders at its `staleDate` (the current phase's end); at that moment this
    /// moves on to the next quiet phase carried in `upcoming`, instead of the card
    /// reading "Finished" while the sequence is still running.
    func current(at date: Date) -> Self {
        guard pausedRemaining == nil, endDate <= date, let upcoming,
              let index = upcoming.firstIndex(where: { $0.endDate > date }) else { return self }
        var copy = self
        // The phase that now runs started when the one before it ended.
        copy.span = upcoming[index].endDate.timeIntervalSince(index == 0 ? endDate : upcoming[index - 1].endDate)
        copy.endDate = upcoming[index].endDate
        copy.label = upcoming[index].label
        copy.kind = upcoming[index].kind
        copy.celebration = nil  // only a sequence has upcoming phases, never a celebration
        copy.upcoming = Array(upcoming[(index + 1)...])
        return copy
    }
}
