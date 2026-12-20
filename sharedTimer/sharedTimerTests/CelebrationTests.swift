import CloudKit
import UserNotifications
import Foundation
import Testing
@testable import sharedTimer

/// Glass Room stage 9 (G10): celebrations travel with the timer, and a floating one
/// ends at the same wall-clock time on every person's own clock (owner's P1/P2).
struct CelebrationTests {
    private let london = TimeZone(identifier: "Europe/London")!
    private let pune = TimeZone(identifier: "Asia/Kolkata")!
    private let newYork = TimeZone(identifier: "America/New_York")!
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private var now: Date { date("2026-12-17T12:00:00Z") }

    private func newYear(floating: Bool = true, yearly: Bool = false, zone: TimeZone? = nil) -> TimerPayload {
        TimerPayload.composeCelebration(label: "New Year", target: date("2027-01-01T00:00:00Z"), message: "Happy New Year 2027!",
                                        emoji: ["🎆", "🥂", "✨"], effect: .fireworks, floating: floating, yearly: yearly,
                                        alarmEnabled: false, from: "Jordan", timeZone: zone ?? london, at: now)
    }

    /// Cross-check: a yearly celebration extended by 5 min shows its moment at the real
    /// end (00:05), not at the rule's 00:00 and then again at 00:05. A copy that rolled on
    /// to next year still shows this year's 00:00 moment within the hour (K3).
    @Test func anExtendedYearlyCelebrationShowsItsMomentAtItsRealEnd() throws {
        var made = newYear(floating: false, yearly: true)
        #expect(made.recurrence != nil)
        made.endDate = date("2027-01-01T00:05:00Z")
        made.extraTime = 300
        made.updatedAt = date("2026-12-31T23:58:00Z")
        #expect(made.recentCelebrationMoment(at: date("2027-01-01T00:00:30Z"), timeZone: london) == nil)
        #expect(made.recentCelebrationMoment(at: date("2027-01-01T00:02:00Z"), timeZone: london) == nil)
        let moment = try #require(made.recentCelebrationMoment(at: date("2027-01-01T00:05:10Z"), timeZone: london))
        #expect(moment.endDate == date("2027-01-01T00:05:00Z"))

        let plain = newYear(floating: false, yearly: true)
        let rolled = plain.advancedSequence(at: date("2027-01-01T00:30:00Z"), timeZone: london)
        #expect(rolled.endDate > date("2027-12-31T00:00:00Z"))
        let missed = try #require(rolled.recentCelebrationMoment(at: date("2027-01-01T00:30:00Z"), timeZone: london))
        #expect(missed.endDate == date("2027-01-01T00:00:00Z"))
        // Past the hour: nothing.
        #expect(rolled.recentCelebrationMoment(at: date("2027-01-01T01:05:00Z"), timeZone: london) == nil)
    }

    @Test func floatingMidnightIsMidnightOnEachClock() {
        let made = newYear()
        #expect(made.endDate == date("2027-01-01T00:00:00Z"))
        let inPune = made.advancedSequence(at: now, timeZone: pune)
        #expect(inPune.endDate == date("2026-12-31T18:30:00Z"))
        #expect(inPune.celebration?.zone == "Asia/Kolkata")
        // The countdown keeps its start, so the ring still means "elapsed since made".
        #expect(abs(inPune.endDate.addingTimeInterval(-inPune.duration).timeIntervalSince(now)) < 0.001)
        // Idempotent, and back again.
        #expect(inPune.projectedCelebration(in: pune).endDate == inPune.endDate)
        #expect(inPune.projectedCelebration(in: london).endDate == made.endDate)
    }

    @Test func fixedMomentIsTheSameInstantEverywhere() {
        let made = newYear(floating: false)
        #expect(made.advancedSequence(at: now, timeZone: pune).endDate == made.endDate)
    }

    @Test func anExtendMadeInOneZoneSurvivesReadingInAnother() {
        let extended = newYear().extended(by: 300)
        #expect(extended.advancedSequence(at: now, timeZone: london).endDate == date("2027-01-01T00:05:00Z"))
        // Read in Pune: 00:05 there, not snapped back to 00:00.
        #expect(extended.advancedSequence(at: now, timeZone: pune).endDate == date("2026-12-31T18:35:00Z"))
    }

    @Test func aResumeIsNotUndoneByTheProjection() {
        let paused = newYear().paused(at: now)
        #expect(paused.advancedSequence(at: now, timeZone: pune).pausedRemaining == paused.pausedRemaining)
        let resumed = paused.resumed(at: now.addingTimeInterval(600), timeZone: london)
        #expect(resumed.advancedSequence(at: now.addingTimeInterval(600), timeZone: london).endDate == resumed.endDate)
    }

    /// 1.0.15.1: a paused copy keeps the zone it was paused in; resumed in another zone,
    /// its new end is an instant on the resumer's clock. It used to be read as wall-clock
    /// time in the pauser's zone: London paused with 1 h left, resumed in Pune, read as
    /// 4.5 h in the past, and the moment never came.
    @Test func aResumeInAnotherZoneKeepsTheTimeLeft() throws {
        let paused = newYear().paused(at: now)                       // zone London
        let left = try #require(paused.pausedRemaining)
        let t = now.addingTimeInterval(600)
        let resumed = paused.resumed(at: t, timeZone: pune)
        #expect(resumed.celebration?.zone == "Asia/Kolkata")
        #expect(resumed.advancedSequence(at: t, timeZone: pune).endDate == t.addingTimeInterval(left))
        // Every other reader sees the same wall-clock end on their own clock.
        let inLondon = resumed.advancedSequence(at: t, timeZone: london)
        #expect(inLondon.endDate.timeIntervalSince(t.addingTimeInterval(left)) == 5.5 * 3600)
        // Yearly: the rule moves with it, so next year is the same wall time in Pune.
        let yearly = newYear(yearly: true).paused(at: now).resumed(at: t, timeZone: pune)
        #expect(yearly.recurrence?.timeZoneID == "Asia/Kolkata")
        #expect(yearly.advancedSequence(at: t, timeZone: pune).endDate == t.addingTimeInterval(left))
        // The new zone travels: iCloud and the link carry Pune, so New York reads the
        // same wall-clock end on its own clock instead of London's.
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: resumed.id))
        CloudSyncController.applyFields(from: resumed, to: record)
        let sent = try #require((record["celebrationData"] as? Data).flatMap(Celebration.decode))
        #expect(sent.zone == "Asia/Kolkata")
        let linked = try #require(TimerPayload.from(url: resumed.url()))
        #expect(linked.projectedCelebration(in: pune).endDate == resumed.endDate)
    }

    @Test func aYearlyRepeatInAnotherZoneIsNextYearsWallTimeHere() {
        let made = newYear(yearly: true)                              // zone London
        let t = date("2027-01-01T00:30:00Z")
        let again = made.repeated(at: t, timeZone: pune)
        #expect(again.recurrence?.timeZoneID == "Asia/Kolkata")
        // Midnight on 1 Jan 2028 in Pune, not London's midnight relabelled.
        #expect(again.endDate == date("2027-12-31T18:30:00Z"))
    }

    /// An edit picks its target on this clock: the zone moves here with it, and an
    /// unchanged target on a copy read from another zone isn't a move.
    @Test func editingOnAnotherClockKeepsTheShownEnd() {
        let made = newYear()                                          // zone London
        let inPune = made.advancedSequence(at: now, timeZone: pune)
        let renamed = made.edited(label: "NYE", alarmEnabled: false, vibrationEnabled: false,
                                  targetDate: inPune.endDate, at: now, timeZone: pune)
        #expect(renamed.advancedSequence(at: now, timeZone: pune).endDate == inPune.endDate)
        #expect(renamed.duration == inPune.duration)
        let moved = made.edited(label: "NYE", alarmEnabled: false, vibrationEnabled: false,
                                targetDate: date("2027-01-01T00:00:00Z"), at: now, timeZone: pune)
        #expect(moved.celebration?.zone == "Asia/Kolkata")
        #expect(moved.endDate == date("2027-01-01T00:00:00Z"))
        #expect(moved.advancedSequence(at: now, timeZone: pune).endDate == date("2027-01-01T00:00:00Z"))
    }

    /// Repeat on a one-off floating celebration starts a run of its length on the
    /// repeater's clock, wherever the copy came from.
    @Test func aRepeatInAnotherZoneRunsItsLengthFromNow() {
        let made = newYear()                                          // zone London
        let t = date("2027-01-01T00:30:00Z")
        let again = made.repeated(at: t, timeZone: pune)
        #expect(again.celebration?.zone == "Asia/Kolkata")
        #expect(again.advancedSequence(at: t, timeZone: pune).endDate == t.addingTimeInterval(again.duration))
    }

    @Test func yearlyFloatingMovesItsRuleIntoTheReadersZone() {
        let made = newYear(yearly: true)
        let inPune = made.advancedSequence(at: now, timeZone: pune)
        #expect(inPune.recurrence?.timeZoneID == "Asia/Kolkata")
        #expect(inPune.endDate == date("2026-12-31T18:30:00Z"))
        // After it passes, next year is midnight in Pune too.
        let later = inPune.advancedSequence(at: date("2027-01-02T00:00:00Z"), timeZone: pune)
        #expect(later.endDate == date("2027-12-31T18:30:00Z"))
    }

    @Test func aDSTGapTimeResolvesForward() {
        // 02:30 on 14 March 2027 doesn't exist in New York.
        var made = TimerPayload.composeCelebration(label: "Gap", target: date("2027-03-14T02:30:00Z"), message: "", emoji: [], effect: .calm,
                                                   floating: true, yearly: false, alarmEnabled: false, from: nil, timeZone: .gmt, at: now)
        made = made.advancedSequence(at: now, timeZone: newYork)
        // The first minute that exists, 03:00, as AnnualRecurrence and the web page.
        #expect(made.endDate == date("2027-03-14T07:00:00Z"))
    }

    @Test func linkRoundTripKeepsTheCelebration() throws {
        let made = newYear()
        let url = made.url()
        #expect(url.absoluteString.contains("cel="))
        let back = try #require(TimerPayload.from(url: url))
        #expect(back.celebration?.message == "Happy New Year 2027!")
        #expect(back.celebration?.emoji == ["🎆", "🥂", "✨"])
        #expect(back.celebration?.effect == .fireworks)
        #expect(back.celebration?.from == "Jordan")
        #expect(back.celebration?.floating == true)
    }

    @Test func aBrokenCelebrationLeavesAPlainCountdown() throws {
        let made = newYear(floating: false)
        var parts = URLComponents(url: made.url(), resolvingAgainstBaseURL: false)!
        parts.queryItems = parts.queryItems!.map { $0.name == "cel" ? URLQueryItem(name: "cel", value: "{nope") : $0 }
        let back = try #require(TimerPayload.from(url: parts.url!))
        #expect(back.celebration == nil)
        #expect(back.kind == .countdown)
    }

    @Test func aTimerNeverCarriesACelebration() {
        var timer = TimerPayload(label: "Tea", duration: 60)
        timer.celebration = Celebration(message: "Hi", emoji: [], effect: .calm, floating: false)
        #expect(!timer.url().absoluteString.contains("cel="))
    }

    @Test func longTextIsClampedByBytesSoItStillTravels() throws {
        let message = String(repeating: "新年快乐", count: 60)
        let made = TimerPayload.composeCelebration(label: "春节", target: date("2027-02-06T00:00:00Z"), message: message,
                                                   emoji: ["🧧"], effect: .confetti, floating: false, yearly: false,
                                                   alarmEnabled: false, from: String(repeating: "龙", count: 80), timeZone: pune, at: now)
        let celebration = try #require(made.celebration)
        #expect(celebration.isValid)
        #expect(celebration.message.utf8.count <= Celebration.maxMessageBytes)
        #expect(Celebration.encode(celebration) != nil)
        let back = try #require(TimerPayload.from(url: made.url()))
        #expect(back.celebration == celebration)
    }

    @Test func emojiKeepsThreeSingleCharacters() {
        #expect(Celebration.emoji(from: "🎆 🥂✨🎉") == ["🎆", "🥂", "✨"])
        #expect(Celebration.emoji(from: "👨‍👩‍👧🇮🇳") == ["👨‍👩‍👧", "🇮🇳"])
        // One the celebration can't carry (41 bytes) is left out in the field too.
        #expect(Celebration.emoji(from: "👨🏽‍👩🏽‍👧🏽‍👦🏽🎉") == ["🎉"])
    }

    /// An extended celebration read in another zone keeps its extends and its start.
    @Test func anExtendedCelebrationKeepsItsRingInAnotherZone() {
        let extended = newYear().extended(by: 600)
        let inPune = extended.advancedSequence(at: now, timeZone: pune)
        #expect(inPune.extraTime == 600)
        #expect(abs(inPune.endDate.addingTimeInterval(-inPune.span).timeIntervalSince(now)) < 0.001)
    }

    @Test func aNameIsTrimmed() {
        let made = TimerPayload.composeCelebration(label: "  Party \n", target: now.addingTimeInterval(3600), message: "Hi", emoji: [],
                                                   effect: .calm, floating: true, yearly: false, alarmEnabled: false, from: nil, timeZone: london, at: now)
        #expect(made.label == "Party")
    }

    @Test func jsonStoreKeepsItAndToleratesJunk() throws {
        let made = newYear()
        let data = try JSONEncoder().encode([made])
        #expect(try JSONDecoder().decode([TimerPayload].self, from: data).first?.celebration == made.celebration)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? [String: Any])
        object["celebration"] = ["effect": "laser", "floating": true]   // floating with no zone: invalid
        let junk = try JSONDecoder().decode(TimerPayload.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(junk.celebration == nil)
        #expect(junk.id == made.id)
    }

    @Test func cloudKitRoundTripAndTimingKey() throws {
        let made = newYear(yearly: true)
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: made.id))
        CloudSyncController.applyFields(from: made, to: record)
        #expect(record["celebrationData"] != nil)
        #expect(CloudSyncController.timingKeys.contains("celebrationData"))
        let back = try #require(CloudSyncController.makePayload(from: record))
        #expect(back.celebration?.message == made.celebration?.message)
        record["celebrationData"] = Data("{}".utf8) as CKRecordValue
        #expect(CloudSyncController.makePayload(from: record)?.celebration == nil)
    }

    @Test func aCopyFromAnotherZoneIsNotAChange() {
        let mine = newYear().advancedSequence(at: now, timeZone: .current)
        // What a phone in Auckland pushes: the same celebration read on its clock.
        let theirs = newYear().projectedCelebration(in: TimeZone(identifier: "Pacific/Auckland")!)
        #expect(theirs.endDate != mine.endDate || TimeZone.current.identifier == "Pacific/Auckland")
        #expect(!CloudSyncController.pulledCopyDiffers(stored: mine, pulled: theirs))
        #expect(!TimerStore.finishMoved(from: mine, to: theirs))
        #expect(CloudSyncController.changedFields(from: mine, to: theirs, at: now).isEmpty)
    }

    @Test func presetsFillTheBoardsValues() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = london
        let values = NewCelebrationSheet.values(for: .newYear, at: now, calendar: calendar)
        #expect(values.target == date("2027-01-01T00:00:00Z"))
        #expect(values.message.contains("2027"))
        #expect(values.emoji == "🎆🥂✨")
        #expect(values.floating && !values.yearly)
        #expect(NewCelebrationSheet.values(for: .birthday, at: now, calendar: calendar).yearly)
        #expect(!NewCelebrationSheet.values(for: .launch, at: now, calendar: calendar).floating)
    }

    /// Christmas is the next 25 December strictly after now, every year; Holidays is a
    /// date the person picks. New Year and Christmas read the Gregorian year whatever
    /// calendar the phone uses (a Japanese calendar said "Happy New Year 9!").
    @Test func christmasAndHolidayPresets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = london
        let christmas = { (now: String) in NewCelebrationSheet.values(for: .christmas, at: date(now), calendar: calendar) }
        #expect(christmas("2026-12-24T23:59:00Z").target == date("2026-12-25T00:00:00Z"))
        #expect(christmas("2026-12-25T00:00:00Z").target == date("2027-12-25T00:00:00Z"))
        #expect(christmas("2026-12-25T10:00:00Z").target == date("2027-12-25T00:00:00Z"))
        #expect(christmas("2026-12-26T09:00:00Z").target == date("2027-12-25T00:00:00Z"))
        let merry = christmas("2026-12-18T12:00:00Z")
        #expect(merry.name == String(localized: "Christmas"))
        #expect(merry.message == String(localized: "Merry Christmas!"))
        #expect(merry.emoji == "🎄🎁⭐" && merry.effect == .emojiRain)
        #expect(merry.floating && merry.yearly)

        let holidays = NewCelebrationSheet.values(for: .holidays, at: now, calendar: calendar)
        #expect(holidays.name == String(localized: "Holidays") && holidays.message == String(localized: "Happy holidays!"))
        #expect(holidays.emoji == "✨🕯️🎉" && holidays.floating && !holidays.yearly)
        #expect(holidays.target > now)
        #expect(NewCelebrationSheet.values(for: .newYear, at: now, calendar: calendar).effect == .fireworks)

        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = london
        #expect(NewCelebrationSheet.values(for: .newYear, at: now, calendar: japanese).target == date("2027-01-01T00:00:00Z"))
        #expect(NewCelebrationSheet.values(for: .newYear, at: now, calendar: japanese).message.contains("2027"))
        #expect(NewCelebrationSheet.values(for: .christmas, at: now, calendar: japanese).target == date("2026-12-25T00:00:00Z"))
        #expect(NewCelebrationSheet.Preset.allCases == [.newYear, .christmas, .birthday, .holidays, .launch, .custom])
    }

    /// The Christmas preset made in London is midnight on 25 December on a Pune clock,
    /// and after it passes, next year's is too.
    @Test func christmasMadeInOneZoneIsMidnightInTheReaders() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = london
        let values = NewCelebrationSheet.values(for: .christmas, at: now, calendar: calendar)
        let made = TimerPayload.composeCelebration(label: values.name, target: values.target, message: values.message,
                                                   emoji: Celebration.emoji(from: values.emoji), effect: values.effect,
                                                   floating: values.floating, yearly: values.yearly, alarmEnabled: false,
                                                   from: nil, timeZone: london, at: now)
        let inPune = made.advancedSequence(at: now, timeZone: pune)
        #expect(inPune.endDate == date("2026-12-24T18:30:00Z"))
        #expect(inPune.advancedSequence(at: now, timeZone: pune).endDate == inPune.endDate)
        // 00:30 on the 25th in Pune, still the 24th in London: Pune's has passed.
        let after = inPune.advancedSequence(at: date("2026-12-24T19:00:00Z"), timeZone: pune)
        #expect(after.endDate == date("2027-12-24T18:30:00Z"))
        #expect(made.advancedSequence(at: date("2026-12-24T19:00:00Z"), timeZone: london).endDate == date("2026-12-25T00:00:00Z"))
    }

    @MainActor @Test func nextYearMovesAOneOffOnAYearAndItsMessage() throws {
        let made = newYear()
        let t = date("2027-01-01T00:01:00Z")
        let next = try #require(ContentView.celebrationNextYear(made, at: t, timeZone: london))
        #expect(next.endDate == date("2028-01-01T00:00:00Z"))
        #expect(next.celebration?.message == "Happy New Year 2028!")
        #expect(ContentView.celebrationNextYear(newYear(yearly: true), at: t, timeZone: london) == nil)
        // Read on a Pune clock: next year's midnight there.
        let inPune = try #require(ContentView.celebrationNextYear(made, at: t, timeZone: pune))
        #expect(inPune.endDate == date("2027-12-31T18:30:00Z"))
        #expect(inPune.celebration?.zone == "Asia/Kolkata")
    }

    /// Owner's pick (2026-12-19): Next year / Repeat on a shared floating celebration
    /// stays on this phone, so the first person past midnight doesn't move everyone
    /// further west on before their moment.
    @Test func aSharedCelebrationsNextRunStaysOnThisPhone() {
        let made = newYear()
        for action in ["repeated", "advanced", "nextYear"] {
            #expect(CloudSyncController.staysOnThisPhone(made, action: action, isShared: true))
            #expect(!CloudSyncController.staysOnThisPhone(made, action: action, isShared: false))
        }
        #expect(!CloudSyncController.staysOnThisPhone(made, action: "paused", isShared: true))
        #expect(!CloudSyncController.staysOnThisPhone(newYear(floating: false), action: "repeated", isShared: true))
        var plain = made
        plain.celebration = nil
        #expect(!CloudSyncController.staysOnThisPhone(plain, action: "repeated", isShared: true))
    }

    /// Launch at 09:00 the next day, even when clocks go forward that night.
    @Test func launchIsNineInTheMorningOnADSTDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYork
        let values = NewCelebrationSheet.values(for: .launch, at: date("2027-03-13T17:00:00Z"), calendar: calendar)
        #expect(calendar.component(.hour, from: values.target) == 9)
        #expect(calendar.component(.day, from: values.target) == 14)
    }

    @MainActor @Test func theForegroundMovesAFloatingCelebrationToThisClock() {
        let other = TimeZone.current.identifier == "Pacific/Auckland" ? london : TimeZone(identifier: "Pacific/Auckland")!
        let made = TimerPayload.composeCelebration(label: "Party", target: Date().addingTimeInterval(86400 * 30), message: "Hi", emoji: [],
                                                   effect: .calm, floating: true, yearly: false, alarmEnabled: false, from: nil, timeZone: other)
        let result = ContentView.rederivedSequences([made])
        #expect(result.moved.count == 1)
        #expect(result.moved.first?.celebration?.zone == TimeZone.current.identifier)
        #expect(ContentView.rederivedSequences(result.timers).moved.isEmpty)
    }

    @Test func aQuietCelebrationEndsWithItsWordsAndTheTone() throws {
        let made = TimerPayload.composeCelebration(label: "New Year", target: now.addingTimeInterval(3600), message: "Happy New Year 2027!",
                                                   emoji: ["🎆", "🥂"], effect: .fireworks, floating: false, yearly: false,
                                                   alarmEnabled: false, from: nil, timeZone: london, at: now)
        let request = try #require(NotificationScheduler.requests(for: made, at: now).first)
        #expect(request.content.body == "Happy New Year 2027! 🎆 🥂")
        #expect(request.content.sound != nil)
        #expect(request.content.sound != .default)
        // Alarm on, AlarmKit not allowed: the loud fallback keeps the words too.
        let loud = TimerPayload.composeCelebration(label: "New Year", target: now.addingTimeInterval(3600), message: "Happy New Year 2027!",
                                                   emoji: [], effect: .fireworks, floating: false, yearly: false,
                                                   alarmEnabled: true, from: nil, timeZone: london, at: now)
        #expect(try #require(NotificationScheduler.requests(for: loud, at: now).first).content.body == "Happy New Year 2027!")
    }

    /// Cross-check W8: the moment's caption names a city only for a city zone.
    @Test func theMomentNamesACityOnlyForACityZone() {
        #expect(CelebrationMomentView.hasCity(TimeZone(identifier: "Asia/Kolkata")!))
        #expect(CelebrationMomentView.hasCity(TimeZone(identifier: "America/Argentina/Buenos_Aires")!))
        #expect(!CelebrationMomentView.hasCity(TimeZone(identifier: "GMT")!))
        #expect(!CelebrationMomentView.hasCity(TimeZone(identifier: "UTC")!))
        #expect(!CelebrationMomentView.hasCity(TimeZone(identifier: "Etc/GMT+5")!))
    }

    /// A leap-day one-off: Next year from a common year's 28 Feb comes back to 29 Feb in
    /// the next leap year; the time of day stays. Copies from before the anchor keep the
    /// old rule.
    @Test func nextYearReturnsToALeapDay() throws {
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = utc
        let made = ISO8601DateFormatter().date(from: "2027-12-01T00:00:00Z")!
        let target = ISO8601DateFormatter().date(from: "2028-02-29T18:30:00Z")!
        var leap = TimerPayload.composeCelebration(label: "Leap", target: target, message: "Leap 2028", emoji: [], effect: .confetti,
                                                   floating: false, yearly: false, alarmEnabled: false, from: nil, timeZone: utc, at: made)
        #expect(leap.celebration?.anchorMonth == 2 && leap.celebration?.anchorDay == 29)
        func next(_ p: TimerPayload) throws -> TimerPayload {
            try #require(ContentView.celebrationNextYear(p, at: p.endDate.addingTimeInterval(60), timeZone: utc))
        }
        leap = try next(leap)                                       // 2029-02-28
        #expect(calendar.dateComponents([.year, .month, .day, .hour, .minute], from: leap.endDate)
                == DateComponents(year: 2029, month: 2, day: 28, hour: 18, minute: 30))
        leap = try next(leap)                                       // 2030
        leap = try next(leap)                                       // 2031
        leap = try next(leap)                                       // 2032
        #expect(calendar.dateComponents([.year, .month, .day], from: leap.endDate) == DateComponents(year: 2032, month: 2, day: 29))
        #expect(leap.celebration?.message == "Leap 2032")
        // It survives the envelope.
        let celebration = try #require(leap.celebration)
        let data = try #require(Celebration.encode(celebration))
        #expect(Celebration.decode(data)?.anchorDay == 29)
        // An anchor out of range is dropped; the celebration stays (cross-check).
        var bad = celebration
        bad.anchorMonth = 13
        let badData = try #require(Celebration.encode(bad))
        let read = try #require(Celebration.decode(badData))
        #expect(read.anchorMonth == nil && read.anchorDay == nil && read.message == "Leap 2032")
        // No anchor (made before 1.0.16): a year on from the shown day.
        #expect(ContentView.nextYearTarget(after: ISO8601DateFormatter().date(from: "2029-02-28T10:00:00Z")!, anchorMonth: nil, anchorDay: nil, calendar: calendar)
                == ISO8601DateFormatter().date(from: "2030-02-28T10:00:00Z"))
    }

    /// Audit, celebrations caption: an extended run that ended with the app closed shows
    /// its real end on opening, not the rule's time; without it known, the rule's.
    @Test func aMissedExtendedMomentShowsItsRealEnd() throws {
        let rule = Date().addingTimeInterval(-30 * 60)
        let made = rule.addingTimeInterval(-86400)
        let party = TimerPayload.composeCelebration(label: "Party", target: rule, message: "", emoji: [], effect: .confetti,
                                                    floating: false, yearly: true, alarmEnabled: false, from: nil, at: made)
        let movedOn = party.advancedRecurrence(at: rule.addingTimeInterval(11 * 60))
        #expect(movedOn.endDate > rule.addingTimeInterval(86400))
        let realEnd = rule.addingTimeInterval(10 * 60)
        let shown = try #require(movedOn.recentCelebrationMoment(at: Date(), runEnd: realEnd))
        #expect(abs(shown.endDate.timeIntervalSince(realEnd)) < 1)
        let ruleOnly = try #require(movedOn.recentCelebrationMoment(at: Date()))
        #expect(abs(ruleOnly.endDate.timeIntervalSince(rule)) < 1)
        // Extended past the hour after its rule time: still its moment, at its real end.
        let lateRule = Date().addingTimeInterval(-80 * 60)
        let late = TimerPayload.composeCelebration(label: "Late", target: lateRule, message: "", emoji: [], effect: .confetti,
                                                   floating: false, yearly: true, alarmEnabled: false, from: nil, at: lateRule.addingTimeInterval(-86400))
            .advancedRecurrence(at: Date())
        let lateMoment = try #require(late.recentCelebrationMoment(at: Date(), runEnd: Date().addingTimeInterval(-5 * 60)))
        #expect(abs(lateMoment.endDate.timeIntervalSince(Date().addingTimeInterval(-5 * 60))) < 2)
        // A recorded end still ahead (read on another clock) never hides the moment.
        let ahead = try #require(movedOn.recentCelebrationMoment(at: Date(), runEnd: Date().addingTimeInterval(3 * 3600)))
        #expect(abs(ahead.endDate.timeIntervalSince(rule)) < 1)
    }

    /// The anchor is read on the celebration's own clock: a fixed one made in Tokyo for
    /// 1 Jan, Next year read in New York, lands a year on, not a day.
    @Test func nextYearAcrossZonesIsAYear() throws {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!, newYork = TimeZone(identifier: "America/New_York")!
        let iso = ISO8601DateFormatter()
        let target = iso.date(from: "2027-12-31T15:00:00Z")!            // 1 Jan 2028 00:00 Tokyo
        let made = iso.date(from: "2027-12-01T00:00:00Z")!
        let party = TimerPayload.composeCelebration(label: "New Year", target: target, message: "", emoji: [], effect: .fireworks,
                                                    floating: false, yearly: false, alarmEnabled: false, from: nil, timeZone: tokyo, at: made)
        let next = try #require(ContentView.celebrationNextYear(party, at: target.addingTimeInterval(60), timeZone: newYork))
        #expect(next.endDate == iso.date(from: "2028-12-31T15:00:00Z"))
    }

    /// Extended past midnight (anchor 31 Dec, end 1 Jan 00:04): a plain year on.
    @Test func nextYearAfterAnExtendPastMidnightIsAYear() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let iso = ISO8601DateFormatter()
        #expect(ContentView.nextYearTarget(after: iso.date(from: "2028-01-01T00:04:00Z")!, anchorMonth: 12, anchorDay: 31, calendar: utc)
                == iso.date(from: "2029-01-01T00:04:00Z"))
    }

    /// Changing only the time of a 29 Feb shown as 28 Feb keeps the 29th; a new day
    /// moves the anchor.
    @Test func editingTheTimeKeepsTheLeapDay() throws {
        let utc = TimeZone(identifier: "UTC")!
        let iso = ISO8601DateFormatter()
        var party = TimerPayload.composeCelebration(label: "Leap", target: iso.date(from: "2029-02-28T18:00:00Z")!, message: "", emoji: [],
                                                    effect: .confetti, floating: false, yearly: false, alarmEnabled: false, from: nil,
                                                    timeZone: utc, at: iso.date(from: "2029-01-01T00:00:00Z")!)
        party.celebration?.anchorDay = 29
        let now = iso.date(from: "2029-02-01T00:00:00Z")!
        let retimed = party.edited(label: "Leap", alarmEnabled: false, vibrationEnabled: false,
                                   targetDate: iso.date(from: "2029-02-28T20:00:00Z")!, at: now, timeZone: utc)
        #expect(retimed.celebration?.anchorDay == 29)
        let moved = party.edited(label: "Leap", alarmEnabled: false, vibrationEnabled: false,
                                 targetDate: iso.date(from: "2029-03-02T20:00:00Z")!, at: now, timeZone: utc)
        #expect(moved.celebration?.anchorMonth == 3 && moved.celebration?.anchorDay == 2)
    }

    /// Audit, celebrations #6: the New Celebration footer's city is in the reader's
    /// language, and a zone with no city has none.
    @Test func theCityIsInTheReadersLanguage() {
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        #expect(CelebrationMomentView.cityName(of: kolkata, locale: Locale(identifier: "en_US")) == "Kolkata")
        #expect(CelebrationMomentView.cityName(of: kolkata, locale: Locale(identifier: "hi_IN")) != "Kolkata")
        #expect(CelebrationMomentView.cityName(of: TimeZone(identifier: "Etc/GMT+5")!) == nil)
    }

    /// Audit, celebrations #2: a repeating celebration extended past its rule's time was
    /// shown at its real end; found again on open at the rule's time, it's already seen.
    /// A one-off keeps the 60 s match.
    @Test func anExtendedRepeatingMomentIsntShownTwice() {
        let id = "cel-seen-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let rule = Date(timeIntervalSince1970: 1_800_000_000)
        TimerStore.markCelebrationSeen(id: id, end: rule.addingTimeInterval(300))
        #expect(!TimerStore.isCelebrationSeen(id: id, end: rule))
        #expect(TimerStore.isCelebrationSeen(id: id, end: rule, after: TimerPayload.overtimeLimit))
        #expect(!TimerStore.isCelebrationSeen(id: id, end: rule.addingTimeInterval(-3600), after: TimerPayload.overtimeLimit))
    }

    /// Audit, celebrations #4: a moment that waited for a sheet shows only within the
    /// hour of its end and only if not seen meanwhile.
    /// Through the store: an extended yearly run that ended, then the copy the clock
    /// moved to next year, records the run's real end, and the missed moment says it.
    @Test func theStoreRecordsAnExtendedRunsRealEnd() throws {
        let rule = Date().addingTimeInterval(-30 * 60)
        var party = TimerPayload.composeCelebration(label: "Party", target: rule, message: "", emoji: [], effect: .confetti,
                                                    floating: false, yearly: true, alarmEnabled: false, from: nil, at: rule.addingTimeInterval(-86400))
        party = party.extended(by: 600)
        party.updatedAt = rule.addingTimeInterval(-60)   // extended before it ended
        defer { TimerStore.delete(id: party.id) }
        TimerStore.save(party)
        let movedOn = party.advancedRecurrence(at: Date())
        #expect(movedOn.endDate > Date().addingTimeInterval(86400))
        TimerStore.save(movedOn)
        let realEnd = try #require(TimerStore.celebrationRunEnd(id: party.id))
        #expect(abs(realEnd.timeIntervalSince(rule.addingTimeInterval(600))) < 1)
        let moment = try #require(TimerStore.unseenCelebrationMoment(movedOn, at: Date()))
        #expect(abs(moment.endDate.timeIntervalSince(realEnd)) < 1)
    }

    @Test func aWaitingMomentExpiresAfterTheHour() {
        var moment = TimerPayload.composeCelebration(label: "New Year", target: Date().addingTimeInterval(60), message: "Hi",
                                                     emoji: [], effect: .confetti, floating: false, yearly: false,
                                                     alarmEnabled: false, from: nil)
        moment.endDate = Date().addingTimeInterval(-120)
        defer { TimerStore.delete(id: moment.id) }
        // Deleted meanwhile: nothing to show.
        #expect(!ContentView.momentStillDue(moment, at: Date()))
        TimerStore.save(moment)
        #expect(ContentView.momentStillDue(moment, at: Date()))
        #expect(!ContentView.momentStillDue(moment, at: Date().addingTimeInterval(4000)))
        TimerStore.markCelebrationSeen(id: moment.id, end: moment.endDate)
        #expect(!ContentView.momentStillDue(moment, at: Date()))
    }
}
