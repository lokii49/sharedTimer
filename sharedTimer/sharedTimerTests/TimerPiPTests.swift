//
//  TimerPiPTests.swift
//  sharedTimerTests
//
//  Picture in Picture (1.0.17, owner's picks A / Show on Screen row / P1). The
//  simulator has no PiP, so every decision lives in `PiPRules` and is tested here as a
//  table; the window itself is checked on a device.
//

import Foundation
import SwiftUI
import Testing
@testable import sharedTimer

@Suite struct TimerPiPRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func running() -> TimerPayload {
        TimerPayload(id: "t", label: "Pasta", endDate: now.addingTimeInterval(300), duration: 480)
    }

    /// P1: PiP's pause/play pauses or resumes the person's own timer, and does nothing on
    /// a shared or view-only one (it would pause it for everyone), a scheduled one, a
    /// finished one, one already that way, or one that's gone.
    @Test func pauseTapActsOnlyOnTheirOwnRunningTimer() {
        let paused = running().paused(at: now)
        var finished = running()
        finished.endDate = now.addingTimeInterval(-5)
        let pending = TimerPayload.composeSequence(
            phases: [SequencePhase(label: "Warm-up", duration: 60, alarmEnabled: false, vibrationEnabled: false)],
            loopCount: 1, startDate: now.addingTimeInterval(3600))
        let rows: [(String, TimerPayload?, Bool, Bool, Bool, Bool?)] = [
            // name, stored, shared, view-only, play tapped, desired paused state
            ("pause own running", running(), false, false, false, true),
            ("play own paused", paused, false, false, true, false),
            ("pause on paused: already", paused, false, false, false, nil),
            ("play on running: already", running(), false, false, true, nil),
            ("shared", running(), true, false, false, nil),
            ("view-only", running(), true, true, false, nil),
            ("view-only, not linked as shared", running(), false, true, false, nil),
            ("finished", finished, false, false, true, nil),
            ("scheduled", pending, false, false, true, nil),
            ("gone", nil, false, false, false, nil),
        ]
        for (name, stored, shared, readOnly, playing, expected) in rows {
            let got = PiPRules.pauseTap(playing: playing, stored: stored, isShared: shared, isReadOnly: readOnly, at: now)
            #expect(got == expected, "\(name)")
        }
    }

    /// The play/pause button PiP draws: pause while it counts, play when it doesn't.
    @Test func reportedPauseFollowsTheTimer() {
        var finished = running()
        finished.endDate = now.addingTimeInterval(-5)
        #expect(!PiPRules.reportsPaused(running(), at: now))
        #expect(PiPRules.reportsPaused(running().paused(at: now), at: now))
        #expect(PiPRules.reportsPaused(finished, at: now))
        #expect(PiPRules.reportsPaused(nil, at: now))
    }

    /// The window's progress: a real run length and the time gone in it, so PiP doesn't
    /// draw the timer as live video (LIVE, "Stop", skip buttons; 14 Pro, 2026-12-25).
    @Test func playbackPositionFollowsTheRun() {
        var finished = running()
        finished.endDate = now.addingTimeInterval(-5)
        var extended = running()
        extended.extraTime = 120
        let pending = TimerPayload.composeSequence(
            phases: [SequencePhase(label: "Warm-up", duration: 60, alarmEnabled: false, vibrationEnabled: false)],
            loopCount: 1, startDate: now.addingTimeInterval(3600))
        let rows: [(String, TimerPayload?, Double, Double)] = [
            // name, stored, elapsed, length
            ("running 8 min, 5 left", running(), 180, 480),
            ("paused keeps its place", running().paused(at: now), 180, 480),
            ("extended by 2 min", extended, 300, 600),
            ("finished at the end", finished, 480, 480),
            ("scheduled at the start", pending, 0, 60),
            ("gone", nil, 0, 1),
        ]
        for (name, stored, elapsed, length) in rows {
            let got = PiPRules.playback(stored, at: now)
            #expect(abs(got.elapsed - elapsed) < 0.001 && abs(got.length - length) < 0.001, "\(name): \(got)")
        }
    }

    /// PiP closes when its timer leaves the phone (only on a fully read store: a newer
    /// build's entry isn't "gone") or when the TV starts showing (they share the audio
    /// session, so one at a time).
    @Test func closesWhenTheTimerGoesOrTheTVStarts() {
        let stored = [running()]
        #expect(!PiPRules.shouldClose(timerID: "t", complete: stored, tvStreaming: false))
        #expect(PiPRules.shouldClose(timerID: "t", complete: [], tvStreaming: false))
        #expect(!PiPRules.shouldClose(timerID: "t", complete: nil, tvStreaming: false))
        #expect(PiPRules.shouldClose(timerID: "t", complete: stored, tvStreaming: true))
    }

    /// Look A: the name, the time, and one line under it.
    @Test func frameWordsFollowTheState() {
        let shown = PiPContent.make(running(), at: now)
        #expect(shown.title == "Pasta")
        #expect(shown.digits == TimeFormat.remaining(300))
        #expect(shown.line != String(localized: "Paused"))

        let paused = PiPContent.make(running().paused(at: now), at: now)
        #expect(paused.line == String(localized: "Paused"))

        var finished = running()
        finished.endDate = now.addingTimeInterval(-5)
        #expect(PiPContent.make(finished, at: now).line == String(localized: "Time's up"))
    }
}

@Suite @MainActor struct PiPFrameRenderTests {
    @Test func frameRendersAtItsSizeAndChangesWithTheState() throws {
        let timer = TimerPayload(id: UUID().uuidString, label: "Pasta", endDate: Date().addingTimeInterval(462), duration: 480)
        func render(_ payload: TimerPayload) throws -> Data {
            let renderer = ImageRenderer(content: PiPFrame(payload: payload, date: Date()))
            renderer.scale = PiPFrame.scale
            let image = try #require(renderer.uiImage)
            #expect(image.size == PiPFrame.size)
            return try #require(image.pngData())
        }
        let counting = try render(timer)
        let paused = try render(timer.paused())
        #expect(counting != paused)
        Attachment.record(counting, named: "pip-running.png")
        Attachment.record(paused, named: "pip-paused.png")
    }
}
