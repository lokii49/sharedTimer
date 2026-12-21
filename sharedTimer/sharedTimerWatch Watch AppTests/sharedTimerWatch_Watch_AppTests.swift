import Foundation
import SwiftUI
import WidgetKit
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import sharedTimerWatch_Watch_App

@MainActor
struct sharedTimerWatch_Watch_AppTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func timer(_ id: String, seconds: Double, paused: Double? = nil) -> TimerPayload {
        TimerPayload(id: id, label: id, endDate: now.addingTimeInterval(seconds), duration: 300, pausedRemaining: paused)
    }

    @Test func selectsEarliestRunningBeforePaused() {
        let timers = [timer("paused", seconds: -100, paused: 60), timer("later", seconds: 200), timer("soon", seconds: 50)]
        #expect(WatchTimerSnapshot.select(timers, at: now).timer?.id == "soon")
        #expect(WatchTimerSnapshot.select([timers[0]], at: now).status == "Paused")
    }
    @Test func configuredTimerDoesNotSwitchAfterDeletion() {
        #expect(WatchTimerSnapshot.select([timer("other", seconds: 100)], id: "deleted", at: now).timer == nil)
        #expect(WatchTimerSnapshot.select([timer("done", seconds: -1)], id: "done", at: now).status == "Done")
    }
    @Test func timelineCompletesAtEndWithoutAnotherSync() {
        let entries = WatchTimerSnapshot.timeline([timer("tea", seconds: 100)], id: nil, at: now)
        #expect(entries.count == 2)
        #expect(entries[0].remaining == 100)
        #expect(entries[1].date == now.addingTimeInterval(100))
        #expect(entries[1].status == "Done")
        #expect(!entries[1].isRunning)
    }
    /// Ext F7: a countdown days out carries its hourly "3d 4h" changes as entries (no
    /// reload each hour), then the one-day mark where the text goes live.
    @Test func aLongCountdownChangesHourlyByEntriesNotReloads() {
        let threeDays = WatchTimerSnapshot.timeline([timer("trip", seconds: 3 * 86400 + 1800)], id: nil, at: now)
        let hourly = WatchTimerSnapshot.hourlyRollovers(until: now.addingTimeInterval(3 * 86400 + 1800), from: now)
        #expect(hourly.count == 24)
        #expect(hourly.first == now.addingTimeInterval(1801))
        #expect(zip(hourly, hourly.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 3600 })
        #expect(threeDays.count == 1 + 24 + 2)
        let nearDay = WatchTimerSnapshot.hourlyRollovers(until: now.addingTimeInterval(86400 + 7200), from: now)
        #expect(nearDay.last == now.addingTimeInterval(7200))
        #expect(WatchTimerSnapshot.hourlyRollovers(until: now.addingTimeInterval(80000), from: now).isEmpty)
    }

    @Test func smartStackRelevanceRanksTheLastHourFirst() {
        let long = WatchTimerSnapshot.timeline([timer("roast", seconds: 7200)], id: nil, at: now)
        #expect(long.map(\.date) == [now, now.addingTimeInterval(3600), now.addingTimeInterval(7200)])
        #expect(long.map(\.relevance.score) == [50, 100, 0])
        #expect(long[0].relevance.duration == 7200)
        #expect(long[1].relevance.duration == 3600)
        #expect(WatchTimerSnapshot.timeline([timer("tea", seconds: 100)], id: nil, at: now).map(\.relevance.score) == [100, 0])
        #expect(WatchTimerSnapshot.select([timer("p", seconds: -1, paused: 60)], at: now).relevance.score == 10)
        #expect(WatchTimerSnapshot.select([], at: now).relevance.score == 0)
    }
    @Test func pausedCountdownIsFrozen() {
        let paused = timer("tea", seconds: -100, paused: 80)
        let entries = WatchTimerSnapshot.timeline([paused], id: "tea", at: now.addingTimeInterval(1000))
        #expect(entries.count == 1)
        #expect(entries[0].remaining == 80)
        #expect(abs(entries[0].progress - 80.0 / 300) < 0.0001)
    }
    @Test func emptyAndExpiredDefaultStayEmpty() {
        #expect(WatchTimerSnapshot.select([], at: now).status == "No Timers")
        #expect(WatchTimerSnapshot.select([timer("expired", seconds: -1)], at: now).timer == nil)
    }
    @Test func cacheRoundTripsReplacesAndClears() throws {
        let suite = "watch-cache-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(WatchTimerCache.load(from: defaults).isEmpty)
        #expect(WatchTimerCache.save([timer("tea", seconds: 100)], to: defaults))
        #expect(WatchTimerCache.load(from: defaults).first?.id == "tea")
        #expect(WatchTimerCache.save([timer("coffee", seconds: 200, paused: 90)], to: defaults))
        #expect(WatchTimerCache.load(from: defaults).count == 1)
        #expect(WatchTimerCache.load(from: defaults).first?.pausedRemaining == 90)
        #expect(WatchTimerCache.save([], to: defaults))
        #expect(WatchTimerCache.load(from: defaults).isEmpty)
        defaults.set(Data("corrupt".utf8), forKey: WatchTimerCache.key)
        #expect(WatchTimerCache.load(from: defaults).isEmpty)
    }
    @Test func renderComplicationStatesForVisualReview() throws {
        let states: [(String, TimerPayload?)] = [
            ("paused", timer("A long timer name for tea", seconds: 100, paused: 80)),
            ("long-paused", timer("Vacation", seconds: 0, paused: 31 * 86400)),
            ("done", timer("Tea", seconds: -1)),
            ("empty", nil)
        ]
        for (name, timer) in states {
            for family in [WidgetFamily.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner] {
                let width: CGFloat = family == .accessoryCircular || family == .accessoryCorner ? 58 : 170
                let height: CGFloat = family == .accessoryInline ? 24 : 64
                let view = WatchTimerWidgetView(snapshot: WatchTimerSnapshot(date: now, timer: timer), family: family)
                    .frame(width: width, height: height).background(Color.black).foregroundStyle(.white)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.cgImage)
                let data = NSMutableData()
                let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(destination, image, nil)
                #expect(CGImageDestinationFinalize(destination))
                Attachment.record(data as Data, named: "watch-\(family)-\(name).png")
            }
        }
    }

    @Test func voiceOverSaysTheStateNotAStaleTimeLeft() {
        let running = WatchTimerSnapshot(date: now, timer: timer("Tea", seconds: 200))
        #expect(running.accessibilityName == "Tea")
        // A running entry's value must stay true for the whole entry: when it ends, not
        // "3:20 remaining" (the old label, frozen at the entry's date).
        #expect(running.accessibilityValue.hasPrefix("Running, ends "))
        #expect(!running.accessibilityValue.contains("3:20"))
        #expect(WatchTimerSnapshot(date: now, timer: timer("Tea", seconds: 200, paused: 80)).accessibilityValue == "Paused, 01:20 remaining")
        #expect(WatchTimerSnapshot(date: now, timer: timer("Tea", seconds: -1)).accessibilityValue == "Done")
        #expect(WatchTimerSnapshot(date: now, timer: nil).accessibilityValue == "Sync timers from iPhone")
    }

    @Test func privacyRedactionHidesOnlyTheName() throws {
        // Rendered redacted for a look: the name is hidden, the time and ring stay.
        let view = WatchTimerWidgetView(snapshot: WatchTimerSnapshot(date: now, timer: timer("Secret name", seconds: 100, paused: 80)), family: .accessoryRectangular)
            .redacted(reason: .privacy)
            .frame(width: 170, height: 64).background(Color.black).foregroundStyle(.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        Attachment.record(data as Data, named: "watch-rectangular-redacted.png")
    }

    @Test func receivedSnapshotsPersistRestoreAndDelete() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = WatchSyncController(defaults: defaults)
        let data = try JSONEncoder().encode([timer("tea", seconds: 100)])
        sync.apply(["timers": data])
        #expect(sync.timers.first?.id == "tea")
        #expect(WatchSyncController(defaults: defaults).timers.first?.id == "tea")
        sync.apply(["timers": Data("invalid".utf8)])
        #expect(sync.timers.first?.id == "tea")
        sync.apply(["timers": try JSONEncoder().encode([TimerPayload]())])
        #expect(sync.timers.isEmpty)
        #expect(WatchSyncController(defaults: defaults).timers.isEmpty)
    }

    /// The phone's late-rolled copy of the occurrence the watch already moved to keeps
    /// the watch's span; a different occurrence or a pause takes the phone's.
    @Test func aLateRollKeepsTheWatchSpan() {
        var mine = timer("pills", seconds: 3600)
        mine.repeats = true
        mine.duration = 86400
        var phone = mine
        phone.duration = 3600
        #expect(WatchSyncController.keepingRolledSpan(phone, shown: mine).duration == 86400)
        var other = phone
        other.endDate = phone.endDate.addingTimeInterval(86400)
        #expect(WatchSyncController.keepingRolledSpan(other, shown: mine).duration == 3600)
        var paused = phone
        paused.pausedRemaining = 100
        #expect(WatchSyncController.keepingRolledSpan(paused, shown: mine).duration == 3600)
    }

    /// A timer the phone left out for size keeps its last copy (and its taps); one the
    /// phone removed goes.
    @Test func aTimerLeftOutForSizeKeepsItsCopy() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = WatchSyncController(defaults: defaults)
        sync.apply(["timers": try JSONEncoder().encode([timer("tea", seconds: 100), timer("egg", seconds: 200)])])
        sync.apply(["timers": try JSONEncoder().encode([timer("tea", seconds: 100)]), "omitted": ["egg"]])
        #expect(Set(sync.timers.map(\.id)) == ["tea", "egg"])
        #expect(sync.applyOptimistic(id: "egg", op: "pause") != nil)
        sync.apply(["timers": try JSONEncoder().encode([timer("tea", seconds: 100)])])
        #expect(sync.timers.map(\.id) == ["tea"])
    }

    /// A +1:00's optimistic result equals the phone's applied one. Once a phone context
    /// arrived after the tap, a late reply error must not roll the extend back.
    @Test func minusTakesAMinuteOffButNeverTheEndOrARepeat() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = WatchSyncController(defaults: defaults)
        var repeating = timer("Pills", seconds: 600)
        repeating.repeats = true
        // Relative to now: the watch model's rule reads the clock.
        let tea = TimerPayload(id: "Tea", label: "Tea", endDate: Date().addingTimeInterval(600), duration: 600)
        let egg = TimerPayload(id: "Egg", label: "Egg", endDate: Date().addingTimeInterval(45), duration: 300)
        repeating.endDate = Date().addingTimeInterval(600)
        controller.apply(["timers": try JSONEncoder().encode([tea, egg, repeating])])
        let off = try #require(controller.applyOptimistic(id: "Tea", op: "shorten"))
        #expect(abs(off.optimistic.endDate.timeIntervalSince(off.before.endDate) + 60) < 0.001)
        // 45 s left: a minute can't come off (the button is disabled too).
        #expect(controller.applyOptimistic(id: "Egg", op: "shorten") == nil)
        // A repeating countdown: no − at all.
        #expect(controller.applyOptimistic(id: "Pills", op: "shorten") == nil)
        #expect(!repeating.canShorten(by: 60))
    }

    @Test func repeatsDecodesAndDefaultsToFalse() throws {
        let old = #"{"id":"a","label":"Tea","endDate":0,"duration":60}"#
        #expect(try JSONDecoder().decode(TimerPayload.self, from: Data(old.utf8)).repeats == false)
        let new = #"{"id":"a","label":"Tea","endDate":0,"duration":60,"repeats":true}"#
        #expect(try JSONDecoder().decode(TimerPayload.self, from: Data(new.utf8)).repeats == true)
    }

    @Test func lateErrorAfterPhoneContextDoesNotUndoAnAppliedExtend() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = WatchSyncController(defaults: defaults)
        let before = timer("tea", seconds: 100)
        sync.apply(["timers": try JSONEncoder().encode([before])])
        let sentAt = sync.contextGeneration
        let extended = before.extended(by: 60)
        sync.apply(["timers": try JSONEncoder().encode([extended])])  // the phone applied it
        sync.rollBack(id: "tea", to: before, ifStill: extended, sentAt: sentAt)
        #expect(sync.timers.first?.endDate == extended.endDate)
        // No context since the tap: a failed send still rolls back.
        sync.rollBack(id: "tea", to: before, ifStill: extended, sentAt: sync.contextGeneration)
        #expect(sync.timers.first?.endDate == before.endDate)
    }

    /// Pause then Resume while the phone is unreachable: both fail, and the watch must end
    /// on the state the phone actually has (running), not the first tap's "paused".
    @Test func twoFailedTapsRollBackToThePhonesState() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = WatchSyncController(defaults: defaults)
        let running = timer("tea", seconds: 100)
        sync.apply(["timers": try JSONEncoder().encode([running])])
        let tap1 = try #require(sync.applyOptimistic(id: "tea", op: "pause"))
        let tap2 = try #require(sync.applyOptimistic(id: "tea", op: "resume"))
        let sentAt = sync.contextGeneration
        sync.rollBack(id: "tea", to: tap1.before, ifStill: tap1.optimistic, sentAt: sentAt)
        sync.rollBack(id: "tea", to: tap2.before, ifStill: tap2.optimistic, sentAt: sentAt)
        #expect(sync.timers.first?.pausedRemaining == nil)
        #expect(sync.timers.first?.endDate == running.endDate)

        // The phone acknowledged the Pause, then the +1:00 failed: paused is right.
        sync.apply(["timers": try JSONEncoder().encode([running])])
        let pause = try #require(sync.applyOptimistic(id: "tea", op: "pause"))
        let extend = try #require(sync.applyOptimistic(id: "tea", op: "extend"))
        sync.noteAcknowledged(id: "tea", optimistic: pause.optimistic)
        sync.rollBack(id: "tea", to: extend.before, ifStill: extend.optimistic, sentAt: sync.contextGeneration)
        #expect(sync.timers.first?.pausedRemaining == pause.optimistic.pausedRemaining)
    }

    /// Tap A still unanswered, a phone context already carrying A's result arrives, then
    /// tap B fails: the watch falls back to that context, not to the state before A.
    @Test func aContextResetsTheRollbackFallback() throws {
        let suite = "watch-sync-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = WatchSyncController(defaults: defaults)
        let running = timer("tea", seconds: 100)
        sync.apply(["timers": try JSONEncoder().encode([running])])
        _ = try #require(sync.applyOptimistic(id: "tea", op: "pause"))                    // tap A, unanswered
        let pausedOnPhone = try #require(sync.timers.first)
        sync.apply(["timers": try JSONEncoder().encode([pausedOnPhone])])                 // the phone applied A
        let tapB = try #require(sync.applyOptimistic(id: "tea", op: "extend"))            // tap B
        sync.rollBack(id: "tea", to: tapB.before, ifStill: tapB.optimistic, sentAt: sync.contextGeneration)
        #expect(sync.timers.first?.pausedRemaining == pausedOnPhone.pausedRemaining, "back to the paused state the phone sent")
        #expect(sync.timers.first?.pausedRemaining != nil, "not to the running state from before tap A")
    }

    /// Audit, Watch #2: a sequence's next phase the phone sent takes over at the end, in
    /// the list's projection and on the face, without another sync; older contexts
    /// (no `next`) decode unchanged.
    @Test func theNextPhaseTakesOverAtTheEnd() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let json = """
        [{"id":"seq","label":"Work","endDate":\(now.addingTimeInterval(60).timeIntervalSinceReferenceDate),"duration":1500,"kind":"timer",
          "next":[{"label":"Break","endDate":\(now.addingTimeInterval(360).timeIntervalSinceReferenceDate),"duration":300,"kind":"timer"}]}]
        """
        let timers = try JSONDecoder().decode([TimerPayload].self, from: Data(json.utf8))
        #expect(timers[0].current(at: now).label == "Work")
        let later = timers[0].current(at: now.addingTimeInterval(120))
        #expect(later.label == "Break" && later.remaining(at: now.addingTimeInterval(120)) == 240 && later.next.isEmpty)
        let face = WatchTimerSnapshot.timeline(timers, id: nil, at: now)
        #expect(face.contains { $0.date == now.addingTimeInterval(60) && $0.timer?.label == "Break" && $0.isRunning })
        let old = try JSONDecoder().decode([TimerPayload].self, from: Data(#"[{"id":"t","label":"Tea","endDate":0,"duration":60}]"#.utf8))
        #expect(old[0].next.isEmpty && old[0].current(at: now).label == "Tea")
    }

    @Test func linksRoundTripAndRejectPayloads() throws {
        let id = "tea / #?💫"
        let url = try #require(WatchTimerLink.url(id: id))
        #expect(WatchTimerLink.id(from: url) == id)
        #expect(WatchTimerLink.id(from: URL(string: "sharedtimer-watch://timer/")!) == nil)
        #expect(WatchTimerLink.id(from: URL(string: "sharedtimer-watch://timer/tea?duration=60")!) == nil)
        #expect(WatchTimerLink.id(from: URL(string: "https://timer/tea")!) == nil)
        #expect(WatchTimerLink.id(from: URL(string: "sharedtimer-watch://user@timer/tea")!) == nil)
    }

    /// Cross-check: +1:00 on a sequence moves the phases after it too, as the phone
    /// does, so the watch doesn't jump to the next phase a minute early.
    @Test func extendingMovesTheNextPhases() {
        var tea = timer("tea", seconds: 100)
        tea.next = [.init(label: "Break", endDate: now.addingTimeInterval(400), duration: 300, kind: .timer)]
        let longer = tea.extended(by: 60)
        #expect(longer.next.first?.endDate == now.addingTimeInterval(460))
        #expect(longer.current(at: now.addingTimeInterval(130)).label == "tea")
        // The complication reloads after this run, not after the break the phone sent.
        #expect(WatchTimerSnapshot.reloadDate(for: tea, from: now) == tea.endDate.addingTimeInterval(60))
        // Paused here, resumed 50 s later: the break moves by the pause.
        let back = tea.paused(at: now).resumed(at: now.addingTimeInterval(50))
        #expect(back.next.first?.endDate == now.addingTimeInterval(450))
    }
}
