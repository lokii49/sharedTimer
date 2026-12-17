//
//  Audit1015Tests.swift
//  sharedTimerTests
//
//  Fixes from the 2026-12-17 audit (branch fixes-1015). Each test failed on the
//  code before its fix.
//

import Foundation
import Testing
@testable import sharedTimer

@Suite(.serialized)
struct Audit1015Tests {
    /// A1: Stop on a buzz-only phase notification re-armed the raw stored copy of a
    /// sequence. When the stored copy still sat on an earlier ringing phase (Timer not
    /// opened since), its window was empty (remaining 0), so every later phase's alert
    /// was cancelled and none planned again. The re-arm only exists for the TV hand-off,
    /// which never covers sequences or repeating countdowns.
    @Test func stopOnABuzzOnlyPhaseNeverRearmsASequence() {
        let phases = [SequencePhase(label: "Focus", duration: 60, alarmEnabled: true, vibrationEnabled: false),
                      SequencePhase(label: "Break", duration: 60, alarmEnabled: false, vibrationEnabled: true)]
        var stale = TimerPayload.composeSequence(phases: phases, loopCount: 3)
        // Stored copy still on phase 0, which ended 90 s ago (the Break notification fired).
        stale.endDate = Date().addingTimeInterval(-90)
        #expect(stale.alarmEnabled)
        #expect(AppDelegate.stopRearm(stale, heldForTV: false) == nil)
        #expect(AppDelegate.stopRearm(stale, heldForTV: true) == nil)
    }

    @Test func stopNeverRearmsARepeatingCountdown() {
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: Date().addingTimeInterval(-30), frequency: .yearly)
        #expect(yearly.recurrence != nil)
        #expect(AppDelegate.stopRearm(yearly, heldForTV: false) == nil)
    }

    @Test func stopStillRearmsAPlainTimerSoTheTVBackupIsDropped() {
        var plain = TimerPayload(label: "Pasta", duration: 60)
        plain.endDate = Date().addingTimeInterval(-10)
        #expect(AppDelegate.stopRearm(plain, heldForTV: false)?.id == plain.id)
        plain.alarmEnabled = false
        #expect(AppDelegate.stopRearm(plain, heldForTV: false) == nil)
        #expect(AppDelegate.stopRearm(plain, heldForTV: true)?.id == plain.id)
    }

    /// A5: Stop on a notification for a finish the timer has since moved past
    /// (repeated, extended, resumed) must not mark the next finish stopped.
    @Test func stopOnAStaleNotificationDoesNotStopTheNextFinish() {
        var plain = TimerPayload(label: "Pasta", duration: 60)
        plain.endDate = Date().addingTimeInterval(-5)
        #expect(AppDelegate.stopAcknowledges(plain))
        let repeated = plain.repeated()
        #expect(!AppDelegate.stopAcknowledges(repeated))
        #expect(!AppDelegate.stopAcknowledges(repeated.paused()))
        #expect(!AppDelegate.stopAcknowledges(plain.extended(by: 300)))
    }
}
