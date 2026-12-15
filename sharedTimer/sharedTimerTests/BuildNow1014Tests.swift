//
//  BuildNow1014Tests.swift
//  sharedTimerTests
//
//  1.0.14 "build now" items (ROADMAP C1–C7) that have logic to pin.
//

import Foundation
import Testing
@testable import sharedTimer

struct BuildNow1014Tests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: C6 — "1 day before" is judged by the clock, like its fire date

    /// US clocks go forward on 2026-03-08. A countdown made at 9:30 the day before, to
    /// 10:00 that morning, is 23½ hours long, yet "1 day before" (10:00 the day before)
    /// is still ahead: the chip must be pickable and the reminder kept and planned.
    @Test func oneDayBeforeFitsARunShorterThan24HoursAcrossSpringForward() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 3, 7, 9, 30)
        let end = date(la, 2026, 3, 8, 10)
        let span = end.timeIntervalSince(now)
        #expect(span == 23.5 * 3_600)
        let trip = TimerPayload(id: "spring", label: "Trip", endDate: end, duration: span, kind: .countdown)
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: trip, calendar: la) == [.oneDay, .oneHour])
        #expect(TimerReminder.oneDay.fireDate(for: trip, at: now, calendar: la) == date(la, 2026, 3, 7, 10))
    }

    /// US clocks go back on 2026-11-01. A countdown made at 10:30 the day before, to
    /// 10:00 that morning, is 24½ hours long, but 10:00 the day before has passed: the
    /// chip must be dimmed and the reminder dropped, never shown as if it will remind.
    @Test func oneDayBeforeDoesNotFitARunLongerThan24HoursAcrossFallBack() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 10, 31, 10, 30)
        let end = date(la, 2026, 11, 1, 10)
        let span = end.timeIntervalSince(now)
        #expect(span == 24.5 * 3_600)
        let trip = TimerPayload(id: "fall", label: "Trip", endDate: end, duration: span, kind: .countdown)
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: trip, calendar: la) == [.oneHour])
        #expect(TimerReminder.oneDay.fireDate(for: trip, at: now, calendar: la) == nil)
    }

    /// A repeating countdown still offers it when this occurrence is too close: the
    /// later occurrences are a year apart (1.0.13 B18), clock changes or not.
    @Test func aYearlyCountdownKeepsOneDayBeforeAcrossFallBack() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 10, 31, 10, 30)
        let end = date(la, 2026, 11, 1, 10)
        let span = end.timeIntervalSince(now)
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .yearly, calendar: la))
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .daily, calendar: la))
    }

    /// A daily countdown whose first occurrence is days away still offers it for that
    /// occurrence (it fires once): only this occurrence's clock and the period decide.
    @Test func aDailyCountdownDaysAwayStillOffersOneDayBefore() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 6, 7, 9)
        let end = date(la, 2026, 6, 10, 9)
        let span = end.timeIntervalSince(now)
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .daily, calendar: la))
        #expect(!TimerReminder.oneDay.fits(span: 3_600, endingAt: end, repeating: .daily, calendar: la))
    }

    /// Away from a clock change nothing moves: exactly 24 hours is still too close
    /// (the reminder would fire at the start), a second more fits.
    @Test func oneDayBeforeAwayFromAClockChangeIsStill24Hours() {
        let la = calendar("America/Los_Angeles")
        let end = date(la, 2026, 6, 10, 10)
        #expect(!TimerReminder.oneDay.fits(span: 86_400, endingAt: end, calendar: la))
        #expect(TimerReminder.oneDay.fits(span: 86_401, endingAt: end, calendar: la))
        // A timer's reminders don't look at the end date.
        #expect(TimerReminder.fiveMinutes.fits(span: 301, endingAt: end, calendar: la))
        #expect(!TimerReminder.fiveMinutes.fits(span: 300, endingAt: end, calendar: la))
    }
}
