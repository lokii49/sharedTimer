//
//  ReadyPlanTests.swift
//  sharedTimerTests
//
//  1.0.18 Ready at: the plan's pure rules (planned starts, order, late starts, slips,
//  one timer per Start) and the store's lenient decode.
//

import Foundation
import Testing
@testable import sharedTimer

@Suite
struct ReadyPlanTests {
    static let now = Date(timeIntervalSince1970: 1_798_300_000)
    static func dinner(at readyIn: TimeInterval = 90 * 60) -> ReadyPlan {
        ReadyPlan(id: "p", name: "Dinner", readyAt: now.addingTimeInterval(readyIn), items: [
            .init(id: "greens", label: "Greens", duration: 8 * 60, timerID: "t-greens"),
            .init(id: "roast", label: "Roast", duration: 90 * 60, timerID: "t-roast"),
            .init(id: "potatoes", label: "Potatoes", duration: 40 * 60, timerID: "t-potatoes"),
        ], createdAt: now)
    }

    @Test func eachItemStartsItsLengthBeforeTheReadyTime() {
        let plan = Self.dinner()
        #expect(plan.waiting.map(\.id) == ["roast", "potatoes", "greens"])
        #expect(plan.plannedStart(of: plan.items[1]) == Self.now)
        #expect(plan.plannedStart(of: plan.items[2]) == Self.now.addingTimeInterval(50 * 60))
        #expect(plan.next?.id == "roast")
        #expect(plan.expectedReady(at: Self.now) == plan.readyAt)
        #expect(plan.slip(at: Self.now) == 0)
    }

    @Test func aLateStartRunsItsFullLengthAndTheReadyTimeSlips() {
        let plan = Self.dinner()
        let late = Self.now.addingTimeInterval(5 * 60)
        let started = plan.starting(itemID: "roast", at: late)!
        #expect(started.timer.id == "t-roast")
        #expect(started.timer.label == "Roast")
        #expect(started.timer.duration == 90 * 60)
        #expect(started.timer.endDate == late.addingTimeInterval(90 * 60))
        #expect(started.plan.slip(at: late) == 5 * 60)
        #expect(started.plan.next?.id == "potatoes")
    }

    @Test func aWaitingItemPastItsStartCountsAsStartingNow() {
        let plan = Self.dinner()
        let later = Self.now.addingTimeInterval(10 * 60)
        // The roast hasn't started 10 minutes after its start: ready 10 minutes late.
        #expect(plan.slip(at: later) == 10 * 60)
    }

    @Test func everythingStartedEarlyIsReadyEarly() {
        var plan = Self.dinner()
        for id in ["roast", "potatoes", "greens"] { plan = plan.starting(itemID: id, at: Self.now.addingTimeInterval(-600))!.plan }
        #expect(plan.expectedReady(at: Self.now) == Self.now.addingTimeInterval(80 * 60))
        #expect(plan.slip(at: Self.now) == 0)
    }

    @Test func notificationsCoverEveryStartWithoutAnAlarm() {
        var plan = Self.dinner()
        // Alarms not allowed: every waiting start ahead (the roast's is now: too late).
        #expect(ReadyPlanNotifications.uncovered(plan, skipping: [], now: Self.now).map(\.id) == ["potatoes", "greens"])
        // The alarm limit stopped after the potatoes: the greens get a notification.
        #expect(ReadyPlanNotifications.uncovered(plan, skipping: ["potatoes"], now: Self.now).map(\.id) == ["greens"])
        // Every start has its alarm, or has started: none.
        #expect(ReadyPlanNotifications.uncovered(plan, skipping: ["potatoes", "greens"], now: Self.now).isEmpty)
        plan = plan.starting(itemID: "greens", at: Self.now)!.plan
        #expect(ReadyPlanNotifications.uncovered(plan, skipping: ["potatoes"], now: Self.now).isEmpty)
    }

    @Test func theItemsTimerMovesThePlan() {
        // The roast starts on time; then its timer is paused, extended, or deleted.
        let (plan, roast) = Self.dinner().starting(itemID: "roast", at: Self.now)!
        let later = Self.now.addingTimeInterval(30 * 60)
        // Extended by 10 minutes: ready 10 minutes late.
        var extended = roast
        extended.endDate = roast.endDate.addingTimeInterval(600)
        #expect(plan.slip(at: later, timers: [roast.id: extended]) == 600)
        // Paused with 60 minutes left at 30 minutes in: ready at later + 60, not done.
        let paused = roast.paused(at: later)
        #expect(plan.expectedReady(at: later, timers: [roast.id: paused]) == later.addingTimeInterval(60 * 60))
        #expect(plan.items[1].isPaused(timers: [roast.id: paused]))
        #expect(!plan.items[1].isDone(at: Self.now.addingTimeInterval(100 * 60), timers: [roast.id: paused]))
        // Deleted: its planned length from Start.
        #expect(plan.items[1].end(at: later, timers: [:]) == Self.now.addingTimeInterval(90 * 60))
        // Stopped early (the card's ✕ ends it now): done.
        var stopped = roast
        stopped.endDate = later
        #expect(plan.items[1].isDone(at: later, timers: [roast.id: stopped]))
    }

    @Test func anAbandonedPlanLeavesMine() {
        let plan = Self.dinner()
        let ready = plan.readyAt
        // Never started: kept until 12 hours past its ready time.
        #expect(plan.isCurrent(at: ready.addingTimeInterval(11 * 3600)))
        #expect(!plan.isCurrent(at: ready.addingTimeInterval(13 * 3600)))
    }

    @Test func startMovesToTheTopBarOnlyOnShortPhoneWindows() {
        // iPhone 13/14 Pro upright (844, 852): the picked big button stays.
        #expect(!NewReadyPlanSheet.startsInTopBar(phone: true, windowHeight: 844))
        #expect(!NewReadyPlanSheet.startsInTopBar(phone: true, windowHeight: 852))
        // The open iPhone Duo (669) and a phone turned sideways (390): the top bar.
        #expect(NewReadyPlanSheet.startsInTopBar(phone: true, windowHeight: 669))
        #expect(NewReadyPlanSheet.startsInTopBar(phone: true, windowHeight: 390))
        // An iPad never, whatever its window.
        #expect(!NewReadyPlanSheet.startsInTopBar(phone: false, windowHeight: 600))
    }

        @Test func aSecondStartMakesNothing() {
        let plan = Self.dinner()
        let once = plan.starting(itemID: "greens", at: Self.now)!.plan
        #expect(once.starting(itemID: "greens", at: Self.now) == nil)
        #expect(plan.starting(itemID: "missing", at: Self.now) == nil)
    }

    @Test func finishedOnceEveryTimerHasRunOut() {
        var plan = Self.dinner()
        for id in ["roast", "potatoes", "greens"] { plan = plan.starting(itemID: id, at: Self.now)!.plan }
        #expect(!plan.isFinished(at: Self.now.addingTimeInterval(89 * 60)))
        #expect(plan.isFinished(at: Self.now.addingTimeInterval(90 * 60)))
        #expect(plan.isCurrent(at: Self.now.addingTimeInterval(140 * 60)))
        #expect(!plan.isCurrent(at: Self.now.addingTimeInterval(151 * 60)))
    }

    @Test func problemsBeforeMakingAPlan() {
        let now = Self.now
        #expect(ReadyPlan.problem(readyAt: now.addingTimeInterval(3600), durations: [], at: now) == .noItems)
        #expect(ReadyPlan.problem(readyAt: now.addingTimeInterval(-1), durations: [60], at: now) == .readyInPast)
        #expect(ReadyPlan.problem(readyAt: now.addingTimeInterval(30 * 60), durations: [40 * 60, 60], at: now) == .tooSoon(longest: 40 * 60))
        #expect(ReadyPlan.problem(readyAt: now.addingTimeInterval(40 * 60), durations: [40 * 60], at: now) == nil)
    }

    @Test func decodesWithLaterFieldsMissing() throws {
        let json = #"{"id":"p","readyAt":800000000,"items":[{"id":"i"}]}"#
        let plan = try JSONDecoder().decode(ReadyPlan.self, from: Data(json.utf8))
        #expect(plan.name == "")
        #expect(plan.items.first?.duration == 60)
        #expect(plan.items.first?.alarmEnabled == true)
        #expect(plan.items.first?.startedAt == nil)
    }
}
