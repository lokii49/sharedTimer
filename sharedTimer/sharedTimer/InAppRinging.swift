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
        let sound: Bool
        let vibrate: Bool
        let startedAt: Date
    }

    @Published private(set) var rings: [String: Ring] = [:]

    /// The ring the banner names: the latest to start.
    var newest: TimerPayload? { rings.values.max { $0.startedAt < $1.startedAt }?.copy }

    func isRinging(_ id: String) -> Bool { rings[id] != nil }

    /// A finish the app itself sounds (AlarmKit isn't handling it).
    func start(_ payload: TimerPayload, at date: Date = Date()) {
        start(payload, sound: AlarmController.shouldSoundInAppAlarm(for: payload),
              vibrate: AlarmController.shouldVibrateInApp(for: payload), at: date)
    }

    func start(_ payload: TimerPayload, sound: Bool, vibrate: Bool, at date: Date = Date()) {
        guard sound || vibrate else { return }
        if rings[payload.id] == nil {
            rings[payload.id] = Ring(copy: payload.advancedSequence(at: date), sound: sound, vibrate: vibrate, startedAt: date)
        }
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
    func check(_ id: String, stored: TimerPayload?) {
        guard let ring = rings[id] else { return }
        if let stored, !TimerStore.shouldStopFinishLoop(shown: ring.copy, stored: stored,
                                                        acknowledged: TimerStore.isFinishAcknowledged(id: id)) { return }
        release(id)
    }

    /// Every ring ends: a Stop that covers them all (the banner), or the app leaving
    /// the screen (`acknowledging: false`, nothing was stopped by anyone).
    func stopAll(acknowledging: Bool) {
        if acknowledging {
            for id in rings.keys { TimerStore.acknowledgeFinish(id: id) }
        }
        rings = [:]
        AlarmPlayer.shared.stop()
        VibrationPlayer.shared.stop()
    }

    /// Pure: which loops the remaining rings still want.
    static func wants(_ rings: [Ring]) -> (sound: Bool, vibrate: Bool) {
        (rings.contains(where: \.sound), rings.contains(where: \.vibrate))
    }

    private func settle() {
        let wants = Self.wants(Array(rings.values))
        if !wants.sound { AlarmPlayer.shared.stop() }
        if !wants.vibrate { VibrationPlayer.shared.stop() }
    }
}
