//
//  TimerModel.swift
//  sharedTimerWatch Watch App
//

import Foundation
import SwiftUI

enum TimerShareMode: String, Codable {
    case appCard
    case link
}

enum TimerKind: String, Codable {
    case timer
    case countdown
}

struct TimerPayload: Codable, Identifiable {
    /// What comes after this run, as the phone projected it (a sequence's next phases,
    /// a repeating countdown's next occurrences): the watch moves on at each end by
    /// itself, where it used to show Done and drop a running timer until the phone app
    /// next ran (audit 2026-12-19, Watch #2). Older phones send none.
    struct Next: Codable, Equatable {
        let label: String
        var endDate: Date
        let duration: TimeInterval
        let kind: TimerKind
    }

    let id: String
    var label: String
    var endDate: Date
    var duration: TimeInterval
    var pausedRemaining: TimeInterval?
    /// Time added by Extend since this run started (phone's `TimerPayload.extraTime`);
    /// progress is measured against `duration + extraTime`.
    var extraTime: TimeInterval = 0
    /// Shared with the phone as view only (phone's `TimerStore.isReadOnly`).
    var readOnly: Bool = false
    /// A repeating countdown (phone's `recurrence != nil`): no Remove time there — on
    /// the phone it would bring the same occurrence back and ring twice.
    var repeats: Bool = false
    var kind: TimerKind
    var next: [Next] = []
    /// When false, finishing raises only a quiet notification (standard sound, no
    /// AlarmKit full-screen ring, no in-app alarm loop) — the compose-sheet "Alarm"
    /// toggle. Defaults true so every pre-toggle timer/link keeps its old behavior.
    let alarmEnabled: Bool
    /// When true, finishing also repeats the device vibration in the foreground
    /// until stopped — the compose-sheet "Vibrate" toggle. Independent of
    /// `alarmEnabled`: it can vibrate with the alarm off, or stay silent with the
    /// alarm on. Defaults true for a newly composed timer, but decodes as false when
    /// absent (old links/stored timers) — see `init(from:)` for why.
    let vibrationEnabled: Bool

    init(id: String = UUID().uuidString, label: String, duration: TimeInterval, kind: TimerKind = .timer, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) {
        self.id = id
        self.label = label
        self.duration = duration
        self.endDate = Date().addingTimeInterval(duration)
        self.pausedRemaining = nil
        self.kind = kind
        self.alarmEnabled = alarmEnabled
        self.vibrationEnabled = vibrationEnabled
    }

    init(id: String, label: String, endDate: Date, duration: TimeInterval, pausedRemaining: TimeInterval? = nil, kind: TimerKind = .timer, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) {
        self.id = id
        self.label = label
        self.endDate = endDate
        self.duration = duration
        self.pausedRemaining = pausedRemaining
        self.kind = kind
        self.alarmEnabled = alarmEnabled
        self.vibrationEnabled = vibrationEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, endDate, duration, pausedRemaining, extraTime, readOnly, repeats, kind, alarmEnabled, vibrationEnabled, next
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        endDate = try container.decode(Date.self, forKey: .endDate)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        pausedRemaining = try container.decodeIfPresent(TimeInterval.self, forKey: .pausedRemaining)
        extraTime = max(0, try container.decodeIfPresent(TimeInterval.self, forKey: .extraTime) ?? 0)
        readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        // Older phones don't send it: not repeating (the phone refuses a bad − anyway).
        repeats = try container.decodeIfPresent(Bool.self, forKey: .repeats) ?? false
        // Older shared links/stored timers predate `kind`; treat them as plain timers.
        kind = try container.decodeIfPresent(TimerKind.self, forKey: .kind) ?? .timer
        // Predates the alarm toggle -> keep the old always-alarm behavior.
        alarmEnabled = try container.decodeIfPresent(Bool.self, forKey: .alarmEnabled) ?? true
        // Predates the vibration toggle -> false, NOT true. Unlike `alarmEnabled`
        // (whose "loud" meaning never changed), `vibrationEnabled` started as a
        // harmless foreground-only buzz and only later started also routing through
        // AlarmKit for a full-screen alert — decoding old data as "on" would silently
        // upgrade an already-quiet stored timer or shared link into a full-screen
        // takeover its creator never asked for.
        vibrationEnabled = try container.decodeIfPresent(Bool.self, forKey: .vibrationEnabled) ?? false
        next = (try? container.decodeIfPresent([Next].self, forKey: .next)) ?? []
    }

    /// The run current at `date`: once this one has ended, the next the phone sent that
    /// hasn't (or the last, finished). Paused and plain timers come back unchanged. Pure.
    func current(at date: Date) -> TimerPayload {
        guard pausedRemaining == nil, endDate <= date, !next.isEmpty else { return self }
        let index = next.firstIndex { $0.endDate > date } ?? next.count - 1
        let run = next[index]
        var copy = self
        copy.label = run.label
        copy.endDate = run.endDate
        copy.duration = run.duration
        copy.kind = run.kind
        copy.extraTime = 0
        copy.next = Array(next[(index + 1)...])
        return copy
    }

    /// Every end ahead: this run's and the ones after it.
    var ends: [Date] { pausedRemaining == nil ? [endDate] + next.map(\.endDate) : [] }

    var isPaused: Bool {
        pausedRemaining != nil
    }

    var remaining: TimeInterval { remaining(at: Date()) }

    /// At a given moment — a TimelineView's `context.date`, which watchOS can render
    /// ahead of time (Always On), unlike `Date()` read while drawing.
    func remaining(at date: Date) -> TimeInterval {
        if let pausedRemaining {
            return max(0, pausedRemaining)
        }
        return max(0, endDate.timeIntervalSince(date))
    }

    var isExpired: Bool { isExpired(at: Date()) }

    func isExpired(at date: Date) -> Bool {
        !isPaused && remaining(at: date) <= 0
    }

    /// True once remaining time has reached zero, whether or not the timer is
    /// currently paused. `isExpired` deliberately stays false while paused — that's
    /// what stops the alarm/notification firing for a timer someone paused on
    /// purpose — but a paused timer at zero should still read as finished in list
    /// grouping and other display contexts, not sit indefinitely as "active/paused".
    var isFinished: Bool {
        remaining <= 0
    }

    /// Fraction of the timer remaining, for progress rings. 1 = just started, 0 = done.
    func progress(at date: Date = Date()) -> Double {
        let span = duration + extraTime
        guard span > 0 else { return 0 }
        let currentRemaining = isPaused ? (pausedRemaining ?? 0) : endDate.timeIntervalSince(date)
        return min(1, max(0, currentRemaining / span))
    }

    func paused(at date: Date = Date()) -> TimerPayload {
        guard !isPaused else { return self }
        var copy = self
        copy.pausedRemaining = max(0, endDate.timeIntervalSince(date))
        return copy
    }

    func resumed(at date: Date = Date()) -> TimerPayload {
        guard let pausedRemaining else { return self }
        var copy = self
        copy.endDate = date.addingTimeInterval(pausedRemaining)
        copy.pausedRemaining = nil
        // A pause tapped here kept the later phases' ends: they move by the pause, as on
        // the phone (a repeating countdown's rule dates don't).
        if !repeats {
            let shift = copy.endDate.timeIntervalSince(endDate)
            copy.next = next.map { run in
                var run = run
                run.endDate = run.endDate.addingTimeInterval(shift)
                return run
            }
        }
        return copy
    }

    /// N3 on the Watch: like the phone's `shortened(by:at:)` — never to or past the end,
    /// never a repeating countdown.
    func canShorten(by interval: TimeInterval, at date: Date = Date()) -> Bool {
        interval > 0 && !repeats && (pausedRemaining ?? endDate.timeIntervalSince(date)) > interval
    }

    func shortened(by interval: TimeInterval, at date: Date = Date()) -> TimerPayload? {
        canShorten(by: interval, at: date) ? extended(by: -interval) : nil
    }

    func extended(by interval: TimeInterval) -> TimerPayload {
        var copy = self
        if let pausedRemaining = copy.pausedRemaining {
            copy.pausedRemaining = max(0, pausedRemaining + interval)
        } else {
            copy.endDate = copy.endDate.addingTimeInterval(interval)
            // A sequence's later phases follow this one, as on the phone; a repeating
            // countdown's later occurrences keep their rule's dates.
            if !repeats {
                copy.next = next.map { run in
                    var run = run
                    run.endDate = run.endDate.addingTimeInterval(interval)
                    return run
                }
            }
        }
        copy.extraTime = max(0, copy.extraTime + interval)
        return copy
    }

    /// Restart a finished timer/countdown in place — same id, label and original
    /// `duration`, running again from now. Keeps the CloudLink and any shared link valid.
    func repeated(at date: Date = Date()) -> TimerPayload {
        var copy = self
        copy.endDate = date.addingTimeInterval(duration)
        copy.pausedRemaining = nil
        copy.extraTime = 0
        return copy
    }

    /// Builds a payload from compose-sheet inputs shared by every creation surface (Messages, main app).
    static func compose(label: String, kind: TimerKind, minutes: Double, targetDate: Date, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) -> TimerPayload {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmed.isEmpty ? (kind == .timer ? "Timer" : "Countdown") : trimmed
        switch kind {
        case .timer:
            return TimerPayload(label: finalLabel, duration: max(1, minutes * 60), kind: .timer, alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        case .countdown:
            return TimerPayload(label: finalLabel, duration: max(1, targetDate.timeIntervalSinceNow), kind: .countdown, alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        }
    }
}

/// Day-aware time formatting shared by every surface that renders a countdown.
enum TimeFormat {
    /// Countdowns at or beyond this range switch from a duration string to a calendar breakdown.
    static let calendarThreshold: TimeInterval = 7 * 86400

    /// "3d 04:12:09" beyond a day, "4:12:09" beyond an hour, else "12:09".
    static func remaining(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let days = total / 86400
        let h = (total % 86400) / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if days > 0 {
            return String(format: String(localized: "%dd %02d:%02d:%02d", comment: "Days, then hours:minutes:seconds"), days, h, m, s)
        }
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// "3d 4h" — a coarse duration for surfaces that refresh on a timeline rather than every
    /// second; never claims a minutes/seconds precision it can't actually keep live.
    static func daysHours(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let days = total / 86400
        let h = (total % 86400) / 3600
        return h > 0 ? String(localized: "\(days)d \(h)h", comment: "Compact days and hours") : String(localized: "\(days)d", comment: "Compact days")
    }

    /// "1y 2mo", "2mo 15d", "21d" — calendar-aware breakdown for far-out countdowns.
    static func calendarBreakdown(_ interval: TimeInterval, at now: Date = Date()) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: now, to: now.addingTimeInterval(max(0, interval)))
        let y = comps.year ?? 0, m = comps.month ?? 0, d = max(comps.day ?? 0, 0)
        if y > 0 { return m > 0 ? String(localized: "\(y)y \(m)mo", comment: "Compact years and months") : String(localized: "\(y)y", comment: "Compact years") }
        if m > 0 { return d > 0 ? String(localized: "\(m)mo \(d)d", comment: "Compact months and days") : String(localized: "\(m)mo", comment: "Compact months") }
        return String(localized: "\(d)d", comment: "Compact days")
    }

    /// Single most significant unit, for ultra-compact slots like the Dynamic Island's compact views.
    static func compactCalendar(_ interval: TimeInterval, at now: Date = Date()) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: now, to: now.addingTimeInterval(max(0, interval)))
        if let y = comps.year, y > 0 { return String(localized: "\(y)y", comment: "Compact years") }
        if let m = comps.month, m > 0 { return String(localized: "\(m)mo", comment: "Compact months") }
        return String(localized: "\(max(comps.day ?? 0, 0))d", comment: "Compact days")
    }

    /// Chooser for surfaces that tick live every second (`TimelineView`, in-app): full precision
    /// under `calendarThreshold`, calendar breakdown beyond it.
    static func display(_ interval: TimeInterval, at now: Date = Date()) -> String {
        interval >= calendarThreshold ? calendarBreakdown(interval, at: now) : remaining(interval)
    }

    /// Chooser for surfaces that only refresh on a timeline or content update (widgets, Live
    /// Activities): never renders a seconds field it can't actually keep live.
    static func snapshot(_ interval: TimeInterval, at now: Date = Date()) -> String {
        interval >= calendarThreshold ? calendarBreakdown(interval, at: now) : daysHours(interval)
    }

    /// Ultra-compact counterpart to `snapshot`, for the Dynamic Island's compact slots.
    static func compactSnapshot(_ interval: TimeInterval, at now: Date = Date()) -> String {
        interval >= calendarThreshold ? compactCalendar(interval, at: now)
            : String(localized: "\(max(0, Int(interval)) / 86400)d", comment: "Compact days")
    }

    /// "2026-08-11" target date, e.g. for countdown rows and share text.
    /// Gregorian + POSIX, same as the phone's TimeFormat.targetDate.
    static func targetDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

extension TimerKind {
    /// System accents, one per kind: orange for timers (the Clock app's color) and red
    /// for date countdowns (the Calendar app's color). System colors adapt to Light/Dark
    /// Mode and accessibility settings on their own.
    var accentColor: Color {
        switch self {
        case .timer: return .orange
        case .countdown: return .red
        }
    }

    var symbolName: String {
        self == .countdown ? "calendar" : "timer"
    }
}

/// Paused state accent — system yellow, distinct from both kind accents.
let pausedColor = Color.yellow
