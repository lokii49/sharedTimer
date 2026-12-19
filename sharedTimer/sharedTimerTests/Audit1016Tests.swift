import Foundation
import Testing
@testable import sharedTimer

/// Fixes from the 1.0.16 audit (2026-12-19): each test fails without its fix.
struct Audit1016Tests {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func calendar(_ tz: TimeZone) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = tz
        return result
    }

    /// C2: Edit → Repeat between frequencies keeps the occurrence it shows. A weekly
    /// rule made on 5 Jan turned yearly rang on 21 Dec and then on 5 Jan.
    @Test func weeklyToYearlyRepeatsOnTheShownDay() throws {
        let made = date("2026-01-05T17:00:00Z")                      // Mon 5 Jan, 09:00 LA
        let weekly = TimerPayload.composeAnnual(label: "Standup", targetDate: date("2026-01-12T17:00:00Z"), timeZone: la, frequency: .weekly, at: made)
        let now = date("2026-12-19T20:00:00Z")
        let shown = weekly.advancedSequence(at: now)                  // Mon 21 Dec
        #expect(calendar(la).component(.day, from: shown.endDate) == 21)
        let yearly = shown.edited(label: "Standup", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .yearly, at: now)
        let rule = try #require(yearly.recurrence)
        #expect(rule.month == 12 && rule.day == 21)
        #expect(yearly.endDate == shown.endDate)
        #expect(yearly.upcomingAnnualDates(limit: 2, at: now) == [shown.endDate, date("2027-12-21T17:00:00Z")])
    }

    @Test func dailyToMonthlyRepeatsOnTheShownDay() throws {
        let daily = TimerPayload.composeAnnual(label: "Pills", targetDate: date("2026-01-05T17:00:00Z"), timeZone: la, frequency: .daily, at: date("2026-01-05T16:00:00Z"))
        let now = date("2026-12-19T20:00:00Z")
        let shown = daily.advancedSequence(at: now)                   // Sun 20 Dec
        let monthly = shown.edited(label: "Pills", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .monthly, at: now)
        #expect(monthly.recurrence?.day == 20)
        #expect(monthly.endDate == shown.endDate)
        #expect(monthly.upcomingAnnualDates(limit: 2, at: now).last == date("2027-01-20T17:00:00Z"))
    }

    /// Yearly → daily counts to tomorrow's occurrence, not the birthday months away.
    @Test func yearlyToDailyStartsAtTheNextDailyOccurrence() throws {
        let now = date("2026-12-19T20:00:00Z")
        let birthday = TimerPayload.composeAnnual(label: "Mum", targetDate: date("2027-03-05T17:00:00Z"), timeZone: la, frequency: .yearly, at: now)
        let daily = birthday.edited(label: "Mum", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .daily, at: now)
        let rule = try #require(daily.recurrence)
        #expect(rule.frequency == .daily)
        #expect(daily.endDate == rule.nextDate(after: now))
        #expect(daily.endDate == date("2026-12-20T17:00:00Z"))
    }

    /// Sharing H1: a link to another record with this timer's id (someone's copy, shared
    /// by them) never replaces the link this phone follows.
    @Test func anAcceptOntoAnotherRecordIsNotTheSameRecord() {
        func link(_ owner: String, isOwner: Bool) -> CloudLink {
            CloudLink(timerID: "X", recordName: "X", zoneName: "SharedTimers", zoneOwnerName: owner, isOwner: isOwner, shareRecordName: "s")
        }
        let mine = link("__defaultOwner__", isOwner: true)
        #expect(CloudSyncController.sameRecord(mine, link("_abc123", isOwner: true)))      // my own share's metadata
        #expect(!CloudSyncController.sameRecord(mine, link("_lee", isOwner: false)))       // Lee's copy
        #expect(CloudSyncController.sameRecord(link("_sam", isOwner: false), link("_sam", isOwner: false)))
        #expect(!CloudSyncController.sameRecord(link("_sam", isOwner: false), link("_lee", isOwner: false)))
    }

    /// Sharing M7 / L1: a deleted or busy timer is its own outcome, never retried, never
    /// blamed on iCloud; the iCloud texts say what to do.
    @Test func inviteRefusalsSayWhy() {
        #expect(!InviteSheet.offersRetry(after: .timerUnavailable))
        #expect(InviteSheet.offersRetry(after: .failed))
        let texts = [ShareInvites.ICloudProblem.noAccount, .restricted, .notReady].map { ShareInvites.failureText(for: $0) } + [ShareInvites.failureText(for: nil)]
        #expect(Set(texts).count == 4)
    }
}
