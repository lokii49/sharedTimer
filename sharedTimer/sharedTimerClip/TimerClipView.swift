//
//  TimerClipView.swift
//  sharedTimerClip
//

import SwiftUI
import UIKit

/// The App Clip's whole job: one shared timer, full-bleed under its own sky.
struct TimerClipView: View {
    let payload: TimerPayload
    @State private var current: TimerPayload?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = SwayingSkyGradient.isLowPower
    @State private var keepAwake = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasAlarmed = false
    /// The finish "Done" was tapped for here, so the count and the pill go at once.
    @State private var acknowledgedEnd: Date?
    /// A celebration at zero (or opened within its hour): its moment.
    @State private var celebrating: TimerPayload?
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let payload = (current ?? self.payload).advancedSequence(at: context.date)
            let remaining = payload.remaining
            let done = payload.isExpired
            let pending = payload.isPending(at: context.date)
            // Stop or Done (here or in the app) ends the count, as everywhere else.
            let acknowledged = acknowledgedEnd == payload.endDate || TimerStore.isFinishAcknowledged(id: payload.id)
            let overtime = done ? Sky.overtimeText(for: payload, at: context.date, acknowledged: acknowledged) : nil

            ZStack {
                SwayingSkyGradient(colors: Sky.colors(for: payload, at: context.date), swaying: !reduceMotion && !lowPower)
                .ignoresSafeArea()

                VStack {
                    Text(payload.kind == .countdown ? "Shared Countdown" : "Shared Timer")
                        .skyLabel()
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.top, 24)

                    Spacer()

                    VStack(spacing: 10) {
                        Text(payload.label)
                            .skyLabel(13)
                            .foregroundStyle(.white.opacity(0.85))
                            // A link label can be 512 bytes; this screen doesn't scroll,
                            // and a long one pushed Stop / Done off it (ext F10).
                            .lineLimit(3)
                            .multilineTextAlignment(.center)
                        if let recurrence = payload.recurrence { Text(recurrence.frequency.repeatsCaption).font(.caption).foregroundStyle(.white.opacity(0.6)) }
                        if let caption = payload.sequenceCaption {
                            Text(pending ? Sky.pendingSequenceCaption(payload.sequence!) : caption)
                                .font(.caption).foregroundStyle(.white.opacity(0.6))
                        }
                        // Seven days or more out the big line is the calendar's ("29d", "4mo 2d"),
                        // which never moved: the day's clock ticks under it (owner's pick A, 2026-12-30).
                        VStack(spacing: 0) {
                            Text(pending ? Sky.pendingStartText(for: payload.scheduledStartDate!, at: context.date) : overtime ?? TimeFormat.display(remaining))
                                .skyDigits(64, weight: .thin)
                                .foregroundStyle(overtime == nil ? Color.white : Sky.overtimeInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.4)
                                .padding(.horizontal, 24)
                                // Text, not String: a String branch here made the whole label
                                // a String, and "Starts %@" / "%@ left" stopped being translated.
                                .accessibilityLabel(pending ? Text("Starts \(payload.scheduledStartDate?.formatted(date: .abbreviated, time: .shortened) ?? "")")
                                                    : overtime != nil ? Text(verbatim: Sky.overtimeAccessibilityText(for: payload, at: context.date))
                                                    : Text("\(Duration.seconds(max(0, remaining.rounded())).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))) left"))
                                .accessibilityAddTraits(.updatesFrequently)
                            if !pending, overtime == nil, let clock = TimeFormat.dayClock(remaining) {
                                Text(verbatim: clock)
                                    .skyDigits(40, weight: .thin)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                    // The big line's label already speaks the days and hours.
                                    .accessibilityHidden(true)
                            }
                        }
                        Text(subtitle(payload: payload, done: done))
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                        // 1.0.14 D4 B: when a scheduled run ends (text only here).
                        if let endText = TimerSubtitle.pendingRunEndText(of: payload, at: context.date) {
                            Text(endText)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }

                    Spacer()

                    Label(
                        // The Clip shows the link's snapshot; it never follows later changes
                        // (audit ext F9; owner, 2026-12-17).
                        done ? "Timer finished" : "Countdown from a shared link",
                        systemImage: done ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
                    )
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))

                    // Not while paused: a snapshot can't resume here (ext F9).
                    if !done && !pending && !payload.isPaused {
                        KeepAwakeButton(isOn: $keepAwake)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.top, 6)
                    }

                    if alarm.isPlaying || vibration.isVibrating {
                        Button("Stop") {
                            alarm.stop()
                            vibration.stop()
                            // Never a next phase already running (deeper audit R2).
                            TimerStore.acknowledgeFinishIfStillFinished(id: payload.id)
                        }
                        .buttonStyle(.glassPill)
                        .padding(.top, 10)
                    } else if overtime != nil {
                        // Ends the orange count when nothing is ringing here (owner's
                        // pick A, 2026-11-28; the Clip has no Repeat to sit beside).
                        Button("Done") {
                            acknowledgedEnd = payload.endDate
                            TimerStore.acknowledgeFinishIfStillFinished(id: payload.id)
                        }
                        .buttonStyle(.glassPill)
                        .padding(.top, 10)
                    }

                    Spacer().frame(height: 20)
                }
            }
            // Evaluated on every tick: outside the TimelineView it only re-ran when some
            // state the body reads changed, so with both toggles off (no loop publishing)
            // the screen stayed on after the finish, its button already gone.
            .keepsScreenAwake($keepAwake, finished: payload.recurrence == nil
                              && (payload.sequence.map { $0.loopIndex >= $0.loopCount } ?? done))
            // TimelineView localizes invalidation to this closure (see ContentView's
            // TimerDetailView for the same pattern) — `done` is recomputed fresh every
            // tick, so the zero-crossing has to be caught in here.
            .onChange(of: payload.sequenceGlobalIndex) { _, _ in
                let before = current ?? self.payload
                // The app arms this timer through AlarmKit: its alert already rings (as in
                // Messages, 1.0.11) — our loop on top was a second alarm.
                if !hasAlarmed && !before.isPending() && !TimerStore.isAlarmKitArmed(id: payload.id) {
                    if before.alarmEnabled { alarm.start() }
                    if before.vibrationEnabled { vibration.start() }
                }
                current = payload
                if saveUnlessChangedElsewhere(payload), !TimerStore.isAlarmKitArmed(id: payload.id) { NotificationScheduler.scheduleAlert(for: payload) }
                hasAlarmed = done
            }
            .onChange(of: payload.endDate) { _, _ in
                guard payload.recurrence != nil else { return }
                let before = current ?? self.payload
                // A yearly celebration has already moved on: its moment is the one that just passed.
                if before.celebration != nil, !before.isPaused, before.endDate <= Date(), before.endDate > Date().addingTimeInterval(-5),
                   !TimerStore.isCelebrationSeen(id: before.id, end: before.endDate) {
                    celebrating = before
                }
                // Only an occurrence that really finished rings here, never a paused one
                // or one the app's AlarmKit alarm already rings for.
                if !before.isPaused, before.endDate <= Date(), !TimerStore.isAlarmKitArmed(id: payload.id) {
                    if before.alarmEnabled { alarm.start() }
                    if before.vibrationEnabled { vibration.start() }
                }
                current = payload
                if saveUnlessChangedElsewhere(payload), !TimerStore.isAlarmKitArmed(id: payload.id) { NotificationScheduler.scheduleAlert(for: payload) }
            }
            .onChange(of: done) { _, isExpired in
                guard payload.sequence == nil, isExpired, !hasAlarmed else { return }
                hasAlarmed = true
                // Not after Stop/Done (the Clip didn't check, unlike Messages).
                if payload.celebration != nil, !TimerStore.isFinishAcknowledged(id: payload.id),
                   !TimerStore.isCelebrationSeen(id: payload.id, end: payload.endDate) { celebrating = payload }
                guard !TimerStore.isAlarmKitArmed(id: payload.id) else { return }
                if payload.alarmEnabled { alarm.start() }
                if payload.vibrationEnabled {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    vibration.start()
                }
            }
        }
        .onReceive(SwayingSkyGradient.lowPowerPublisher) { lowPower = $0 }
        .onAppear {
            current = payload.advancedSequence()
            hasAlarmed = current!.isExpired
            // Opened after zero, within the hour and not yet seen: the moment.
            // Yearly ones too (1.0.16): the occurrence that just passed.
            if let shown = current, let moment = TimerStore.unseenCelebrationMoment(shown) { celebrating = moment }
        }
        .fullScreenCover(item: $celebrating) { moment in
            CelebrationMomentView(payload: moment, fromName: moment.celebration?.from,
                                  onDone: {
                                      alarm.stop()
                                      vibration.stop()
                                      if (current ?? payload).isExpired {
                                          acknowledgedEnd = moment.endDate
                                          TimerStore.acknowledgeFinish(id: moment.id)
                                      }
                                      celebrating = nil
                                  },
                                  onBack: { celebrating = nil })
        }
        .onDisappear {
            alarm.stop()
            vibration.stop()
        }
        // The loops can't run in the background anyway; stop them so `isPlaying` and the
        // Stop button don't linger in a stale "ringing" state (same as the main app).
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                alarm.stop()
                vibration.stop()
            }
        }
    }

    /// The clock's advance saves this view's copy: a change stored meanwhile (the app,
    /// a Live Activity button) must not be overwritten by it.
    /// Returns whether it saved (and so whether its alert should be armed).
    @discardableResult
    private func saveUnlessChangedElsewhere(_ payload: TimerPayload) -> Bool {
        if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }), payload.hasOutsideChange(stored) { return false }
        TimerStore.save(payload)
        return true
    }

    private func subtitle(payload: TimerPayload, done: Bool) -> String {
        TimerSubtitle.text(for: payload, done: done, pending: payload.isPending(), scheduledIfNoPhase: true)
    }
}
