//
//  LiveActivityDeviceTests.swift
//  sharedTimerTests
//
//  The custom (both toggles off) Live Activity against real ActivityKit — needs no
//  AlarmKit permission, only Live Activities enabled, so it runs on a physical device
//  and is skipped where activities are unavailable. Each test ends its own card.
//

import ActivityKit
import AlarmKit
import Foundation
import Testing
@testable import sharedTimer

@Suite(.serialized, .enabled(if: ActivityAuthorizationInfo().areActivitiesEnabled))
struct LiveActivityDeviceTests {
    private func cards(_ id: String) -> [Activity<TimerActivityAttributes>] {
        Activity<TimerActivityAttributes>.activities.filter { $0.attributes.timerID == id }
    }

    /// Alarms audit #2: a quiet sequence phase's card, ended by the app when an alarm
    /// phase took over, comes back for the next quiet phase of the same run (the card
    /// memory kept the whole run as "requested" and refused it). Needs AlarmKit allowed,
    /// so the alarm phase really is AlarmKit's.
    /// Skipped (not failed) without AlarmKit: CI's simulator has Live Activities but
    /// no AlarmKit permission, and there the middle phase would keep the card.
    @Test(.enabled(if: AlarmManager.shared.authorizationState == .authorized))
    func aQuietPhaseAfterAnAlarmPhaseGetsItsCardBack() async throws {
        // Advanced on the clock, as a real run is: restarting a phase "now" moves the
        // run's end, and the memory never refused it (the first version passed with
        // the fix removed).
        let phases = [SequencePhase(label: "Card quiet 1", duration: 3, alarmEnabled: false, vibrationEnabled: false),
                      SequencePhase(label: "Card alarm", duration: 3, alarmEnabled: false, vibrationEnabled: true),
                      SequencePhase(label: "Card quiet 2", duration: 600, alarmEnabled: false, vibrationEnabled: false)]
        let seq = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        defer {
            TimerStore.delete(id: seq.id)
            AlarmController.clear(seq)
        }
        TimerStore.save(seq)
        await TimerArming.armAwaiting(seq)
        #expect(cards(seq.id).contains { $0.activityState == .active }, "the first quiet phase has a card")
        try? await Task.sleep(for: .seconds(seq.endDate.timeIntervalSinceNow + 0.5))
        let alarm = seq.advancedSequence()
        #expect(alarm.label == "Card alarm")
        TimerStore.save(alarm)
        await TimerArming.armAwaiting(alarm)
        #expect(!cards(seq.id).contains { $0.activityState == .active }, "AlarmKit's card replaces ours")
        try? await Task.sleep(for: .seconds(alarm.endDate.timeIntervalSinceNow + 0.5))
        let quiet = alarm.advancedSequence()
        #expect(quiet.label == "Card quiet 2")
        #expect(CardMemory.runKey(quiet) == CardMemory.runKey(seq), "one run throughout")
        TimerStore.save(quiet)
        await TimerArming.armAwaiting(quiet)
        #expect(cards(seq.id).contains { $0.activityState == .active }, "the next quiet phase gets its card back")
        await LiveActivityController.endAwaiting(id: seq.id)
        await AlarmController.clearAwaiting(id: seq.id)
    }

    /// Arming a timer again after its card's end (a widget Repeat, a quiet sequence's
    /// next phase) must reuse that card, not add a second one. Reuse accepts `.stale`
    /// too — on the iPhone 14 Pro (2026-11-13) a foreground app's card still read
    /// `.active` 15 s past its `staleDate`, so whether the system ever reports `.stale`
    /// here is unconfirmed; this checks the outcome either way.
    @Test func cardPastItsEndIsReusedInsteadOfDoubled() async {
        let quiet = TimerPayload(label: "Stale card test", duration: 2, alarmEnabled: false, vibrationEnabled: false)
        await LiveActivityController.startAwaiting(for: quiet)
        #expect(cards(quiet.id).count == 1)
        try? await Task.sleep(for: .seconds(4))

        await LiveActivityController.startAwaiting(for: quiet.repeated())
        #expect(cards(quiet.id).count == 1)
        // The update's new stale date brings the card back to `.active`, but ActivityKit
        // reports that a moment later (a CI simulator read `.stale` right after it).
        var state = cards(quiet.id).first?.activityState
        for _ in 0..<30 where state != .active {
            try? await Task.sleep(for: .milliseconds(100))
            state = cards(quiet.id).first?.activityState
        }
        #expect(state == .active)

        await LiveActivityController.endAwaiting(id: quiet.id)
    }

    /// Repeat within 5 min of a finish (2026-12-09 audit): the finished card lingers
    /// ended (`endFinished` dismisses it after 5 min) and isn't reusable, so the new
    /// request takes the old one down — one card on screen, not "Finished" beside the
    /// new running one. Also settles that ending an already-ended card with
    /// `.immediate` really removes it.
    @Test func repeatingRightAfterAFinishLeavesOneCard() async {
        let quiet = TimerPayload(label: "Repeat card test", duration: 2, alarmEnabled: false, vibrationEnabled: false)
        await LiveActivityController.startAwaiting(for: quiet)
        try? await Task.sleep(for: .seconds(3))
        LiveActivityController.endFinished([quiet])
        var ended = false
        for _ in 0..<30 where !ended {
            try? await Task.sleep(for: .milliseconds(100))
            ended = cards(quiet.id).contains { $0.activityState == .ended }
        }
        #expect(ended)

        await LiveActivityController.startAwaiting(for: quiet.repeated())
        var onScreen = cards(quiet.id).filter { $0.activityState != .dismissed }
        for _ in 0..<30 where onScreen.count != 1 {
            try? await Task.sleep(for: .milliseconds(100))
            onScreen = cards(quiet.id).filter { $0.activityState != .dismissed }
        }
        print("LA_REPEAT states=\(cards(quiet.id).map { "\($0.activityState)" })")
        #expect(onScreen.count == 1)
        #expect(onScreen.first?.activityState == .active)

        await LiveActivityController.endAwaiting(id: quiet.id)
    }

    /// With several quiet cards up, the soonest finish carries the highest score and a
    /// paused card the lowest — read back from ActivityKit itself.
    @Test func soonestRunningCardCarriesTheHighestRelevance() async {
        let soon = TimerPayload(label: "Relevance soon", duration: 120, alarmEnabled: false, vibrationEnabled: false)
        let later = TimerPayload(label: "Relevance later", duration: 600, alarmEnabled: false, vibrationEnabled: false)
        let paused = TimerPayload(label: "Relevance paused", duration: 60, alarmEnabled: false, vibrationEnabled: false).paused()
        for payload in [later, paused, soon] { await LiveActivityController.startAwaiting(for: payload) }
        // Read without throwing, so the cards are always ended (awaited) below.
        let scores = [soon, later, paused].map { cards($0.id).first?.content.relevanceScore ?? -1 }
        print("LA_RELEVANCE soon=\(scores[0]) later=\(scores[1]) paused=\(scores[2])")
        #expect(scores[0] > scores[1])
        #expect(scores[1] > scores[2])
        for payload in [soon, later, paused] { await LiveActivityController.endAwaiting(id: payload.id) }
    }

    /// N8: a quiet sequence starting later gets its card scheduled ahead (`.pending`),
    /// arming it again reuses that card, and ending it (Delete, Start Now) removes it.
    @Test func aScheduledQuietSequenceGetsOneCardAheadOfItsStart() async {
        let quiet = SequencePhase(label: "Scheduled card test", kind: .timer, duration: 120, alarmEnabled: false, vibrationEnabled: false)
        let pending = TimerPayload.composeSequence(phases: [quiet], loopCount: 1, startDate: Date().addingTimeInterval(120))
        #expect(pending.isPending())
        // Not saved to the store: count it as stored for the Start Now re-request.
        LiveActivityController.stillStored = { _ in true }
        defer { LiveActivityController.stillStored = { id in TimerStore.loadAll().contains { $0.id == id } } }
        await LiveActivityController.startAwaiting(for: pending)
        #expect(cards(pending.id).count == 1)
        #expect(cards(pending.id).first?.activityState == .pending)
        await LiveActivityController.startAwaiting(for: pending)
        #expect(cards(pending.id).count == 1)
        // Start Now: the waiting card is replaced by one live card.
        await LiveActivityController.startAwaiting(for: pending.repeated())
        try? await Task.sleep(for: .milliseconds(500))
        let live = cards(pending.id).filter { $0.activityState == .active }
        #expect(live.count == 1)
        #expect(cards(pending.id).filter { $0.activityState == .pending }.isEmpty)
        await LiveActivityController.endAwaiting(id: pending.id)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(cards(pending.id).allSatisfy { $0.activityState == .dismissed || $0.activityState == .ended })
    }

    /// Alerts F12: Start Now ends the waiting card and requests a live one; a Delete in
    /// between (its `end(id:)` already ran) must not leave that live card behind.
    @Test func startNowOnADeletedTimerLeavesNoCard() async {
        let quiet = SequencePhase(label: "Deleted start test", kind: .timer, duration: 120, alarmEnabled: false, vibrationEnabled: false)
        let pending = TimerPayload.composeSequence(phases: [quiet], loopCount: 1, startDate: Date().addingTimeInterval(120))
        await LiveActivityController.startAwaiting(for: pending)
        #expect(cards(pending.id).first?.activityState == .pending)
        LiveActivityController.stillStored = { _ in false }
        defer { LiveActivityController.stillStored = { id in TimerStore.loadAll().contains { $0.id == id } } }
        await LiveActivityController.startAwaiting(for: pending.repeated())
        try? await Task.sleep(for: .milliseconds(500))
        #expect(cards(pending.id).filter { $0.activityState == .active || $0.activityState == .pending }.isEmpty)
        await LiveActivityController.endAwaiting(id: pending.id)
    }

    /// N8, device only (the simulator never leaves `.pending`): a card scheduled five
    /// seconds ahead is live once its start passes — the release notes' "on time" claim.
    @Test func aScheduledCardGoesLiveAtItsStart() async throws {
        #if targetEnvironment(simulator)
        return
        #else
        let quiet = SequencePhase(label: "Goes live test", kind: .timer, duration: 120, alarmEnabled: false, vibrationEnabled: false)
        let pending = TimerPayload.composeSequence(phases: [quiet], loopCount: 1, startDate: Date().addingTimeInterval(5))
        await LiveActivityController.startAwaiting(for: pending)
        #expect(cards(pending.id).first?.activityState == .pending)
        try await Task.sleep(for: .seconds(9))
        let state = cards(pending.id).first?.activityState
        print("LA_SCHEDULED state after start: \(String(describing: state))")
        #expect(state == .active)
        await LiveActivityController.endAwaiting(id: pending.id)
        #endif
    }
}

