//
//  TimerSubtitle.swift
//  Shared
//
//  Compiled by the app, the App Clip and the Messages extension: the three targets
//  with a foreground countdown view. Excluded from the widget and the notification
//  service, whose string catalogs don't carry these keys.
//

import Foundation

/// The line under a timer's big digits on the detail screen (app), the App Clip and
/// Messages' running view. It was copied into each of the three.
enum TimerSubtitle {
    /// - Parameters:
    ///   - pending: a scheduled sequence that hasn't started. The big digits already show
    ///     the start date/time, so repeating it here ("Starts Sun, 3:00 PM") would be the
    ///     duplication SkyCard's redesign fixed; what phase 0 is fills this slot instead,
    ///     same as SkyCard's endText.
    ///   - scheduledIfNoPhase: with no phase to describe (an empty phase list), say
    ///     "Scheduled" (Clip, Messages) instead of falling through to the end time
    ///     (detail screen).
    /// G11's line under a finished timer's overtime: "Ended 7:42 PM", with the day
    /// when it wasn't today.
    static func endedText(for payload: TimerPayload, now: Date = Date(), calendar: Calendar = .current) -> String {
        let end = payload.endDate
        let when = calendar.isDate(end, inSameDayAs: now) ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "Ended \(when)")
    }

    static func text(for payload: TimerPayload, done: Bool, pending: Bool, scheduledIfNoPhase: Bool = false) -> String {
        if pending, let sequence = payload.sequence {
            if let phaseText = Sky.pendingFirstPhaseText(sequence) { return phaseText }
            if scheduledIfNoPhase { return String(localized: "Scheduled") }
        }
        if done {
            return String(localized: "Finished \(payload.endDate.formatted(date: .omitted, time: .shortened))")
        }
        if payload.isPaused {
            return String(localized: "Paused")
        }
        if payload.kind == .countdown {
            return TimeFormat.dateDisplay(payload.endDate)
        }
        return String(localized: "ends at \(payload.endDate.formatted(date: .omitted, time: .shortened))")
    }

    /// When a scheduled sequence's last phase ends if nobody changes it: the start plus
    /// every phase of every loop (1.0.14 D4 B). Nil for anything not waiting to start.
    static func pendingRunEnd(of payload: TimerPayload, at now: Date = Date()) -> Date? {
        guard payload.isPending(at: now), let start = payload.scheduledStartDate,
              let sequence = payload.sequence else { return nil }
        let loop = sequence.phases.reduce(0) { $0 + $1.duration }
        return start.addingTimeInterval(loop * Double(max(1, sequence.loopCount)))
    }

    /// "Ends Sat 8:05 PM" under a scheduled sequence: day-aware like the start time above
    /// it, since a fasting plan ends days after it starts and a bare time would mislead.
    static func pendingRunEndText(of payload: TimerPayload, at now: Date = Date()) -> String? {
        pendingRunEnd(of: payload, at: now).map { String(localized: "Ends \(Sky.pendingStartText(for: $0, at: now))") }
    }
}
