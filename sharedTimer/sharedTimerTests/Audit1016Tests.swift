import CloudKit
import Foundation
import os
import Testing
import UserNotifications
@testable import sharedTimer

/// Fixes from the 1.0.16 audit and its cross-checks (2026-12-19). Many pin the pure rule
/// a fix calls (`keepsOwed`, `peekBasedIDs`, `acceptFailureRetryable`, …), not its call
/// site, which needs CloudKit or AlarmKit: those still pass with the call removed.
/// Serialized: two tests read and bump the process-wide token generation.
@Suite(.serialized) struct Audit1016Tests {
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

    /// Cross-check X2: a repeat's slot that fired a moment ago (not alerting yet) isn't
    /// free for the next date; the planner then picks another slot.
    @Test func aJustFiredRepeatSlotIsNotGivenTheNextDate() {
        let now = Date()
        #expect(AlarmController.annualSlotBusy(alerting: false, scheduled: now.addingTimeInterval(-2), paused: false, now: now))
        #expect(AlarmController.annualSlotBusy(alerting: true, scheduled: nil, paused: true, now: now))
        #expect(!AlarmController.annualSlotBusy(alerting: false, scheduled: now.addingTimeInterval(-2), paused: true, now: now))
        #expect(!AlarmController.annualSlotBusy(alerting: false, scheduled: now.addingTimeInterval(-30), paused: false, now: now))
        #expect(!AlarmController.annualSlotBusy(alerting: false, scheduled: now.addingTimeInterval(60), paused: false, now: now))
        let fired = UUID(), free = UUID()
        let next = now.addingTimeInterval(86_400)
        let planned = AlarmController.planAnnualSlots(
            dates: [next],
            existing: [fired: .init(keptDate: nil, isAlerting: AlarmController.annualSlotBusy(alerting: false, scheduled: now.addingTimeInterval(-1), paused: false, now: now))],
            slots: { _ in [fired, free] })
        #expect(planned.map(\.1) == [free])
    }

    /// Cross-check X1: a monthly 31st shown on 30 Apr, made yearly, became 31 April — an
    /// invalid rule that stopped the stored timer decoding (it vanished from the list).
    @Test func monthlyThirtyFirstToYearlyInAShortMonthStaysValid() throws {
        let made = date("2026-01-31T17:00:00Z")                      // 31 Jan, 09:00 LA
        let monthly = TimerPayload.composeAnnual(label: "Rent", targetDate: made.addingTimeInterval(3600), timeZone: la, frequency: .monthly, at: made)
        #expect(monthly.recurrence?.day == 31)
        let now = date("2026-04-10T20:00:00Z")
        let shown = monthly.advancedSequence(at: now)                // 30 Apr (clamped)
        #expect(calendar(la).component(.day, from: shown.endDate) == 30)
        let yearly = shown.edited(label: "Rent", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .yearly, at: now)
        let rule = try #require(yearly.recurrence)
        #expect(rule.isValid)
        #expect(rule.month == 4 && rule.day == 30)
        #expect(yearly.endDate == shown.endDate)
        // It survives a save and a load.
        let data = try JSONEncoder().encode(yearly)
        #expect((try? JSONDecoder().decode(TimerPayload.self, from: data)) != nil)
        // Shown on 28 Feb of a common year: yearly on the 28th, not a leap day.
        let feb = monthly.advancedSequence(at: date("2027-02-10T20:00:00Z"))
        #expect(calendar(la).component(.day, from: feb.endDate) == 28)
        let febYearly = feb.edited(label: "Rent", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .yearly, at: date("2027-02-10T20:00:00Z"))
        #expect(febYearly.recurrence?.month == 2 && febYearly.recurrence?.day == 28)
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

    /// C3: a sequence starting in five days gets an entry at every midnight before it,
    /// so the widget never says "Tomorrow" on the start's own morning.
    @Test func scheduledWidgetRollsOverEveryMidnightBeforeTheStart() {
        let now = Date()
        let cal = Calendar.current
        let start = cal.date(byAdding: .hour, value: 7, to: cal.date(byAdding: .day, value: 5, to: cal.startOfDay(for: now))!)!
        let payload = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 60)], loopCount: 1, startDate: start)
        let dates = TimerWidgetSnapshot.timeline(payload: payload, at: now).map(\.date)
        for day in 1...5 {
            #expect(dates.contains(cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: now))!))
        }
        #expect(dates.contains(start))
    }

    /// C5: a repeating countdown stays in Spotlight past its current occurrence.
    @MainActor @Test func repeatingCountdownStaysSearchable() throws {
        let now = date("2026-12-19T20:00:00Z")
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: date("2026-12-20T17:00:00Z"), timeZone: la, frequency: .yearly, at: now)
        let entry = try #require(TimerSpotlightIndex.entries(from: [yearly], at: now).first)
        #expect(entry.expirationDate == .distantFuture)
    }

    /// C7: no undo is offered for Add Time on a repeating countdown (Remove Time refuses it).
    @Test func addTimeOnARepeatOffersNoUndo() {
        let now = date("2026-12-19T20:00:00Z")
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: date("2026-12-20T17:00:00Z"), timeZone: la, frequency: .yearly, at: now)
        #expect(!TimerIntentActions.canUndo(.extend(minutes: 5), on: yearly))
        #expect(TimerIntentActions.canUndo(.extend(minutes: 5), on: TimerPayload(label: "Tea", duration: 300)))
        #expect(TimerIntentActions.canUndo(.pause, on: yearly))
    }

    /// C9: a Watch tap that crossed a phase boundary is refused, not applied to the next phase.
    @Test func watchCommandForAnEndedPhaseIsRefused() {
        let start = Date().addingTimeInterval(-90)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 300)]
        let seq = TimerPayload.composeSequence(phases: phases, loopCount: 1, startDate: start)
        let shownEnd = start.addingTimeInterval(60)                    // "Work", as the watch showed it
        let now = seq.advancedSequence()                               // "Rest" by now
        #expect(!WatchCommandCheck.matchesShownOccurrence(now, shownEnd: shownEnd))
        #expect(WatchCommandCheck.matchesShownOccurrence(now, shownEnd: now.endDate))
        let plain = TimerPayload(label: "Tea", duration: 300)
        #expect(WatchCommandCheck.matchesShownOccurrence(plain, shownEnd: plain.endDate.addingTimeInterval(-60)))
    }

    /// C10: Siri's suggestions put the timer with the least time left first, paused ones included.
    @Test func siriSuggestionsSortByTimeLeft() {
        let now = Date()
        // Paused a day ago with an hour left: its stored end is long past.
        let paused = TimerPayload(id: "p", label: "Paused", endDate: now.addingTimeInterval(-82800), duration: 7200, pausedRemaining: 3600)
        let soon = TimerPayload(id: "s", label: "Soon", endDate: now.addingTimeInterval(120), duration: 300)
        let choices = TimerChoiceQuery.choices(from: [paused, soon], at: now)
        #expect(choices.map(\.label) == ["Soon", "Paused"])
    }

    /// AL4: a swiped-away quiet card isn't requested again for the same run; a new run
    /// (Repeat, Resume, Extend) or the same run 8 h on (iOS ended it) may get one.
    @Test func dismissedCardStaysDismissedForTheSameRun() {
        let saved = CardMemory.defaults
        CardMemory.defaults = UserDefaults(suiteName: "Audit1016.CardMemory.\(UUID().uuidString)")
        defer { CardMemory.defaults = saved }
        let now = Date()
        let quiet = TimerPayload(label: "Tea", duration: 600, alarmEnabled: false, vibrationEnabled: false)
        #expect(CardMemory.mayRequest(quiet, at: now))
        CardMemory.noteRequested(quiet, at: now)
        #expect(!CardMemory.mayRequest(quiet, at: now.addingTimeInterval(60)))
        #expect(CardMemory.mayRequest(quiet.extended(by: 60), at: now.addingTimeInterval(60)))
        #expect(CardMemory.mayRequest(quiet.repeated(at: now.addingTimeInterval(60)), at: now.addingTimeInterval(60)))
        #expect(CardMemory.mayRequest(quiet.paused(at: now.addingTimeInterval(60)), at: now.addingTimeInterval(60)))
        #expect(CardMemory.mayRequest(quiet, at: now.addingTimeInterval(CardMemory.systemLifetime)))
        // A sequence keeps one run across its phases.
        let seq = TimerPayload.composeSequence(phases: [SequencePhase(label: "A", duration: 60), SequencePhase(label: "B", duration: 60)], loopCount: 1)
        CardMemory.noteRequested(seq, at: now)
        #expect(!CardMemory.mayRequest(seq.advancedSequence(at: now.addingTimeInterval(70)), at: now.addingTimeInterval(70)))
    }

    /// AL5: a daily alarm still ringing keeps its slot and all eight upcoming dates are armed.
    @Test func ringingDailySlotLeavesRoomForEightDates() {
        let ids = AlarmController.annualSlotIDs(timerID: "daily", year: 2026, frequency: .daily)
        let base = date("2026-12-01T17:00:00Z")
        let dates = (1...8).map { base.addingTimeInterval(Double($0) * 86400) }
        let existing: [UUID: AlarmController.AnnualSlot] = [ids[0]: .init(keptDate: nil, isAlerting: true)]
        let planned = AlarmController.planAnnualSlots(dates: dates, existing: existing) { _ in ids }
        #expect(planned.count == 8)
        #expect(!planned.contains { $0.1 == ids[0] })
    }

    /// AL8: a daily countdown's heads-ups cover tomorrow's occurrence too, with their own ids.
    @Test func repeatRemindersCoverTheNextOccurrence() {
        let now = date("2026-12-19T15:00:00Z")
        let daily = TimerPayload.composeAnnual(label: "Pills", targetDate: date("2026-12-19T17:00:00Z"), timeZone: la, frequency: .daily, at: now)
        let planned = TimerReminders.planned(for: daily, choices: [.oneHour], at: now)
        #expect(planned.map(\.fire) == [date("2026-12-19T16:00:00Z"), date("2026-12-20T16:00:00Z")])
        #expect(Set(planned.map { TimerReminders.identifier(daily.id, $0.reminder, occurrence: $0.occurrence) }).count == 2)
        // A plain timer stays one run.
        #expect(TimerReminders.planned(for: TimerPayload(label: "Tea", duration: 600), choices: [.fiveMinutes], at: Date()).count == 1)
    }

    /// Y2: a peek saves only over the copy it read; a newer one stored meanwhile wins.
    @Test func peekNeverStoresOverANewerCopy() {
        let now = Date()
        var read = TimerPayload(id: "y2", label: "Tea", endDate: now.addingTimeInterval(600), duration: 600, updatedAt: now.addingTimeInterval(-60))
        #expect(TimerStore.unchangedSince(read, current: read))
        #expect(TimerStore.unchangedSince(nil, current: nil))
        var paused = read.paused(at: now)
        paused.updatedAt = now
        #expect(!TimerStore.unchangedSince(read, current: paused))     // the app's pull stored a pause
        #expect(!TimerStore.unchangedSince(read, current: nil))        // deleted meanwhile
        #expect(!TimerStore.unchangedSince(nil, current: read))        // added meanwhile
        read.label = "Renamed"                                          // same stamp and finish
        #expect(TimerStore.unchangedSince(read, current: paused.resumed(at: now)) == false)
    }

    /// Y4: Cancel's silent snapshot sends its toggles, so other phones don't ring for it.
    @Test func cancelledSequencePushesItsSilentToggles() {
        let now = Date()
        let running = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 600), SequencePhase(label: "Rest", duration: 300)], loopCount: 1)
        var cancelled = running
        var info = cancelled.sequence!
        info.phaseIndex = 0
        info.loopIndex = info.loopCount
        cancelled.sequence = info
        cancelled.endDate = now
        cancelled.alarmEnabled = false
        cancelled.vibrationEnabled = false
        let fields = CloudSyncController.changedFields(from: running, to: cancelled, at: now)
        #expect(fields.contains(.alarm) && fields.contains(.vibration))
        // A running sequence's phase change still isn't a toggle change.
        #expect(!CloudSyncController.changedFields(from: running, to: running.advancedSequence(at: now.addingTimeInterval(700)), at: now.addingTimeInterval(700)).contains(.alarm))
    }

    /// Y6: a pull that began before tokens were cleared doesn't save its tokens back.
    @Test func tokensClearedDuringAPullStayCleared() {
        let batch = CloudSyncController.PullBatch()
        #expect(batch.mayCommitTokens)
        CloudSyncController.tokensClearedFromOutside()
        #expect(!batch.mayCommitTokens)
        #expect(CloudSyncController.PullBatch().mayCommitTokens)
    }

    /// Cross-check Y6: a clear from outside waits for a commit holding the token lock,
    /// so the commit's check and saves can't straddle it.
    @Test func aClearFromOutsideWaitsForACommitInProgress() async {
        let batch = CloudSyncController.PullBatch()
        let held = DispatchSemaphore(value: 0)
        // Ordered, not timed: on a busy CI runner this thread was paused past the
        // holder's whole 0.3 s between `held.wait()` and starting a clock.
        let releasedAt = Locked<Date?>(nil)
        DispatchQueue.global().async {
            CloudSyncController.tokenWrites.withLock {
                held.signal()
                Thread.sleep(forTimeInterval: 0.3)
                releasedAt.withLock { $0 = Date() }
            }
        }
        held.wait()
        var ranAt: Date?
        CloudSyncController.clearingTokensFromOutside { ranAt = Date() }
        let released = releasedAt.withLock { $0 }
        #expect(ranAt != nil && released != nil && ranAt! >= released!, "the clear ran inside the commit's hold")
        #expect(!batch.mayCommitTokens)
    }

    /// Cross-check Y5: a stray upload's removal is queued under its own key, pointing at
    /// the timer's record in this person's zone, so the timer itself isn't read as deleted.
    @Test func aStrayUploadIsQueuedUnderItsOwnKey() {
        let link = CloudSyncController.strayUploadLink("abc")
        #expect(link.timerID != "abc")
        #expect(link.recordName == "abc")
        #expect(link.isOwner && link.zoneOwnerName == CKCurrentUserDefaultName)
        // Its record a stored timer's own again: never deleted.
        let own = CloudLink(timerID: "abc", recordName: "abc", zoneName: "z", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil)
        #expect(CloudSyncController.strayUploadIsLive(linkNow: own, stored: true, recordName: "abc"))
        #expect(!CloudSyncController.strayUploadIsLive(linkNow: own, stored: false, recordName: "abc"))
        #expect(!CloudSyncController.strayUploadIsLive(linkNow: nil, stored: true, recordName: "abc"))
        // Linking the record clears the queued removal.
        let id = "y5-" + UUID().uuidString
        CloudLinkStore.addPendingDelete(CloudSyncController.strayUploadLink(id))
        #expect(CloudLinkStore.pendingDeletes().contains { $0.timerID == CloudLinkStore.strayUploadPrefix + id })
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "z", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil))
        #expect(!CloudLinkStore.pendingDeletes().contains { $0.timerID == CloudLinkStore.strayUploadPrefix + id })
        CloudLinkStore.remove(timerID: id)
    }

    /// Cross-check Y1: a push that lands leaves the timer owed when a newer change is
    /// stored (another process's), and settles it otherwise.
    @Test func aLandedPushLeavesANewerStoredChangeOwed() {
        let sent = TimerPayload(id: "y1", label: "Tea", endDate: Date().addingTimeInterval(600), duration: 600, kind: .timer)
        #expect(!CloudSyncController.keepsOwed(pushed: sent, stored: sent))
        #expect(!CloudSyncController.keepsOwed(pushed: sent, stored: nil))
        var newer = sent.paused()
        newer.updatedAt = Date().addingTimeInterval(1)
        #expect(CloudSyncController.keepsOwed(pushed: sent, stored: newer))
    }

    /// Cross-check Y2: a peek writes a base only for a copy stored as pulled after its
    /// caller saved — not for one the caller didn't save.
    @Test func aPeekBasesOnlyCopiesItsCallerStored() {
        let old = TimerPayload(id: "y2", label: "Tea", endDate: Date().addingTimeInterval(600), duration: 600, kind: .timer)
        var pulled = old.paused()
        pulled.updatedAt = Date().addingTimeInterval(5)
        #expect(CloudSyncController.peekBasedIDs([pulled], storedAfter: ["y2": pulled]) == ["y2"])
        #expect(CloudSyncController.peekBasedIDs([pulled], storedAfter: ["y2": old]).isEmpty)
        #expect(CloudSyncController.peekBasedIDs([pulled], storedAfter: [:]).isEmpty)
    }

    /// Cross-check of Y7: "already there" is told apart (it's linked to that record; the
    /// upload stays owed until then, sync audit #7). Helper only.
    @Test func anUploadAlreadyThereIsRecognised() {
        #expect(CloudSyncController.isRecordAlreadyThere(CKError(.serverRecordChanged)))
        let id = CKRecord.ID(recordName: "x")
        #expect(CloudSyncController.isRecordAlreadyThere(CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: CKError(.serverRecordChanged)]])))
        #expect(!CloudSyncController.isRecordAlreadyThere(CKError(.networkUnavailable)))
    }

    /// Sharing audit #1/#6: a copy waiting on a join request is read as joining, through
    /// the very entry `PendingRequests` writes (the sync code decodes it on its own).
    @Test func aJoinRequestMarksTheCopyAsJoining() throws {
        let id = "join-\(UUID().uuidString)"
        defer { ShareInvites.PendingRequests.set(nil, timerID: id) }
        #expect(!CloudLinkStore.isJoiningSomeoneElses(timerID: id))
        ShareInvites.PendingRequests.set(.init(shareURL: try #require(URL(string: "https://www.icloud.com/share/x")), label: "Pasta",
                                               ownerName: nil, askedAt: Date()), timerID: id)
        #expect(CloudLinkStore.isJoiningSomeoneElses(timerID: id))
        #expect(!CloudLinkStore.isJoiningSomeoneElses(timerID: id, now: Date().addingTimeInterval(15 * 86400)))
    }

    /// Sync audit #2: a shared record of an id followed elsewhere is ignored.
    @Test func aSharedCopyOfATimerFollowedElsewhereIsIgnored() {
        let zone = CKRecordZone.ID(zoneName: "Timers", ownerName: "_other")
        let own = CloudLink(timerID: "t", recordName: "t", zoneName: "Timers", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil)
        let joined = CloudLink(timerID: "t", recordName: "t", zoneName: "Timers", zoneOwnerName: "_other", isOwner: false, shareRecordName: "s")
        let elsewhere = CloudLink(timerID: "t", recordName: "t", zoneName: "Timers", zoneOwnerName: "_third", isOwner: false, shareRecordName: "s")
        #expect(CloudSyncController.ignoresSharedZoneChange(link: own, zoneID: zone))
        #expect(!CloudSyncController.ignoresSharedZoneChange(link: joined, zoneID: zone))
        #expect(CloudSyncController.ignoresSharedZoneChange(link: elsewhere, zoneID: zone))
        #expect(!CloudSyncController.ignoresSharedZoneChange(link: nil, zoneID: zone))
    }

    /// Audit, Watch #2: the phone sends a sequence's next phases (with the ends
    /// `advancedSequence` reaches) and a repeating countdown's next occurrences; none for
    /// a paused or plain timer.
    @Test func theWatchGetsWhatComesNext() throws {
        let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Break", duration: 300)]
        let run = TimerPayload.composeSequence(phases: phases, loopCount: 2)
        let next = WatchSyncController.WatchTimer.upcoming(after: run)
        #expect(next.map(\.label) == ["Break", "Work", "Break"])
        let advanced = run.advancedSequence(at: run.endDate.addingTimeInterval(1))
        #expect(abs(next[0].endDate.timeIntervalSince(advanced.endDate)) < 0.001)
        #expect(WatchSyncController.WatchTimer.upcoming(after: run.paused()).isEmpty)
        #expect(WatchSyncController.WatchTimer.upcoming(after: TimerPayload(label: "Tea", duration: 60)).isEmpty)
        let repeating = TimerPayload.composeAnnual(label: "Pills", targetDate: Date().addingTimeInterval(3600), timeZone: .current,
                                                   frequency: .daily, alarmEnabled: true, vibrationEnabled: false, at: Date())
        let days = WatchSyncController.WatchTimer.upcoming(after: repeating)
        #expect(days.count == WatchSyncController.WatchTimer.nextLimit)
        #expect(days.allSatisfy { $0.label == "Pills" && abs($0.duration - 86400) < 7200 })
    }

    /// Removal audit #2/#3/#7: one timer's change or Stop ends only its own ring; a
    /// sequence phase's ring survives an unrelated store change (its stored copy has
    /// already moved on); the loop stops when no ring is left.
    @MainActor @Test func eachRingEndsOnlyForItsOwnTimer() {
        let rings = InAppRinging.shared
        rings.stopAll(acknowledging: false)
        defer { rings.stopAll(acknowledging: false) }
        let now = Date()
        let a = TimerPayload(id: "ring-a-\(UUID().uuidString)", label: "A", endDate: now.addingTimeInterval(-2), duration: 60, kind: .timer)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Break", duration: 60)]
        var b = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        b.endDate = now.addingTimeInterval(-2)
        rings.start(a, sound: false, vibrate: true, at: now)
        rings.start(b, sound: false, vibrate: true, at: now)
        #expect(VibrationPlayer.shared.isVibrating)
        // B's stored copy, advanced to its break by the tick: still B's ring.
        rings.check(b.id, stored: b.advancedSequence(at: now))
        #expect(rings.isRinging(b.id))
        // A paused elsewhere: A's ring ends, B's goes on.
        rings.check(a.id, stored: a.paused())
        #expect(!rings.isRinging(a.id) && rings.isRinging(b.id))
        #expect(VibrationPlayer.shared.isVibrating)
        // B deleted: nothing left, the loop stops.
        rings.check(b.id, stored: nil)
        #expect(rings.rings.isEmpty)
        #expect(!VibrationPlayer.shared.isVibrating)
    }

    /// Cross-check: the next phase ending during a ring takes the ring over (the old
    /// copy against the twice-advanced store read as a moved finish).
    @MainActor @Test func aSecondPhaseEndingKeepsTheRing() {
        let rings = InAppRinging.shared
        rings.stopAll(acknowledging: false)
        defer { rings.stopAll(acknowledging: false) }
        let now = Date()
        let phases = [SequencePhase(label: "A", duration: 1), SequencePhase(label: "B", duration: 1), SequencePhase(label: "C", duration: 60)]
        var seq = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        seq.endDate = now.addingTimeInterval(-2)
        rings.start(seq, sound: false, vibrate: true, at: now.addingTimeInterval(-1.5))
        // Phase B ends a second later: the tick starts the ring again with B.
        let onB = seq.advancedSequence(at: now.addingTimeInterval(-1.5))
        rings.start(onB, sound: false, vibrate: true, at: now)
        rings.check(seq.id, stored: onB.advancedSequence(at: now))
        #expect(rings.isRinging(seq.id))
        // The banner names the phase that ended, not the one now running.
        #expect(rings.newest?.label == "B")
    }

    /// Cross-check: the banner's Stop marks a finish stopped only while it's still in
    /// place; a sequence already on its next phase would lose that phase's alert.
    @Test func stopAcknowledgesOnlyAFinishStillInPlace() {
        let now = Date()
        let done = TimerPayload(id: "d", label: "D", endDate: now.addingTimeInterval(-3), duration: 60)
        #expect(InAppRinging.stopAcknowledges(done, at: now))
        #expect(!InAppRinging.stopAcknowledges(nil, at: now))
        let phases = [SequencePhase(label: "A", duration: 60), SequencePhase(label: "B", duration: 60)]
        var seq = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        seq.endDate = now.addingTimeInterval(-3)
        #expect(!InAppRinging.stopAcknowledges(seq, at: now))
    }

    /// Sharing audit #7: an invite a send gave up on is cancelled when it shows up
    /// unopened, and never listed; one someone opened is left alone.
    @Test func anAbandonedInviteIsCancelledWhenItLands() {
        var memory = ShareInvites.Memory()
        memory.abandoned["p1"] = Date().timeIntervalSince1970
        memory.abandoned["p2"] = Date().timeIntervalSince1970
        let members = [
            ShareInvites.Member(id: "o", isOwner: true, status: .accepted, access: nil, name: "Owner"),
            ShareInvites.Member(id: "p1", isOwner: false, status: .pending, access: .viewOnly, name: nil),
            ShareInvites.Member(id: "p2", isOwner: false, status: .accepted, access: .viewOnly, name: "Joined"),
        ]
        let result = ShareInvites.reconcile(members: members, requesters: [], memory: memory)
        #expect(result.toRevoke == ["p1"])
        #expect(!result.people.contains { $0.id == "p1" })
        #expect(result.people.contains { $0.id == "p2" })
    }

    /// Sharing audit #7 (Messages): a deleted bubble is matched to its invite by the
    /// `ckshare` item read back from the bubble's link, so that item must decode to the
    /// invite link exactly (a fragment, spaces, `+`, non-Latin text).
    @Test func aBubblesInviteLinkReadsBackExactly() throws {
        let payload = TimerPayload(id: "inv", label: "C++ Tea", endDate: Date().addingTimeInterval(60), duration: 60)
        for raw in ["https://www.icloud.com/share/0AbC_dEf#Tea_Time", "https://www.icloud.com/share/0x9?a=b&c=d#T%20e+a",
                    "https://www.icloud.com/share/0q#%E8%8C%B6"] {
            let invite = try #require(URL(string: raw))
            let link = payload.url(liveShare: invite)
            let read = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ckshare" }?.value
            #expect(read == invite.absoluteString)
        }
    }

    /// Re-audit #5b: Undo of a delete clears the deletion mark, or a later run leaving by
    /// the 24 h prune read as "deleted before it ended" and History dropped it.
    @Test func undoClearsTheDeletionMark() {
        let payload = TimerPayload(id: "undo-mark-\(UUID().uuidString)", label: "Undo mark", endDate: Date().addingTimeInterval(300), duration: 300)
        TimerStore.save(payload)
        TimerStore.delete(id: payload.id)
        #expect(TimerStore.deletionTimes()[payload.id] != nil)
        TimerStore.restore(payload, finishAcknowledged: false)
        defer { TimerStore.delete(id: payload.id) }
        #expect(TimerStore.deletionTimes()[payload.id] == nil)
    }

    /// Re-audit #5a: Clear marks up to now; a run logged past now (clock set back) is
    /// forgotten on its own, so runs ending from now on still show.
    @Test func historyClearMarksUpToNow() {
        let now = Date()
        let ahead = TimerHistoryEntry(TimerPayload(id: "ahead", label: "Ahead", endDate: now.addingTimeInterval(3600), duration: 60),
                                      endedAt: now.addingTimeInterval(3600))
        let past = TimerHistoryEntry(TimerPayload(id: "past", label: "Past", endDate: now.addingTimeInterval(-60), duration: 60),
                                     endedAt: now.addingTimeInterval(-60))
        let marks = TimerHistory.clearMarks([ahead, past], now: now)
        #expect(marks.clearedAt == now)
        #expect(TimerHistory.isForgotten(ahead, forgotten: marks.forgotten, clearedAt: marks.clearedAt))
        #expect(TimerHistory.isForgotten(past, forgotten: marks.forgotten, clearedAt: marks.clearedAt))
        let later = TimerHistoryEntry(TimerPayload(id: "later", label: "Later", endDate: now.addingTimeInterval(600), duration: 60),
                                      endedAt: now.addingTimeInterval(600))
        #expect(!TimerHistory.isForgotten(later, forgotten: marks.forgotten, clearedAt: marks.clearedAt))
    }

    /// Re-audit #3: a quiet phase ending during a ring takes over the ring's copy, so the
    /// store moving on to the next phase doesn't read as a moved finish and end it.
    @MainActor @Test func aQuietPhaseEndingKeepsTheRing() {
        let t0 = Date()
        let phases = [SequencePhase(label: "Loud", duration: 10, vibrationEnabled: true),
                      SequencePhase(label: "Quiet", duration: 5, alarmEnabled: false, vibrationEnabled: false),
                      SequencePhase(label: "Rest", duration: 300, alarmEnabled: false, vibrationEnabled: false)]
        var seq = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        seq.endDate = t0.addingTimeInterval(10)
        let ringing = InAppRinging.shared
        defer { ringing.release(seq.id) }
        ringing.start(seq, sound: false, vibrate: true, at: t0.addingTimeInterval(10.1))
        let quiet = seq.advancedSequence(at: t0.addingTimeInterval(10.1))
        #expect(quiet.label == "Quiet")
        ringing.start(quiet, sound: false, vibrate: false, at: t0.addingTimeInterval(15.1))
        let stored = seq.advancedSequence(at: t0.addingTimeInterval(15.1))
        #expect(stored.label == "Rest")
        #expect(!ringing.check(seq.id, stored: stored), "the ring ended when a quiet phase ended")
        #expect(ringing.rings[seq.id]?.ended.label == "Loud", "the banner keeps naming the loud phase")
    }

    /// C4, through the intent's own path: Pause on a paused timer changes nothing, so
    /// no undo (which would resume it) is offered; nothing is saved either.
    @Test func siriPauseOnAPausedTimerChangesNothing() async throws {
        let paused = TimerPayload(id: "c4-\(UUID().uuidString)", label: "C4", endDate: Date().addingTimeInterval(300), duration: 300).paused()
        TimerStore.save(paused)
        defer { TimerStore.delete(id: paused.id) }
        let (_, changed) = try await TimerIntentActions.performChange(timerID: paused.id, mutation: .pause)
        #expect(!changed)
        #expect(TimerStore.loadAll().first { $0.id == paused.id }?.updatedAt == paused.updatedAt)
    }

    /// AL6: a tone change re-arms a quiet celebration (its notification uses the tone),
    /// never a quiet plain timer or one that's over.
    @Test func toneChangeRearmsTheTimersThatCanSoundIt() {
        let quiet = TimerPayload(id: "q", label: "Q", endDate: Date().addingTimeInterval(300), duration: 300, alarmEnabled: false, vibrationEnabled: true)
        #expect(!SettingsView.rearmsForTone(quiet))
        let loud = TimerPayload(id: "l", label: "L", endDate: Date().addingTimeInterval(300), duration: 300)
        #expect(SettingsView.rearmsForTone(loud))
        #expect(!SettingsView.rearmsForTone(TimerPayload(id: "o", label: "O", endDate: Date().addingTimeInterval(-5), duration: 300)))
        let party = TimerPayload.composeCelebration(label: "P", target: Date().addingTimeInterval(600), message: "", emoji: [], effect: .confetti,
                                                    floating: false, yearly: false, alarmEnabled: false, from: nil)
        #expect(SettingsView.rearmsForTone(party))
    }

    /// Re-audit sync #2: a share is dropped after a withdrawn invite only when nobody's
    /// on it and this phone remembers nothing else about it.
    @Test func aWithdrawnFirstInviteLeavesNoEmptyShare() {
        let share = CKShare(rootRecord: CKRecord(recordType: "Timer"))
        #expect(ShareInvites.leftEmpty(share, memory: ShareInviteMemory()))
        var other = ShareInviteMemory()
        other.pendingInvites["p2"] = Date().timeIntervalSince1970
        #expect(!ShareInvites.leftEmpty(share, memory: other))
        var removed = ShareInviteMemory()
        removed.removed["p3"] = "Grandma"
        #expect(!ShareInvites.leftEmpty(share, memory: removed))
        // B4: the withdrawn invite's own pending entry (People hadn't reconciled yet)
        // doesn't keep the empty share.
        var waiting = ShareInviteMemory()
        waiting.pendingInvites["p1"] = Date().timeIntervalSince1970
        waiting.labels["p1"] = "Grandma"
        #expect(ShareInvites.leftEmpty(share, memory: ShareInvites.withdrawn("p1", from: waiting)))
    }

    /// Re-audit sync #3: asking again clears an earlier Stop Waiting.
    @Test func askingAgainClearsAnEarlierStopWaiting() throws {
        let suite = "askAgain-\(UUID().uuidString)"
        let real = ShareInvites.PendingRequests.defaults
        ShareInvites.PendingRequests.defaults = UserDefaults(suiteName: suite)
        defer {
            ShareInvites.PendingRequests.defaults = real
            UserDefaults().removePersistentDomain(forName: suite)
        }
        let started = Date()
        ShareInvites.PendingRequests.stopWaiting(timerID: "t", now: started.addingTimeInterval(1))
        #expect(ShareInvites.PendingRequests.stoppedWaiting(timerID: "t", since: started))
        let url = try #require(URL(string: "https://www.icloud.com/share/0x"))
        ShareInvites.PendingRequests.set(.init(shareURL: url, label: "T", ownerName: nil, askedAt: Date()), timerID: "t")
        #expect(!ShareInvites.PendingRequests.stoppedWaiting(timerID: "t", since: started))
    }

    /// E1 M1: a share made on another device (People's read finds it) opens no invite
    /// card; a share nobody's on, or a read that failed, does; never while loading.
    @Test func theFirstInviteWaitsForTheShare() {
        #expect(PeopleShareSection.firstInviteAfterLoad(.loaded(.notShared)))
        #expect(!PeopleShareSection.firstInviteAfterLoad(.loaded(.invites([]))))
        #expect(!PeopleShareSection.firstInviteAfterLoad(.loading))
        #expect(PeopleShareSection.firstInviteAfterLoad(.failed))
    }

    /// Sharing audit: only Stop Waiting (not an expiry) tells a running retry to leave.
    @Test func onlyStopWaitingMarksARetryToLeave() {
        let id = "stop-\(UUID().uuidString)"
        let suite = "stopWaiting-\(UUID().uuidString)"
        let real = ShareInvites.PendingRequests.defaults
        ShareInvites.PendingRequests.defaults = UserDefaults(suiteName: suite)
        defer {
            ShareInvites.PendingRequests.defaults = real
            UserDefaults().removePersistentDomain(forName: suite)
        }
        let started = Date()
        #expect(!ShareInvites.PendingRequests.stoppedWaiting(timerID: id, since: started))
        ShareInvites.PendingRequests.set(nil, timerID: id)
        #expect(!ShareInvites.PendingRequests.stoppedWaiting(timerID: id, since: started))
        ShareInvites.PendingRequests.stopWaiting(timerID: id, now: started.addingTimeInterval(1))
        #expect(ShareInvites.PendingRequests.stoppedWaiting(timerID: id, since: started))
        #expect(!ShareInvites.PendingRequests.stoppedWaiting(timerID: id, since: started.addingTimeInterval(5)))
    }

    /// Sync audit #12: a purged own zone removes its links whichever owner name CloudKit
    /// gives it; a shared zone matches its owner exactly.
    @Test func aDeletedZoneMatchesItsLinksByScope() {
        let own = CloudLink(timerID: "t", recordName: "t", zoneName: "Timers", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil)
        let joined = CloudLink(timerID: "u", recordName: "u", zoneName: "Timers", zoneOwnerName: "_other", isOwner: false, shareRecordName: "s")
        #expect(CloudSyncController.zone(CKRecordZone.ID(zoneName: "Timers", ownerName: "_me"), holds: own, isPrivate: true))
        #expect(!CloudSyncController.zone(CKRecordZone.ID(zoneName: "Timers", ownerName: "_me"), holds: joined, isPrivate: true))
        #expect(CloudSyncController.zone(CKRecordZone.ID(zoneName: "Timers", ownerName: "_other"), holds: joined, isPrivate: false))
        #expect(!CloudSyncController.zone(CKRecordZone.ID(zoneName: "Timers", ownerName: "_third"), holds: joined, isPrivate: false))
        #expect(!CloudSyncController.zone(CKRecordZone.ID(zoneName: "Other", ownerName: "_other"), holds: joined, isPrivate: false))
    }

    /// Alarms audit #2: a card the app ended (AlarmKit took a phase) may come back.
    @Test func aCardTheAppEndedMayBeRequestedAgain() {
        let payload = TimerPayload(id: "card-\(UUID().uuidString)", label: "Rest", endDate: Date().addingTimeInterval(300), duration: 300)
        CardMemory.noteRequested(payload)
        #expect(!CardMemory.mayRequest(payload))
        CardMemory.forget(id: payload.id)
        #expect(CardMemory.mayRequest(payload))
    }

    /// Cross-check of M6: a failed join is retried only when it can work later. A share
    /// that's gone left the copy unshareable and unsynced for two weeks.
    @Test func onlyAJoinThatCanWorkLaterIsRetried() {
        #expect(CloudSyncController.acceptFailureRetryable(CKError(.networkUnavailable)))
        #expect(CloudSyncController.acceptFailureRetryable(CKError(.serviceUnavailable)))
        #expect(!CloudSyncController.acceptFailureRetryable(CKError(.unknownItem)))
        #expect(!CloudSyncController.acceptFailureRetryable(CKError(.zoneNotFound)))
        #expect(!CloudSyncController.acceptFailureRetryable(CKError(.permissionFailure)))
        let id = CKRecord.ID(recordName: "x")
        #expect(!CloudSyncController.acceptFailureRetryable(CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: CKError(.unknownItem)]])))
        #expect(CloudSyncController.acceptFailureRetryable(CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: CKError(.networkFailure)]])))
    }

    /// Alarms audit #4: a plain timer's alarm a second past its end is kept like a ringing one.
    @Test func anAlarmJustPastItsEndCountsAsRinging() {
        let now = Date()
        #expect(AlarmController.treatsAsRinging(alerting: false, intendedEnd: now.addingTimeInterval(-1), now: now))
        #expect(!AlarmController.treatsAsRinging(alerting: false, intendedEnd: now.addingTimeInterval(-30), now: now))
        #expect(!AlarmController.treatsAsRinging(alerting: false, intendedEnd: now.addingTimeInterval(5), now: now))
        #expect(AlarmController.treatsAsRinging(alerting: true, intendedEnd: nil, now: now))
    }

    /// Alarms audit #5: a request that waited its turn fires at its time, not late by
    /// the wait; a calendar trigger is left alone.
    @Test func aRequestThatWaitedItsTurnIsRetimed() throws {
        let content = UNMutableNotificationContent()
        let interval = UNNotificationRequest(identifier: "a", content: content,
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
        let soon = UNNotificationRequest(identifier: "b", content: content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false))
        let calendar = UNNotificationRequest(identifier: "c", content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: 9), repeats: false))
        let timed = NotificationScheduler.retimed([interval, soon, calendar], waited: 8)
        #expect((timed[0].trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval == 52)
        #expect((timed[1].trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval == 1)
        #expect(timed[2].trigger is UNCalendarNotificationTrigger)
        #expect(timed.map(\.identifier) == ["a", "b", "c"])
    }

    /// Alarms audit #5: a pending-list read that never answers still answers (empty).
    @Test func aPendingReadThatNeverAnswersStillAnswers() async {
        let answered: [String]? = await withCheckedContinuation { done in
            NotificationScheduler.answeredOnce(within: 0.2, ask: { _ in }) { done.resume(returning: $0) }
        }
        #expect(answered == [])
        // And a real answer wins, once.
        let real: [String]? = await withCheckedContinuation { done in
            NotificationScheduler.answeredOnce(within: 0.3, ask: { reply in reply(["x"]); reply(["y"]) }) { done.resume(returning: $0) }
        }
        #expect(real == ["x"])
    }

    /// Alarms audit #8: a Repeat tapped on the alert survives a re-arm of the finished
    /// copy; a moved finish or a Stop doesn't keep it.
    @Test func aPanelRepeatSurvivesAReArmOfTheFinishedCopy() {
        let now = Date()
        let ended = now.addingTimeInterval(-20)
        let done = TimerPayload(id: "panel", label: "Tea", endDate: ended, duration: 180)
        #expect(AlarmController.keepsPanelRepeat(done, counting: true, intendedEnd: ended, acknowledged: false, at: now))
        #expect(!AlarmController.keepsPanelRepeat(done, counting: true, intendedEnd: ended, acknowledged: true, at: now))
        #expect(!AlarmController.keepsPanelRepeat(done, counting: false, intendedEnd: ended, acknowledged: false, at: now))
        var moved = done
        moved.endDate = ended.addingTimeInterval(-60)
        #expect(!AlarmController.keepsPanelRepeat(moved, counting: true, intendedEnd: ended, acknowledged: false, at: now))
        // Still counting to its original end: not a Repeat.
        #expect(!AlarmController.keepsPanelRepeat(done, counting: true, intendedEnd: now.addingTimeInterval(30), acknowledged: false, at: now))
    }

    /// Alarms audit #6: a yearly 29 Feb countdown made monthly in a common year keeps
    /// the 29th, not the shown 28th.
    @Test func aLeapDayMadeMonthlyKeepsThe29th() throws {
        let made = date("2027-01-10T17:00:00Z")
        let leap = TimerPayload.composeAnnual(label: "Leap", targetDate: date("2028-02-29T17:00:00Z"), timeZone: la, frequency: .yearly, at: made)
        #expect(leap.recurrence?.day == 29)
        let rule = try #require(leap.recurrence).changingFrequency(to: .monthly, shown: date("2027-02-28T17:00:00Z"))
        #expect(rule.day == 29)
        #expect(rule.isValid)
    }

    /// Y8: iCloud full is retried later (owed), not dropped.
    @Test func iCloudFullIsOwed() {
        #expect(CloudSyncController.pushFailureIsRetryable(CKError(.quotaExceeded)))
    }

    /// Y12: the owner's own write refused for permission is owed; a participant's isn't
    /// (it turns view-only instead).
    @Test func ownerRefusalIsOwedParticipantsIsNot() {
        let owner = "y12-owner-" + UUID().uuidString, guest = "y12-guest-" + UUID().uuidString
        defer { CloudLinkStore.remove(timerID: owner); CloudLinkStore.remove(timerID: guest) }
        CloudLinkStore.set(CloudLink(timerID: owner, recordName: owner, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil))
        CloudLinkStore.set(CloudLink(timerID: guest, recordName: guest, zoneName: "SharedTimers", zoneOwnerName: "_sam", isOwner: false, shareRecordName: nil))
        let plain = CKError(.permissionFailure)
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [CKRecord.ID(recordName: owner): CKError(.permissionFailure)]])
        #expect(CloudSyncController.ownerWriteRefused(plain, timerID: owner))
        #expect(CloudSyncController.ownerWriteRefused(partial, timerID: owner))
        #expect(!CloudSyncController.ownerWriteRefused(plain, timerID: guest))
        #expect(!CloudSyncController.ownerWriteRefused(CKError(.networkFailure), timerID: owner))
    }

    /// Y11: a deleted zone's links go only when the pull commits.
    @Test func goneLinksWaitForTheCommit() {
        let id = "y11-" + UUID().uuidString
        defer { CloudLinkStore.remove(timerID: id) }
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: "_sam", isOwner: false, shareRecordName: nil))
        let batch = CloudSyncController.PullBatch()
        batch.noteGoneLink(id)
        #expect(CloudLinkStore.get(timerID: id) != nil)
        batch.removeGoneLinks()
        #expect(CloudLinkStore.get(timerID: id) == nil)
    }

    /// Y9: an unlisted zone is gone only when CloudKit says so.
    @Test func unlistedZoneIsGoneOnlyWhenCloudKitSaysSo() {
        #expect(CloudSyncController.zoneFetchVerdict(CKError(.zoneNotFound), succeeded: false) == .gone)
        #expect(CloudSyncController.zoneFetchVerdict(CKError(.userDeletedZone), succeeded: false) == .gone)
        #expect(CloudSyncController.zoneFetchVerdict(nil, succeeded: true) == .exists)
        #expect(CloudSyncController.zoneFetchVerdict(CKError(.networkUnavailable), succeeded: false) == .unknown)
        #expect(CloudSyncController.zoneFetchVerdict(CKError(.requestRateLimited), succeeded: false) == .unknown)
    }

    /// Y9: a shared zone a from-scratch fetch no longer lists is noticed as gone.
    @Test func sharedZoneMissingFromAScratchFetchIsGone() {
        let sam = CloudLink(timerID: "a", recordName: "a", zoneName: "SharedTimers", zoneOwnerName: "_sam", isOwner: false, shareRecordName: nil)
        let lee = CloudLink(timerID: "b", recordName: "b", zoneName: "SharedTimers", zoneOwnerName: "_lee", isOwner: false, shareRecordName: nil)
        let mine = CloudLink(timerID: "c", recordName: "c", zoneName: "SharedTimers", zoneOwnerName: "__defaultOwner__", isOwner: true, shareRecordName: nil)
        let listed = [CKRecordZone.ID(zoneName: "SharedTimers", ownerName: "_sam")]
        #expect(CloudSyncController.sharedZonesMissing(listed: listed, links: [sam, lee, mine]) == [CKRecordZone.ID(zoneName: "SharedTimers", ownerName: "_lee")])
    }

    /// AL3: an alarm whose end just passed is left by re-arms; one ending later, or long
    /// past, isn't.
    @Test func justFiredCoversOnlyTheLastTenSeconds() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        #expect(AlarmController.justFired(intendedEnd: now.addingTimeInterval(-0.5), now: now))
        #expect(AlarmController.justFired(intendedEnd: now, now: now))
        #expect(!AlarmController.justFired(intendedEnd: now.addingTimeInterval(1), now: now))
        #expect(!AlarmController.justFired(intendedEnd: now.addingTimeInterval(-11), now: now))
        #expect(!AlarmController.justFired(intendedEnd: nil, now: now))
    }

    // MARK: Deeper audit round 7, joining side

    /// P10: every verb a push carries reads as a phrase, never the bare name.
    @Test func everyPushedVerbHasWords() {
        for verb in ["created", "started", "added", "paused", "resumed", "extended", "shortened", "repeated",
                     "nextYear", "edited", "advanced", "cancelled", "stopped", "startedEarly", "updated", "updatedFromLink"] {
            #expect(CloudSyncController.attributionPhrase(name: "Sam", action: verb) != "Sam", "\(verb)")
        }
    }

    /// P11: an end on another day shows its day.
    @Test func addSheetEndShowsTheDayWhenNotToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let later = now.addingTimeInterval(600)
        let tomorrow = now.addingTimeInterval(86400)
        let today = AddSharedTimerSheet.endText(later, now: now, calendar: calendar)
        let other = AddSharedTimerSheet.endText(tomorrow, now: now, calendar: calendar)
        #expect(today == later.formatted(date: .omitted, time: .shortened))
        #expect(other == tomorrow.formatted(date: .abbreviated, time: .shortened))
    }

    /// R1: a run another phone stopped (✕) arrives as finished; that is a Stop, never a
    /// finish to ring. A finish reached on its own isn't.
    @Test func aRunStoppedElsewhereIsNotAFinish() {
        let now = Date()
        let running = TimerPayload(id: "r1", label: "Pasta", endDate: now.addingTimeInterval(300), duration: 600, kind: .timer)
        var stopped = running
        stopped.endDate = now.addingTimeInterval(-0.5)
        #expect(TimerStore.stoppedEarly(from: running, to: stopped, at: now))
        // Ended on its own: both copies end at the same moment.
        var ended = running
        ended.endDate = now.addingTimeInterval(-2)
        #expect(!TimerStore.stoppedEarly(from: ended, to: ended, at: now))
        // A new timer, a pause, and a run that moves later aren't stops.
        #expect(!TimerStore.stoppedEarly(from: nil, to: stopped, at: now))
        #expect(!TimerStore.stoppedEarly(from: running, to: running.paused(at: now), at: now))
        var extended = running
        extended.endDate = now.addingTimeInterval(900)
        #expect(!TimerStore.stoppedEarly(from: running, to: extended, at: now))
        // A paused timer stopped elsewhere is a stop too, but it never rang: nothing to do.
        #expect(!TimerStore.stoppedEarly(from: running.paused(at: now), to: stopped, at: now))
    }

    /// R1, through the store: saving another phone's Stop marks the finish stopped here,
    /// so nothing rings; a Repeat after it clears that again.
    @Test func savingAStopFromElsewhereAcknowledgesIt() {
        let id = "r1-store-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let now = Date()
        let running = TimerPayload(id: id, label: "Pasta", endDate: now.addingTimeInterval(300), duration: 600, kind: .timer)
        TimerStore.save(running)
        #expect(!TimerStore.isFinishAcknowledged(id: id))
        var stopped = running
        stopped.endDate = now.addingTimeInterval(-0.5)
        TimerStore.save(stopped)
        #expect(TimerStore.isFinishAcknowledged(id: id))
        TimerStore.save(stopped.repeated(at: Date()))
        #expect(!TimerStore.isFinishAcknowledged(id: id))
    }

    /// R2: Stop in Messages or the Clip after the stored sequence moved on to its next
    /// phase marks nothing; a plain finished timer is marked.
    @Test func stopAfterTheNextPhaseStartedMarksNothing() {
        let id = "r2-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let now = Date()
        let phases = [SequencePhase(label: "Work", kind: .timer, duration: 60), SequencePhase(label: "Rest", kind: .timer, duration: 600)]
        var sequence = TimerPayload(id: id, label: "Work", endDate: now.addingTimeInterval(-1), duration: 60, kind: .timer,
                                    sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0))
        TimerStore.save(sequence)
        #expect(!TimerStore.acknowledgeFinishIfStillFinished(id: id, at: now))
        #expect(!TimerStore.isFinishAcknowledged(id: id))
        let plainID = "r2p-\(UUID().uuidString)"
        defer { TimerStore.delete(id: plainID) }
        TimerStore.save(TimerPayload(id: plainID, label: "Pasta", endDate: now.addingTimeInterval(-1), duration: 60, kind: .timer))
        #expect(!TimerStore.isFinishAcknowledged(id: plainID))
        #expect(TimerStore.acknowledgeFinishIfStillFinished(id: plainID, at: now))
        #expect(TimerStore.isFinishAcknowledged(id: plainID))
    }

    /// R6: a pause made elsewhere is a moved run; an echo with a new stamp or label, or
    /// another process advancing the same sequence, isn't.
    @Test func aRunMovedElsewhereIsToldFromAnEcho() {
        let now = Date()
        let shown = TimerPayload(id: "r6", label: "Pasta", endDate: now.addingTimeInterval(-0.5), duration: 600, kind: .timer)
        #expect(TimerStore.runMovedElsewhere(shown: shown, stored: shown.paused(at: now.addingTimeInterval(-60)), at: now))
        var echo = shown
        echo.label = "Pasta!"
        echo.updatedAt = now
        #expect(!TimerStore.runMovedElsewhere(shown: shown, stored: echo, at: now))
        var extended = shown
        extended.endDate = now.addingTimeInterval(60)
        #expect(TimerStore.runMovedElsewhere(shown: shown, stored: extended, at: now))
        let phases = [SequencePhase(label: "Work", kind: .timer, duration: 60), SequencePhase(label: "Rest", kind: .timer, duration: 600)]
        let sequence = TimerPayload(id: "r6s", label: "Work", endDate: now.addingTimeInterval(-0.5), duration: 60, kind: .timer,
                                    sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0))
        #expect(!TimerStore.runMovedElsewhere(shown: sequence, stored: sequence.advancedSequence(at: now), at: now))
    }

    /// R1, a celebration: a stop made on another phone is stored as seen, so the moment
    /// never shows on open here. The seen entry is read back as readers compute it.
    @Test func aCelebrationStoppedElsewhereIsSeenHere() {
        let id = "r1c-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let made = TimerPayload.composeCelebration(label: "P", target: Date().addingTimeInterval(600), message: "", emoji: [], effect: .confetti,
                                                   floating: false, yearly: false, alarmEnabled: true, from: nil)
        let running = TimerPayload(id: id, label: "P", endDate: Date().addingTimeInterval(600), duration: 900, kind: .countdown)
            .withCelebration(made.celebration)
        TimerStore.save(running)
        var stopped = running
        stopped.endDate = Date().addingTimeInterval(-0.5)
        TimerStore.save(stopped)
        #expect(TimerStore.isCelebrationSeen(id: id, end: stopped.endDate))
        let moment = stopped.recentCelebrationMoment(at: Date(), timeZone: .current, runEnd: nil)
        #expect(moment.map { TimerStore.isCelebrationSeen(id: id, end: $0.endDate) } ?? true)
        #expect(TimerStore.unseenCelebrationMoment(stopped) == nil)
    }

    /// P3: Stop Waiting counts for two weeks, as the request itself.
    @Test func stopWaitingIsBoundedByTheRequestLifetime() {
        let id = "p3-\(UUID().uuidString)"
        let then = Date().addingTimeInterval(-20 * 86400)
        ShareInvites.PendingRequests.stopWaiting(timerID: id, now: then)
        #expect(!ShareInvites.PendingRequests.stoppedWaitingRecently(timerID: id))
        ShareInvites.PendingRequests.stopWaiting(timerID: id)
        #expect(ShareInvites.PendingRequests.stoppedWaitingRecently(timerID: id))
    }

    /// P4/P6 review: only the errors that say so read as "no longer shared".
    @Test func onlyAGoneShareReadsAsGone() {
        #expect(CloudSyncController.acceptFailureShareGone(CKError(.unknownItem)))
        #expect(CloudSyncController.acceptFailureShareGone(CKError(.zoneNotFound)))
        #expect(CloudSyncController.acceptFailureShareGone(CKError(.userDeletedZone)))
        #expect(!CloudSyncController.acceptFailureShareGone(CKError(.serverRejectedRequest)))
        #expect(!CloudSyncController.acceptFailureShareGone(CKError(.networkFailure)))
        #expect(!CloudSyncController.acceptFailureShareGone(CKError(.permissionFailure)))
        #expect(ContentView.joinProblem(followedElsewhere: true, shareGone: true) == .alreadyYours)
        #expect(ContentView.joinProblem(followedElsewhere: false, shareGone: true) == .gone)
        #expect(ContentView.joinProblem(followedElsewhere: false, shareGone: false) == .couldNotJoin)
    }

    /// G1: a known timer paused or extended elsewhere is re-armed when the list reloads;
    /// an unchanged one, or a finished plain timer (ringing), isn't.
    @Test func anOutsideChangeToAKnownTimerRearmsIt() {
        let now = Date()
        let running = TimerPayload(id: "g1", label: "Pasta", endDate: now.addingTimeInterval(300), duration: 600, kind: .timer)
        #expect(!ContentView.rearmsOnOutsideChange(old: running, new: running, at: now))
        #expect(ContentView.rearmsOnOutsideChange(old: running, new: running.paused(at: now), at: now))
        #expect(ContentView.rearmsOnOutsideChange(old: running, new: running.extended(by: 300), at: now))
        var finished = running
        finished.endDate = now.addingTimeInterval(-1)
        #expect(!ContentView.rearmsOnOutsideChange(old: running, new: finished, at: now))
    }

    /// Watch: a timer left out of the context for its size is named as omitted, so the
    /// watch never says "Removed on iPhone" for it.
    @Test func watchContextNamesWhatItLeftOut() {
        let now = Date()
        let timers = (0..<3).map { i in
            WatchSyncController.WatchTimer(TimerPayload(id: "w\(i)", label: String(repeating: "x", count: 150), endDate: now.addingTimeInterval(Double(60 * (i + 1))), duration: 600))
        }
        let all = WatchSyncController.fittedContext(timers, at: now)!
        #expect(WatchSyncController.omittedIDs(timers, fitted: all).isEmpty)
        let small = WatchSyncController.fittedContext(timers, at: now, budget: 600)!
        let left = WatchSyncController.omittedIDs(timers, fitted: small)
        #expect(!left.isEmpty)
        // What comes next is cut before any whole timer goes.
        let daily = TimerPayload.composeAnnual(label: String(repeating: "y", count: 150), targetDate: now.addingTimeInterval(3600), timeZone: .current,
                                               frequency: .daily, alarmEnabled: true, vibrationEnabled: false, at: now)
        let withNext = [WatchSyncController.WatchTimer(daily)]
        let whole = try! JSONEncoder().encode(withNext.map { $0.trimmedLabel(200) }).count
        let bare = WatchSyncController.fittedContext(withNext, at: now, budget: whole - 1)!
        #expect(WatchSyncController.omittedIDs(withNext, fitted: bare).isEmpty)
        #expect(left.allSatisfy { id in timers.contains { $0.id == id } })
    }

    /// A loop that couldn't start: every ring stays (banner + Stop), none wants sound.
    @Test func aFailedLoopLeavesOnlyVibration() {
        let p = TimerPayload(id: "f", label: "F", endDate: Date(), duration: 60)
        let rings: [String: InAppRinging.Ring] = [
            "a": .init(copy: p, ended: p, sound: true, vibrate: false, startedAt: Date()),
            "b": .init(copy: p, ended: p, sound: true, vibrate: true, startedAt: Date())
        ]
        let left = InAppRinging.withoutSound(rings)
        #expect(left["a"]?.sound == false && left["a"]?.vibrate == false)
        #expect(left["b"]?.sound == false && left["b"]?.vibrate == true)
        #expect(!InAppRinging.wants(Array(left.values)).sound)
    }

    /// A repeating moment found at its rule's time and seen at its real, later end (it
    /// was extended) is not still due when a sheet closes: the same window as on open.
    @Test func aWaitingRepeatMomentSeenAtItsRealEndIsNotDueAgain() {
        let id = "msd-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let ruleEnd = Date().addingTimeInterval(-900)
        var moment = TimerPayload(id: id, label: "Y", endDate: ruleEnd, duration: 3600, kind: .countdown)
        moment.recurrence = AnnualRecurrence(date: ruleEnd, frequency: .yearly)
        TimerStore.save(moment)
        TimerStore.markCelebrationSeen(id: id, end: ruleEnd.addingTimeInterval(600))
        #expect(!TimerStore.celebrationMomentStillDue(moment))
        // A one-off keeps the narrow match: a different run is a different moment.
        moment.recurrence = nil
        #expect(TimerStore.celebrationMomentStillDue(moment))
    }

    /// Sync #7: change tokens live in App Group files; one an older build kept in
    /// defaults is still listed, so an account change or refetch clears it.
    @Test func legacyTokenKeysAreStillListed() {
        let key = "zoneChangeToken.test-\(UUID().uuidString).zone"
        let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        defaults?.set(Data([1, 2, 3]), forKey: key)
        defer { defaults?.removeObject(forKey: key) }
        #expect(CloudSyncController.storedTokenKeys().contains(key))
        #expect(CloudSyncController.storedTokenData(key: key) != nil)
        // Cleared, then another process's stale defaults cache writes the old value back:
        // the clear still stands (no fall-back to defaults once a file says "none").
        CloudSyncController.clearToken(key: key)
        defaults?.set(Data([1, 2, 3]), forKey: key)
        #expect(CloudSyncController.storedTokenData(key: key) == nil)
    }

    /// Owner's pick 2A: a one-off moment stopped from the Lock Screen alarm (finish
    /// acknowledged, moment never shown) shows once on open within the hour; seen or
    /// past the hour, it doesn't.
    @Test func aStoppedOneOffMomentStillShowsOnceWithinTheHour() {
        let id = "2a-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id) }
        let made = TimerPayload.composeCelebration(label: "Launch", target: Date().addingTimeInterval(600), message: "", emoji: [], effect: .confetti,
                                                   floating: false, yearly: false, alarmEnabled: true, from: nil)
        let ended = TimerPayload(id: id, label: "Launch", endDate: Date().addingTimeInterval(-600), duration: 3600, kind: .countdown)
            .withCelebration(made.celebration)
        TimerStore.save(ended)
        TimerStore.acknowledgeFinish(id: id)
        #expect(TimerStore.unseenCelebrationMoment(ended) != nil)
        #expect(TimerStore.unseenCelebrationMoment(ended, at: ended.endDate.addingTimeInterval(TimerPayload.overtimeLimit + 60)) == nil)
        TimerStore.markCelebrationSeen(id: id, end: ended.endDate)
        #expect(TimerStore.unseenCelebrationMoment(ended) == nil)
    }

    /// Owner's pick 1A: only the Not Now button, on a share this offer's accept joined,
    /// leaves it; a swipe or a share already joined only hides it.
    @Test func notNowLeavesOnlyAShareThisOfferJoined() {
        #expect(ContentView.notNowLeavesShare(tappedNotNow: true, joinedByThisOffer: true))
        #expect(!ContentView.notNowLeavesShare(tappedNotNow: false, joinedByThisOffer: true))
        #expect(!ContentView.notNowLeavesShare(tappedNotNow: true, joinedByThisOffer: false))
        #expect(!CloudSyncController.joinedByThisAccept("never-\(UUID().uuidString)"))
    }

    /// Owner's pick 5: the owner's avatars count everyone who joined, named or not.
    @Test func ownerAvatarsCountEveryoneWhoJoined() {
        #expect(SharedRoom.ownerAvatars(nil).isEmpty)
        #expect(SharedRoom.ownerAvatars(PeopleSummary(joinedNames: [], joined: 0)).isEmpty)
        #expect(SharedRoom.ownerAvatars(PeopleSummary(joinedNames: [], joined: 2)) == ["+2"])
        #expect(SharedRoom.ownerAvatars(PeopleSummary(joinedNames: ["maya"], joined: 3)) == ["M", "+2"])
        #expect(SharedRoom.ownerAvatars(PeopleSummary(joinedNames: ["A", "B", "C", "D", "E"], joined: 5)) == ["A", "B", "C", "+2"])
        #expect(SharedRoom.ownerAvatars(PeopleSummary(joinedNames: ["A", "B"], joined: 2)) == ["A", "B"])
    }

    /// Owner's pick 5: a stored copy waiting on an accept retry, with no link yet, is
    /// "Joining"; one already linked, or not stored, isn't.
    @Test func joiningIsAStoredCopyWithARetryAndNoLink() {
        let link = CloudLink(timerID: "b", recordName: "b", zoneName: "z", zoneOwnerName: "o", isOwner: false, shareRecordName: "s")
        #expect(SharedRoom.joining(retries: ["a", "b", "c"], links: ["b": link], stored: ["a", "b"]) == ["a"])
    }

    /// Owner's pick 5: the Add sheet says it's an invite only for a participant link.
    @Test func addSheetSaysInviteOnlyForAJoinedShare() {
        let participant = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: false, shareRecordName: "s")
        let owner = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: true, shareRecordName: "s")
        #expect(AddSharedTimerSheet.invite(link: nil, ownerName: "Sam", readOnly: true) == nil)
        #expect(AddSharedTimerSheet.invite(link: owner, ownerName: "Sam", readOnly: true) == nil)
        let invite = AddSharedTimerSheet.invite(link: participant, ownerName: "", readOnly: false)
        #expect(invite == AddSharedTimerSheet.Invite(ownerName: nil, readOnly: false))
        #expect(AddSharedTimerSheet.inviteHeadline(AddSharedTimerSheet.Invite(ownerName: "Sam", readOnly: true)).contains("Sam"))
    }

    /// Owner's pick 5: every refused invite offers a copy, except a timer that's gone.
    @Test func refusedInviteOffersACopyUnlessTheTimerIsGone() {
        #expect(InviteSheet.offersCopyInstead(after: .failed))
        #expect(InviteSheet.offersCopyInstead(after: .notOwner))
        #expect(InviteSheet.offersCopyInstead(after: .everyoneShare))
        #expect(InviteSheet.offersCopyInstead(after: .timedOut(participantID: "p")))
        #expect(!InviteSheet.offersCopyInstead(after: .timerUnavailable))
    }

    /// Owner's pick C: only an offer whose accept joined a share refuses a swipe; it
    /// closes by Add or Not Now. Joined with no link yet (re-offered offline) too: a
    /// swipe there marked it left while the account stayed on the share (audit
    /// 2026-12-20 #5).
    @Test func anOfferThatJoinedNeedsAnAnswer() {
        let participant = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: false, shareRecordName: "s")
        let owner = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: true, shareRecordName: "s")
        #expect(ContentView.offerNeedsAnswer(link: participant, joinedByThisOffer: true))
        #expect(!ContentView.offerNeedsAnswer(link: participant, joinedByThisOffer: false))
        #expect(!ContentView.offerNeedsAnswer(link: owner, joinedByThisOffer: true))
        #expect(ContentView.offerNeedsAnswer(link: nil, joinedByThisOffer: true))
        #expect(!ContentView.offerNeedsAnswer(link: nil, joinedByThisOffer: false))
    }

    /// Owner's pick 1 (2026-12-20): an unanswered offer is shown again for two weeks,
    /// unless it's this person's own timer. Stored isn't answered. A left mark from
    /// before the offer no longer drops it (audit 2026-12-20 #6): every answer removes
    /// the entry itself.
    @Test func anUnansweredJoinIsOfferedAgainOnlyWhileItStillApplies() {
        let participant = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: false, shareRecordName: "s")
        let owner = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "o", isOwner: true, shareRecordName: "s")
        let now = Date()
        let entry = UnansweredOffers.Entry(url: "sharedtimer://share?id=t", at: now.addingTimeInterval(-60))
        #expect(UnansweredOffers.reoffer(entry, link: participant, now: now) == .offerJoined)
        // Timer went away before the accept landed: offered as the link would be.
        #expect(UnansweredOffers.reoffer(entry, link: nil, now: now) == .offerLink)
        #expect(UnansweredOffers.reoffer(entry, link: owner, now: now) == .drop)
        var hidden = entry; hidden.hidden = true
        #expect(UnansweredOffers.reoffer(hidden, link: nil, now: now) == .offerLink)
        // Not Now tapped offline: iCloud is asked whether the account is on the share,
        // never shown again.
        var declined = entry; declined.declined = true
        #expect(UnansweredOffers.reoffer(declined, link: nil, now: now) == .checkDeclined)
        #expect(UnansweredOffers.reoffer(declined, link: participant, now: now) == .checkDeclined)
        let stale = UnansweredOffers.Entry(url: entry.url, at: now.addingTimeInterval(-UnansweredOffers.lifetime - 1))
        #expect(UnansweredOffers.reoffer(stale, link: participant, now: now) == .drop)
    }

    /// A Not Now, swipe or replaced sheet with no link and no accept in flight is settled
    /// by what the offer knew (audit 2026-12-20 #3, #4, #7). Nothing asked iCloud: nothing
    /// can have landed, so it's forgotten without a left mark. Already on the share
    /// (another device): hidden. Possibly joined by this offer: Not Now asks iCloud once
    /// it answers; a swipe or a second link keeps it owed an answer.
    @Test func aDeclineWithoutALinkIsSettledByWhatTheOfferKnew() {
        let offShare = UnansweredOffers.Entry(url: "u", at: Date(), wasMember: false)
        let onShare = UnansweredOffers.Entry(url: "u", at: Date(), wasMember: true)
        let unknown = UnansweredOffers.Entry(url: "u", at: Date())
        let joined = UnansweredOffers.Entry(url: "u", at: Date(), joined: true, wasMember: false)
        typealias D = UnansweredOffers.UnlinkedDecline
        let table: [(UnansweredOffers.Entry?, Bool, D)] = [
            (nil, true, .none), (nil, false, .none),
            (unknown, true, .drop), (unknown, false, .drop),
            (onShare, true, .hide), (onShare, false, .hide),
            (offShare, true, .checkLater), (offShare, false, .hideAskAgain),
            (joined, true, .checkLater), (joined, false, .hideAskAgain),
        ]
        for (entry, tapped, expected) in table {
            #expect(UnansweredOffers.unlinkedDecline(entry: entry, notNowTapped: tapped) == expected,
                    "\(String(describing: entry)) tapped=\(tapped)")
        }
    }

    /// What iCloud's answer does to an offer declined offline (owner's pick 2026-12-20:
    /// on the share but not known joined by this offer → hidden, never left; audit #1).
    @Test func aDeclinedOfferIsSettledByMembershipWithoutJoining() {
        let declined = UnansweredOffers.Entry(url: "u", at: Date(), wasMember: false, declined: true)
        let joined = UnansweredOffers.Entry(url: "u", at: Date(), joined: true, wasMember: false, declined: true)
        typealias M = CloudSyncController.ShareMembership
        let table: [(UnansweredOffers.Entry, M, UnansweredOffers.AfterCheck)] = [
            (declined, .notMember, .drop), (joined, .notMember, .drop),
            (declined, .gone, .drop), (joined, .gone, .drop),
            (declined, .unknown, .wait), (joined, .unknown, .wait),
            (declined, .member, .hide), (joined, .member, .leave),
        ]
        for (entry, membership, expected) in table {
            #expect(UnansweredOffers.afterCheck(entry, membership: membership) == expected, "\(entry) \(membership)")
        }
    }

    /// Fresh audit (2026-12-20, re-check of the offer fixes):
    /// - An accept that ran with no offer on screen (a stored copy: a re-tap, or the
    ///   retry of a copy Messages stored from a bubble) was an explicit open: it answers
    ///   the remembered offer, which otherwise later left the share and removed the timer.
    /// - A declined offer found off the share takes back a left mark it set itself (a
    ///   swipe or a second link), unless a leave is still queued; a later join on another
    ///   device was otherwise dropped by this phone's pulls.
    /// - Never a removal or leave for this account's own record.
    @Test func freshAuditOfferRules() {
        #expect(UnansweredOffers.acceptAnswersOffer(accepted: true, offerShown: false))
        #expect(!UnansweredOffers.acceptAnswersOffer(accepted: true, offerShown: true))
        #expect(!UnansweredOffers.acceptAnswersOffer(accepted: false, offerShown: false))
        #expect(UnansweredOffers.dropClearsLeft(hasLink: false, leaveQueued: false))
        #expect(!UnansweredOffers.dropClearsLeft(hasLink: false, leaveQueued: true))
        #expect(!UnansweredOffers.dropClearsLeft(hasLink: true, leaveQueued: false))
        let owner = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil)
        let joined = CloudLink(timerID: "t", recordName: "t", zoneName: "z", zoneOwnerName: "_sam", isOwner: false, shareRecordName: nil)
        #expect(!UnansweredOffers.mayLeaveOrRemove(link: owner))
        #expect(UnansweredOffers.mayLeaveOrRemove(link: joined))
        #expect(UnansweredOffers.mayLeaveOrRemove(link: nil))
    }

    /// An accept's result can make an offer "joined", never take it back; only an offer
    /// whose first accept found the account off the share is "joined"; an accept that may
    /// have landed keeps the offer (audit #3); a withheld one (declined before it joined)
    /// joined nothing.
    @Test func anAcceptNeverTakesBackAJoinedOffer() {
        let fresh = UnansweredOffers.Entry(url: "u", at: Date())
        let joined = UnansweredOffers.Entry(url: "u", at: Date(), joined: true)
        let offShare = UnansweredOffers.Entry(url: "u", at: Date(), wasMember: false)
        let onShare = UnansweredOffers.Entry(url: "u", at: Date(), wasMember: true)
        func outcome(_ entry: UnansweredOffers.Entry?, created: Bool = false, accepted: Bool = true,
                     now: Bool = false, settled: Bool = false, withheld: Bool = false) -> UnansweredOffers.AcceptOutcome {
            UnansweredOffers.outcome(entry: entry, createdHere: created, accepted: accepted, joinedNow: now,
                                     settled: settled, withheld: withheld)
        }
        #expect(outcome(offShare, created: true, now: true) == .markJoined)
        #expect(outcome(onShare, created: true) == .remove)
        #expect(outcome(joined) == .keep)
        #expect(outcome(fresh) == .keep)
        #expect(outcome(offShare) == .markJoined)
        #expect(outcome(onShare) == .keep)
        #expect(outcome(joined, accepted: false) == .keep)
        #expect(outcome(fresh, created: true, accepted: false) == .remove)
        #expect(outcome(fresh, accepted: false) == .keep)
        // Failed after iCloud found the account off the share: it may have landed.
        #expect(outcome(offShare, created: true, accepted: false) == .keep)
        #expect(outcome(onShare, created: true, accepted: false) == .remove)
        #expect(outcome(joined, accepted: false, settled: true) == .remove)
        #expect(outcome(offShare, created: true, accepted: false, withheld: true) == .remove)
        #expect(outcome(nil, created: true, now: true) == .keep)
    }

    /// The people line says "no longer shared" only for a gone record, zone or share;
    /// anything else is iCloud not answering (audit 2026-12-20).
    @Test func onlyGoneErrorsReadAsNoLongerShared() {
        #expect(CloudSyncController.errorMeansGone(CKError(.unknownItem)))
        #expect(CloudSyncController.errorMeansGone(CKError(.zoneNotFound)))
        #expect(CloudSyncController.errorMeansGone(CKError(.userDeletedZone)))
        #expect(!CloudSyncController.errorMeansGone(CKError(.networkUnavailable)))
        #expect(!CloudSyncController.errorMeansGone(CKError(.notAuthenticated)))
        #expect(!CloudSyncController.errorMeansGone(nil))
    }

    /// The store round-trips, removes, and an unreadable entry drops only itself.
    @Test func unansweredOffersStoreRoundTrips() throws {
        let suite = "unanswered-\(UUID().uuidString)"
        let saved = UnansweredOffers.defaults
        UnansweredOffers.defaults = UserDefaults(suiteName: suite)
        defer { UserDefaults().removePersistentDomain(forName: suite); UnansweredOffers.defaults = saved }
        let url = try #require(URL(string: "sharedtimer://share?id=a&ckshare=x"))
        #expect(UnansweredOffers.add("a", url: url, at: Date(timeIntervalSince1970: 100)))
        UnansweredOffers.add("b", url: url)
        #expect(UnansweredOffers.all()["a"]?.url == url.absoluteString)
        // A second add keeps the first date and the joined mark.
        UnansweredOffers.markJoined("a")
        #expect(!UnansweredOffers.add("a", url: url))
        #expect(UnansweredOffers.get("a") == UnansweredOffers.Entry(url: url.absoluteString, at: Date(timeIntervalSince1970: 100), joined: true))
        #expect(UnansweredOffers.joined("a") && !UnansweredOffers.joined("b"))
        UnansweredOffers.recordMembership("a", wasMember: false)
        UnansweredOffers.recordMembership("a", wasMember: true)
        #expect(UnansweredOffers.get("a")?.wasMember == false)
        UnansweredOffers.markDeclined("b")
        #expect(UnansweredOffers.get("b")?.declined == true)
        UnansweredOffers.markHidden("b")
        #expect(UnansweredOffers.get("b")?.hidden == true)
        // Hidden is owed an answer, not declined.
        #expect(UnansweredOffers.get("b")?.declined == false)
        UnansweredOffers.markDeclined("b")
        // The link tapped again is a fresh offer: earlier Not Now / hidden marks go, the
        // first date, join and membership answer stay (audit 2026-12-20 #2).
        UnansweredOffers.recordMembership("b", wasMember: false)
        let firstDate = try #require(UnansweredOffers.get("b")?.at)
        #expect(!UnansweredOffers.add("b", url: url))
        #expect(UnansweredOffers.get("b") == UnansweredOffers.Entry(url: url.absoluteString, at: firstDate, wasMember: false))
        // Marks on an id with no entry create nothing.
        UnansweredOffers.markJoined("none")
        UnansweredOffers.recordMembership("none", wasMember: false)
        #expect(UnansweredOffers.get("none") == nil)
        UnansweredOffers.removeAll()
        #expect(UnansweredOffers.all().isEmpty)
        UnansweredOffers.add("a", url: url, at: Date(timeIntervalSince1970: 100))
        UnansweredOffers.markJoined("a")
        UnansweredOffers.add("b", url: url)
        // Written before `joined` existed.
        UnansweredOffers.defaults?.set(Data(#"{"d":{"url":"x","at":0}}"#.utf8), forKey: UnansweredOffers.key)
        #expect(UnansweredOffers.get("d") == UnansweredOffers.Entry(url: "x", at: Date(timeIntervalSinceReferenceDate: 0)))
        UnansweredOffers.remove("d")
        UnansweredOffers.add("a", url: url)
        UnansweredOffers.add("b", url: url)
        UnansweredOffers.remove("a")
        #expect(UnansweredOffers.all().keys.sorted() == ["b"])
        // A newer build's entry this build can't read.
        let stored = try #require(UnansweredOffers.defaults?.data(forKey: UnansweredOffers.key))
        var raw = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
        raw["c"] = ["url": 5]
        UnansweredOffers.defaults?.set(try JSONSerialization.data(withJSONObject: raw), forKey: UnansweredOffers.key)
        #expect(UnansweredOffers.all().keys.sorted() == ["b"])
        // ...and a write keeps it (audit nit): only an explicit remove drops it.
        UnansweredOffers.markJoined("b")
        UnansweredOffers.add("e", url: url)
        let after = try #require(UnansweredOffers.defaults?.data(forKey: UnansweredOffers.key))
        let rawAfter = try #require(try JSONSerialization.jsonObject(with: after) as? [String: Any])
        #expect(rawAfter.keys.sorted() == ["b", "c", "e"])
        UnansweredOffers.remove("c")
        let removed = try #require(UnansweredOffers.defaults?.data(forKey: UnansweredOffers.key))
        #expect((try JSONSerialization.jsonObject(with: removed) as? [String: Any])?.keys.sorted() == ["b", "e"])
    }
}
