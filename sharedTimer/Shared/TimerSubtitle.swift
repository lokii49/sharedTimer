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
            return TimeFormat.targetDate(payload.endDate)
        }
        return String(localized: "ends at \(payload.endDate.formatted(date: .omitted, time: .shortened))")
    }
}
