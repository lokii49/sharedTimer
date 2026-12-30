//
//  TimerModel.swift
//  Shared
//

import Foundation
import SwiftUI

enum TimerShareMode: String, Codable {
    case appCard
    case link
}

enum TimerKind: String, Codable, Identifiable {
    var id: String { rawValue }
    case timer
    case countdown
}

/// One phase of a sequence timer (e.g. Pomodoro's "Work" or "Rest"). `kind` here is
/// cosmetic only — icon/tint for the phase — never date-anchored the way a top-level
/// `TimerPayload.kind == .countdown` is, since a phase re-runs on every loop.
struct SequencePhase: Codable, Hashable {
    var label: String
    var kind: TimerKind
    var duration: TimeInterval
    var alarmEnabled: Bool
    var vibrationEnabled: Bool

    init(label: String, kind: TimerKind = .timer, duration: TimeInterval, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) {
        self.label = label
        self.kind = kind
        self.duration = max(1, duration)
        self.alarmEnabled = alarmEnabled
        self.vibrationEnabled = vibrationEnabled
    }

    // Hand-written so a field added later can default instead of failing the decode:
    // this struct is a decode root for saved templates, and a nested failure also
    // drops the whole TimerPayload (`decodeIfPresent` rethrows). Every new field goes
    // in as `decodeIfPresent` + default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decode(String.self, forKey: .label)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        kind = try container.decodeIfPresent(TimerKind.self, forKey: .kind) ?? .timer
        alarmEnabled = try container.decodeIfPresent(Bool.self, forKey: .alarmEnabled) ?? true
        vibrationEnabled = try container.decodeIfPresent(Bool.self, forKey: .vibrationEnabled) ?? false
    }
}

/// Carried on a sequence-owning `TimerPayload`. `phaseIndex`/`loopIndex` name whichever
/// phase is currently materialized into the payload's top-level fields — see
/// `TimerPayload.advancedSequence(at:)`, the only place these ever change.
struct SequenceInfo: Codable, Hashable {
    var phases: [SequencePhase]
    var loopCount: Int
    var phaseIndex: Int
    var loopIndex: Int

    init(phases: [SequencePhase], loopCount: Int, phaseIndex: Int, loopIndex: Int) {
        self.phases = phases
        self.loopCount = loopCount
        self.phaseIndex = phaseIndex
        self.loopIndex = loopIndex
    }

    // Same rule as SequencePhase: new fields are `decodeIfPresent` + default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phases = try container.decode([SequencePhase].self, forKey: .phases)
        loopCount = try container.decodeIfPresent(Int.self, forKey: .loopCount) ?? 1
        phaseIndex = try container.decodeIfPresent(Int.self, forKey: .phaseIndex) ?? 0
        loopIndex = try container.decodeIfPresent(Int.self, forKey: .loopIndex) ?? 0
    }
}

/// One entry of `TimerPayload.upcomingSequencePhases(limit:)` — a phase boundary
/// AlarmController can arm ahead of time.
struct ScheduledPhase: Equatable {
    /// loopIndex * phases.count + phaseIndex — stable per phase occurrence, used to
    /// derive that occurrence's own AlarmKit alarm id.
    let globalIndex: Int
    let phase: SequencePhase
    let endDate: Date
    /// Last phase of the last loop — its alert offers "Cancel" instead of "Next".
    let isFinal: Bool
}

struct TimerPayload: Codable, Identifiable {
    let id: String
    /// `var`, not `let`: for a sequence-owning payload (`sequence != nil`), this and
    /// `duration`/`kind`/`alarmEnabled`/`vibrationEnabled` below are the "currently
    /// materialized phase" projection — `advancedSequence(at:)` overwrites them in
    /// place at each phase transition so every existing consumer (AlarmController,
    /// NotificationScheduler, LiveActivityController, widgets, SkyCard) keeps reading
    /// "whichever phase is running now" with no sequence-awareness of its own.
    var label: String
    var endDate: Date
    /// Assigning a new length (a phase change, the next anniversary, an edited
    /// countdown) starts a fresh run, so the extends counted for the old one go.
    var duration: TimeInterval { didSet { extraTime = 0 } }
    var pausedRemaining: TimeInterval?
    /// Time added by Extend since this run started. Progress is measured against
    /// `duration + extraTime` (`span`), so an extended timer's ring keeps draining
    /// instead of sitting full until the remaining time drops back under `duration`.
    /// Stored locally and carried in links (`ext`); not in CloudKit (no schema field),
    /// so a remotely extended timer falls back to `duration`.
    var extraTime: TimeInterval = 0
    var kind: TimerKind
    /// When false, finishing raises only a quiet notification (standard sound, no
    /// AlarmKit full-screen ring, no in-app alarm loop) — the compose-sheet "Alarm"
    /// toggle. Defaults true so every pre-toggle timer/link keeps its old behavior.
    var alarmEnabled: Bool
    /// When true, finishing also repeats the device vibration in the foreground
    /// until stopped — the compose-sheet "Vibrate" toggle. Independent of
    /// `alarmEnabled`: it can vibrate with the alarm off, or stay silent with the
    /// alarm on. Defaults true for a newly composed timer, but decodes as false when
    /// absent (old links/stored timers) — see `init(from:)` for why.
    var vibrationEnabled: Bool
    /// Phase definitions and current position, carried in versioned share links/CloudKit.
    /// The Watch intentionally retains only the flattened current-phase mirror.
    var sequence: SequenceInfo?
    /// Non-nil only for a sequence-owning payload created with "Start later" — the
    /// picked start date/time for phase 0. Sequence-only, same as `sequence` itself
    /// (shared through links and CloudKit) — `endDate` is computed at
    /// creation time from this same as any other far-future endDate, so scheduling
    /// (AlarmKit/NotificationScheduler) needs no changes at all: this field is purely
    /// derived display state, never mutated after creation. `isPending(at:)` is the only
    /// thing that reads it. See CLAUDE.md.
    var scheduledStartDate: Date?
    /// When a person last changed this timer (create, pause, resume, extend, repeat,
    /// stop, phase step) — not touched by pure re-derivation (`advancedSequence`).
    /// Carried in share links as `upd` so a re-shared *plain* link can update a copy
    /// the recipient already has, but only when it's actually newer (see
    /// `shouldAdopt(_:)`). nil = unknown (older stored data/links, CloudKit records).
    var updatedAt: Date?
    /// Annual date/time anchor; absent on all older countdowns. Mutually exclusive with sequence.
    var recurrence: AnnualRecurrence?
    /// A countdown that ends in a celebration (message, emoji, effect; maybe each
    /// person's own clock). Countdowns only, never with a sequence. See Celebration.swift.
    var celebration: Celebration?

    init(id: String = UUID().uuidString, label: String, duration: TimeInterval, kind: TimerKind = .timer, alarmEnabled: Bool = true, vibrationEnabled: Bool = true, sequence: SequenceInfo? = nil, scheduledStartDate: Date? = nil, recurrence: AnnualRecurrence? = nil) {
        self.id = id
        self.label = label
        // Clamped like resume, repeat and extend: Siri/Shortcuts take any number of
        // minutes, and an end past the year 9999 made a link no device decodes and a
        // record other devices drop (core F5).
        self.duration = min(duration, Self.longestInterval)
        self.endDate = min(Date().addingTimeInterval(self.duration), Self.latestEnd)
        self.pausedRemaining = nil
        self.kind = kind
        self.alarmEnabled = alarmEnabled
        self.vibrationEnabled = vibrationEnabled
        self.sequence = sequence
        self.scheduledStartDate = scheduledStartDate
        self.recurrence = recurrence
        self.updatedAt = Date()
    }

    init(id: String, label: String, endDate: Date, duration: TimeInterval, pausedRemaining: TimeInterval? = nil, kind: TimerKind = .timer, alarmEnabled: Bool = true, vibrationEnabled: Bool = true, sequence: SequenceInfo? = nil, scheduledStartDate: Date? = nil, updatedAt: Date? = nil, recurrence: AnnualRecurrence? = nil) {
        self.id = id
        self.label = label
        self.endDate = endDate
        self.duration = duration
        self.pausedRemaining = pausedRemaining
        self.kind = kind
        self.alarmEnabled = alarmEnabled
        self.vibrationEnabled = vibrationEnabled
        self.sequence = sequence
        self.scheduledStartDate = scheduledStartDate
        self.updatedAt = updatedAt
        self.recurrence = recurrence
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, endDate, duration, pausedRemaining, extraTime, kind, alarmEnabled, vibrationEnabled, sequence, scheduledStartDate, updatedAt, recurrence, celebration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        endDate = try container.decode(Date.self, forKey: .endDate)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        pausedRemaining = try container.decodeIfPresent(TimeInterval.self, forKey: .pausedRemaining)
        extraTime = max(0, try container.decodeIfPresent(TimeInterval.self, forKey: .extraTime) ?? 0)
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
        // Brand new field, no prior default to preserve — absent simply means "not a sequence."
        sequence = try container.decodeIfPresent(SequenceInfo.self, forKey: .sequence)
        // Brand new field, no prior default to preserve — absent simply means "not pending."
        scheduledStartDate = try container.decodeIfPresent(Date.self, forKey: .scheduledStartDate)
        // Brand new field — absent means "unknown", which never beats a known stamp.
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        recurrence = try container.decodeIfPresent(AnnualRecurrence.self, forKey: .recurrence)
        if let recurrence, (!recurrence.isValid || kind != .countdown || sequence != nil) {
            throw DecodingError.dataCorruptedError(forKey: .recurrence, in: container, debugDescription: "Invalid annual countdown")
        }
        // Lenient: an unreadable or invalid celebration leaves a plain countdown rather
        // than dropping the timer.
        let decoded = (try? container.decodeIfPresent(Celebration.self, forKey: .celebration)) ?? nil
        celebration = decoded.flatMap { $0.isValid && kind == .countdown && sequence == nil ? $0 : nil }
    }

    /// Whether `incoming` (e.g. the snapshot in a re-opened share link) should replace
    /// this stored copy of the same timer: only when it's stamped strictly newer. An
    /// unstamped incoming never wins (an old link must not roll back newer local
    /// state); a stamped incoming beats an unstamped stored copy.
    /// For a share accept: whether this local copy carries a change made *after* the
    /// authoritative record (made while the accept was in flight, which couldn't push).
    /// A 1 s margin, unlike `shouldAdopt`: the link's `upd` keeps full precision while
    /// CloudKit keeps milliseconds, so an unchanged copy read as "newer" by a fraction
    /// of a millisecond and every first accept pushed a spurious "updated".
    func hasChange(newerThan authoritative: TimerPayload) -> Bool {
        guard let stamp = updatedAt else { return false }
        guard let serverStamp = authoritative.updatedAt else { return true }
        return stamp.timeIntervalSince(serverStamp) >= 1
    }

    /// Accepting a share: whether this copy is pushed over the shared timer. Joining
    /// (this phone wasn't on the share): only a change made while the accept was in
    /// flight, a tap it couldn't upload yet — a private copy changed before it loses to
    /// the shared timer everyone sees (owner's call, 1.0.14 Messages #2). Already on the
    /// share (a re-tapped link, the owner opening their own): any newer change, as before
    /// (a push still in flight or made offline).
    func keepsChangeMadeDuringAccept(over authoritative: TimerPayload, acceptStarted: Date, wasOnShare: Bool) -> Bool {
        guard hasChange(newerThan: authoritative), let stamp = updatedAt else { return false }
        return wasOnShare || stamp >= acceptStarted
    }

    func shouldAdopt(_ incoming: TimerPayload) -> Bool {
        guard incoming.id == id, let incomingStamp = incoming.updatedAt else { return false }
        guard let stamp = updatedAt else { return true }
        return incomingStamp > stamp
    }

    var isPaused: Bool {
        pausedRemaining != nil
    }

    /// True until the picked "Start later" moment arrives — pure/date-parameterized so
    /// it stays testable and consistent with the rest of this file. Never true for a
    /// payload created without a scheduled start, and never true again once the start
    /// date has passed (this field is never cleared afterward — see its declaration).
    func isPending(at date: Date = Date()) -> Bool {
        guard let scheduledStartDate else { return false }
        return scheduledStartDate > date
    }

    var remaining: TimeInterval {
        if let pausedRemaining {
            return max(0, pausedRemaining)
        }
        return max(0, endDate.timeIntervalSinceNow)
    }

    var isExpired: Bool {
        !isPaused && remaining <= 0
    }

    /// How long the overtime count-up runs after a timer finishes (1.0.7, D2).
    static let overtimeLimit: TimeInterval = 3600

    /// Time since a finished plain timer/countdown ended, for the "+2:13" overtime
    /// count; nil when it isn't counting — paused, a sequence or yearly countdown (they
    /// move on to their next phase/year), not finished yet, or more than an hour over.
    /// Callers also stop showing it once the finish was acknowledged (Stop).
    func overtime(at date: Date = Date()) -> TimeInterval? {
        guard sequence == nil, recurrence == nil, pausedRemaining == nil else { return nil }
        let over = date.timeIntervalSince(endDate)
        guard over >= 0, over < Self.overtimeLimit else { return nil }
        return over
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
    /// The whole run this progress is measured against: the length plus every extend.
    var span: TimeInterval { duration + extraTime }

    func progress(at date: Date = Date()) -> Double {
        guard span > 0 else { return 0 }
        let currentRemaining = isPaused ? (pausedRemaining ?? 0) : endDate.timeIntervalSince(date)
        return min(1, max(0, currentRemaining / span))
    }

    func paused(at date: Date = Date()) -> TimerPayload {
        guard !isPaused else { return self }
        var copy = self
        copy.pausedRemaining = max(0, endDate.timeIntervalSince(date))
        copy.updatedAt = date
        return copy
    }

    /// The latest end a link (`end`) or a CloudKit record is accepted with: the last
    /// second of the year 9999. `paused` and `dur` are accepted up to `longestInterval`
    /// (~31,700 years), so a resume, repeat or extend clamps to it — otherwise a timer
    /// from such a link got an end its own link, and every other phone, rejected.
    static let latestEnd = Date(timeIntervalSince1970: 253_402_300_799)
    static let longestInterval: TimeInterval = 1_000_000_000_000

    /// `timeZone`: the clock the new end is read on. A floating celebration's paused copy
    /// still names the zone it was paused in (the projection leaves paused copies
    /// alone), and its new end is an instant on this clock, so the zone moves here too
    /// (1.0.16: resumed in another zone, it was read as that zone's wall time, hours off).
    func resumed(at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload {
        guard let pausedRemaining else { return self }
        var copy = stampingCelebrationZone(timeZone)
        copy.endDate = min(date.addingTimeInterval(pausedRemaining), Self.latestEnd)
        copy.pausedRemaining = nil
        copy.updatedAt = date
        return copy
    }

    /// N3 Remove time (owner's pick A, 2026-11-27): takes `interval` off the current run
    /// (a sequence's current phase; never a repeating countdown — see `canShorten`), never to
    /// or past its end — nil then, and the button is disabled, so a tap can't finish the
    /// timer by accident. Not for a pending sequence (it hasn't started). Extends are
    /// eaten first (`extraTime` floors at 0 in `extended`).
    func shortened(by interval: TimeInterval, at date: Date = Date()) -> TimerPayload? {
        guard canShorten(by: interval, at: date) else { return nil }
        return extended(by: -interval)
    }

    func canShorten(by interval: TimeInterval, at date: Date = Date()) -> Bool {
        // Not a repeating countdown: an occurrence ended before its rule time comes back
        // as the next rule date and rings twice (test aRepeatingCountdownOffersNoRemoveTime).
        guard interval > 0, !isPending(at: date), recurrence == nil else { return false }
        return (pausedRemaining ?? endDate.timeIntervalSince(date)) > interval
    }

    func extended(by interval: TimeInterval) -> TimerPayload {
        var copy = self
        if let pausedRemaining = copy.pausedRemaining {
            copy.pausedRemaining = min(max(0, pausedRemaining + interval), Self.longestInterval)
        } else {
            copy.endDate = min(copy.endDate.addingTimeInterval(interval), Self.latestEnd)
        }
        copy.extraTime = max(0, copy.extraTime + interval)
        copy.updatedAt = Date()
        return copy
    }

    /// The Edit sheet's change: rename, flip the Alarm/Vibrate toggles, and (countdowns
    /// only, not while paused) move the target date. Sequences are never edited — their
    /// label/toggles are the current phase's projection — so they come back unchanged.
    /// A target date within 1s of the current `endDate` counts as unchanged, so an edit
    /// that only renames an annual countdown can't re-anchor it from a clamped
    /// occurrence (Feb 29 shown as Feb 28, or a DST-shifted time).
    /// The countdown keeps its original start (`endDate - duration`, never later than
    /// now) and only `duration` grows/shrinks, so the progress ring still means "elapsed
    /// since created".
    /// `repeatFrequency`: nil leaves Repeat alone; `.some(nil)` makes a countdown one-off
    /// (keeping the occurrence it shows); `.some(f)` makes it repeat at `f`.
    func edited(label newLabel: String, alarmEnabled: Bool, vibrationEnabled: Bool,
                targetDate: Date? = nil, repeatFrequency: AnnualRecurrence.Frequency?? = nil,
                at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload {
        guard sequence == nil else { return self }
        // The sheet shows this clock's reading of a floating celebration; its picked
        // target is an instant on this clock.
        var copy = projectedCelebration(in: timeZone)
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { copy.label = trimmed }
        copy.alarmEnabled = alarmEnabled
        copy.vibrationEnabled = vibrationEnabled
        // Compared with this clock's reading (`copy`), the end the sheet showed.
        if kind == .countdown, !isPaused, let targetDate, abs(targetDate.timeIntervalSince(copy.endDate)) >= 1 {
            let shownEnd = copy.endDate
            let start = min(copy.endDate.addingTimeInterval(-copy.span), date)
            var end = max(targetDate, date)
            if let recurrence = copy.recurrence {
                let anchor = recurrence.reanchored(from: copy.endDate, to: targetDate)
                copy.recurrence = anchor
                end = targetDate > date ? targetDate : (anchor.nextDate(after: date) ?? end)
            }
            copy.endDate = end
            copy.duration = max(1, end.timeIntervalSince(start))
            // A new day picked: Next year follows it. A time-only change keeps the day
            // it was set for (a 29 Feb shown as 28 Feb stays the 29th).
            if var celebration = copy.celebration {
                var own = Calendar(identifier: .gregorian)
                own.timeZone = celebration.zone.flatMap(TimeZone.init(identifier:)) ?? timeZone
                if own.dateComponents([.month, .day], from: targetDate) != own.dateComponents([.month, .day], from: shownEnd) || celebration.anchorDay == nil {
                    celebration.anchor(on: targetDate, in: own.timeZone)
                    copy.celebration = celebration
                }
            }
        }
        if kind == .countdown, let change = repeatFrequency, change != copy.recurrence?.frequency {
            if let frequency = change {
                let rule = copy.recurrence?.changingFrequency(to: frequency, shown: copy.endDate)
                    ?? AnnualRecurrence(date: copy.endDate, timeZone: .current, frequency: frequency)
                // Never store a rule that can't be read back: the whole timer would fail
                // to decode and vanish (X1). Keep the repeat as it was instead.
                if rule.isValid {
                    copy.recurrence = rule
                    // Already over, or the new rule comes round sooner (yearly → daily used
                    // to wait for the old date, months away, while saying "Repeats daily"):
                    // the repeat counts to its next occurrence, as a new one would.
                    if !copy.isPaused, let next = rule.nextDate(after: date),
                       copy.endDate <= date || next < copy.endDate.addingTimeInterval(-1) {
                        copy.endDate = next
                        copy.duration = max(1, next.timeIntervalSince(date))
                        copy.extraTime = 0
                    }
                }
            } else {
                copy.recurrence = nil
            }
        }
        copy.updatedAt = date
        return copy
    }

    /// Restart a finished timer/countdown in place — same id, label and original
    /// `duration`, running again from now. Keeps the CloudLink and any shared link valid.
    /// For a sequence-owning payload, restarts the whole sequence at phase 0/loop 0
    /// (never "repeat the phase that happened to be current") — see CLAUDE.md.
    /// `timeZone`: as in `resumed`; a floating celebration's new run, and its yearly
    /// rule's next date, are read on this clock.
    func repeated(at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload {
        var copy = stampingCelebrationZone(timeZone)
        if var seq = copy.sequence, let first = seq.phases.first {
            seq.phaseIndex = 0
            seq.loopIndex = 0
            copy.label = first.label
            copy.kind = first.kind
            copy.duration = first.duration
            copy.alarmEnabled = first.alarmEnabled
            copy.vibrationEnabled = first.vibrationEnabled
            copy.endDate = date.addingTimeInterval(first.duration)
            copy.sequence = seq
        } else if let recurrence = copy.recurrence, let next = recurrence.nextDate(after: date) {
            copy.endDate = next
            copy.duration = max(1, next.timeIntervalSince(date))
        } else {
            copy.endDate = min(date.addingTimeInterval(duration), Self.latestEnd)
        }
        copy.extraTime = 0
        copy.pausedRemaining = nil
        // A repeated payload is running now, by definition -- clear any stale scheduled
        // start so it never reads as pending (belt-and-suspenders: nothing currently
        // calls repeated() on a still-pending payload, but isPending() must never lie
        // about a payload this function just started).
        copy.scheduledStartDate = nil
        copy.updatedAt = date
        return copy
    }

    /// Advances a sequence-owning payload to whatever phase should be current *right
    /// now*, re-derived from scratch each call — never a single "+1 phase" step. This
    /// is what makes correctness independent of how long the app was backgrounded:
    /// reopening after missing several whole phases still lands on the right one.
    /// No-op for a plain (non-sequence) payload, a paused one, or one not yet expired.
    func advancedSequence(at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload {
        // Each person's own clock: this device's reading of the moment first.
        if celebration?.floating == true { return projectedCelebration(in: timeZone).advancedRecurrence(at: date) }
        guard var seq = sequence, !seq.phases.isEmpty else { return advancedRecurrence(at: date) }
        var copy = self
        // Bounded by index (phases.count * loopCount), not by the clock, so a
        // malformed zero/negative-duration phase can never spin this forever.
        for _ in 0..<(seq.phases.count * max(1, seq.loopCount)) {
            // Date-parameterized remaining check, not `copy.remaining` (which always reads
            // the real wall clock) — keeps this function pure/testable against `date`.
            guard !copy.isPaused, copy.endDate.timeIntervalSince(date) <= 0, seq.loopIndex < seq.loopCount else { break }
            seq.phaseIndex += 1
            if seq.phaseIndex >= seq.phases.count {
                seq.phaseIndex = 0
                seq.loopIndex += 1
            }
            guard seq.loopIndex < seq.loopCount else {
                // Sequence exhausted — the top-level fields keep the last-run phase,
                // isExpired forever after. Canonical exhausted shape everywhere:
                // phaseIndex 0, loopIndex == loopCount (global index == total).
                seq.phaseIndex = 0
                seq.loopIndex = seq.loopCount
                copy.sequence = seq
                break
            }
            let next = seq.phases[seq.phaseIndex]
            // Chain off the previous boundary, not `date` — exact regardless of how
            // late this happens to run, and correctly compounds through pause/resume/extend.
            copy.endDate = copy.endDate.addingTimeInterval(next.duration)
            copy.duration = next.duration
            copy.label = next.label
            copy.kind = next.kind
            copy.alarmEnabled = next.alarmEnabled
            copy.vibrationEnabled = next.vibrationEnabled
            copy.sequence = seq
        }
        return copy
    }

    /// A literal one-phase-forward step for an explicit "Next" action (the AlarmKit
    /// alert's secondary button) — deliberately NOT `advancedSequence(at:)`. That
    /// function chains the new phase's `endDate` off the stale *original* boundary, so
    /// it's correct for "re-derive whatever should be current after being away," but
    /// wrong for "the user just tapped Next, start the next phase now": with short
    /// phase durations, any real delay between the alert firing and the tap makes
    /// `advancedSequence` walk through (or exhaust) several phases in one call —
    /// confirmed on device as "Next" looking like it silently ended the sequence.
    /// This instead always lands on exactly the next phase, timed from `date` (the
    /// moment of the tap), regardless of how long the alert sat there first.
    func steppedToNextPhase(at date: Date = Date()) -> TimerPayload {
        guard let seq = sequence, !seq.phases.isEmpty else { return self }
        let next = seq.loopIndex * seq.phases.count + seq.phaseIndex + 1
        return materializingPhase(globalIndex: next, startingAt: date)
    }

    /// Materializes the phase at `globalIndex` (= loopIndex * phases.count + phaseIndex)
    /// into the top-level fields, running from `date` for that phase's full duration.
    /// An index past the last phase of the last loop exhausts the sequence instead
    /// (`loopIndex = loopCount`), leaving every other field untouched — the same
    /// settled state `advancedSequence` ends in. Used by `steppedToNextPhase` and by
    /// `AdvanceSequenceIntent` stepping from the specific phase whose alert was tapped.
    func materializingPhase(globalIndex: Int, startingAt date: Date) -> TimerPayload {
        guard var seq = sequence, !seq.phases.isEmpty else { return self }
        var copy = self
        let count = seq.phases.count
        copy.updatedAt = date
        guard globalIndex < count * seq.loopCount else {
            // Same exhausted shape as advancedSequence.
            seq.phaseIndex = 0
            seq.loopIndex = seq.loopCount
            copy.sequence = seq
            return copy
        }
        let clamped = max(0, globalIndex)
        seq.phaseIndex = clamped % count
        seq.loopIndex = clamped / count
        let next = seq.phases[seq.phaseIndex]
        copy.endDate = date.addingTimeInterval(next.duration)
        // The phase starts running at `date`: a paused copy kept the old phase's time
        // left under the new phase's label (core F14; its one caller cleared it itself).
        copy.pausedRemaining = nil
        copy.duration = next.duration
        copy.label = next.label
        copy.kind = next.kind
        copy.alarmEnabled = next.alarmEnabled
        copy.vibrationEnabled = next.vibrationEnabled
        copy.sequence = seq
        return copy
    }

    /// Position of the currently materialized phase across all loops; nil for a plain
    /// payload. `phases.count * loopCount` (or more) once exhausted.
    var sequenceGlobalIndex: Int? {
        sequence.map { $0.loopIndex * $0.phases.count + $0.phaseIndex }
    }

    /// The currently materialized phase plus up to `limit - 1` following ones, each
    /// with the end date it will have if nothing is paused/extended/stepped — chained
    /// off the current `endDate` exactly the way `advancedSequence(at:)` chains them, so
    /// an alarm pre-armed at one of these dates always matches what the stored payload
    /// later re-derives to. Empty for a plain, paused, or exhausted payload. This is
    /// what `AlarmController` pre-arms so a sequence keeps ringing through phases the
    /// app never got to see (e.g. after the user tapped Stop, not Next, on an alert).
    func upcomingSequencePhases(limit: Int) -> [ScheduledPhase] {
        guard let seq = sequence, !seq.phases.isEmpty, !isPaused, limit > 0,
              seq.loopIndex < seq.loopCount else { return [] }
        let count = seq.phases.count
        let total = count * seq.loopCount
        var index = seq.loopIndex * count + seq.phaseIndex
        var end = endDate
        var result: [ScheduledPhase] = []
        while result.count < limit && index < total {
            let phase = seq.phases[index % count]
            result.append(ScheduledPhase(globalIndex: index, phase: phase, endDate: end, isFinal: index == total - 1))
            index += 1
            if index < total {
                end = end.addingTimeInterval(seq.phases[index % count].duration)
            }
        }
        return result
    }

    /// "Phase 2 of 4 · Loop 1 of 3" — nil for a plain payload, and once the sequence is
    /// fully exhausted (the plain "Finished ..." subtitle already covers that case).
    var sequenceCaption: String? {
        guard let sequence, sequence.loopIndex < sequence.loopCount else { return nil }
        return String(localized: "Phase \(sequence.phaseIndex + 1) of \(sequence.phases.count) · Loop \(sequence.loopIndex + 1) of \(sequence.loopCount)")
    }

    /// Builds a sequence-owning payload (Pomodoro/Intermittent-Fasting style) from a
    /// preset's phase list + loop count. Links and CloudKit preserve the full sequence.
    /// `startDate` in the past (or omitted) means "start now" -- same clamp as `compose`.
    /// The payload's `label` is phase 0's, like every later phase's projection — the
    /// sequence name used to show for phase 0 only, then vanish at the first boundary.
    static func composeSequence(phases: [SequencePhase], loopCount: Int, startDate: Date? = nil) -> TimerPayload {
        precondition(!phases.isEmpty, "a sequence needs at least one phase")
        let first = phases[0]
        let effectiveStart = startDate.flatMap { $0 > Date() ? $0 : nil }
        let seq = SequenceInfo(phases: phases, loopCount: max(1, loopCount), phaseIndex: 0, loopIndex: 0)
        return TimerPayload(
            id: UUID().uuidString, label: first.label,
            endDate: (effectiveStart ?? Date()).addingTimeInterval(first.duration),
            duration: first.duration, kind: first.kind,
            alarmEnabled: first.alarmEnabled, vibrationEnabled: first.vibrationEnabled,
            sequence: seq, scheduledStartDate: effectiveStart, updatedAt: Date()
        )
    }

    /// Builds a payload from compose-sheet inputs shared by every creation surface
    /// (Messages, main app). "Start later" is sequence-only (see `composeSequence`) --
    /// a plain timer/countdown always starts now.
    static func compose(label: String, kind: TimerKind, minutes: Double, targetDate: Date, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) -> TimerPayload {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // In the person's language: it's stored as the label (and shown to whoever they
        // share it with, who sees the sender's word — like the share message).
        let finalLabel = trimmed.isEmpty ? (kind == .timer ? String(localized: "Timer") : String(localized: "Countdown")) : trimmed
        switch kind {
        case .timer:
            return TimerPayload(label: finalLabel, duration: max(1, minutes * 60), kind: .timer, alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        case .countdown:
            return TimerPayload(label: finalLabel, duration: max(1, targetDate.timeIntervalSinceNow), kind: .countdown, alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        }
    }

    func url() -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "mirrornotes.org"
        components.path = "/timer"
        var items = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(endDate.timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: String(duration)),
            URLQueryItem(name: "kind", value: kind.rawValue)
        ]
        if let pausedRemaining {
            items.append(URLQueryItem(name: "paused", value: String(pausedRemaining)))
        }
        // Only emitted when off — absence means "alarm on", so old links stay valid.
        if !alarmEnabled {
            items.append(URLQueryItem(name: "alarm", value: "0"))
        }
        // Unlike `alarm`, always emitted explicitly (not just when off): absence has
        // to unambiguously mean "predates the vibration toggle" so an old link decodes
        // as off (see `from(url:)`) — `alarm`'s on-by-default-when-absent convention is
        // safe because "alarm on" never changed meaning, but "vibration on" started
        // also triggering a full-screen AlarmKit takeover, so a pre-existing link
        // silently inheriting "on" would surprise whoever shared it.
        items.append(URLQueryItem(name: "vib", value: vibrationEnabled ? "1" : "0"))
        // Last-change stamp so a re-shared link can update an existing copy — see
        // `shouldAdopt`. Absent on links from before 1.0.4 (decodes as nil = unknown).
        if extraTime > 0 {
            items.append(URLQueryItem(name: "ext", value: String(extraTime)))
        }
        if let updatedAt {
            items.append(URLQueryItem(name: "upd", value: String(updatedAt.timeIntervalSince1970)))
        }
        if let sequence, let data = TimerSequenceWire.encode(sequence),
           let json = String(data: data, encoding: .utf8) {
            items.append(URLQueryItem(name: "seq", value: json))
            if let scheduledStartDate {
                items.append(URLQueryItem(name: "start", value: String(scheduledStartDate.timeIntervalSince1970)))
            }
        }
        if let recurrence, let data = AnnualRecurrence.encode(recurrence), let json = String(data: data, encoding: .utf8) {
            items.append(URLQueryItem(name: "annual", value: json))
        }
        if let recurrence, let data = AnnualRecurrence.encodeRepeat(recurrence), let json = String(data: data, encoding: .utf8) {
            items.append(URLQueryItem(name: "repeat", value: json))
        }
        if kind == .countdown, sequence == nil, let celebration, let data = Celebration.encode(celebration), let json = String(data: data, encoding: .utf8) {
            items.append(URLQueryItem(name: "cel", value: json))
        }
        components.queryItems = items
        // URLComponents leaves "+" literal in query values, and the web page's
        // URLSearchParams reads a literal "+" as a space ("C++" showed as "C  ").
        // "%2B" decodes back to "+" in both URLComponents and URLSearchParams.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// Caps text from a link at `maxBytes` UTF-8 bytes without splitting a character —
    /// same limit the sequence wire format applies to phase labels, so a hand-built link
    /// can't push a huge label into AlarmKit, ActivityKit (4 KB) or CloudKit.
    static func clampedLabel(_ label: String, maxBytes: Int = 512) -> String {
        guard label.utf8.count > maxBytes else { return label }
        var result = ""
        var used = 0
        for character in label {
            let size = String(character).utf8.count
            guard used + size <= maxBytes else { break }
            result.append(character)
            used += size
        }
        return result
    }

    /// A sequence's top-level label/duration/kind/toggles are the current phase's
    /// projection. A link or record carries both, so take the phase list as the truth
    /// rather than trust the scalars (a hand-edited or pre-1.0.6 link could disagree —
    /// the old phase-0 sequence name, say). An exhausted sequence keeps its scalars:
    /// Cancel deliberately stores a silent snapshot.
    fileprivate func withExtraTime(_ value: TimeInterval) -> TimerPayload {
        var copy = self
        copy.extraTime = value
        return copy
    }

    func alignedToCurrentPhase(at date: Date = Date()) -> TimerPayload {
        if let sequence, sequence.loopIndex >= sequence.loopCount, endDate > date, !isPaused {
            // A finished sequence with an end still ahead (a hand-made link, or Cancel
            // stamped by a device whose clock runs ahead) read as running with time left
            // and no caption; the page already says "Sequence complete" (core F4).
            var copy = self
            copy.endDate = date
            return copy
        }
        guard let sequence, sequence.loopIndex < sequence.loopCount,
              sequence.phases.indices.contains(sequence.phaseIndex) else { return self }
        let phase = sequence.phases[sequence.phaseIndex]
        var copy = self
        copy.label = phase.label
        if copy.duration != phase.duration { copy.duration = phase.duration }
        copy.kind = phase.kind
        copy.alarmEnabled = phase.alarmEnabled
        copy.vibrationEnabled = phase.vibrationEnabled
        return copy
    }

    static func from(url: URL?) -> TimerPayload? {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty, id.utf8.count <= 512,
              let rawLabel = items.first(where: { $0.name == "label" })?.value,
              let endString = items.first(where: { $0.name == "end" })?.value,
              let endInterval = Double(endString), endInterval.isFinite, abs(endInterval) <= 253_402_300_799 else {
            return nil
        }
        let label = clampedLabel(rawLabel)
        let endDate = Date(timeIntervalSince1970: endInterval)
        let durString = items.first(where: { $0.name == "dur" })?.value
        let duration = durString.flatMap(Double.init) ?? max(endDate.timeIntervalSinceNow, 1)
        let pausedRemaining = items.first(where: { $0.name == "paused" })?.value.flatMap(Double.init)
        let kind = items.first(where: { $0.name == "kind" })?.value.flatMap(TimerKind.init(rawValue:)) ?? .timer
        // Absent -> alarm on (old links). Only "0" turns it off.
        let alarmEnabled = items.first(where: { $0.name == "alarm" })?.value != "0"
        // Absent -> vibration off (a link from before the toggle existed): unlike
        // `alarm`, "vibration on" now also means a full-screen AlarmKit takeover, so an
        // old link can't default to it. "1" turns it on; anything else (including "0"
        // or absent) is off.
        let vibrationEnabled = items.first(where: { $0.name == "vib" })?.value == "1"
        guard duration.isFinite, duration > 0, duration <= 1_000_000_000_000,
              pausedRemaining.map({ $0.isFinite && $0 >= 0 && $0 <= 1_000_000_000_000 }) ?? true else { return nil }
        var sequence: SequenceInfo?
        if let item = items.first(where: { $0.name == "seq" }) {
            guard let json = item.value, let decoded = TimerSequenceWire.decode(Data(json.utf8)) else { return nil }
            sequence = decoded
        }
        var recurrence: AnnualRecurrence?
        if let item = items.first(where: { $0.name == "annual" }) {
            guard kind == .countdown, sequence == nil, let json = item.value,
                  let value = AnnualRecurrence.decode(Data(json.utf8)) else { return nil }
            recurrence = value
        }
        if let item = items.first(where: { $0.name == "repeat" }) {
            guard kind == .countdown, sequence == nil, recurrence == nil, let json = item.value,
                  let value = AnnualRecurrence.decodeRepeat(Data(json.utf8)) else { return nil }
            recurrence = value
        }
        // An unreadable celebration leaves a plain countdown (older apps ignore `cel`).
        let celebration = kind == .countdown && sequence == nil
            ? items.first(where: { $0.name == "cel" })?.value.flatMap { Celebration.decode(Data($0.utf8)) } : nil
        var start: Date?
        if sequence != nil, let value = items.first(where: { $0.name == "start" })?.value {
            guard let seconds = Double(value), seconds.isFinite, abs(seconds) <= 253_402_300_799 else { return nil }
            start = Date(timeIntervalSince1970: seconds)
            // A scheduled sequence starts at phase zero, running (not paused).
            // …and ends after it starts: an end before a future start armed phase 0's
            // alarm before the sequence began (core F3; the page and the Worker agree).
            if start! > Date(), (sequence!.loopIndex != 0 || sequence!.phaseIndex != 0 || pausedRemaining != nil || endDate <= start!) { return nil }
        }
        let extraTime = items.first(where: { $0.name == "ext" })?.value.flatMap(Double.init)
            .flatMap { $0.isFinite && $0 >= 0 && $0 <= 1_000_000_000_000 ? $0 : nil } ?? 0
        let updatedAt = items.first(where: { $0.name == "upd" })?.value.flatMap(Double.init).flatMap { $0.isFinite && abs($0) <= 253_402_300_799 ? Date(timeIntervalSince1970: $0) : nil }
        var payload = TimerPayload(id: id, label: label, endDate: endDate, duration: duration, pausedRemaining: pausedRemaining, kind: kind, alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled, sequence: sequence, scheduledStartDate: start, updatedAt: updatedAt, recurrence: recurrence)
        payload.celebration = celebration
        return payload.withExtraTime(extraTime).alignedToCurrentPhase().advancedSequence()
    }
}

// MARK: - Live share links

extension TimerPayload {
    /// `url()` plus the CloudKit share as a `ckshare` item, which the App Clip, the web
    /// page and older apps ignore. Appended to the already-encoded query: re-setting
    /// `queryItems` re-encodes the whole query and undid `url()`'s `+` → `%2B` (a "C++"
    /// label read "C  " on the web).
    func url(liveShare shareURL: URL?) -> URL {
        let base = url()
        guard let shareURL, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard let share = shareURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return base }
        components.percentEncodedQuery = (components.percentEncodedQuery.map { $0 + "&" } ?? "") + "ckshare=" + share
        return components.url ?? base
    }
}

// MARK: - Outside changes

extension TimerPayload {
    /// Whether `stored` carries a change this on-screen copy doesn't — compared with both
    /// projected to the same moment. Projecting only the stored side made a phase or
    /// occurrence boundary look like an outside change in the second before the view's
    /// own tick advanced, so a reload swallowed that phase's alert (Messages, 1.0.9).
    /// CloudKit keeps milliseconds, so times get 1 s.
    func hasOutsideChange(_ stored: TimerPayload, at date: Date = Date()) -> Bool {
        let a = stored.advancedSequence(at: date), b = advancedSequence(at: date)
        return abs(a.endDate.timeIntervalSince(b.endDate)) >= 1 || a.isPaused != b.isPaused || a.label != b.label
            || abs((a.pausedRemaining ?? 0) - (b.pausedRemaining ?? 0)) >= 1 || a.updatedAt != b.updatedAt
            || a.sequence?.phaseIndex != b.sequence?.phaseIndex || a.sequence?.loopIndex != b.sequence?.loopIndex
    }
}

// MARK: - Share text

extension TimerPayload {
    /// The line that goes with a shared link, e.g. "⏱️ Pasta — 8 min timer". Used by the
    /// app's share sheet and the Messages extension's plain-link mode, so both match.
    /// A copy's link carries the whole sequence. `url()` leaves the phases out when they
    /// can't be encoded (past 64 KiB: 64 long names; `/` doubles under JSON escaping), and
    /// a copy then arrives as one plain timer (core F7). Messages asks the same of a
    /// saved template (`SavedSequence.shareablePayload`).
    var linkCarriesWholeSequence: Bool {
        // The encoder's own verdict, not a round trip through `from(url:)`: a paused,
        // pending or finished sequence can fail that decode for other reasons.
        guard let sequence else { return true }
        return TimerSequenceWire.encode(sequence) != nil
    }

    var shareMessage: String {
        "\(kind == .countdown && sequence == nil ? "📅" : "⏱️") \(label) — \(shareSummary)"
    }

    var shareSummary: String {
        if let sequence {
            // English, like the rest of the share text (it goes to other people).
            let phases = sequence.phases.count == 1 ? "1 phase" : "\(sequence.phases.count) phases"
            return "\(phases) · \(sequence.loopCount) \(sequence.loopCount == 1 ? "loop" : "loops")"
        }
        switch kind {
        case .timer:
            // Under a minute, seconds: "0 min timer" was what a 20 s timer shared as.
            return duration < 60 ? "\(max(1, Int(duration.rounded()))) sec timer" : "\(Int((duration / 60).rounded())) min timer"
        case .countdown:
            guard let recurrence else { return "counting down to \(TimeFormat.targetDate(endDate))" }
            let every = switch recurrence.frequency {
            case .daily: "every day"
            case .weekly: "every week"
            case .monthly: "every month"
            case .yearly: "every year"
            }
            return "\(every), next \(TimeFormat.targetDate(endDate))"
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

    /// "23:59:38": the clock within the day, shown under the calendar's "29d" or "4mo 2d"
    /// on the screens that tick each second (timer screen, Messages, App Clip), so a far-out
    /// countdown visibly moves. Nil below `calendarThreshold`, where `display` has seconds.
    static func dayClock(_ interval: TimeInterval) -> String? {
        guard interval >= calendarThreshold else { return nil }
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d:%02d", (total % 86400) / 3600, (total % 3600) / 60, total % 60)
    }

    /// "3d 4h" — a coarse duration for surfaces that refresh on a timeline rather than every
    /// second; never claims a minutes/seconds precision it can't actually keep live.
    static func daysHours(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let days = total / 86400
        let h = (total % 86400) / 3600
        return h > 0 ? String(localized: "\(days)d \(h)h", comment: "Compact days and hours") : String(localized: "\(days)d", comment: "Compact days")
    }

    /// A phase's length: under a day "0d" said nothing (1.0.14, owner's call), so hours,
    /// minutes and seconds in the system's own narrow units ("10m", "1h 30m", "5h"; no new
    /// catalog keys); a day or more keeps "1d 4h". The scheduled-plan line and the
    /// sequence builder's phase rows (UI audit B1: every phase read "0d" there).
    static func phaseLength(_ interval: TimeInterval) -> String {
        interval < 86400
            ? Duration.seconds(max(1, interval.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
            : daysHours(interval)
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
    /// Always Gregorian + POSIX (same as docs/t.html's `formatTargetDate`): a fixed
    /// "yyyy-MM-dd" format on the user's own calendar printed e.g. 2569 under the
    /// Buddhist calendar or a Japanese era year.
    /// "2026-12-30": fixed, for text that goes to other people (share messages, the
    /// Messages bubble caption) and must read the same in every language.
    static func targetDate(_ date: Date) -> String {
        targetDateFormatter.string(from: date)
    }

    /// "30 Dec 2026" in the reader's language: a countdown's date on this phone's own
    /// screens (rows, cards, the Lock Screen card, the compose footer).
    static func dateDisplay(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private static let targetDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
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

    /// A celebration (a countdown underneath) shows sparkles; nil or false keeps the kind's.
    func symbolName(celebration: Bool?) -> String {
        celebration == true ? "sparkles" : symbolName
    }
}

/// Paused state accent — system yellow, distinct from both kind accents.
let pausedColor = Color.yellow
