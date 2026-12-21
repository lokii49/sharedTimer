//
//  LowItems1013Tests.swift
//  sharedTimerTests
//
//  The 1.0.11 low items fixed in 1.0.13 (ROADMAP B17–B21): heads-up reminders across
//  a clock change and on repeating countdowns, the History duplicate at a rounding
//  edge, reminder adds racing a delete, and an end date past what any link accepts.
//

import Foundation
import Testing
import UserNotifications
@testable import sharedTimer

@Suite(.serialized)
struct LowItems1013Tests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: B17 — "1 day before" across a clock change

    /// US clocks go back on 2026-11-01. A countdown to 9:00 that morning reminds at 9:00
    /// the day before (25 hours earlier), not at 10:00.
    @Test func oneDayBeforeKeepsTheWallClockTimeAcrossAClockChange() {
        let la = calendar("America/Los_Angeles")
        let end = date(la, 2026, 11, 1, 9)
        let now = date(la, 2026, 10, 25, 12)
        let countdown = TimerPayload(id: "dst", label: "Trip", endDate: end, duration: end.timeIntervalSince(now), kind: .countdown)
        #expect(TimerReminder.oneDay.fireDate(for: countdown, at: now, calendar: la) == date(la, 2026, 10, 31, 9))
        // "1 hour before" is an hour of real time either way.
        #expect(TimerReminder.oneHour.fireDate(for: countdown, at: now, calendar: la) == end.addingTimeInterval(-3_600))

        // Spring forward (2026-03-08): 9:00 the day before is 23 hours earlier.
        let springEnd = date(la, 2026, 3, 8, 9)
        let spring = TimerPayload(id: "dst2", label: "Trip", endDate: springEnd, duration: 5 * 86_400, kind: .countdown)
        #expect(TimerReminder.oneDay.fireDate(for: spring, at: date(la, 2026, 3, 4, 9), calendar: la) == date(la, 2026, 3, 7, 9))
    }

    /// A repeating countdown keeps its own time zone's wall clock, whatever this
    /// phone's zone is.
    @Test func aRepeatingCountdownRemindsADayBeforeInItsOwnTimeZone() {
        let la = calendar("America/Los_Angeles")
        let end = date(la, 2026, 11, 1, 9)
        let now = date(la, 2026, 10, 1, 12)
        let yearly = TimerPayload.composeAnnual(label: "Anniversary", targetDate: end, timeZone: la.timeZone, at: now)
        #expect(TimerReminder.oneDay.fireDate(for: yearly, at: now, calendar: calendar("Asia/Kolkata")) == date(la, 2026, 10, 31, 9))
    }

    // MARK: B18 — chips on a repeating countdown

    /// A yearly countdown whose first occurrence is under a day away used to drop
    /// "1 day before" at Start (it didn't fit that first run), so no later year ever
    /// reminded. Later occurrences are a year apart: keep it.
    @Test func aRepeatingCountdownKeepsAReminderItsFirstOccurrenceIsTooCloseFor() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let soon = now.addingTimeInterval(20 * 3_600)
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: soon, timeZone: .gmt, at: now)
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: yearly) == [.oneDay, .oneHour])
        // Nothing this year (a day before has passed)…
        #expect(TimerReminder.oneDay.fireDate(for: yearly, at: now) == nil)
        // …and next year it reminds a day before.
        let after = yearly.endDate.addingTimeInterval(60)
        let nextYear = yearly.advancedRecurrence(at: after)
        #expect(TimerReminder.oneDay.fireDate(for: nextYear, at: after, calendar: calendar("GMT"))
                == calendar("GMT").date(byAdding: .day, value: -1, to: nextYear.endDate))

        // A one-off countdown that close still drops it, and a daily one never offers it.
        let oneOff = TimerPayload(id: "o", label: "Trip", endDate: soon, duration: soon.timeIntervalSince(now), kind: .countdown)
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: oneOff) == [.oneHour])
        let daily = TimerPayload.composeAnnual(label: "Standup", targetDate: soon, timeZone: .gmt, frequency: .daily, at: now)
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: daily) == [.oneHour])
        #expect(!TimerReminder.oneDay.fits(span: 0, repeating: .daily))
        #expect(TimerReminder.oneDay.fits(span: 0, repeating: .weekly))
        #expect(TimerReminder.oneHour.fits(span: 0, repeating: .daily))
    }

    // MARK: B19 — History at a rounding edge

    /// CloudKit keeps milliseconds: a pulled copy of the same run can end a hair either
    /// side of a half second, and the second-rounded id then differed — two entries.
    @Test func theSameRunEndingEitherSideOfAHalfSecondIsLoggedOnce() {
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let local = TimerPayload(id: "h", label: "Pasta", endDate: Date(timeIntervalSince1970: 1_800_000_000.4996), duration: 300, kind: .timer)
        var echoed = local
        echoed.endDate = Date(timeIntervalSince1970: 1_800_000_000.500)
        let first = TimerHistory.merged([], adding: TimerHistory.endedRuns(stored: [local], lastSeen: [:], now: now), now: now)
        let second = TimerHistory.merged(first, adding: TimerHistory.endedRuns(stored: [echoed], lastSeen: ["h": local], now: now), now: now)
        #expect(first.count == 1)
        #expect(second.count == 1)
        // A real second run of the same timer still counts.
        var repeated = local
        repeated.endDate = local.endDate.addingTimeInterval(300)
        #expect(TimerHistory.merged(second, adding: [TimerHistoryEntry(repeated, endedAt: repeated.endDate)], now: now.addingTimeInterval(400)).count == 2)
    }

    // MARK: B20 — reminder adds racing a delete

    /// A delete (cancel) while `syncAwaiting` waited for the permission read used to be
    /// overridden: it claimed its generation only after that wait and added the
    /// reminders for the deleted timer anyway.
    @Test func aCancelWhileSyncAwaitingReadsPermissionAddsNothing() async {
        let payload = TimerPayload(id: "low1013-\(UUID().uuidString)", label: "Tea", endDate: Date().addingTimeInterval(600), duration: 600, kind: .timer)
        TimerReminders.set([.oneMinute, .halfway], for: payload.id)
        defer { TimerReminders.set([], for: payload.id) }
        let added = Box()
        await TimerReminders.syncAwaiting(payload, at: Date(), status: {
            TimerReminders.cancel(id: payload.id)
            return .authorized
        }, add: { request, done in added.append(request.identifier); done() })
        #expect(added.values.isEmpty)

        // Without a cancel, both are added.
        await TimerReminders.syncAwaiting(payload, at: Date(), status: { .authorized },
                                          add: { request, done in added.append(request.identifier); done() })
        #expect(Set(added.values) == [TimerReminders.identifier(payload.id, .oneMinute), TimerReminders.identifier(payload.id, .halfway)])
        TimerReminders.cancel(id: payload.id)
    }

    /// Cross-check X3: heads-ups count against the notification budget. With the app's
    /// pending total at the budget only the earliest goes in; a full budget never drops
    /// a finish alert for them.
    @Test func headsUpsStayWithinTheNotificationBudget() async {
        #expect(NotificationScheduler.reminderBudgetedCount(wanted: 4, others: 0) == 4)
        #expect(NotificationScheduler.reminderBudgetedCount(wanted: 4, others: 46) == 2)
        #expect(NotificationScheduler.reminderBudgetedCount(wanted: 4, others: 60) == 1)
        #expect(NotificationScheduler.reminderBudgetedCount(wanted: 0, others: 60) == 0)
        let payload = TimerPayload(id: "low1013-\(UUID().uuidString)", label: "Tea", endDate: Date().addingTimeInterval(600), duration: 600, kind: .timer)
        TimerReminders.set([.oneMinute, .halfway], for: payload.id)
        defer { TimerReminders.set([], for: payload.id) }
        let full = (0..<48).map { "other-\($0)" } + [TimerReminders.identifier(payload.id, .halfway)]
        let added = Box()
        await TimerReminders.syncAwaiting(payload, at: Date(), status: { .authorized }, pendingIDs: { $0(full) },
                                          add: { request, done in added.append(request.identifier); done() })
        // Only the earliest (halfway, at 5 min); its own old copy isn't counted.
        #expect(added.values == [TimerReminders.identifier(payload.id, .halfway)])
        TimerReminders.cancel(id: payload.id)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func append(_ value: String) { lock.withLock { stored.append(value) } }
        var values: [String] { lock.withLock { stored } }
    }

    // MARK: B21 — an end past what any link accepts

    /// Links accept `paused` and `dur` up to 1e12 s but `end` only to the year 9999.
    /// Resuming or repeating such a timer made an end its own link (and every other
    /// phone's CloudKit decode) rejects.
    @Test func resumingOrRepeatingAHugeLinkStaysWithinTheLinkLimits() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let paused = try #require(TimerPayload.from(url: URL(string: "https://mirrornotes.org/timer?id=big&label=Big&end=1800000000&dur=1000000000000&kind=timer&paused=1000000000000")))
        let resumed = paused.resumed(at: now)
        #expect(TimerPayload.from(url: resumed.url()) != nil)

        let finished = try #require(TimerPayload.from(url: URL(string: "https://mirrornotes.org/timer?id=big2&label=Big&end=1700000000&dur=1000000000000&kind=timer")))
        #expect(TimerPayload.from(url: finished.repeated(at: now).url()) != nil)

        let running = TimerPayload(id: "big3", label: "Big", endDate: Date(timeIntervalSince1970: 253_402_000_000), duration: 600, kind: .timer)
        #expect(TimerPayload.from(url: running.extended(by: 10_000_000).url()) != nil)
        let pausedBig = try #require(TimerPayload.from(url: URL(string: "https://mirrornotes.org/timer?id=big4&label=Big&end=1800000000&dur=600&kind=timer&paused=999999999999")))
        #expect(TimerPayload.from(url: pausedBig.extended(by: 3_600).url()) != nil)

        // Ordinary timers are untouched.
        let tea = TimerPayload(id: "tea", label: "Tea", endDate: now.addingTimeInterval(240), duration: 240, kind: .timer)
        #expect(tea.paused(at: now).resumed(at: now.addingTimeInterval(10)).endDate == now.addingTimeInterval(250))
        #expect(tea.extended(by: 60).endDate == now.addingTimeInterval(300))
    }

    // MARK: Spotlight wait (Claude's pick, delegated by the owner 2026-12-11: give up after a timeout)

    @Test func aSpotlightWaitGivesUpWithoutStoppingTheWork() async {
        let clock = ContinuousClock()
        let start = clock.now
        let finished = await TimerSpotlightIndex.finishes(within: .milliseconds(200)) {
            try? await Task.sleep(for: .seconds(30))
        }
        #expect(!finished)
        #expect(clock.now - start < .seconds(5))
        #expect(await TimerSpotlightIndex.finishes(within: .seconds(5)) {})
    }
}
