//
//  sharedTimerTests.swift
//  sharedTimerTests
//
//  Created by Lokesh Pudhari on 09/08/26.
//

import Foundation
import Testing
import CloudKit
@testable import sharedTimer

// .serialized: the TimerStore tests below share one real App Group UserDefaults key
// (TimerStore's suite name isn't injectable) — Swift Testing's default parallel
// execution races two tests writing/reading that key at once otherwise.
@Suite(.serialized)
struct sharedTimerTests {

    @Test func example() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
        // Swift Testing Documentation
        // https://developer.apple.com/documentation/testing
    }

    // MARK: - TimerPayload.isFinished / isExpired (1.0.1 bug fix)

    @Test func pausedAtZeroReadsFinishedButStaysUnexpired() {
        let now = Date()
        let payload = TimerPayload(id: "t1", label: "Pasta", endDate: now, duration: 60)
        let paused = payload.paused(at: now)

        #expect(paused.isPaused)
        #expect(paused.remaining == 0)
        // isFinished drives list categorization: a paused timer at zero should read
        // as finished, not sit in "Active" forever.
        #expect(paused.isFinished == true)
        // isExpired drives the alarm/notification path, which must never fire just
        // because someone paused a timer — that invariant must hold regardless of
        // how close to zero the pause happened.
        #expect(paused.isExpired == false)
    }

    @Test func runningTimerIsNeitherFinishedNorExpired() {
        let payload = TimerPayload(id: "t2", label: "Tea", duration: 300)
        #expect(payload.isFinished == false)
        #expect(payload.isExpired == false)
    }

    @Test func unpausedTimerPastEndDateIsFinishedAndExpired() {
        let payload = TimerPayload(
            id: "t3", label: "Eggs",
            endDate: Date().addingTimeInterval(-5), duration: 1
        )
        #expect(payload.isFinished == true)
        #expect(payload.isExpired == true)
    }

    // MARK: - TimerStore.loadAll resilience (1.0.1 bug fix)

    @Test func loadAllSkipsOnlyTheMalformedEntry() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let originalData = defaults.data(forKey: "sharedTimers")
        defer {
            if let originalData {
                defaults.set(originalData, forKey: "sharedTimers")
            } else {
                defaults.removeObject(forKey: "sharedTimers")
            }
        }

        let good = TimerPayload(id: "good-1", label: "Good", duration: 60)
        let goodData = try JSONEncoder().encode(good)
        let goodDict = try JSONSerialization.jsonObject(with: goodData)
        // Missing every required field bar `id` — guaranteed to fail TimerPayload's decode.
        let badDict: [String: Any] = ["id": "bad-1"]
        let raw = try JSONSerialization.data(withJSONObject: [goodDict, badDict])
        defaults.set(raw, forKey: "sharedTimers")

        let loaded = TimerStore.loadAll()

        #expect(loaded.count == 1)
        #expect(loaded.first?.id == "good-1")
        // The JSONSerialization round-trip is where a Date-as-Double could drift —
        // assert the field that's actually at risk, not just that decoding succeeded.
        #expect(loaded.first?.endDate == good.endDate)

        // A later save must not delete the entry this build can't read.
        TimerStore.save(TimerPayload(id: "good-2", label: "Also good", duration: 60))
        let stored = try #require(defaults.data(forKey: "sharedTimers"))
        let ids = try #require(JSONSerialization.jsonObject(with: stored) as? [[String: Any]]).compactMap { $0["id"] as? String }
        #expect(Set(ids) == ["good-1", "good-2", "bad-1"])
        #expect(TimerStore.loadAll().count == 2)
    }

    @Test func loadAllSkipsAWronglyTypedArrayElement() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let originalData = defaults.data(forKey: "sharedTimers")
        defer {
            if let originalData {
                defaults.set(originalData, forKey: "sharedTimers")
            } else {
                defaults.removeObject(forKey: "sharedTimers")
            }
        }

        let good = TimerPayload(id: "good-2", label: "Good", duration: 60)
        let goodData = try JSONEncoder().encode(good)
        let goodDict = try JSONSerialization.jsonObject(with: goodData)
        // Not an object at all — casting the whole array straight to [[String: Any]]
        // fails on this and used to fall back to wiping every timer.
        let raw = try JSONSerialization.data(withJSONObject: [goodDict, "garbage"])
        defaults.set(raw, forKey: "sharedTimers")

        let loaded = TimerStore.loadAll()

        #expect(loaded.count == 1)
        #expect(loaded.first?.id == "good-2")
    }

    // MARK: - TimerPayload.url() / .from(url:) round-trip

    @Test func urlRoundTripPreservesCoreFields() {
        let now = Date()
        let original = TimerPayload(
            id: "url-1", label: "Pasta", endDate: now, duration: 600,
            kind: .countdown, alarmEnabled: false, vibrationEnabled: true
        )

        let decoded = try? #require(TimerPayload.from(url: original.url()))

        #expect(decoded?.id == original.id)
        #expect(decoded?.label == original.label)
        // `end` is seconds-since-1970 as a string — round-trips through Double, not exact
        // Date equality (sub-millisecond drift is possible), so compare within a tolerance.
        #expect(abs((decoded?.endDate.timeIntervalSince1970 ?? 0) - now.timeIntervalSince1970) < 0.001)
        #expect(decoded?.duration == original.duration)
        #expect(decoded?.kind == .countdown)
        #expect(decoded?.alarmEnabled == false)
        #expect(decoded?.vibrationEnabled == true)
        // A plain timer stays plain; sequence round trips have their own coverage.
        #expect(decoded?.sequence == nil)
        #expect(decoded?.scheduledStartDate == nil)
    }

    @Test func urlAlarmAbsentDecodesTrueVibAbsentDecodesFalse() throws {
        // Simulates a link shared before the alarm/vibration toggles existed: no
        // `alarm` or `vib` query item at all, not even "0"/"1".
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lokii49.github.io"
        components.path = "/sharedTimer/t.html"
        components.queryItems = [
            URLQueryItem(name: "id", value: "old-link"),
            URLQueryItem(name: "label", value: "Legacy"),
            URLQueryItem(name: "end", value: String(Date().timeIntervalSince1970 + 300)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer")
        ]
        let url = try #require(components.url)

        let decoded = try #require(TimerPayload.from(url: url))

        #expect(decoded.alarmEnabled == true)
        #expect(decoded.vibrationEnabled == false)
    }

    @Test func plusInLabelSurvivesTheLinkAndTheWebPage() throws {
        // URLSearchParams (docs/t.html) reads a literal "+" as a space; it must go out as %2B.
        let payload = TimerPayload(label: "C++ 1+1", duration: 60, kind: .timer)
        let url = payload.url()
        #expect(!(url.query ?? "").contains("+"))
        #expect(url.absoluteString.contains("C%2B%2B"))
        #expect(try #require(TimerPayload.from(url: url)).label == "C++ 1+1")
    }

    @Test func oversizedLinkLabelIsClampedOnACharacterBoundary() throws {
        let long = String(repeating: "é", count: 400) // 800 UTF-8 bytes
        let payload = TimerPayload(label: long, duration: 60, kind: .timer)
        let decoded = try #require(TimerPayload.from(url: payload.url()))
        #expect(decoded.label.utf8.count <= 512)
        #expect(decoded.label == String(repeating: "é", count: 256))
        #expect(TimerPayload.clampedLabel("Pasta") == "Pasta")
    }

    @Test func reminderFireDatesFitTheRun() {
        let now = Date()
        let timer = TimerPayload(id: "t", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 600, kind: .timer)
        #expect(TimerReminder.halfway.fireDate(for: timer, at: now) == now.addingTimeInterval(300))
        #expect(TimerReminder.fiveMinutes.fireDate(for: timer, at: now) == now.addingTimeInterval(300))
        #expect(TimerReminder.oneMinute.fireDate(for: timer, at: now) == now.addingTimeInterval(540))
        #expect(TimerReminder.oneDay.fireDate(for: timer, at: now) == nil)  // countdown-only

        let short = TimerPayload(id: "s", label: "Tea", endDate: now.addingTimeInterval(180), duration: 180, kind: .timer)
        #expect(!TimerReminder.fiveMinutes.fits(span: short.span))
        #expect(TimerReminder.fiveMinutes.fireDate(for: short, at: now) == nil)

        let paused = timer.paused(at: now)
        #expect(TimerReminder.oneMinute.fireDate(for: paused, at: now) == nil)
        // Already past: nothing to schedule.
        #expect(TimerReminder.halfway.fireDate(for: timer, at: now.addingTimeInterval(400)) == nil)

        let countdown = TimerPayload(id: "c", label: "Trip", endDate: now.addingTimeInterval(3 * 86_400), duration: 4 * 86_400, kind: .countdown)
        // A calendar day before (B17); in GMT that is always 24 hours.
        var gmt = Calendar(identifier: .gregorian); gmt.timeZone = .gmt
        #expect(TimerReminder.oneDay.fireDate(for: countdown, at: now, calendar: gmt) == now.addingTimeInterval(2 * 86_400))
        #expect(TimerReminder.halfway.fireDate(for: countdown, at: now) == nil)
    }

    @Test func sequenceRecentRoundTripsAndStartsASequence() throws {
        let phases = [SequencePhase(label: "Focus", duration: 1500), SequencePhase(label: "Break", duration: 300)]
        let running = SequenceInfo(phases: phases, loopCount: 4, phaseIndex: 1, loopIndex: 2)
        let recent = RecentTimer(sequence: running, name: "  Pomodoro ")
        #expect(recent.label == "Pomodoro")
        #expect(recent.duration == 1800 * 4)
        #expect(recent.sequence?.phaseIndex == 0 && recent.sequence?.loopIndex == 0)
        #expect(recent.id != RecentTimer(label: "Pomodoro", duration: 7200, alarmEnabled: true, vibrationEnabled: false).id)

        let decoded = try JSONDecoder().decode([RecentTimer].self, from: JSONEncoder().encode([recent]))
        #expect(decoded.first?.sequence == recent.sequence)
        let payload = try #require(decoded.first).payload()
        #expect(payload.sequence?.phases == phases)
        #expect(payload.label == "Focus")

        // A recents list written before 1.0.7 (no sequence key) still decodes.
        let old = Data(#"[{"label":"Pasta","duration":480,"alarmEnabled":true,"vibrationEnabled":false}]"#.utf8)
        #expect(try JSONDecoder().decode([RecentTimer].self, from: old).first?.sequence == nil)
    }

    @Test func overtimeCountsUpForAnHourOnPlainTimersOnly() {
        let now = Date()
        let finished = TimerPayload(id: "o", label: "Pasta", endDate: now.addingTimeInterval(-133), duration: 480, kind: .timer)
        #expect(finished.overtime(at: now).map { Int($0.rounded()) } == 133)
        #expect(Sky.overtimeText(for: finished, at: now, acknowledged: false) == "+2:13")
        #expect(Sky.overtimeText(for: finished, at: now, acknowledged: true) == nil)
        #expect(finished.overtime(at: now.addingTimeInterval(TimerPayload.overtimeLimit)) == nil)

        let running = TimerPayload(id: "r", label: "Run", endDate: now.addingTimeInterval(60), duration: 60, kind: .timer)
        #expect(running.overtime(at: now) == nil)
        let paused = TimerPayload(id: "p", label: "Held", endDate: now.addingTimeInterval(-5), duration: 60, pausedRemaining: 0, kind: .timer)
        #expect(paused.overtime(at: now) == nil)
        let phases = [SequencePhase(label: "Work", duration: 60)]
        let sequence = TimerPayload(id: "s", label: "Work", endDate: now.addingTimeInterval(-5), duration: 60, kind: .timer,
                                    sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 1))
        #expect(sequence.overtime(at: now) == nil)
    }

    @Test func liveActivityIsNotRequestedForAFinishedTimer() {
        let now = Date()
        let finished = TimerPayload(id: "f", label: "Done", endDate: now.addingTimeInterval(-5), duration: 60, kind: .timer)
        let running = TimerPayload(id: "r", label: "Run", endDate: now.addingTimeInterval(60), duration: 60, kind: .timer)
        #expect(!LiveActivityController.shouldRequest(finished, at: now))
        #expect(LiveActivityController.shouldRequest(running, at: now))
    }

    @Test func urlDecodeIgnoresHostAndPath() throws {
        // Links moved from lokii49.github.io/sharedTimer/t.html to mirrornotes.org/timer in
        // 1.0.5; links already sent on the old host must keep decoding identically.
        let payload = TimerPayload(label: "Pasta", duration: 480, kind: .timer)
        #expect(payload.url().absoluteString.hasPrefix("https://mirrornotes.org/timer?"))
        var moved = try #require(URLComponents(url: payload.url(), resolvingAgainstBaseURL: false))
        moved.host = "lokii49.github.io"
        moved.path = "/sharedTimer/t.html"

        let original = try #require(TimerPayload.from(url: payload.url()))
        let decoded = try #require(TimerPayload.from(url: try #require(moved.url)))

        #expect(decoded.id == original.id)
        #expect(decoded.label == original.label)
        #expect(decoded.endDate == original.endDate)
        #expect(decoded.duration == original.duration)
        #expect(decoded.kind == original.kind)
        #expect(decoded.alarmEnabled == original.alarmEnabled)
        #expect(decoded.vibrationEnabled == original.vibrationEnabled)
        #expect(decoded.updatedAt == original.updatedAt)
    }

    @Test func urlAlarmZeroDecodesFalseVibOneDecodesTrue() throws {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lokii49.github.io"
        components.path = "/sharedTimer/t.html"
        components.queryItems = [
            URLQueryItem(name: "id", value: "new-link"),
            URLQueryItem(name: "label", value: "Fresh"),
            URLQueryItem(name: "end", value: String(Date().timeIntervalSince1970 + 300)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "1")
        ]
        let url = try #require(components.url)

        let decoded = try #require(TimerPayload.from(url: url))

        #expect(decoded.alarmEnabled == false)
        #expect(decoded.vibrationEnabled == true)
    }

    // MARK: - TimerPayload JSON back-compat decode

    @Test func jsonDecodeBackCompatsMissingToggleAndSequenceFields() throws {
        // Golden fixture: an old-format stored/synced payload predating `alarmEnabled`,
        // `vibrationEnabled`, `kind`, and `sequence` entirely.
        let json = """
        {"id":"legacy-1","label":"Legacy","endDate":\(Date().timeIntervalSinceReferenceDate + 60),"duration":60}
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        let decoded = try decoder.decode(TimerPayload.self, from: json)

        #expect(decoded.kind == .timer)
        #expect(decoded.alarmEnabled == true)
        #expect(decoded.vibrationEnabled == false)
        #expect(decoded.sequence == nil)
    }

    // MARK: - SavedSequence decode (no back-compat init yet — golden-fixture guard)

    @Test func savedSequenceDecodesCurrentShapeDirectly() throws {
        let original = [
            SavedSequence(
                id: "seq-1", name: "Pomodoro",
                phases: [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Rest", duration: 300)],
                loopCount: 4
            )
        ]
        let data = try JSONEncoder().encode(original)
        // Decoded straight from JSONDecoder, not `SavedSequenceStore.loadAll()` — that
        // swallows any decode error into `[]`, which would hide the exact regression
        // this test exists to catch (see CLAUDE.md on adding fields to SequencePhase).
        let decoded = try JSONDecoder().decode([SavedSequence].self, from: data)

        #expect(decoded == original)
    }

    // MARK: - TimerPayload.advancedSequence(at:) / steppedToNextPhase(at:) / repeated(at:)

    @Test func advancedSequenceCatchesUpAcrossMultiplePhasesAndLoops() {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0)
        // endDate == now: phase 0 (Work) already ended exactly at `now`.
        let payload = TimerPayload(id: "adv-1", label: "Work", endDate: now, duration: 60, kind: .timer, sequence: seq)

        // Backgrounded 100s: Work(60)->Rest(30, ends+90)->Work(loop2, ends+150)->Rest(ends+180).
        // At now+100 the walk stops having just entered loop2's Rest phase (ends at now+120).
        let advanced = payload.advancedSequence(at: now.addingTimeInterval(100))

        #expect(advanced.sequence?.phaseIndex == 1)
        #expect(advanced.sequence?.loopIndex == 1)
        #expect(advanced.label == "Rest")
        #expect(advanced.duration == 30)
        #expect(advanced.endDate == now.addingTimeInterval(120))
    }

    @Test func advancedSequenceSettlesExhaustedAfterFinalLoop() {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0)
        let payload = TimerPayload(id: "adv-2", label: "Work", endDate: now, duration: 60, kind: .timer, sequence: seq)

        // Total sequence length is 180s; asking far beyond that must settle exhausted,
        // not loop or spin — bounded by phases.count * loopCount, not by elapsed time.
        let advanced = payload.advancedSequence(at: now.addingTimeInterval(10_000))

        #expect(advanced.sequence?.loopIndex == 2)
    }

    @Test func steppedToNextPhaseAnchorsToTapTimeNotStaleBoundary() {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0)
        // Stale endDate far in the past -- a real delay between the alert firing and the tap.
        let payload = TimerPayload(id: "step-1", label: "Work", endDate: now.addingTimeInterval(-500), duration: 60, kind: .timer, sequence: seq)

        let tapTime = now
        let stepped = payload.steppedToNextPhase(at: tapTime)

        // Exactly one phase forward, timed from `tapTime` -- not chained off the stale
        // endDate the way advancedSequence(at:) would be.
        #expect(stepped.sequence?.phaseIndex == 1)
        #expect(stepped.sequence?.loopIndex == 0)
        #expect(stepped.label == "Rest")
        #expect(stepped.endDate == tapTime.addingTimeInterval(30))
    }

    @Test func steppedToNextPhaseOnFinalPhaseExhaustsWithoutOverwritingFields() {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        // Already on the final phase of the final loop.
        let seq = SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 1, loopIndex: 0)
        let payload = TimerPayload(id: "step-2", label: "Rest", endDate: now, duration: 30, kind: .timer, sequence: seq)

        let stepped = payload.steppedToNextPhase(at: now.addingTimeInterval(5))

        #expect(stepped.sequence?.loopIndex == 1)
        // No next phase to materialize -- label/duration/endDate stay whatever they were.
        #expect(stepped.label == "Rest")
        #expect(stepped.duration == 30)
    }

    @Test func repeatedResetsSequenceToPhaseZeroLoopZero() {
        let now = Date()
        let phases = [SequencePhase(label: "Work", kind: .timer, duration: 60), SequencePhase(label: "Rest", kind: .timer, duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: 3, phaseIndex: 1, loopIndex: 2)
        let payload = TimerPayload(id: "rep-1", label: "Rest", endDate: now, duration: 30, kind: .timer, sequence: seq)

        let repeated = payload.repeated(at: now)

        #expect(repeated.sequence?.phaseIndex == 0)
        #expect(repeated.sequence?.loopIndex == 0)
        #expect(repeated.label == "Work")
        #expect(repeated.duration == 60)
        #expect(repeated.endDate == now.addingTimeInterval(60))
        #expect(repeated.isPaused == false)
    }

    @Test func repeatedOnPlainPayloadKeepsOriginalDuration() {
        let now = Date()
        let payload = TimerPayload(id: "rep-2", label: "Tea", duration: 300)

        let repeated = payload.repeated(at: now)

        #expect(repeated.sequence == nil)
        #expect(repeated.endDate == now.addingTimeInterval(300))
    }

    // MARK: - TimerStore.persist prune, projected through advancedSequence()

    @Test func persistPrunesAnExhaustedSequenceOlderThan24h() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let originalData = defaults.data(forKey: "sharedTimers")
        defer {
            if let originalData {
                defaults.set(originalData, forKey: "sharedTimers")
            } else {
                defaults.removeObject(forKey: "sharedTimers")
            }
        }

        // Single one-loop phase whose endDate is 25h in the past: advancedSequence()
        // walks it straight to exhausted, and the projected endDate never moves
        // forward -- this must prune same as a plain expired timer would.
        let phases = [SequencePhase(label: "Work", duration: 60)]
        let seq = SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0)
        let stale = TimerPayload(
            id: "prune-exhausted", label: "Work",
            endDate: Date().addingTimeInterval(-90_000), duration: 60, kind: .timer, sequence: seq
        )
        TimerStore.save(stale)

        let loaded = TimerStore.loadAll()
        #expect(loaded.contains { $0.id == "prune-exhausted" } == false)
    }

    @Test func persistKeepsAStaleSequenceStillMidwayThroughLaterPhases() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let originalData = defaults.data(forKey: "sharedTimers")
        defer {
            if let originalData {
                defaults.set(originalData, forKey: "sharedTimers")
            } else {
                defaults.removeObject(forKey: "sharedTimers")
            }
        }

        // Phase 0 already 25h stale, but phase 1 is ~2.3 days long, so the projected
        // endDate lands in the future once advanced -- the raw (unadvanced) endDate
        // alone would wrongly look long-expired and get deleted.
        let phases = [SequencePhase(label: "Work", duration: 1), SequencePhase(label: "Rest", duration: 200_000)]
        let seq = SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0)
        let midway = TimerPayload(
            id: "prune-midway", label: "Work",
            endDate: Date().addingTimeInterval(-90_000), duration: 1, kind: .timer, sequence: seq
        )
        TimerStore.save(midway)

        let loaded = TimerStore.loadAll()
        #expect(loaded.contains { $0.id == "prune-midway" } == true)
    }

    // MARK: - "Start later" (sequence-only: TimerPayload.isPending / composeSequence / repeated)

    @Test func isPendingBoundary() {
        let now = Date()
        let future = TimerPayload(id: "p1", label: "T", endDate: now.addingTimeInterval(100), duration: 100, scheduledStartDate: now.addingTimeInterval(50))
        let past = TimerPayload(id: "p2", label: "T", endDate: now.addingTimeInterval(100), duration: 100, scheduledStartDate: now.addingTimeInterval(-1))
        let none = TimerPayload(id: "p3", label: "T", endDate: now.addingTimeInterval(100), duration: 100)

        #expect(future.isPending(at: now) == true)
        // Exactly at the boundary: no longer pending -- `>` not `>=`, matching
        // `advancedSequence`'s own boundary convention elsewhere in this file.
        #expect(future.isPending(at: now.addingTimeInterval(50)) == false)
        #expect(past.isPending(at: now) == false)
        #expect(none.isPending(at: now) == false)
    }

    @Test func composeSequenceWithFutureStartSetsFirstPhaseEndDateFromStart() {
        let start = Date().addingTimeInterval(1800)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let payload = TimerPayload.composeSequence(phases: phases, loopCount: 2, startDate: start)

        #expect(payload.scheduledStartDate == start)
        #expect(payload.endDate == start.addingTimeInterval(60))
        #expect(payload.sequence?.phaseIndex == 0)
        #expect(payload.sequence?.loopIndex == 0)
    }

    @Test func composeSequenceWithPastStartClampsToStartingNow() {
        let past = Date().addingTimeInterval(-600)
        let phases = [SequencePhase(label: "Work", duration: 60)]
        let payload = TimerPayload.composeSequence(phases: phases, loopCount: 1, startDate: past)

        // A start at/before now means "start now" -- never a payload whose own
        // scheduled start already lies in the past. Same clamp `compose` used to have
        // when it also took a startDate, now sequence-only.
        #expect(payload.scheduledStartDate == nil)
        #expect(payload.isPending() == false)
    }

    @Test func repeatedOnAPendingSequenceStartsItNow() {
        // "Start Now" (ContentView.startEarly) reuses repeated(at:) rather than a new
        // model function -- a pending sequence is already at phase 0/loop 0, so
        // resetting to phase 0/loop 0 with a fresh endDate/no scheduledStartDate is
        // exactly "start now."
        let now = Date()
        let start = now.addingTimeInterval(3600)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let pending = TimerPayload.composeSequence(phases: phases, loopCount: 2, startDate: start)
        #expect(pending.isPending(at: now) == true)

        let started = pending.repeated(at: now)

        #expect(started.isPending(at: now) == false)
        #expect(started.scheduledStartDate == nil)
        #expect(started.endDate == now.addingTimeInterval(60))
        #expect(started.sequence?.phaseIndex == 0)
        #expect(started.sequence?.loopIndex == 0)
    }

    @Test func repeatedClearsScheduledStartDate() {
        let now = Date()
        let payload = TimerPayload(id: "rep-3", label: "T", endDate: now, duration: 60, scheduledStartDate: now.addingTimeInterval(500))

        let repeated = payload.repeated(at: now)

        #expect(repeated.scheduledStartDate == nil)
        #expect(repeated.isPending(at: now) == false)
    }

    @Test func jsonRoundTripPreservesScheduledStartDate() throws {
        // scheduledStartDate is main-app-only local state: TimerStore's plain JSON
        // persistence is the only thing that still needs to carry it (never url()/
        // CloudKit -- see composeSequenceWithFutureStartSetsFirstPhaseEndDateFromStart's
        // sibling tests above and CLAUDE.md).
        let now = Date()
        let original = TimerPayload(id: "seq-persist-1", label: "Pomodoro", endDate: now.addingTimeInterval(60), duration: 60, scheduledStartDate: now.addingTimeInterval(1800))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        let decoded = try decoder.decode(TimerPayload.self, from: encoder.encode(original))

        #expect(decoded.scheduledStartDate == original.scheduledStartDate)
        #expect(decoded.isPending(at: now) == true)
    }

    @Test func jsonDecodeBackCompatsMissingScheduledStartDate() throws {
        let json = """
        {"id":"legacy-2","label":"Legacy","endDate":\(Date().timeIntervalSinceReferenceDate + 60),"duration":60}
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        let decoded = try decoder.decode(TimerPayload.self, from: json)

        #expect(decoded.scheduledStartDate == nil)
        #expect(decoded.isPending() == false)
    }

    // MARK: - TimerStore AlarmKit-armed registry (1.0.4, Messages/Clip double-arm fix)

    @Test func alarmKitArmedRegistrySetsClearsAndIsClearedByDelete() {
        let id = "armed-registry-\(UUID().uuidString)"
        defer { TimerStore.setAlarmKitArmed(id: id, false) }

        #expect(TimerStore.isAlarmKitArmed(id: id) == false)
        TimerStore.setAlarmKitArmed(id: id, true)
        #expect(TimerStore.isAlarmKitArmed(id: id) == true)
        TimerStore.setAlarmKitArmed(id: id, false)
        #expect(TimerStore.isAlarmKitArmed(id: id) == false)

        // Deleting a timer must drop it too, or an extension opening a re-shared link
        // with the same id would wrongly skip arming its own alert.
        TimerStore.setAlarmKitArmed(id: id, true)
        TimerStore.delete(id: id)
        #expect(TimerStore.isAlarmKitArmed(id: id) == false)
    }

    // MARK: - Sequence pre-armed window (1.0.4, Stop-stalls-sequence fix)

    private func pomodoro(loops: Int, phaseIndex: Int = 0, loopIndex: Int = 0, endDate: Date) -> TimerPayload {
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: loops, phaseIndex: phaseIndex, loopIndex: loopIndex)
        let current = phases[phaseIndex]
        return TimerPayload(id: "win-\(UUID().uuidString)", label: current.label, endDate: endDate, duration: current.duration, kind: .timer, sequence: seq)
    }

    @Test func upcomingPhaseEndDatesMatchAdvancedSequenceChain() {
        let now = Date()
        let payload = pomodoro(loops: 3, endDate: now.addingTimeInterval(60))
        let window = payload.upcomingSequencePhases(limit: 8)

        // Pre-armed alarm dates must equal what the stored payload later re-derives to,
        // or the no-rearm foreground advance would drift from what AlarmKit rings at.
        var derived = payload
        for occurrence in window {
            #expect(derived.endDate == occurrence.endDate)
            #expect(derived.sequenceGlobalIndex == occurrence.globalIndex)
            derived = derived.advancedSequence(at: occurrence.endDate.addingTimeInterval(0.5))
        }
    }

    @Test func upcomingPhasesRespectsLimitWrapsLoopsAndFlagsOnlyTheLastAsFinal() {
        let now = Date()
        let payload = pomodoro(loops: 2, phaseIndex: 1, loopIndex: 0, endDate: now.addingTimeInterval(30))

        let window = payload.upcomingSequencePhases(limit: 8)
        // Rest(loop0), Work(loop1), Rest(loop1) — only 3 occurrences left of 4.
        #expect(window.map(\.globalIndex) == [1, 2, 3])
        #expect(window.map(\.phase.label) == ["Rest", "Work", "Rest"])
        #expect(window.map(\.isFinal) == [false, false, true])
        #expect(window.map(\.endDate) == [now.addingTimeInterval(30), now.addingTimeInterval(90), now.addingTimeInterval(120)])

        #expect(payload.upcomingSequencePhases(limit: 2).count == 2)
    }

    @Test func upcomingPhasesIsEmptyWhenPausedExhaustedOrPlain() {
        let now = Date()
        let running = pomodoro(loops: 2, endDate: now.addingTimeInterval(60))
        #expect(running.paused(at: now).upcomingSequencePhases(limit: 8).isEmpty)

        var exhausted = running
        exhausted.sequence?.loopIndex = 2
        #expect(exhausted.upcomingSequencePhases(limit: 8).isEmpty)

        #expect(TimerPayload(label: "Plain", duration: 60).upcomingSequencePhases(limit: 8).isEmpty)
    }

    @Test func materializingPhaseSkipsAheadAndExhaustsLikeSteppedToNextPhase() {
        let now = Date()
        let payload = pomodoro(loops: 2, endDate: now)

        // "Next" tapped on phase occurrence 1's pre-armed alert while the stored payload
        // still sits on occurrence 0 (user had tapped Stop on it) -> start occurrence 2.
        let skipped = payload.materializingPhase(globalIndex: 2, startingAt: now)
        #expect(skipped.sequence?.phaseIndex == 0)
        #expect(skipped.sequence?.loopIndex == 1)
        #expect(skipped.label == "Work")
        #expect(skipped.endDate == now.addingTimeInterval(60))

        let onFinal = pomodoro(loops: 1, phaseIndex: 1, endDate: now)
        let pastEnd = onFinal.materializingPhase(globalIndex: 2, startingAt: now.addingTimeInterval(5))
        let stepped = onFinal.steppedToNextPhase(at: now.addingTimeInterval(5))
        #expect(pastEnd.sequence == stepped.sequence)
        #expect(pastEnd.label == stepped.label)
        #expect(pastEnd.endDate == stepped.endDate)
    }

    @Test func phaseAlarmIDsAreStableAndDistinct() {
        let timerID = UUID().uuidString
        let ids = (0..<16).map { AlarmController.phaseAlarmID(timerID: timerID, globalIndex: $0) }
        #expect(Set(ids).count == 16)
        #expect(ids == (0..<16).map { AlarmController.phaseAlarmID(timerID: timerID, globalIndex: $0) })
        // Never collides with the legacy single-id alarm (the timer's own UUID).
        #expect(!ids.contains(UUID(uuidString: timerID)!))
        #expect(AlarmController.phaseAlarmID(timerID: "other", globalIndex: 0) != ids[0])
    }

    // MARK: - CloudLinkStore left-share tombstones (1.0.4, deleted shared timer reappearing)

    @Test func leftShareMarkIsSetAndClearedOnRejoin() {
        let id = "left-\(UUID().uuidString)"
        defer { CloudLinkStore.clearLeft(timerID: id) }

        #expect(CloudLinkStore.hasLeft(timerID: id) == false)
        CloudLinkStore.markLeft(timerID: id)
        #expect(CloudLinkStore.hasLeft(timerID: id))
        CloudLinkStore.markLeft(timerID: id)  // idempotent
        CloudLinkStore.clearLeft(timerID: id)
        #expect(CloudLinkStore.hasLeft(timerID: id) == false)
    }

    // MARK: - RecentTimersStore (1.0.4 quick start)

    @Test func recentsDedupeMoveToFrontCapAndSkipCountdownsAndSequences() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let original = defaults.data(forKey: "recentTimers")
        defer {
            if let original { defaults.set(original, forKey: "recentTimers") } else { defaults.removeObject(forKey: "recentTimers") }
        }
        defaults.removeObject(forKey: "recentTimers")

        for i in 1...8 {
            RecentTimersStore.record(TimerPayload.compose(label: "T\(i)", kind: .timer, minutes: Double(i), targetDate: Date()))
        }
        #expect(RecentTimersStore.all().map(\.label) == ["T8", "T7", "T6", "T5", "T4", "T3"])

        // Same label + length again moves to the front instead of duplicating.
        RecentTimersStore.record(TimerPayload.compose(label: "T5", kind: .timer, minutes: 5, targetDate: Date(), alarmEnabled: false))
        #expect(RecentTimersStore.all().map(\.label) == ["T5", "T8", "T7", "T6", "T4", "T3"])
        #expect(RecentTimersStore.all().first?.alarmEnabled == false)

        RecentTimersStore.record(TimerPayload.compose(label: "Trip", kind: .countdown, minutes: 0, targetDate: Date().addingTimeInterval(86400)))
        RecentTimersStore.record(TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60)], loopCount: 1))
        #expect(RecentTimersStore.all().first?.label == "T5")

        RecentTimersStore.remove(id: "T5|300")
        #expect(RecentTimersStore.all().first?.label == "T8")
    }

    @Test func recentLengthTextAndLenientDecode() throws {
        #expect(RecentTimer.lengthText(8 * 60) == "8m")
        #expect(RecentTimer.lengthText(90 * 60) == "1h 30m")
        #expect(RecentTimer.lengthText(45) == "45s")
        #expect(RecentTimer.lengthText(3600) == "1h")

        // Missing toggles (an older/newer schema) must not drop the entry.
        let json = #"[{"label":"Tea","duration":180}]"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode([RecentTimer].self, from: json)
        #expect(decoded.first?.title == "Tea 3m")
        #expect(decoded.first?.payload().duration == 180)
    }

    @Test func recentsSeedOnceFromStoredTimersNewestFirst() throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let original = defaults.data(forKey: "recentTimers")
        let originalSeeded = defaults.object(forKey: "recentTimersSeeded")
        defer {
            if let original { defaults.set(original, forKey: "recentTimers") } else { defaults.removeObject(forKey: "recentTimers") }
            defaults.set(originalSeeded, forKey: "recentTimersSeeded")
        }
        defaults.removeObject(forKey: "recentTimers")
        defaults.removeObject(forKey: "recentTimersSeeded")

        let now = Date()
        let older = TimerPayload(id: "s1", label: "Tea", endDate: now.addingTimeInterval(-600), duration: 180)
        let newer = TimerPayload(id: "s2", label: "Pasta", endDate: now.addingTimeInterval(300), duration: 480)
        let countdown = TimerPayload(id: "s3", label: "Trip", endDate: now.addingTimeInterval(86400), duration: 86400, kind: .countdown)
        RecentTimersStore.seedIfNeeded(from: [older, countdown, newer])
        #expect(RecentTimersStore.all().map(\.label) == ["Pasta", "Tea"])

        // Only once: clearing the list afterwards must not re-seed it.
        RecentTimersStore.remove(id: "Pasta|480")
        RecentTimersStore.remove(id: "Tea|180")
        RecentTimersStore.seedIfNeeded(from: [older, newer])
        #expect(RecentTimersStore.all().isEmpty)
    }

    // MARK: - TimeFormat.targetDate (1.0.4, wrong year on non-Gregorian calendars)

    @Test func targetDateIsGregorianWhateverTheUserCalendar() {
        var components = DateComponents()
        components.year = 2026; components.month = 10; components.day = 7; components.hour = 12
        let date = Calendar(identifier: .gregorian).date(from: components)!
        // The formatter is pinned, so the device calendar can't leak in; assert the
        // exact output a Buddhist/Japanese-calendar device would previously have broken.
        #expect(TimeFormat.targetDate(date) == "2026-10-07")
    }

    // MARK: - updatedAt / re-shared links (1.0.4)

    @Test func updatedAtRoundTripsThroughLinkAndOldLinksDecodeUnknown() {
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = TimerPayload(id: "upd-1", label: "Pasta", endDate: stamp.addingTimeInterval(480), duration: 480, updatedAt: stamp)
        let decoded = TimerPayload.from(url: payload.url())
        #expect(decoded?.updatedAt == stamp)

        // A pre-1.0.4 link has no `upd`.
        var components = URLComponents(url: payload.url(), resolvingAgainstBaseURL: false)!
        components.queryItems?.removeAll { $0.name == "upd" }
        #expect(TimerPayload.from(url: components.url)?.updatedAt == nil)
    }

    @Test func shouldAdoptOnlyStrictlyNewerStampedSnapshots() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let stored = TimerPayload(id: "a", label: "Pasta", endDate: t0.addingTimeInterval(480), duration: 480, updatedAt: t0)
        let newer = TimerPayload(id: "a", label: "Pasta", endDate: t0.addingTimeInterval(540), duration: 480, updatedAt: t0.addingTimeInterval(60))
        let older = TimerPayload(id: "a", label: "Pasta", endDate: t0.addingTimeInterval(420), duration: 480, updatedAt: t0.addingTimeInterval(-60))
        let unstamped = TimerPayload(id: "a", label: "Pasta", endDate: t0.addingTimeInterval(999), duration: 480)
        let otherID = TimerPayload(id: "b", label: "Pasta", endDate: t0, duration: 480, updatedAt: t0.addingTimeInterval(600))

        #expect(stored.shouldAdopt(newer))
        #expect(!stored.shouldAdopt(older))
        #expect(!stored.shouldAdopt(stored))
        #expect(!stored.shouldAdopt(unstamped))          // an old link never rolls state back
        #expect(unstamped.shouldAdopt(newer))            // stamped beats unknown
        #expect(!stored.shouldAdopt(otherID))
    }

    @Test func userMutationsStampUpdatedAtButRederivationDoesNot() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let base = TimerPayload(id: "m", label: "Tea", endDate: t0.addingTimeInterval(180), duration: 180, updatedAt: t0)
        let t1 = t0.addingTimeInterval(30)
        #expect(base.paused(at: t1).updatedAt == t1)
        #expect(base.paused(at: t1).resumed(at: t1.addingTimeInterval(5)).updatedAt == t1.addingTimeInterval(5))
        #expect(base.repeated(at: t1).updatedAt == t1)
        let beforeExtend = Date()  // extended(by:) has no date parameter — stamps "now"
        #expect((base.extended(by: 60).updatedAt ?? .distantPast) >= beforeExtend)

        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = TimerPayload(id: "s", label: "Work", endDate: t0, duration: 60, sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0), updatedAt: t0)
        #expect(seq.advancedSequence(at: t1).updatedAt == t0)
        #expect(seq.steppedToNextPhase(at: t1).updatedAt == t1)
    }

    // MARK: - Siri timer selection and mutation safety

    @Test func siriMissingSelectionReportsDeletedTimer() {
        #expect(throws: TimerIntentError.timerNotFound) {
            try TimerIntentActions.snapshot(nil)
        }
        #expect(throws: TimerIntentError.timerNotFound) {
            try TimerIntentActions.updated(nil, mutation: .pause)
        }
    }

    @Test func siriScheduledSequenceCanBeReadButNotChanged() throws {
        let now = Date()
        let pending = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60)], loopCount: 1, startDate: now.addingTimeInterval(120))
        let current = try TimerIntentActions.snapshot(pending, at: now)
        #expect(current.status == .scheduled)
        #expect(current.seconds == 180)
        for mutation in [TimerIntentActions.Mutation.pause, .resume, .extend(minutes: 1)] {
            #expect(throws: TimerIntentError.timerScheduled) {
                try TimerIntentActions.updated(pending, mutation: mutation, at: now)
            }
        }
    }

    @Test func siriFinishedTimersCannotBeRevivedByMutation() throws {
        let now = Date()
        let finished = TimerPayload(id: "finished", label: "Done", endDate: now.addingTimeInterval(-10), duration: 60)
        for payload in [finished, finished.paused(at: now)] {
            let current = try TimerIntentActions.snapshot(payload, at: now)
            #expect(current.status == .finished)
            #expect(current.seconds == 0)
            for mutation in [TimerIntentActions.Mutation.pause, .resume, .extend(minutes: 1)] {
                #expect(throws: TimerIntentError.timerFinished) {
                    try TimerIntentActions.updated(payload, mutation: mutation, at: now)
                }
            }
        }
    }

    @Test func siriPauseAndResumeAreIdempotent() throws {
        let now = Date()
        let running = TimerPayload(id: "pasta", label: "Pasta", endDate: now.addingTimeInterval(90), duration: 120)
        let paused = try TimerIntentActions.updated(running, mutation: .pause, at: now)
        let pausedAgain = try TimerIntentActions.updated(paused, mutation: .pause, at: now.addingTimeInterval(30))
        #expect(pausedAgain.pausedRemaining == 90)
        #expect(pausedAgain.updatedAt == paused.updatedAt)
        let resumed = try TimerIntentActions.updated(pausedAgain, mutation: .resume, at: now.addingTimeInterval(30))
        let resumedAgain = try TimerIntentActions.updated(resumed, mutation: .resume, at: now.addingTimeInterval(40))
        #expect(resumed.endDate == now.addingTimeInterval(120))
        #expect(resumedAgain.endDate == resumed.endDate)
        #expect(resumedAgain.updatedAt == resumed.updatedAt)
    }

    @Test func siriExtendPreservesPauseAndSupportsFractionalMinutes() throws {
        let now = Date()
        let running = TimerPayload(id: "extend", label: "Tea", endDate: now.addingTimeInterval(90), duration: 120)
        let extended = try TimerIntentActions.updated(running, mutation: .extend(minutes: 1.5), at: now)
        #expect(extended.endDate == now.addingTimeInterval(180))
        #expect(extended.duration == running.duration)
        #expect(extended.updatedAt == now)
        let paused = running.paused(at: now)
        let longerPause = try TimerIntentActions.updated(paused, mutation: .extend(minutes: 0.5), at: now.addingTimeInterval(300))
        #expect(longerPause.isPaused)
        #expect(longerPause.pausedRemaining == 120)
        #expect(longerPause.endDate == paused.endDate)
        let current = try TimerIntentActions.snapshot(longerPause, at: now.addingTimeInterval(300))
        #expect(current.status == .paused)
        #expect(current.seconds == 120)
    }

    @Test func siriExtendRejectsInvalidAndOverflowingDurations() {
        let running = TimerPayload(label: "Tea", duration: 300)
        for minutes in [0, -1, Double.nan, Double.infinity, -Double.infinity, Double.greatestFiniteMagnitude] {
            #expect(throws: TimerIntentError.nonPositiveMinutes) {
                try TimerIntentActions.updated(running, mutation: .extend(minutes: minutes))
            }
        }
    }

    @Test func siriActsOnCurrentSequencePhaseAfterBackgrounding() throws {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0)
        let stale = TimerPayload(id: "sequence", label: "Work", endDate: now.addingTimeInterval(-10), duration: 60, sequence: seq)
        let current = try TimerIntentActions.snapshot(stale, at: now)
        #expect(current.status == .running)
        #expect(current.payload.label == "Rest")
        #expect(current.seconds == 20)
        let paused = try TimerIntentActions.updated(stale, mutation: .pause, at: now)
        #expect(paused.label == "Rest")
        #expect(paused.sequence?.phaseIndex == 1)
        #expect(paused.pausedRemaining == 20)
        let extended = try TimerIntentActions.updated(stale, mutation: .extend(minutes: 1), at: now)
        #expect(extended.sequence?.phaseIndex == 1)
        #expect(extended.endDate == now.addingTimeInterval(80))
        let exhausted = try TimerIntentActions.snapshot(stale, at: now.addingTimeInterval(1000))
        #expect(exhausted.status == .finished)
    }

    @Test func siriNameSearchPreservesDuplicateNamesAndPrefersExactMatches() {
        let choices = [TimerChoice(id: "a", label: "Café"), TimerChoice(id: "b", label: "Cafe"), TimerChoice(id: "c", label: "Cafe break")]
        #expect(TimerChoiceQuery.matches(" CAFE ", in: choices).map(\.id) == ["a", "b"])
        #expect(TimerChoiceQuery.matches("break", in: choices).map(\.id) == ["c"])
        #expect(TimerChoiceQuery.matches("missing", in: choices).isEmpty)
        #expect(TimerChoiceQuery.matches(" ", in: choices) == choices)
    }

    @Test func siriSuggestionsCatchUpSequencesAndExcludeFinishedIncludingPausedZero() {
        let now = Date()
        let finished = TimerPayload(id: "finished", label: "Done", endDate: now.addingTimeInterval(-1), duration: 60)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let stale = TimerPayload(id: "sequence", label: "Work", endDate: now.addingTimeInterval(-10), duration: 60, sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0))
        let paused = TimerPayload(id: "paused", label: "Tea", endDate: now.addingTimeInterval(-300), duration: 120, pausedRemaining: 90)
        let choices = TimerChoiceQuery.choices(from: [finished, finished.paused(at: now), stale, paused], at: now)
        // Soonest finish first (audit C10): Rest has 20 s left, Tea 90 s.
        #expect(choices.map(\.id) == ["sequence", "paused"])
        #expect(choices.first?.label == "Rest")
    }

    @Test func siriEntityLookupKeepsFinishedWidgetSelectionAndUsesCurrentNames() async throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let original = defaults.data(forKey: "sharedTimers")
        defer {
            if let original { defaults.set(original, forKey: "sharedTimers") }
            else { defaults.removeObject(forKey: "sharedTimers") }
        }
        let now = Date()
        let finished = TimerPayload(id: "done", label: "Renamed", endDate: now.addingTimeInterval(-30), duration: 60)
        defaults.set(try JSONEncoder().encode([finished]), forKey: "sharedTimers")
        let resolved = try await TimerChoiceQuery().entities(for: ["deleted", "done"])
        #expect(resolved == [TimerChoice(id: "done", label: "Renamed")])
        let suggestions = try await TimerChoiceQuery().suggestedEntities()
        #expect(suggestions.isEmpty)
    }

    @Test func siriCancelledSequenceStaysFinishedBeforeItsOldEndDate() throws {
        let now = Date()
        let phases = [SequencePhase(label: "Work", duration: 60)]
        let cancelled = TimerPayload(id: "cancelled", label: "Work", endDate: now.addingTimeInterval(60), duration: 60, sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 1))
        let current = try TimerIntentActions.snapshot(cancelled, at: now)
        #expect(current.status == .finished)
        #expect(current.seconds == 0)
        #expect(TimerChoiceQuery.choices(from: [cancelled], at: now).isEmpty)
        #expect(throws: TimerIntentError.timerFinished) {
            try TimerIntentActions.updated(cancelled, mutation: .resume, at: now)
        }
    }

    @Test func finishAcknowledgementSurvivesSavesThatLeaveTheFinishInPlace() {
        let now = Date()
        let stopped = TimerPayload(id: "ack", label: "Pasta", endDate: now, duration: 60)
        // A CloudKit echo of this device's own Stop, rounded to the millisecond.
        var echo = stopped
        echo.endDate = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1000).rounded() / 1000)
        #expect(!TimerStore.finishMoved(from: stopped, to: echo))
        var renamed = stopped
        renamed.label = "Spaghetti"
        #expect(!TimerStore.finishMoved(from: stopped, to: renamed))
        #expect(TimerStore.finishMoved(from: stopped, to: stopped.extended(by: 60)))
        #expect(TimerStore.finishMoved(from: stopped, to: stopped.repeated(at: now)))
        #expect(TimerStore.finishMoved(from: nil, to: stopped))
    }

    /// The live link Messages and the app's share sheet send: still a valid timer link,
    /// the exact share URL back out of `ckshare` (fragment included), and `url()`'s `%2B`
    /// kept — re-setting `queryItems` used to turn it back into `+`.
    @Test func liveShareLinkKeepsTheShareAndTheEncoding() throws {
        let payload = TimerPayload(label: "C++ & tea", duration: 300)
        let share = try #require(URL(string: "https://www.icloud.com/share/0AbC_dEf#Timer+test"))
        let live = payload.url(liveShare: share)
        let decoded = try #require(TimerPayload.from(url: live))
        #expect(decoded.id == payload.id && decoded.label == "C++ & tea")
        let item = URLComponents(url: live, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ckshare" }
        #expect(item?.value == share.absoluteString)
        #expect(live.absoluteString.contains("C%2B%2B"))
        #expect(payload.url(liveShare: nil) == payload.url())
    }

    @Test func backgroundRefreshKeepsAskingPastAPhaseBoundary() {
        let now = Date()
        // Phase 0 ended 30 s ago; the stored copy reads finished, the sequence isn't.
        var sequence = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 60)], loopCount: 4)
        sequence.endDate = now.addingTimeInterval(-30)
        #expect(sequence.isFinished)
        #expect(BackgroundRefresh.wantsRuns(for: [sequence], at: now))
        // Exhausted: no more runs.
        #expect(!BackgroundRefresh.wantsRuns(for: [sequence], at: now.addingTimeInterval(8 * 60)))
        // A daily repeat whose occurrence passed still wants runs.
        let daily = TimerPayload.composeAnnual(label: "Pills", targetDate: now.addingTimeInterval(-3600), timeZone: .gmt, frequency: .daily, at: now.addingTimeInterval(-7200))
        #expect(BackgroundRefresh.wantsRuns(for: [daily], at: now))
    }

    @Test func conflictMergeKeepsAConcurrentChangeToAnotherField() {
        func record(_ end: Date, _ paused: Double?) -> CKRecord {
            let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: "merge"))
            record["endDate"] = end as CKRecordValue
            record["pausedRemaining"] = paused as CKRecordValue?
            return record
        }
        let t0 = Date(timeIntervalSince1970: 1_000), t1 = Date(timeIntervalSince1970: 1_060)
        // A field outside the timing state (their rename) survives our pause.
        let renamed = record(t0, nil); renamed["label"] = "Pasta" as CKRecordValue
        let paused = CloudSyncController.merged(client: record(t0, 30), ancestor: record(t0, nil), server: renamed)
        #expect(paused["label"] as? String == "Pasta")
        #expect(paused["pausedRemaining"] as? Double == 30)
        // We paused; someone else extended in between. The timing state is ours whole —
        // never their end with our paused remainder, a state nobody made.
        let merged = CloudSyncController.merged(client: record(t0, 30), ancestor: record(t0, nil), server: record(t1, nil))
        #expect(merged["endDate"] as? Date == t0)
        #expect(merged["pausedRemaining"] as? Double == 30)
        // We resumed (cleared to nil); the server still has the pause.
        let resumed = CloudSyncController.merged(client: record(t0, nil), ancestor: record(t0, 30), server: record(t1, 30))
        #expect(resumed["pausedRemaining"] == nil)
        #expect(resumed["endDate"] as? Date == t0)
        // Resume racing this device's own Pause: the Resume push fetched the pre-pause
        // record, so only endDate differs from its ancestor. It must land running.
        let t2 = Date(timeIntervalSince1970: 1_005)
        let race = CloudSyncController.merged(client: record(t2, nil), ancestor: record(t0, nil), server: record(t0, 300))
        #expect(race["pausedRemaining"] == nil)
        #expect(race["endDate"] as? Date == t2)
        // The other order: the Resume saved first, then this device's earlier Pause push
        // conflicts. The server's newer stamp keeps it running (and keeps its stamp).
        let pausedAt = Date(timeIntervalSince1970: 1_001), resumedAt = Date(timeIntervalSince1970: 1_004)
        let stalePause = record(t0, 300); stalePause["updatedAt"] = pausedAt as CKRecordValue
        stalePause["lastAction"] = "paused" as CKRecordValue; stalePause["lastActorName"] = "Owner" as CKRecordValue
        let base = record(t0, nil); base["updatedAt"] = Date(timeIntervalSince1970: 900) as CKRecordValue
        let resumedOnServer = record(t2, nil); resumedOnServer["updatedAt"] = resumedAt as CKRecordValue
        resumedOnServer["lastAction"] = "resumed" as CKRecordValue; resumedOnServer["lastActorName"] = "Friend" as CKRecordValue
        let reverse = CloudSyncController.merged(client: stalePause, ancestor: base, server: resumedOnServer)
        #expect(reverse["pausedRemaining"] == nil)
        #expect(reverse["endDate"] as? Date == t2)
        #expect(reverse["updatedAt"] as? Date == resumedAt)
        #expect(reverse["lastAction"] as? String == "resumed" && reverse["lastActorName"] as? String == "Friend")
        // A change to no timing key leaves the server's timing state alone.
        let relabel = record(t0, nil); relabel["label"] = "Tea" as CKRecordValue
        let onlyLabel = CloudSyncController.merged(client: relabel, ancestor: record(t0, nil), server: record(t1, 30))
        #expect(onlyLabel["endDate"] as? Date == t1)
        #expect(onlyLabel["pausedRemaining"] as? Double == 30)
        #expect(onlyLabel["label"] as? String == "Tea")
        // No ancestor: every local key wins, as before.
        let fallback = CloudSyncController.merged(client: record(t0, 30), ancestor: nil, server: record(t1, nil))
        #expect(fallback["endDate"] as? Date == t0)
    }

    @Test func sequenceLinkScalarsFollowTheCurrentPhase() throws {
        var payload = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)], loopCount: 2)
        payload.label = "Pomodoro"  // what a pre-1.0.6 link carried for phase 0
        payload.vibrationEnabled = false
        let decoded = try #require(TimerPayload.from(url: payload.url()))
        #expect(decoded.label == "Work")
        #expect(decoded.vibrationEnabled)
        // Cancel's silent snapshot of an exhausted sequence keeps its own scalars.
        var cancelled = payload
        cancelled.sequence!.loopIndex = 2
        cancelled.alarmEnabled = false
        #expect(cancelled.alignedToCurrentPhase().alarmEnabled == false)
    }

    @Test func modelTypesDecodeWithLaterFieldsMissing() throws {
        let phase = try JSONDecoder().decode(SequencePhase.self, from: Data(#"{"label":"Work","duration":60}"#.utf8))
        #expect(phase.kind == .timer && phase.alarmEnabled && !phase.vibrationEnabled)
        let info = try JSONDecoder().decode(SequenceInfo.self, from: Data(#"{"phases":[{"label":"Work","duration":60}]}"#.utf8))
        #expect(info.loopCount == 1 && info.phaseIndex == 0 && info.loopIndex == 0)
        let saved = try JSONDecoder().decode(SavedSequence.self, from: Data(#"{"id":"s1","phases":[{"label":"Work","duration":60}]}"#.utf8))
        #expect(saved.name == "Sequence" && saved.loopCount == 1)
        let annual = try JSONDecoder().decode(AnnualRecurrence.self, from: Data(#"{"month":2,"day":29,"timeZoneID":"UTC"}"#.utf8))
        #expect(annual.hour == 0 && annual.isValid)
    }

    @Test func quietSequenceLiveActivityMovesToTheNextPhaseWhenStale() {
        let now = Date()
        let payload = TimerPayload.composeSequence(phases: [
            SequencePhase(label: "Work", duration: 60, alarmEnabled: false, vibrationEnabled: false),
            SequencePhase(label: "Rest", duration: 30, alarmEnabled: false, vibrationEnabled: false),
            SequencePhase(label: "Loud", duration: 30)
        ], loopCount: 1)
        let upcoming = LiveActivityController.upcomingQuietPhases(of: payload, ringingHaveAlarmKitCard: true) ?? []
        // Stops at the first phase AlarmKit owns.
        #expect(upcoming.map(\.label) == ["Rest"])
        // AlarmKit denied (or Messages): the card is the only one, so it carries on (F7).
        #expect(LiveActivityController.upcomingQuietPhases(of: payload, ringingHaveAlarmKitCard: false)?.map(\.label) == ["Rest", "Loud"])
        let state = TimerActivityAttributes.ContentState(endDate: payload.endDate, pausedRemaining: nil,
                                                         label: "Work", kind: .timer, upcoming: upcoming)
        #expect(state.current(at: now).label == "Work")
        let afterFirst = state.current(at: payload.endDate.addingTimeInterval(1))
        #expect(afterFirst.label == "Rest")
        #expect(afterFirst.endDate == upcoming[0].endDate)
        // Past every carried phase: unchanged, so the card reads Finished.
        #expect(state.current(at: upcoming[0].endDate.addingTimeInterval(1)).label == "Work")
    }

    @Test func watchSnapshotSendsCurrentPhasesOnlyAndSlimFields() throws {
        let now = Date()
        var stale = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 600)], loopCount: 1)
        stale.endDate = now.addingTimeInterval(-5)
        let pending = TimerPayload.composeSequence(phases: [SequencePhase(label: "Later", duration: 60)], loopCount: 1, startDate: now.addingTimeInterval(3600))
        let plain = TimerPayload(id: "plain", label: "Tea", duration: 300)
        let snapshot = WatchSyncController.watchSnapshot([stale, pending, plain], at: now)
        #expect(snapshot.map(\.id) == [stale.id, "plain"])
        #expect(snapshot.first?.label == "Rest")
        let data = try JSONEncoder().encode(snapshot)
        let keys = Set(try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]]).flatMap(\.keys))
        #expect(keys.isSubset(of: ["id", "label", "endDate", "duration", "pausedRemaining", "extraTime", "readOnly", "repeats", "kind", "alarmEnabled", "vibrationEnabled"]))
    }

    @Test func extendedTimerKeepsDrainingInsteadOfSittingFull() throws {
        let now = Date()
        let timer = TimerPayload(id: "ext", label: "Tea", endDate: now.addingTimeInterval(240), duration: 300)
        #expect(abs(timer.progress(at: now) - 0.8) < 0.001)
        let extended = timer.extended(by: 300)
        // 540s left of a 600s run, not clamped to full.
        #expect(abs(extended.progress(at: now) - 0.9) < 0.001)
        // Pause/resume keep the run; a link carries it; Repeat starts a fresh one.
        #expect(extended.paused(at: now).resumed(at: now).extraTime == 300)
        #expect(TimerPayload.from(url: extended.url())?.extraTime == 300)
        #expect(extended.repeated(at: now).extraTime == 0)
        // A CloudKit echo (no extraTime) of the same run keeps the stored extends.
        var echo = extended
        echo.extraTime = 0
        #expect(TimerStore.keepingExtraTime(of: extended, in: echo).extraTime == 300)
        #expect(TimerStore.keepingExtraTime(of: extended, in: extended.repeated(at: now)).extraTime == 0)
    }

    @Test @MainActor func viewOnlyTimerRefusesSiriAndLiveActivityChanges() async throws {
        let defaults = try #require(UserDefaults(suiteName: "group.com.lokesh.sharedTimer"))
        let original = defaults.data(forKey: "sharedTimers")
        let timer = TimerPayload(id: "view-only", label: "Shared", endDate: Date().addingTimeInterval(300), duration: 600)
        defer {
            TimerStore.setReadOnly(id: timer.id, false)
            if let original { defaults.set(original, forKey: "sharedTimers") } else { defaults.removeObject(forKey: "sharedTimers") }
        }
        defaults.set(try JSONEncoder().encode([timer]), forKey: "sharedTimers")
        TimerStore.setReadOnly(id: timer.id, true)
        #expect(TimerStore.isReadOnly(id: timer.id))
        await #expect(throws: TimerIntentError.timerReadOnly) {
            _ = try await TimerIntentActions.perform(timerID: timer.id, mutation: .pause)
        }
        await LiveActivityActions.setPaused(timerID: timer.id, paused: true)
        #expect(TimerStore.loadAll().first { $0.id == timer.id }?.isPaused == false)
        // Deleting it locally is still allowed, and forgets the flag.
        TimerStore.delete(id: timer.id)
        #expect(!TimerStore.isReadOnly(id: timer.id))
    }

}
