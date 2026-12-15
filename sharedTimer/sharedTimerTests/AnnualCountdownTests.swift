import CloudKit
import EventKit
import Foundation
import Testing
import UserNotifications
@testable import sharedTimer

@MainActor
struct AnnualCountdownTests {
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func annual(_ target: String = "2028-02-29T09:30:00Z", zone: String = "GMT") -> AnnualRecurrence {
        AnnualRecurrence(date: date(target), timeZone: TimeZone(identifier: zone)!)
    }
    @Test func leapDayUsesLastDayOfFebruaryAndReturnsToLeapDay() {
        let rule = annual()
        #expect(rule.date(in: 2029) == date("2029-02-28T09:30:00Z"))
        #expect(rule.date(in: 2032) == date("2032-02-29T09:30:00Z"))
        #expect(rule.nextDate(after: date("2029-02-28T09:30:00Z")) == date("2030-02-28T09:30:00Z"))
    }
    @Test func skippedYearsCatchUpWithoutChangingMutationStamp() {
        let initial = date("2026-01-01T12:00:00Z")
        let target = date("2026-04-05T09:00:00Z")
        let source = TimerPayload.composeAnnual(label: "Anniversary", targetDate: target, timeZone: .gmt, at: initial)
        let projected = source.advancedSequence(at: date("2030-05-01T00:00:00Z"))
        #expect(projected.endDate == date("2031-04-05T09:00:00Z"))
        #expect(projected.updatedAt == initial)
        #expect(projected.advancedSequence(at: date("2030-05-01T00:00:00Z")).endDate == projected.endDate)
    }
    @Test func timeZoneAndSpringGapAreStable() {
        let rule = annual("2026-03-14T06:30:00Z", zone: "America/New_York") // 02:30 standard time
        #expect(rule.date(in: 2027) == date("2027-03-14T07:00:00Z")) // Missing 02:30 -> 03:00
        #expect(rule.date(in: 2028) == date("2028-03-14T06:30:00Z"))
        let repeated = annual("2025-11-01T05:30:00Z", zone: "America/New_York")
        #expect(repeated.date(in: 2026) == date("2026-11-01T05:30:00Z")) // First 01:30
    }
    @Test func invalidRulesAreRejectedAndExtremeDatesDoNotTrap() throws {
        var rule = annual()
        rule.month = 13; #expect(AnnualRecurrence.encode(rule) == nil)
        rule = annual(); rule.day = 30; #expect(!rule.isValid)
        rule = annual(); rule.timeZoneID = "No/Such_Zone"; #expect(!rule.isValid)
        #expect(AnnualRecurrence.decode(Data(repeating: 65, count: 2049)) == nil)
        #expect(annual().nextDate(after: date("9999-01-01T00:00:00Z")) == nil)
        let future = Data("{\"version\":2,\"recurrence\":{}}".utf8)
        #expect(AnnualRecurrence.decode(future) == nil)
    }
    @Test func pausesFreezeOccurrenceAndExtensionsDoNotMoveAnnualAnchor() {
        let start = date("2026-02-01T00:00:00Z")
        let source = TimerPayload.composeAnnual(label: "Birthday", targetDate: date("2026-02-28T09:30:00Z"), timeZone: .gmt, at: start)
        let paused = source.paused(at: start)
        #expect(paused.advancedSequence(at: date("2030-01-01T00:00:00Z")).endDate == source.endDate)
        let extended = paused.extended(by: 60)
        let resumed = extended.resumed(at: start)
        #expect(resumed.endDate == source.endDate.addingTimeInterval(60))
        #expect(resumed.recurrence == source.recurrence)
        #expect(resumed.advancedSequence(at: date("2026-03-01T00:00:00Z")).endDate == date("2027-02-28T09:30:00Z"))
    }
    @Test func linksAndStoragePreserveYearlyAnchorWithLegacyCompatibility() throws {
        let source = TimerPayload.composeAnnual(label: "Birthday 🎉", targetDate: Date().addingTimeInterval(7200))
        let linked = try #require(TimerPayload.from(url: source.url()))
        #expect(linked.recurrence == source.recurrence)
        #expect(linked.kind == .countdown)
        let stored = try JSONDecoder().decode(TimerPayload.self, from: JSONEncoder().encode(source))
        #expect(stored.recurrence == source.recurrence)
        var legacy = source; legacy.recurrence = nil
        #expect(TimerPayload.from(url: legacy.url())?.recurrence == nil)
        var parts = URLComponents(url: source.url(), resolvingAgainstBaseURL: false)!
        parts.queryItems?.append(URLQueryItem(name: "seq", value: "{}"))
        #expect(TimerPayload.from(url: parts.url) == nil)
    }
    @Test func cloudMappingPreservesAndClearsYearlyRules() throws {
        let source = TimerPayload.composeAnnual(label: "Birthday", targetDate: Date().addingTimeInterval(7200))
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: source.id))
        CloudSyncController.applyFields(from: source, to: record)
        #expect(CloudSyncController.makePayload(from: record)?.recurrence == source.recurrence)
        record["recurrenceData"] = Data("{}".utf8) as CKRecordValue
        #expect(CloudSyncController.makePayload(from: record) == nil)
        var plain = source; plain.recurrence = nil
        CloudSyncController.applyFields(from: plain, to: record)
        #expect(record["recurrenceData"] == nil)
        #expect(CloudSyncController.makePayload(from: record)?.recurrence == nil)
    }
    @Test func notificationWindowHasTwoIndependentDatesAndExcludesOnlyCoveredOccurrence() throws {
        let now = date("2026-01-01T00:00:00Z")
        let source = TimerPayload.composeAnnual(label: "Birthday", targetDate: date("2026-02-28T09:30:00Z"), timeZone: .gmt, alarmEnabled: false, vibrationEnabled: false, at: now)
        let dates = source.upcomingAnnualDates(at: now)
        #expect(dates == [date("2026-02-28T09:30:00Z"), date("2027-02-28T09:30:00Z")])
        let requests = NotificationScheduler.requests(for: source, at: now)
        #expect(requests.count == 2)
        #expect(requests.map(\.identifier) == ["\(source.id).phase.0", "\(source.id).phase.1"])
        #expect(requests[0].content.userInfo["annualYear"] as? Int == 2026)
        let remaining = NotificationScheduler.requests(for: source, at: now, excludingAnnualDates: [dates[0]])
        #expect(remaining.count == 1)
        #expect(remaining[0].identifier == requests[1].identifier)
        #expect(NotificationScheduler.requests(for: source.paused(at: now), at: now).isEmpty)
    }
    @Test func selectedPastAnniversaryStartsAtNextOccurrence() {
        let source = TimerPayload.composeAnnual(label: "", targetDate: date("2020-02-29T09:30:00Z"), timeZone: .gmt, at: date("2026-03-01T00:00:00Z"))
        #expect(source.endDate == date("2027-02-28T09:30:00Z"))
        #expect(source.label == "Countdown")
        #expect(source.repeated(at: date("2027-03-01T00:00:00Z")).endDate == date("2028-02-29T09:30:00Z"))
    }
    @Test func calendarImportCopiesOnlyEventTitleTimeAndAnnualRule() {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = "Anniversary"
        event.startDate = date("2027-04-05T15:30:00Z")
        event.endDate = event.startDate.addingTimeInterval(3600)
        event.timeZone = TimeZone(identifier: "Asia/Kolkata")
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil))
        let choice = CalendarCountdownChoice(event: event)
        #expect(choice.title == event.title)
        #expect(choice.date == event.startDate)
        #expect(choice.timeZone.identifier == "Asia/Kolkata")
        #expect(choice.repeatsYearly)
        let payload = TimerPayload.composeAnnual(label: choice.title, targetDate: choice.date, timeZone: choice.timeZone)
        #expect(payload.recurrence?.hour == 21)
        #expect(payload.recurrence?.minute == 0)
    }
    @Test func allDayImportUsesLocalMidnightAndWeeklyEventStaysOneOff() {
        let event = EKEvent(eventStore: EKEventStore())
        event.title = "Holiday"; event.startDate = date("2027-01-05T12:00:00Z")
        event.endDate = event.startDate.addingTimeInterval(86400); event.timeZone = .gmt; event.isAllDay = true
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
        let choice = CalendarCountdownChoice(event: event)
        #expect(Calendar.current.component(.hour, from: choice.date) == 0)
        #expect(Calendar.current.component(.day, from: choice.date) == 5)
        #expect(choice.timeZone == .current) // EventKit all-day events have no time zone.
        #expect(!choice.repeatsYearly)

        // An all-day day from the store arrives as local midnight: same local day.
        let stored = EKEvent(eventStore: EKEventStore())
        stored.title = "Holiday"; stored.isAllDay = true
        stored.startDate = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 5))!
        stored.endDate = stored.startDate.addingTimeInterval(86400)
        let local = CalendarCountdownChoice(event: stored)
        #expect(Calendar.current.component(.day, from: local.date) == 5)
        #expect(Calendar.current.component(.hour, from: local.date) == 0)
    }
    @Test func recurringCalendarOccurrencesHaveDistinctIDsAndRelativeYearlyRulesStayOneOff() {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = "Annual Thursday meeting"; event.startDate = date("2027-11-25T12:00:00Z")
        event.endDate = event.startDate.addingTimeInterval(3600)
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .yearly, interval: 1,
            daysOfTheWeek: [EKRecurrenceDayOfWeek(.thursday, weekNumber: 4)], daysOfTheMonth: nil,
            monthsOfTheYear: [11], weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil))
        let first = CalendarCountdownChoice(event: event)
        #expect(!first.repeatsYearly)
        event.startDate = date("2028-11-23T12:00:00Z")
        #expect(CalendarCountdownChoice(event: event).id != first.id)
    }

    @MainActor private final class Source: CalendarCountdownSource {
        var authorizationStatus: EKAuthorizationStatus = .fullAccess
        var allowed = true
        var failed = false
        var requested = 0
        var reads = 0
        var fixtures: [EKEvent] = []
        func requestAccess() async throws -> Bool { requested += 1; return allowed }
        func events(from start: Date, to end: Date) throws -> [EKEvent] {
            reads += 1
            if failed { throw NSError(domain: "Calendar fixture", code: 1) }
            return fixtures
        }
    }
    @Test func deniedAndRestrictedCalendarAccessNeverReadsEvents() async {
        let source = Source(); source.authorizationStatus = .denied
        let importer = CalendarCountdownImporter(source: source)
        await importer.load()
        #expect(source.requested == 0 && source.reads == 0)
        #expect(importer.needsSettings && importer.message != nil && !importer.isLoading)
        #expect(importer.message == String(localized: "Turn on Calendars in Settings › Apps › Timer to choose an event. You can also enter a date yourself."))
        source.authorizationStatus = .restricted
        await importer.load()
        #expect(!importer.needsSettings && source.reads == 0)
    }
    @Test func newlyDeniedCalendarPermissionNeverReadsEvents() async {
        let source = Source(); source.authorizationStatus = .notDetermined; source.allowed = false
        let importer = CalendarCountdownImporter(source: source)
        await importer.load()
        #expect(source.requested == 1 && source.reads == 0)
        #expect(importer.choices.isEmpty && importer.needsSettings)
    }
    @Test func grantedCalendarImportFiltersPastEventsSearchesAndRecoversFromErrors() async {
        let source = Source(); source.authorizationStatus = .notDetermined
        let store = EKEventStore()
        func event(_ title: String, after seconds: TimeInterval) -> EKEvent {
            let event = EKEvent(eventStore: store)
            event.title = title; event.startDate = Date().addingTimeInterval(seconds)
            event.endDate = event.startDate.addingTimeInterval(3600)
            return event
        }
        source.fixtures = [event("Birthday", after: 7200), event("Old event", after: -3600), event("Meeting", after: 3600)]
        let importer = CalendarCountdownImporter(source: source)
        await importer.load()
        #expect(importer.choices.map(\.title) == ["Meeting", "Birthday"])
        importer.search = "BIRTH"
        #expect(importer.visibleChoices.map(\.title) == ["Birthday"])
        source.failed = true; await importer.load()
        #expect(importer.message != nil && importer.choices.isEmpty && !importer.isLoading)
        source.failed = false; await importer.load()
        #expect(importer.message == nil && importer.choices.count == 2)
    }

    @Test func widgetProjectsNextAnniversaryInsteadOfFinished() {
        let now = date("2026-02-28T09:30:00Z")
        let source = TimerPayload.composeAnnual(label: "Birthday", targetDate: now, timeZone: .gmt, at: now.addingTimeInterval(-60))
        let snapshot = TimerWidgetSnapshot(payload: source, at: now)
        #expect(snapshot.status == .running)
        #expect(snapshot.payload?.endDate == date("2027-02-28T09:30:00Z"))
    }
}

/// Daily / weekly / monthly repeating countdowns (1.0.7, D8).
struct RepeatingCountdownTests {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    @Test func nextDatesFollowEachFrequency() throws {
        let anchor = date("2027-01-05T09:00:00Z")  // a Tuesday
        let daily = AnnualRecurrence(date: anchor, timeZone: .gmt, frequency: .daily)
        #expect(daily.nextDate(after: date("2027-03-10T10:00:00Z")) == date("2027-03-11T09:00:00Z"))
        let weekly = AnnualRecurrence(date: anchor, timeZone: .gmt, frequency: .weekly)
        #expect(weekly.weekday == 3)
        #expect(weekly.nextDate(after: date("2027-03-10T10:00:00Z")) == date("2027-03-16T09:00:00Z"))
        let monthly = AnnualRecurrence(date: date("2027-01-31T09:00:00Z"), timeZone: .gmt, frequency: .monthly)
        // February has no 31st: its last day instead, then back to the 31st.
        #expect(monthly.nextDate(after: date("2027-02-01T00:00:00Z")) == date("2027-02-28T09:00:00Z"))
        #expect(monthly.nextDate(after: date("2027-02-28T09:00:00Z")) == date("2027-03-31T09:00:00Z"))
        let yearly = AnnualRecurrence(date: anchor, timeZone: .gmt)
        #expect(yearly.nextDate(after: date("2027-03-10T10:00:00Z")) == date("2028-01-05T09:00:00Z"))
    }

    /// 01:30 happens twice on 2027-11-07 in New York (05:30Z EDT, 06:30Z EST). From
    /// inside the repeated hour the next occurrence is the following night, never the
    /// second copy — that rang twice.
    @Test func dailyAndWeeklySkipTheSecondCopyOfARepeatedAutumnTime() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let daily = AnnualRecurrence(date: date("2027-11-01T05:30:00Z"), timeZone: newYork, frequency: .daily)
        #expect(daily.nextDate(after: date("2027-11-07T05:29:59Z")) == date("2027-11-07T05:30:00Z"))
        #expect(daily.nextDate(after: date("2027-11-07T05:30:00Z")) == date("2027-11-08T06:30:00Z"))
        #expect(daily.nextDate(after: date("2027-11-07T05:30:01Z")) == date("2027-11-08T06:30:00Z"))
        #expect(daily.nextDate(after: date("2027-11-07T06:15:00Z")) == date("2027-11-08T06:30:00Z"))
        // 2027-11-07 is a Sunday; the anchor 2027-10-31 01:30 EDT is a Sunday too.
        let weekly = AnnualRecurrence(date: date("2027-10-31T05:30:00Z"), timeZone: newYork, frequency: .weekly)
        #expect(weekly.nextDate(after: date("2027-11-07T05:30:01Z")) == date("2027-11-14T06:30:00Z"))
        // Not the repeated hour: unchanged.
        #expect(daily.nextDate(after: date("2027-11-09T07:00:00Z")) == date("2027-11-10T06:30:00Z"))
    }

    @Test func yearlyKeepsTheOldWireAndOtherRepeatsUseTheNewOne() throws {
        let target = Date().addingTimeInterval(3 * 86_400)
        let weekly = TimerPayload.composeAnnual(label: "Standup", targetDate: target, timeZone: .gmt, frequency: .weekly)
        let url = weekly.url().absoluteString
        #expect(url.contains("repeat=") && !url.contains("annual="))
        let decoded = try #require(TimerPayload.from(url: weekly.url()))
        #expect(decoded.recurrence?.frequency == .weekly && decoded.recurrence == weekly.recurrence)

        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: target, timeZone: .gmt)
        #expect(yearly.url().absoluteString.contains("annual=") && !yearly.url().absoluteString.contains("repeat="))
        #expect(AnnualRecurrence.encodeRepeat(yearly.recurrence!) == nil)
        #expect(AnnualRecurrence.encode(weekly.recurrence!) == nil)
        // A hand-made `annual` envelope claiming weekly is still read as yearly.
        var forged = weekly.recurrence!
        forged.frequency = .yearly; forged.weekday = nil
        #expect(AnnualRecurrence.decode(AnnualRecurrence.encode(forged)!)?.frequency == .yearly)
    }

    @Test func olderRecurrenceJSONStillDecodesAsYearly() throws {
        let json = Data(#"{"month":2,"day":29,"hour":9,"minute":0,"second":0,"timeZoneID":"GMT"}"#.utf8)
        let decoded = try JSONDecoder().decode(AnnualRecurrence.self, from: json)
        #expect(decoded.frequency == .yearly && decoded.weekday == nil)
    }

    @Test func extendingADailyRepeatKeepsTomorrowsAlarmSlot() {
        // Day 2 is current in slot 1, day 3 already armed in slot 0 (slots alternate).
        // Extending day 2 must take slot 1 again, never day 3's slot 0.
        let s0 = UUID(), s1 = UUID()
        let d2 = date("2026-11-28T09:00:00Z"), d3 = date("2026-11-29T09:00:00Z")
        let extended = d2.addingTimeInterval(300)
        let existing: [UUID: AlarmController.AnnualSlot] = [s0: .init(keptDate: d3, isAlerting: false),
                                                             s1: .init(keptDate: d2, isAlerting: false)]
        let plan = AlarmController.planAnnualSlots(dates: [extended, d3], existing: existing) { _ in [s0, s1] }
        #expect(plan.count == 2)
        #expect(plan.first(where: { $0.0 == d3 })?.1 == s0)
        #expect(plan.first(where: { $0.0 == extended })?.1 == s1)
        #expect(Set(plan.map(\.1)).count == 2)

        // A ringing slot is never taken; with no free slot the date goes unplanned.
        let ringing: [UUID: AlarmController.AnnualSlot] = [s0: .init(keptDate: d3, isAlerting: false),
                                                            s1: .init(keptDate: nil, isAlerting: true)]
        let full = AlarmController.planAnnualSlots(dates: [extended, d3], existing: ringing) { _ in [s0, s1] }
        #expect(full.count == 1 && full[0].0 == d3 && full[0].1 == s0)
    }

    /// The verdicts docs/tests pins for hand-made recurrence envelopes, from the real
    /// decoder (the page must accept exactly what the app accepts).
    @Test func handMadeRecurrenceEnvelopesDecodeAsThePageExpects() {
        let end = Int(Date().timeIntervalSince1970) + 86400
        func link(_ annualJSON: String, keepPlus: Bool = false) -> URL {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+")
            if keepPlus { allowed.insert("+") }
            let value = annualJSON.addingPercentEncoding(withAllowedCharacters: allowed)!
            return URL(string: "https://mirrornotes.org/timer?id=a&label=C++&end=\(end)&dur=86400&kind=countdown&annual=\(value)")!
        }
        // Missing hour/minute/second mean 0.
        #expect(TimerPayload.from(url: link(#"{"version":1,"recurrence":{"month":3,"day":1,"timeZoneID":"GMT"}}"#)) != nil)
        // A non-integer weekday fails, even for a yearly rule that ignores it.
        #expect(TimerPayload.from(url: link(#"{"version":1,"recurrence":{"month":2,"day":29,"hour":9,"minute":30,"second":0,"timeZoneID":"GMT","weekday":"x"}}"#)) == nil)
        #expect(TimerPayload.from(url: link(#"{"version":1,"recurrence":{"month":2,"day":29,"hour":9,"minute":30,"second":0,"timeZoneID":"GMT","weekday":2.5}}"#)) == nil)
        // null is absent.
        #expect(TimerPayload.from(url: link(#"{"version":1,"recurrence":{"month":2,"day":29,"hour":null,"minute":30,"second":0,"timeZoneID":"GMT","weekday":null}}"#)) != nil)
        // A literal + (1.0.4–1.0.6 links) stays a +: "GMT+0530" and the label "C++".
        let plus = TimerPayload.from(url: link(#"{"version":1,"recurrence":{"month":2,"day":29,"hour":9,"minute":30,"second":0,"timeZoneID":"GMT+0530"}}"#, keepPlus: true))
        #expect(plus?.recurrence?.timeZoneID == "GMT+0530")
        #expect(plus?.label == "C++")
    }

    @Test func skippingAnOccurrenceCountsToTheNextOneOnce() {
        let now = date("2026-11-27T10:00:00Z")
        let weekly = TimerPayload.composeAnnual(label: "Gym", targetDate: date("2026-11-28T09:00:00Z"), timeZone: .gmt, frequency: .weekly, at: now)
        let skipped = weekly.skippingOccurrence(endingAt: weekly.endDate, at: now)
        #expect(skipped?.endDate == date("2026-12-05T09:00:00Z"))
        #expect(skipped?.isPaused == false)
        #expect(skipped?.updatedAt == now)
        // A second tap for the same occurrence doesn't skip another week.
        #expect(skipped?.skippingOccurrence(endingAt: weekly.endDate, at: now) == nil)
        // Paused: resumes counting to the next one.
        let paused = weekly.paused(at: now)
        #expect(paused.skippingOccurrence(endingAt: weekly.endDate, at: now)?.isPaused == false)
        // Not a repeating countdown.
        #expect(TimerPayload(label: "Tea", duration: 60).skippingOccurrence(endingAt: Date(), at: now) == nil)
    }
}
