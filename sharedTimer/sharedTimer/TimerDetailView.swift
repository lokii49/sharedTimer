//
//  TimerDetailView.swift
//  sharedTimer
//

import SwiftUI
import UIKit

/// Tap-through detail: the timer's sky, full-bleed and slowly swaying, with the time
/// glowing in the middle and frosted controls floating at the bottom.
struct TimerDetailView: View {
    @State private var payload: TimerPayload
    let onUpdate: (TimerPayload, String) -> Void
    /// The tick's own sequence advance — (payload, rearm). See ContentView.apply.
    let onSequenceAdvance: (TimerPayload, Bool) -> Void
    let onDelete: (TimerPayload) -> Void
    let onShare: (TimerPayload) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var lowPower = SwayingSkyGradient.isLowPower
    /// Whether every alarm of a scheduled run is set (AlarmController.coversWholeScheduledRun),
    /// read once per change rather than every tick: it asks AlarmKit for its alarms.
    @State private var scheduledRunArmed = false
    /// This phone's display name, cached for `statusLine` (read every tick).
    @State private var myName = DisplayNameStore.name
    @State private var keepAwake = false
    /// iPhone Duo standing half open: the fold to split the Stand page at (nil otherwise).
    @Environment(\.duoStand) private var stand
    /// Keep Screen On was switched on by Stand, so leaving Stand switches it off again.
    @State private var standTurnedOnAwake = false
    /// Stand's own switch of Keep Screen On goes unannounced: the page says it.
    @State private var standSwitchesAwake = false
    /// N1 spoken cues (sequences only; remembered per run and per sequence pattern).
    @State private var voiceOn = false
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var sharePlay = SharePlayController.shared
    @State private var participantCount: Int?
    @State private var attribution: (name: String, action: String)?
    @State private var hasBuzzedFinish = false
    @State private var showingEdit = false
    @State private var confirmingDeleteForEveryone = false
    /// Shared with this phone as view only — see TimerStore.isReadOnly.
    @State private var readOnly = false
    /// Shared with this phone by someone else (shows the permission badge).
    @State private var isParticipant = false
    @State private var showingCustomExtend = false
    /// Has a CloudKit share (owner or participant) — shows the Manage Sharing button.
    @State private var isShared = false
    @State private var cloudShare: CloudShareItem?
    @State private var loadingShare = false
    /// Why the people line opened nothing: gone, or iCloud's answer (nil: none).
    @State private var sharingProblem: SharingProblem?
    enum SharingProblem: Equatable { case gone, unreachable(String) }
    @State private var showingSaveTemplate = false
    @State private var templateName = ""
    /// Flipped on save so the bookmark redraws as filled.
    @State private var templateSaved = false
    /// The finish "Done" was tapped for here, so the orange count and the pill go at
    /// once instead of on the next tick (the stored acknowledgment isn't observed).
    @State private var acknowledgedEnd: Date?
    @State private var replayingCelebration = false
    /// G7/G8, from what's stored on this phone: who's on it and who changed it last.
    @State private var joinedNames: [String] = []
    @State private var peopleSummary: PeopleSummary?
    @State private var ownerName: String?
    @State private var lastFacts: SharedRoom.BaseFacts?
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared
    @ObservedObject private var ringing = InAppRinging.shared

    init(payload: TimerPayload, onUpdate: @escaping (TimerPayload, String) -> Void, onSequenceAdvance: @escaping (TimerPayload, Bool) -> Void, onDelete: @escaping (TimerPayload) -> Void, onShare: @escaping (TimerPayload) -> Void) {
        self._payload = State(initialValue: payload)
        // Seeded here so the first frame already shows the right Delete/Remove wording.
        let link = CloudLinkStore.get(timerID: payload.id)
        self._isShared = State(initialValue: link?.isShared == true)
        self._isParticipant = State(initialValue: link?.isOwner == false)
        self.onUpdate = onUpdate
        self.onSequenceAdvance = onSequenceAdvance
        self.onDelete = onDelete
        self.onShare = onShare
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = payload.remaining
            let done = payload.isExpired
            let pending = payload.isPending(at: context.date)
            let colors = Sky.colors(for: payload, at: context.date)
            let acknowledged = acknowledgedEnd == payload.endDate || TimerStore.isFinishAcknowledged(id: payload.id)
            let overtime = done ? Sky.overtimeText(for: payload, at: context.date, acknowledged: acknowledged) : nil
            // G11: a finished timer shows one glass card (Time's up, Done / Repeat).
            let finishCard = done && !pending && payload.recurrence == nil
            // iPhone Duo standing: a running or paused timer this phone may change.
            // Finished, scheduled and view-only timers keep the usual screen.
            let standing = stand != nil && !done && !pending && !readOnly

            Group {
            if standing, let stand {
                standPage(remaining: remaining, stand: stand, date: context.date)
            } else {
            ZStack {
                Group {
                    // N13: the timer's own photo (this phone only) in place of the sky.
                    if let photo = TimerPhotos.image(for: payload.id) {
                        PhotoBackdrop(image: photo)
                    } else {
                        SwayingSkyGradient(colors: colors, swaying: !reduceMotion && !lowPower)
                    }
                }
                .ignoresSafeArea()
                // Same "not live yet" muting as SkyCard's row treatment.
                .saturation(pending ? 0.35 : 1)
                .brightness(pending ? -0.1 : 0)

                // Scrolls only when it must (largest text sizes, small phones), so the
                // remove button at the bottom is never cut off; otherwise the spacers
                // centre everything as before.
                GeometryReader { geometry in
                ScrollView {
                VStack {
                    Spacer()

                    if finishCard {
                        finishCardView(overtime: overtime)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
                    } else {
                    VStack(spacing: 10) {
                        Text(payload.label)
                            .skyLabel(13)
                            .foregroundStyle(.white.opacity(0.85))
                        // "Phase 1 of 2 · Loop 1 of 7" would misread as already running.
                        if pending, let sequence = payload.sequence {
                            Text(Sky.pendingSequenceCaption(sequence))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        } else if let caption = payload.sequenceCaption {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        }
                        Text(pending ? (payload.scheduledStartDate.map { Sky.pendingStartText(for: $0, at: context.date) } ?? "") : overtime ?? TimeFormat.display(remaining))
                            .skyDigits(72, weight: .thin)
                            .contentTransition(reduceMotion ? .identity : .numericText(value: remaining))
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
                        Text(subtitle(done: done, pending: pending))
                            .font(.subheadline)
                            // Wraps centred at the largest sizes ("termina a las / 10:48 p.m."),
                            // never truncated.
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        if let recurrence = payload.recurrence {
                            Text("\(String(localized: recurrence.frequency.repeatsCaption)) · \(TimeZone.displayName(forID: recurrence.timeZoneID))")
                                .font(.caption).foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        }
                        if pending, let sequence = payload.sequence {
                            // 1.0.14 D4 B: the plan, when it ends, and (only when it's
                            // true) that it rings without Timer opening again.
                            if sequence.phases.count <= SequencePlanBar.maxPhases {
                                SequencePlanBar(phases: sequence.phases)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 4)
                            }
                            if let endText = TimerSubtitle.pendingRunEndText(of: payload, at: context.date) {
                                Text(endText)
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                            }
                            if scheduledRunArmed {
                                Text("Its alarms are set, so they ring even if Timer isn’t opened again.")
                                    .font(.footnote)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                                    .padding(.horizontal, 24)
                            }
                        }
                        if isShared {
                            peoplePill(at: context.date)
                                .padding(.top, 6)
                        } else if let statusLine {
                            Text(statusLine)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        }
                    }
                    // C6 · A: captions at 85% (white with Increase Contrast) over a
                    // soft centered scrim, instead of 55–75% straight on the sky.
                    .background(SkyCenterScrim().padding(.horizontal, -40).padding(.vertical, -20))
                    }

                    // Its own view, keyed by the timer only: inside the 1 s tick a menu
                    // rebuilt every second swallowed taps on its items.
                    TimerNoteAndTags(timerID: payload.id)
                        .padding(.horizontal, 24)
                        .padding(.top, 16)

                    Spacer()

                    if sharePlay.sharedTimerID == payload.id {
                        // D11: running together in a FaceTime call.
                        Label("Shared with the call · People: \(sharePlay.participantCount)", systemImage: "shareplay")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: Capsule())
                            .padding(.bottom, 10)
                    }

                    if isParticipant {
                        // Someone shared this with you: say what you may do with it.
                        // Updates live when the owner changes it in Manage Sharing.
                        // G8: a lock pill when only the owner can change it.
                        if readOnly {
                            Label("View only", systemImage: "lock.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 34)
                                .glassEffect(.regular, in: Capsule())
                                .accessibilityHint(String(localized: "Only the owner can pause or change this timer."))
                                .padding(.bottom, 14)
                        } else {
                            SharePermissionBadge(readOnly: false)
                                .padding(.bottom, 14)
                        }
                    }

                    // View-only share: the change controls stay in place but disabled
                    // (owner's choice — visible, so it's clear why nothing happens);
                    // Stop, which only silences this phone, and remove stay enabled.
                    if pending {
                        // Pause/Extend don't mean anything before the scheduled start
                        // actually begins; Delete (below, unconditional) is Cancel.
                        Button("Start Now") {
                            startEarly()
                        }
                        .buttonStyle(.glassPill)
                        .disabled(readOnly)
                        .opacity(readOnly ? 0.45 : 1)
                    } else if !done {
                        // One merged glass shape for the pair (C8 · A).
                        GlassEffectContainer(spacing: 16) {
                            // One row while it fits; at the largest text sizes Pause moves
                            // under the time controls rather than squeezing "+1:00".
                            // G7: Pause first, white; the time controls beside it.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { pauseButton; timeControls }
                                VStack(spacing: 12) { pauseButton; timeControls }
                            }
                        }
                        .disabled(readOnly)
                        .opacity(readOnly ? 0.45 : 1)
                        if readOnly {
                            // G8: say who can, under the dimmed controls.
                            Text(ownerName.map { String(localized: "Only \($0) can change this timer.") }
                                 ?? String(localized: "Only the owner can change this timer."))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(red: 0.1, green: 0.12, blue: 0.22).opacity(0.85)))
                                .padding(.top, 10)
                        }
                    } else if !finishCard {
                        HStack(spacing: 12) {
                            // This timer's own ring: another timer's shows the list's banner.
                            if ringing.isRinging(payload.id) {
                                Button("Stop") {
                                    // Same acknowledgment the notification's own "Stop"
                                    // action writes — keeps the two Stop paths consistent.
                                    // Never a next phase already running (R2).
                                    TimerStore.acknowledgeFinishIfStillFinished(id: payload.id)
                                    ringing.release(payload.id)
                                }
                                .buttonStyle(.glassPill)
                            } else if overtime != nil {
                                // Ends the orange count when nothing is ringing here — a
                                // quiet timer never shows Stop (owner's pick A, 2026-11-28).
                                // This phone only, like Stop, so a view-only share keeps it.
                                Button("Done") { finishOvertime() }
                                    .buttonStyle(.glassPill)
                            }
                            Button("Repeat") {
                                repeatTimer()
                            }
                            .buttonStyle(.glassPill)
                            .disabled(readOnly)
                            .opacity(readOnly ? 0.45 : 1)
                        }
                    }

                    if let recurrence = payload.recurrence {
                        Button(String(localized: recurrence.frequency.nextTitle)) {
                            Task { await LiveActivityActions.advanceAnnual(timerID: payload.id, occurrenceEnd: payload.endDate.timeIntervalSince1970) }
                        }
                        .buttonStyle(.glassPill)
                        .padding(.top, 12)
                        .disabled(readOnly)
                        .opacity(readOnly ? 0.45 : 1)
                    }

                    Button(role: .destructive) {
                        // Read the link at the tap: the timer may have been shared since
                        // this screen last looked (sent with an invite from Messages), and
                        // a plain Delete then removed it for everyone with no confirmation.
                        refreshSharingState()
                        if Self.removal(for: CloudLinkStore.get(timerID: payload.id)) == .deleteForEveryone {
                            confirmingDeleteForEveryone = true
                        } else {
                            onDelete(payload)
                            dismiss()
                        }
                    } label: {
                        Text(removal.title)
                    }
                    .buttonStyle(GlassDangerPill())
                    .accessibilityIdentifier("Delete")
                    .confirmationDialog(String(localized: "Delete for everyone?"), isPresented: $confirmingDeleteForEveryone, titleVisibility: .visible) {
                        Button(String(localized: "Delete for Everyone"), role: .destructive) {
                            onDelete(payload)
                            dismiss()
                        }
                    } message: {
                        Text("It stops for everyone you shared it with.")
                    }
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
                // Full width too: inside a ScrollView the stack shrinks to its content
                // and everything slid to the leading edge.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                // The card settles in at zero (and out on Repeat) instead of cutting.
                .animation(GlassMotion.card(reduceMotion), value: finishCard)
                }
                .scrollBounceBehavior(.basedOnSize)
                }
            }
            }
            }
            // Stand keeps the screen on, through the same switch as the toolbar's, and
            // gives it back off on leaving only if it was off before.
            .onChange(of: standing, initial: true) { _, on in
                if on, !keepAwake {
                    standSwitchesAwake = true
                    keepAwake = true
                    standTurnedOnAwake = true
                } else if !on, standTurnedOnAwake {
                    standSwitchesAwake = true
                    standTurnedOnAwake = false
                    keepAwake = false
                }
            }
            // Inside the tick, like `.onChange(of: done)` below. A sequence is done once
            // exhausted (last phase over, or Cancel) — not at each phase boundary, where
            // the stored copy reads finished for a moment before it advances. Before, it
            // never counted as finished, so the screen stayed on with its button gone.
            .keepsScreenAwake($keepAwake, finished: payload.recurrence == nil
                              && (payload.sequence.map { $0.loopIndex >= $0.loopCount } ?? done),
                              quietNext: $standSwitchesAwake)
            // N1: the cues due since the last tick — only while this screen is in front.
            .onChange(of: context.date) { previous, now in
                guard voiceOn, scenePhase == .active else { return }
                for cue in SpokenCuePlan.cues(for: payload, from: previous, to: now) {
                    SpokenCuePlayer.shared.play(cue)
                }
            }
            // TimelineView localizes invalidation to this closure — a modifier attached
            // outside it (below) only re-evaluates on @State changes, never on the tick
            // that actually crosses zero. `done` is recomputed fresh every tick, so
            // .onChange has to live in here to see the flip.
            .onChange(of: done) { _, isExpired in
                guard isExpired, !hasBuzzedFinish else { return }
                // A newer stored copy (a pause made elsewhere this screen hasn't
                // reloaded) is shown: never rung at the old end nor saved over (deeper
                // audit R6).
                if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }),
                   TimerStore.runMovedElsewhere(shown: payload, stored: stored) {
                    payload = stored.advancedSequence()
                    hasBuzzedFinish = payload.isExpired
                    return
                }
                hasBuzzedFinish = true
                // ContentView's own root-level check also catches this zero-crossing
                // while this screen is pushed, but AlarmPlayer/VibrationPlayer.start()
                // no-op when already running, so calling again here is free — don't
                // rely on the (unverified) assumption that the ancestor TimelineView
                // keeps ticking behind an active NavigationStack push.
                // Only sound/vibrate the in-app loop where the app itself owns the
                // alert (see AlarmController.shouldSoundInAppAlarm/shouldVibrateInApp,
                // and checkForNewlyExpired for why this can't key on alarm-dismissed
                // state).
                if AlarmController.shouldVibrateInApp(for: payload) {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                ringing.start(payload)
                // This view holds its own @State copy, seeded once when pushed, so it
                // needs the same advance-and-reseed ContentView's checkForNewlyExpired
                // does — nothing else refreshes it on a plain tick. Same no-rearm rule
                // as there while AlarmKit owns the alert (see
                // AlarmController.alarmKitOwnsAlert): the next phases are pre-armed, and
                // touching AlarmKit here could race the alert it's presenting.
                if payload.sequence != nil || payload.recurrence != nil {
                    let advanced = payload.advancedSequence()
                    let rearm = payload.recurrence != nil || !AlarmController.alarmKitOwnsAlert(for: payload)
                        || AlarmController.sequenceWindowRanOut(for: advanced)
                    #if DEBUG
                    AlarmController.logAlertButton("detail-advance timer=\(payload.id.prefix(8)) to=\(advanced.sequenceGlobalIndex ?? -1) rearm=\(rearm)")
                    #endif
                    payload = advanced
                    onSequenceAdvance(advanced, rearm)
                    // Not exhausted -> a new phase just started and can finish again
                    // later; let it re-buzz on that future zero-crossing.
                    hasBuzzedFinish = advanced.isExpired
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        // Standing, the pages carry everything; opening flat brings the bar back.
        .toolbarVisibility(stand != nil && !readOnly && !payload.isFinished && !payload.isPending() ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            if payload.sequence != nil && !payload.isFinished && !payload.isPending() {
                ToolbarItem(placement: .topBarTrailing) {
                    VoiceCueButton(isOn: $voiceOn)
                }
            }
            if !payload.isFinished && !payload.isPending() {
                ToolbarItem(placement: .topBarTrailing) {
                    KeepAwakeButton(isOn: $keepAwake)
                }
            }
            if payload.sequence == nil && !readOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingEdit = true } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel("Edit")
                }
            }
            if let sequence = payload.sequence {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        templateName = SavedSequenceStore.suggestedName(for: sequence)
                        showingSaveTemplate = true
                    } label: {
                        Image(systemName: SavedSequenceStore.contains(sequence) ? "bookmark.fill" : "bookmark")
                    }
                    .accessibilityLabel(SavedSequenceStore.contains(sequence) ? "Saved as Template" : "Save as Template")
                    .disabled(templateSaved || SavedSequenceStore.contains(sequence))
                }
            }
            // Only once it's actually shared: the owner gets People (each person's
            // rights, Stop Sharing), someone it was shared with Apple's screen (Remove Me).
            if isShared {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isParticipant ? manageSharing() : onShare(payload) } label: {
                        Image(systemName: "person.2")
                    }
                    .disabled(loadingShare)
                    .accessibilityLabel("Manage Sharing")
                }
            }
            if payload.sequence.map(TimerSequenceWire.isValid) ?? true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { onShare(payload) } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share")
                }
            }
        }
        .alert(sharingProblem == .gone ? String(localized: "“\(payload.label)” is no longer shared with you.")
                                       : String(localized: "Couldn't reach iCloud"),
               isPresented: Binding(get: { sharingProblem != nil }, set: { if !$0 { sharingProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            if case .unreachable(let text) = sharingProblem { Text(text) }
        }
        .alert("Save as Template", isPresented: $showingSaveTemplate) {
            TextField("Name", text: $templateName)
            Button("Save") {
                if let sequence = payload.sequence {
                    SavedSequenceStore.add(sequence, name: templateName)
                    templateSaved = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Start it again any time from New Sequence → Start from.")
        }
        .sheet(item: $cloudShare, onDismiss: {
            // A permission or participant change made in the sheet shows right away.
            CloudSyncController.refreshPermissions(for: [payload.id]) { refreshSharingState() }
        }) { item in
            CloudSharingView(item: item, title: payload.label) {
                CloudSyncController.didStopSharing(timerID: payload.id)
                refreshSharingState()
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $replayingCelebration) {
            CelebrationMomentView(payload: payload, photo: TimerPhotos.image(for: payload.id),
                                  fromName: payload.celebration?.from.flatMap { $0 == DisplayNameStore.name ? nil : $0 },
                                  onDone: { replayingCelebration = false; if overtimeShowing { finishOvertime() } },
                                  onBack: { replayingCelebration = false })
                .inAppAlarmStop()
        }
        .sheet(isPresented: $showingEdit) {
            EditTimerSheet(payload: payload, fullScreenAlarmsOff: AlarmController.fullScreenAlarmsDenied, showsTagsAndNote: true) { edited in
                applyEdit(edited)
            }
            .inAppAlarmStop()
        }
        .onReceive(SwayingSkyGradient.lowPowerPublisher) { lowPower = $0 }
        // Feedback for the taps that change the timer (pause/resume, extend, repeat).
        .sensoryFeedback(.selection, trigger: payload.isPaused)
        .sensoryFeedback(.increase, trigger: payload.extraTime)
        .onChange(of: voiceOn) { _, on in
            SpokenCuePreference.set(on, for: payload)
            if on {
                // Speaking needs the screen on, so the voice turns it on (and says so).
                keepAwake = true
                if let cue = SpokenCuePlan.announcement(for: payload, at: Date()) { SpokenCuePlayer.shared.play(cue) }
            } else {
                SpokenCuePlayer.shared.stop()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back in front (an alarm dismissed, another app left): say where we are.
            guard voiceOn, phase == .active else { return }
            keepAwake = true
            if let cue = SpokenCuePlan.announcement(for: payload, at: Date()) { SpokenCuePlayer.shared.play(cue) }
        }
        .onDisappear { if voiceOn { SpokenCuePlayer.shared.stop() } }
        .onAppear {
            if payload.sequence != nil, SpokenCuePreference.isOn(for: payload) { voiceOn = true }
            hasBuzzedFinish = payload.isExpired
            readOnly = TimerStore.isReadOnly(id: payload.id)
            refreshSharingState()
            CloudSyncController.refreshPermissions(for: [payload.id]) {
                readOnly = TimerStore.isReadOnly(id: payload.id)
            }
            CloudSyncController.fetchParticipantCount(for: payload) { participantCount = $0 }
            CloudSyncController.fetchAttribution(for: payload) { attribution = $0 }
        }
        // Presented from here, outside the 1s TimelineView's running branch, so it stays
        // open if the timer ends mid-pick (the add is then skipped).
        .sheet(isPresented: $showingCustomExtend) {
            CustomExtendSheet { interval in
                if !payload.isFinished { extend(by: interval) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in
            refreshSharingState()
        }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { _ in
            refreshSharingState()
        }
        // Fallback for a delayed silent push: while someone it was shared with is
        // looking at it, re-check the permission every 30s.
        .task(id: "\(payload.id)|\(payload.updatedAt?.timeIntervalSince1970 ?? 0)|\(payload.isPending())") {
            scheduledRunArmed = AlarmController.coversWholeScheduledRun(payload)
            // The app arms a new run just after saving it; look again once that's had time.
            guard payload.isPending(), !scheduledRunArmed else { return }
            try? await Task.sleep(for: .seconds(2))
            scheduledRunArmed = AlarmController.coversWholeScheduledRun(payload)
        }
        .task(id: isParticipant) {
            guard isParticipant else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                CloudSyncController.refreshPermissions(for: [payload.id]) {
                    readOnly = TimerStore.isReadOnly(id: payload.id)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in
            // This view holds its own @State copy of payload (seeded once when pushed),
            // so a watch-relayed pause or CloudKit push landing while this exact screen is
            // open would otherwise sit invisible until the user backs out and re-enters —
            // ContentView's own reload (TimerStore.loadAll() into its `timers` array)
            // doesn't touch this already-pushed view's local copy at all.
            refreshSharingState()
            guard let fresh = TimerStore.loadAll().first(where: { $0.id == payload.id }) else { return }
            // Someone changed it: "Sam paused" was fetched only on appear and kept naming
            // the previous change (UI audit B16). Only on a new stamp: it's a fetch.
            let changedBySomeone = fresh.updatedAt != payload.updatedAt
            payload = fresh
            if changedBySomeone {
                CloudSyncController.fetchAttribution(for: fresh) { attribution = $0 }
            }
            // Revived elsewhere (a remote Repeat/Extend/Resume): its next finish must
            // alert, advance and release Keep Screen On like the first one did.
            if !fresh.isExpired { hasBuzzedFinish = false }
        }
    }

    /// What the remove button does, which depends on who's looking: the owner of a
    /// shared timer deletes it for everyone (CloudSyncController.pushDelete), someone
    /// it was shared with only removes their own copy, a local timer is just deleted.
    enum Removal {
        case delete, removeMine, deleteForEveryone
        var title: String {
            switch self {
            case .delete: return String(localized: "Delete")
            case .removeMine: return String(localized: "Remove from My Timers")
            case .deleteForEveryone: return String(localized: "Delete for Everyone")
            }
        }
    }

    /// From the sharing state `refreshSharingState` keeps — this is read on every 1s
    /// tick, and `CloudLinkStore.get` decodes the whole links table each time.
    private var removal: Removal {
        guard isShared else { return .delete }
        return isParticipant ? .removeMine : .deleteForEveryone
    }

    /// The same decision from a freshly read link (ContentView.delete reads it fresh too).
    static func removal(for link: CloudLink?) -> Removal {
        guard let link, link.isShared else { return .delete }
        return link.isOwner ? .deleteForEveryone : .removeMine
    }

    /// Re-checks the stored permission at the moment of a change: the on-screen
    /// `readOnly` can lag (another process refreshed it, or a sheet was already open),
    /// and changing the local copy first would show an edit the app then drops.
    private func canChange() -> Bool {
        if TimerStore.isReadOnly(id: payload.id) {
            refreshSharingState()
            return false
        }
        return true
    }

    private func refreshSharingState() {
        let link = CloudLinkStore.get(timerID: payload.id)
        // Shared with people — not merely synced between this person's devices.
        isShared = link?.isShared == true
        isParticipant = link?.isOwner == false
        readOnly = TimerStore.isReadOnly(id: payload.id)
        myName = DisplayNameStore.name
        let memory = ShareInviteMemoryStore.get(payload.id)
        joinedNames = memory.summary?.joinedNames ?? []
        peopleSummary = memory.summary
        ownerName = memory.ownerName
        lastFacts = isShared ? SharedRoom.storedFacts(timerID: payload.id) : nil
    }

    private func manageSharing() {
        loadingShare = true
        CloudSyncController.fetchShareResult(for: payload) { result in
            switch result {
            case .share(let share, let container):
                loadingShare = false
                cloudShare = CloudShareItem(share: share, container: container)
            case .gone:
                // Said, not silent: the people line is a button now.
                loadingShare = false
                sharingProblem = .gone
            case .unreachable:
                Task { @MainActor in
                    let problem = await ShareInvites.iCloudProblem()
                    loadingShare = false
                    sharingProblem = .unreachable(ShareInvites.failureText(for: problem))
                }
            }
        }
    }

    private func subtitle(done: Bool, pending: Bool = false) -> String {
        TimerSubtitle.text(for: payload, done: done, pending: pending)
    }

    private func togglePause() {
        guard canChange() else { return }
        withAnimation(GlassMotion.card(reduceMotion)) { payload = payload.isPaused ? payload.resumed() : payload.paused() }
        onUpdate(payload, payload.isPaused ? "paused" : "resumed")
    }

    /// Row's own `startEarly` action, mirrored here the same way `togglePause`/`extend`
    /// mirror the row's -- see the row's `startEarly` doc comment for why `repeated()`.
    private func startEarly() {
        guard canChange() else { return }
        payload = payload.repeated()
        onUpdate(payload, "startedEarly")
    }

    private func extend(by interval: TimeInterval) {
        guard canChange() else { return }
        // The digits roll to the new time (numericText), as the Clock app's do.
        withAnimation(GlassMotion.card(reduceMotion)) { payload = payload.extended(by: interval) }
        onUpdate(payload, "extended")
    }

    /// iPhone Duo standing half open (owner's pick, 2026-12-21): the time large on the
    /// left page, big controls on the right, nothing on the fold. Made to read and tap
    /// from across a kitchen.
    @ViewBuilder private func standPage(remaining: TimeInterval, stand: DuoStand, date: Date) -> some View {
        GeometryReader { geometry in
            let pages = DuoPosture.pages(in: geometry.frame(in: .global), fold: stand.fold)
            HStack(spacing: 0) {
                ZStack {
                    if let photo = TimerPhotos.image(for: payload.id) {
                        PhotoBackdrop(image: photo)
                    } else {
                        SwayingSkyGradient(colors: Sky.colors(for: payload, at: date), swaying: !reduceMotion && !lowPower)
                    }
                    VStack(spacing: 12) {
                        Text(payload.label)
                            .skyLabel(15)
                            .foregroundStyle(.white.opacity(0.85))
                        if let caption = payload.sequenceCaption {
                            Text(caption)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                        }
                        Text(TimeFormat.display(remaining))
                            .skyDigits(150, weight: .thin)
                            .contentTransition(reduceMotion ? .identity : .numericText(value: remaining))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.3)
                            .padding(.horizontal, 24)
                            .accessibilityLabel(Text("\(Duration.seconds(max(0, remaining.rounded())).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))) left"))
                            .accessibilityAddTraits(.updatesFrequently)
                        Text(subtitle(done: false))
                            .font(.title3)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(Sky.captionOpacity(contrast)))
                    }
                    .background(SkyCenterScrim().padding(.horizontal, -40).padding(.vertical, -20))
                    .padding(.horizontal, 16)
                }
                .frame(width: pages.left)
                .clipped()

                Color.black
                    .frame(width: pages.gutter)
                    .accessibilityHidden(true)

                ZStack {
                    GlassRoomBackground()
                    VStack(spacing: 18) {
                        // What comes next, for a sequence: its name, length and start.
                        if let next = payload.upcomingSequencePhases(limit: 2).dropFirst().first {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Up next")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.7))
                                Text(verbatim: "\(next.phase.label) · \(Duration.seconds(next.phase.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))")
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("Starts at \(payload.endDate.formatted(date: .omitted, time: .shortened))")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .accessibilityElement(children: .combine)
                        }
                        Button { togglePause() } label: {
                            Label(payload.isPaused ? "Resume" : "Pause", systemImage: payload.isPaused ? "play.fill" : "pause.fill")
                                .font(.title2.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 64)
                        }
                        .buttonStyle(GlassPrimaryPill())
                        .accessibilityIdentifier("standPause")
                        HStack(spacing: 14) {
                            ForEach([60.0, 300.0], id: \.self) { seconds in
                                Button { extend(by: seconds) } label: {
                                    Text(verbatim: seconds == 60 ? "+1:00" : "+5:00")
                                        .font(.title3.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 60)
                                }
                                .buttonStyle(GlassDarkPill())
                                .accessibilityLabel(seconds == 60 ? Text("Add 1 minute") : Text("Add 5 minutes"))
                            }
                        }
                        Text("Screen stays on while it stands.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 28)
                }
                .frame(width: pages.right)
            }
        }
        .ignoresSafeArea()
    }

    private var timeControls: some View {
        ExtendTimeMenu(onExtend: { extend(by: $0) }, onCustom: { showingCustomExtend = true },
                       canRemove: { payload.canShorten(by: $0) },
                       // Hidden, not just disabled, on a repeating countdown (see canShorten).
                       onRemove: payload.recurrence == nil ? { remove($0) } : nil)
    }

    private var pauseButton: some View {
        Button { togglePause() } label: {
            Label(payload.isPaused ? "Resume" : "Pause", systemImage: payload.isPaused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(GlassPrimaryPill())
    }

    /// G7: avatars with who's on it and the last change someone else made.
    @ViewBuilder private func peoplePill(at date: Date) -> some View {
        let change = SharedRoom.lastChange(lastFacts, stored: payload).map { "\($0.phrase) \(SharedRoom.relative($0.at, now: date))" }
            ?? attribution.flatMap { $0.name == myName ? nil : CloudSyncController.attributionPhrase(name: $0.name, action: $0.action) }
        let line = SharedRoom.detailLine(isOwner: !isParticipant, summary: peopleSummary, ownerName: ownerName, change: change)
        let initials = SharedRoom.initials(isParticipant ? [ownerName].compactMap { $0 } : [myName ?? String(localized: "You")] + joinedNames)
        if !line.isEmpty {
            // A button since 2026-12-20 (owner's pick A): the owner gets People, someone
            // it was shared with Apple's sharing screen, as the toolbar's person icon. A
            // plain Button: this is built inside the 1 s tick, where a Menu lost taps.
            Button {
                isParticipant ? manageSharing() : onShare(payload)
            } label: {
                HStack(spacing: 8) {
                    if !initials.isEmpty { GlassAvatars(initials: initials, size: 26).accessibilityHidden(true) }
                    Text(line)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        if loadingShare {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .accessibilityHidden(true)
                }
                .padding(.leading, initials.isEmpty ? 14 : 6)
                .padding(.trailing, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(loadingShare)
            // Real glass, like the note and tag pills beside it; it answers a touch.
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 24)
            .accessibilityLabel(line)
            .accessibilityHint(Text("Shows who's on this timer."))
            .accessibilityIdentifier("peoplePill")
        }
    }

    /// G11: the finished card over the still sky — "Time's up", the count since, when
    /// it ended, and Done (or Stop while it rings here) beside Repeat.
    private func finishCardView(overtime: String?) -> some View {
        VStack(spacing: 8) {
            Text(payload.label)
                .skyLabel(13)
                .foregroundStyle(.white.opacity(0.9))
            if let celebration = payload.celebration, !celebration.message.isEmpty {
                // A celebration's card says its own words.
                Text(celebration.message)
                    .font(.largeTitle.weight(.light))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                if !celebration.emoji.isEmpty {
                    Text(celebration.emoji.joined(separator: " ")).font(.title)
                        .accessibilityLabel(celebration.emoji.joined(separator: ", "))
                }
            } else {
                Text("Time's up")
                    .font(.largeTitle.weight(.bold))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
            }
            if let overtime {
                Text(overtime)
                    .font(.title2)
                    .monospacedDigit()
                    .foregroundStyle(Sky.overtimeInk)
                    .accessibilityLabel(Text(verbatim: Sky.overtimeAccessibilityText(for: payload, at: Date())))
                    .accessibilityAddTraits(.updatesFrequently)
            }
            Text(TimerSubtitle.endedText(for: payload))
                .font(.subheadline)
                .foregroundStyle(GlassRoom.sub)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { finishButtons(overtime: overtime) }
                VStack(spacing: 10) { finishButtons(overtime: overtime) }
            }
            .padding(.top, 10)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: 460)
        // Real glass, darkened a little so the white words hold over a bright sky or
        // photo. Its buttons are the system's solid ones: glass buttons on a glass card
        // would be glass on glass.
        .glassEffect(.regular.tint(GlassRoom.hole.opacity(0.35)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func finishButtons(overtime: String?) -> some View {
        if payload.celebration != nil {
            Button { replayingCelebration = true } label: {
                Label("Play again", systemImage: "sparkles")
            }
            .finishCardSecondary()
            .accessibilityIdentifier("celebrationReplay")
        }
        if ringing.isRinging(payload.id) {
            Button {
                TimerStore.acknowledgeFinishIfStillFinished(id: payload.id)
                ringing.release(payload.id)
            } label: {
                Text("Stop").foregroundStyle(GlassRoom.ink)
            }
            .finishCardPrimary()
        } else if overtime != nil {
            Button { finishOvertime() } label: {
                Text("Done").foregroundStyle(GlassRoom.ink)
            }
            .finishCardPrimary()
        }
        Button { repeatTimer() } label: {
            Label("Repeat", systemImage: "arrow.clockwise")
        }
        .finishCardSecondary()
        .disabled(readOnly)
        .opacity(readOnly ? 0.45 : 1)
    }

    private func remove(_ interval: TimeInterval) {
        guard canChange(), let shorter = payload.shortened(by: interval) else { return }
        withAnimation(GlassMotion.card(reduceMotion)) { payload = shorter }
        onUpdate(payload, "shortened")
    }

    /// A countdown moved to a future date is running again: silence the finished
    /// alert and let its new zero-crossing buzz, same as `repeatTimer`.
    private func applyEdit(_ edited: TimerPayload) {
        guard canChange() else { return }
        if payload.isFinished && !edited.isFinished {
            ringing.release(payload.id)
            hasBuzzedFinish = false
        }
        payload = edited
        onUpdate(edited, "edited")
    }

    /// Restart a finished timer from its detail screen — stop any in-app alarm loop,
    /// re-arm the finish handler, and run the standard mutation path (which reschedules
    /// the AlarmKit alarm / notification and Live Activity).
    /// "Done" on a finished timer still counting overtime: the same acknowledgment Stop
    /// writes, plus the finished card goes (it would otherwise keep counting for its
    /// last minutes) and an alarm still ringing for this finish ends — an explicit tap,
    /// like the alert's own buttons. Saves nothing and pushes nothing: this phone only.
    private var overtimeShowing: Bool {
        payload.isExpired && acknowledgedEnd != payload.endDate && !TimerStore.isFinishAcknowledged(id: payload.id)
            && payload.overtime() != nil
    }

    private func finishOvertime() {
        acknowledgedEnd = payload.endDate
        TimerStore.acknowledgeFinish(id: payload.id)
        LiveActivityController.end(id: payload.id)
        let id = payload.id
        Task { await AlarmController.dismissRinging(timerID: id, reason: "done") }
    }

    private func repeatTimer() {
        guard canChange() else { return }
        ringing.release(payload.id)
        hasBuzzedFinish = false
        payload = payload.repeated()
        onUpdate(payload, "repeated")
    }

    /// "2 watching" / "Sam paused" — whichever cloud status has resolved so far; nil
    /// (renders nothing) until the on-demand fetches in .onAppear land, and permanently
    /// nil for a purely local timer.
    private var statusLine: String? {
        var parts: [String] = []
        if let participantCount, participantCount > 1 {
            parts.append(String(localized: "\(participantCount) watching"))
        }
        if let attribution, attribution.name != myName {
            parts.append(CloudSyncController.attributionPhrase(name: attribution.name, action: attribution.action))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

}

/// N5: edit a timer's note (this phone only).
private struct NoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var note: String
    let onSave: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Add a note", text: $note, axis: .vertical)
                        .lineLimit(3...12)
                        .focused($focused)
                        .accessibilityIdentifier("noteEditor")
                } footer: {
                    Text("Kept on this device. People you share the timer with don't see it.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Sky.room)
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(note); dismiss() }.fontWeight(.semibold)
                }
            }
            .onAppear { focused = true }
        }
    }
}

/// N5 · 2A: the note under the time (tap to edit; "Add a note" when there's none) and a
/// Tags menu. Not behind the view-only check: neither changes the timer. This phone only.
private struct TimerNoteAndTags: View {
    let timerID: String
    @State private var organizer = TimerTagStore.load()
    @State private var editingNote = false
    @State private var namingTag = false
    @State private var newTagName = ""

    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder private func noteAndTagButtons(note: String?, tags: [TimerTag]) -> some View {
                if note == nil {
                    Button { editingNote = true } label: { Label("Add a note", systemImage: "note.text").detailPill() }
                        .accessibilityIdentifier("addNoteButton")
                }
                Menu {
                    ForEach(organizer.tags) { tag in
                        let on = tags.contains(tag)
                        Button {
                            TimerTagStore.update { $0.toggle(tagID: tag.id, for: timerID) }
                            organizer = TimerTagStore.load()
                        } label: {
                            if on { Label(tag.name, systemImage: "checkmark") } else { Text(tag.name) }
                        }
                    }
                    Button { newTagName = ""; namingTag = true } label: { Label("New Tag…", systemImage: "plus") }
                } label: {
                    Label(tags.isEmpty ? String(localized: "Tags") : tags.map(\.name).joined(separator: ", "), systemImage: "tag")
                        .lineLimit(1)
                        .detailPill()
                }
                .accessibilityIdentifier("tagsMenu")
    }

    var body: some View {
        let note = organizer.note(for: timerID)
        let tags = organizer.tags(for: timerID)
        return VStack(spacing: 10) {
            if let note {
                Button { editingNote = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Note").font(.caption2.weight(.semibold)).textCase(.uppercase).opacity(0.7)
                        Text(note).font(.footnote).lineLimit(4).multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: 420, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("noteBox")
                .accessibilityHint("Edits the note")
            }
            // Side by side; stacked at accessibility sizes, where "Add a note" broke mid-word.
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 10) { noteAndTagButtons(note: note, tags: tags) }
                } else {
                    HStack(spacing: 10) { noteAndTagButtons(note: note, tags: tags) }
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $editingNote) {
            NoteEditorSheet(note: note ?? "") { text in
                TimerTagStore.update { $0.setNote(text, for: timerID) }
                organizer = TimerTagStore.load()
            }
            .preferredColorScheme(.dark)
        }
        .alert("New Tag", isPresented: $namingTag) {
            TextField("Name", text: $newTagName)
            Button("Add") {
                TimerTagStore.update { organizer in
                    if let tag = organizer.addTag(named: newTagName), !(organizer.tagsByTimer[timerID] ?? []).contains(tag.id) {
                        organizer.toggle(tagID: tag.id, for: timerID)
                    }
                }
                organizer = TimerTagStore.load()
            }
            Button("Cancel", role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: TimerTagStore.changed)) { _ in
            organizer = TimerTagStore.load()
        }
    }

}

private extension View {
    /// G7's note and tag pills: light glass capsules.
    func detailPill() -> some View {
        padding(.horizontal, 14)
            .frame(minHeight: 38)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// G11's buttons on the glass finish card: the system's own capsules, solid (a glass
/// button on the glass card would be glass on glass).
private extension View {
    func finishCardPrimary() -> some View {
        buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.white)
            .fontWeight(.semibold)
    }

    func finishCardSecondary() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.white)
            .fontWeight(.semibold)
    }
}
