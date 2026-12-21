//
//  InAppRinging.swift
//  sharedTimer
//
//  Which timers the app's own alarm / vibration loop is sounding for. The loops
//  (`AlarmPlayer`, `VibrationPlayer`) are one each for the whole app, and every Stop,
//  Repeat, edit and store change used to stop them outright: a change to one timer
//  silenced another's ring, a sequence phase's ring stopped at the next unrelated save
//  (its stored copy had already moved on), and a Stop acknowledged the timer on screen
//  rather than the one ringing (audit 2026-12-19, removal/Undo #2, #3, #7; TV #2).
//  Each ring is now kept per timer, and a loop stops when no ring wants it.
//

import Combine
import Foundation

@MainActor
final class InAppRinging: ObservableObject {
    static let shared = InAppRinging()

    struct Ring {
        /// The copy the ring is for, moved on as the store moves it on its own (a
        /// sequence's next phase, a repeating countdown's next occurrence): a stored copy
        /// that differs from it beyond that was changed by someone (`shouldStopFinishLoop`).
        let copy: TimerPayload
        /// The run that ended, as the banner names it ("Work · Time's up +0:12"): the
        /// copy is already on the next phase.
        let ended: TimerPayload
        let sound: Bool
        let vibrate: Bool
        let startedAt: Date
    }

    @Published private(set) var rings: [String: Ring] = [:]

    /// The ring the banner names: the latest to start.
    var newest: TimerPayload? { rings.values.max { $0.startedAt < $1.startedAt }?.ended }

    func isRinging(_ id: String) -> Bool { rings[id] != nil }

    private init() {
        AlarmPlayer.shared.onStartFailed = {
            MainActor.assumeIsolated { InAppRinging.shared.soundFailed() }
        }
    }

    /// The alarm loop couldn't start (one system tone and a buzz played instead): the
    /// rings stay, so the banner still names the finish and its Stop acknowledges it,
    /// but none claims the loop.
    private func soundFailed() {
        rings = Self.withoutSound(rings)
        settle()
    }

    /// Pure: every ring without its sound.
    nonisolated static func withoutSound(_ rings: [String: Ring]) -> [String: Ring] {
        rings.mapValues { Ring(copy: $0.copy, ended: $0.ended, sound: false, vibrate: $0.vibrate, startedAt: $0.startedAt) }
    }

    /// A finish the app itself sounds (AlarmKit isn't handling it).
    func start(_ payload: TimerPayload, at date: Date = Date()) {
        start(payload, sound: AlarmController.shouldSoundInAppAlarm(for: payload),
              vibrate: AlarmController.shouldVibrateInApp(for: payload), at: date)
    }

    func start(_ payload: TimerPayload, sound: Bool, vibrate: Bool, at date: Date = Date()) {
        // A second finish of a ringing timer (the next phase ended during the ring)
        // takes over its copy: the old copy against the advanced store read as a moved
        // finish and ended the ring (cross-check). A quiet phase ending does too, while
        // the banner keeps naming the loud one (re-audit #3).
        let earlier = rings[payload.id]
        guard sound || vibrate || earlier != nil else { return }
        let loud = sound || vibrate
        rings[payload.id] = Ring(copy: payload.advancedSequence(at: date), ended: loud ? payload : earlier!.ended,
                                 sound: sound || earlier?.sound == true, vibrate: vibrate || earlier?.vibrate == true,
                                 startedAt: loud ? date : earlier!.startedAt)
        if sound { AlarmPlayer.shared.start() }
        if vibrate { VibrationPlayer.shared.start() }
    }

    /// This timer's ring is over (its Stop, Repeat, an edit that moved it, deleted).
    func release(_ id: String) {
        guard rings.removeValue(forKey: id) != nil else { return }
        settle()
    }

    /// The stored copy changed (nil: deleted): the ring ends if the finish moved, the
    /// timer was paused or stopped elsewhere, or it's gone.
    @discardableResult
    func check(_ id: String, stored: TimerPayload?) -> Bool {
        guard let ring = rings[id] else { return false }
        if let stored, !TimerStore.shouldStopFinishLoop(shown: ring.copy, stored: stored,
                                                        acknowledged: TimerStore.isFinishAcknowledged(id: id)) { return false }
        release(id)
        return true
    }

    /// Every ring ends: a Stop that covers them all (the banner), or the app leaving
    /// the screen (`acknowledging: false`, nothing was stopped by anyone).
    func stopAll(acknowledging: Bool) {
        if acknowledging {
            // Only a finish still in place: a sequence or repeating countdown the store
            // has moved on to its next phase or occurrence would have that one's alert
            // silenced once (the mark lasts until the finish moves).
            let stored = TimerStore.loadAll()
            for id in rings.keys where Self.stopAcknowledges(stored.first { $0.id == id }) {
                TimerStore.acknowledgeFinish(id: id)
            }
        }
        rings = [:]
        AlarmPlayer.shared.stop()
        VibrationPlayer.shared.stop()
    }

    /// Pure: whether a Stop of this ring marks the finish stopped — only while the
    /// stored copy, as of now, is still finished.
    nonisolated static func stopAcknowledges(_ stored: TimerPayload?, at date: Date = Date()) -> Bool {
        guard let shown = stored?.advancedSequence(at: date) else { return false }
        return !shown.isPaused && shown.endDate <= date
    }

    /// Pure: which loops the remaining rings still want.
    nonisolated static func wants(_ rings: [Ring]) -> (sound: Bool, vibrate: Bool) {
        (rings.contains(where: \.sound), rings.contains(where: \.vibrate))
    }

    private func settle() {
        let wants = Self.wants(Array(rings.values))
        if !wants.sound { AlarmPlayer.shared.stop() }
        if !wants.vibrate { VibrationPlayer.shared.stop() }
    }
}
