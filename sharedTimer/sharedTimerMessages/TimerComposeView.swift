//
//  TimerComposeView.swift
//  sharedTimerMessages
//

import SwiftUI

struct TimerComposeView: View {
    @State private var label: String = ""
    @State private var kind: TimerKind = .timer
    @State private var minutes: Double = 5
    @State private var targetDate: Date = Date().addingTimeInterval(86400)
    /// Never (nil) / Daily / Weekly / Monthly / Yearly, as in the app (owner's pick 1A).
    @State private var repeatFrequency: AnnualRecurrence.Frequency?
    @State private var alarmEnabled = true
    @State private var vibrationEnabled = true
    /// Heads-up reminders for this phone (owner's pick 5A), as in the app.
    @State private var reminders: Set<TimerReminder> = []
    @State private var shareMode: TimerShareMode = .link
    /// "They can": what the person who opens the invite can do (per-person invites, owner's
    /// picks 2026-12-09; mockup "Messages compose: invite rights"). Each send is one invite.
    /// Offered for a new timer and for re-sharing one this person owns (or never shared);
    /// someone a timer was shared with sends its share link. View only first, as in the
    /// app's Invite sheet and the mockup.
    @State private var viewOnly = true
    @State private var activeTimers: [TimerPayload] = TimerStore.loadAll().map { $0.advancedSequence() }.filter { !$0.isExpired }
    @State private var pickedExisting: TimerPayload?
    /// Templates saved in the app (owner's pick 2A): one tap starts and shares one.
    /// Building or editing sequences stays in the app.
    @State private var savedSequences: [SavedSequence] = SavedSequenceStore.loadAll()
    @FocusState private var labelFocused: Bool

    /// Just removed from its bubble's view (owner's pick 4A): an Undo shows for 5 s.
    /// The controller keeps the real window and finishes it on its own.
    var removed: TimerPayload? = nil
    /// The removal leaves a share once Undo is over: say the owner lets them back.
    var removedLeavesShare = false
    /// Undo found the shared timer deleted by its owner meanwhile (F11).
    var ownerDeletedLabel: String? = nil
    var deletedOnOtherDevice = false
    @State private var ownerNoteVisible = true
    var onUndo: () -> Void = {}
    @State private var undoVisible = true
    /// People in the conversation besides this person (a group chat when more than one).
    var otherPeople: Int = 1

    /// (payload, mode, isExisting, access) — `isExisting` when re-sharing a picked timer;
    /// `access` is what the invite allows for a new timer (or saved sequence), nil when re-sharing.
    let onStart: (TimerPayload, TimerShareMode, Bool, CloudSyncController.ShareAccess?) -> Void

    /// Whether this send is an invite with rights: not for someone else's timer.
    /// Nor for a copy still joining someone else's share (a request or a retry): it can't
    /// be invited to, and went "being changed elsewhere" for two weeks; it goes as a copy
    /// (sharing audit #6).
    private var choosesRights: Bool {
        guard let picked = pickedExisting else { return true }
        guard let link = CloudLinkStore.get(timerID: picked.id) else {
            return !CloudLinkStore.isJoiningSomeoneElses(timerID: picked.id)
        }
        return link.isOwner
    }

    private func canStart(at date: Date) -> Bool {
        if pickedExisting != nil { return true }
        return ComposeRules.canStart(kind: kind, minutes: minutes, targetDate: targetDate, repeatFrequency: repeatFrequency, at: date)
    }

    var body: some View {
        Form {
            Section {
                SkyCard(payload: previewPayload, date: Date())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            if let picked = pickedExisting {
                Section {
                    existingRow(picked)
                } header: {
                    Text("Sharing")
                } footer: {
                    Button("Choose a different timer") {
                        pickedExisting = nil
                    }
                    .font(.footnote)
                }
            } else {
                if !activeTimers.isEmpty {
                    Section("Share a running timer") {
                        ForEach(activeTimers) { timer in
                            // No .buttonStyle(.plain): the default Form/List button style
                            // gives the whole row cell (insets included) a tap target, not
                            // just the label's own rendered content.
                            Button {
                                labelFocused = false
                                pickedExisting = timer
                            } label: {
                                existingRow(timer)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                if !savedSequences.isEmpty {
                    Section("Your sequences") {
                        ForEach(savedSequences) { saved in
                            savedSequenceRow(saved)
                        }
                    }
                }

                TimerFieldsView(
                    label: $label,
                    kind: $kind,
                    minutes: $minutes,
                    targetDate: $targetDate,
                    alarmEnabled: $alarmEnabled,
                    vibrationEnabled: $vibrationEnabled,
                    labelFocused: $labelFocused,
                    yearlyCountdown: repeatFrequency != nil && kind == .countdown,
                    repeatFrequency: kind == .countdown ? repeatFrequency : nil,
                    notificationOnlyHere: true,
                    whenItEndsExtra: AnyView(ReminderChips(kind: kind, span: kind == .timer ? minutes * 60 : max(0, targetDate.timeIntervalSinceNow), repeating: repeatFrequency, end: kind == .countdown ? targetDate : nil, selection: $reminders))
                )

                if kind == .countdown {
                    Section {
                        Picker("Repeat", selection: $repeatFrequency) {
                            Text("Never").tag(AnnualRecurrence.Frequency?.none)
                            ForEach(AnnualRecurrence.Frequency.allCases) { frequency in
                                Text(frequency.pickerTitle).tag(Optional(frequency))
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(kind.accentColor)
                    } footer: {
                        if let repeatFrequency { Text(repeatFrequency.composeFooter(targetDate: targetDate, timeZone: .current)) }
                    }
                }
            }

            Section {
                Picker("Share as", selection: $shareMode) {
                    Text("Link").tag(TimerShareMode.link)
                    Text("App Card").tag(TimerShareMode.appCard)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(shareMode == .appCard
                     ? "A richer bubble, but it only works if your friend has Timer too."
                     : "A plain link that opens for anyone, app or not.")
            }

            if choosesRights {
                Section {
                    Picker("They can", selection: $viewOnly) {
                        Text("View only").tag(true)
                        Text("Make changes").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("TheyCan")
                } header: {
                    Text("They can")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(viewOnly
                             ? "They can't pause, add time or edit. You'll see when they open it. It rings for them only if they have Timer and allow alerts."
                             : "They can pause, add time and edit, and everyone sees the change.")
                        if otherPeople > 1 {
                            Label(String(localized: "Group chat · \(otherPeople + 1) people"), systemImage: "person.3")
                                .font(.footnote.weight(.semibold))
                            Text(viewOnly
                                 ? "The first person to open it joins, view only. Everyone else can tap it to ask to join, and you choose what each person can do."
                                 : "The first person to open it joins, able to make changes. Everyone else can tap it to ask to join, and you choose what each person can do.")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Sky.room)
        .safeAreaInset(edge: .bottom) {
            // Re-checked every second, like the app's New Timer sheet: a 0:00:00 timer or a
            // target that passed while the sheet was open would ring at once.
            VStack(spacing: 10) {
            if let removed, undoVisible {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Removed “\(removed.label)”")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if removedLeavesShare {
                            Text("To get it back later, ask the owner.")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Button("Undo") {
                        undoVisible = false
                        onUndo()
                    }
                    .buttonStyle(.glassPill)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: removedLeavesShare ? AnyShape(RoundedRectangle(cornerRadius: 22)) : AnyShape(Capsule()))
                .accessibilityElement(children: .contain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task {
                    try? await Task.sleep(for: .seconds(UndoWindow.seconds))
                    withAnimation(.easeOut(duration: 0.2)) { undoVisible = false }
                }
            }
            if let ownerDeletedLabel, ownerNoteVisible {
                Text(deletedOnOtherDevice ? "“\(ownerDeletedLabel)” was deleted on another device." : "“\(ownerDeletedLabel)” was deleted by the owner.")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(for: .seconds(4))
                        withAnimation(.easeOut(duration: 0.2)) { ownerNoteVisible = false }
                    }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Button {
                    guard canStart(at: Date()) else { return }
                    // The list is refreshed only on appear and store changes: a picked
                    // timer may have finished (or been deleted) since (ext F11).
                    if let picked = pickedExisting, !ComposeRules.canReshare(TimerStore.loadAll().first { $0.id == picked.id }) {
                        pickedExisting = nil
                        activeTimers = TimerStore.loadAll().map { $0.advancedSequence() }.filter { !$0.isExpired }
                        return
                    }
                    labelFocused = false
                    let toShare = pickedExisting ?? composedPayload
                    if pickedExisting == nil {
                        // Set before onStart: its arm plans them. Never for a re-shared timer.
                        TimerReminders.set(TimerReminders.kept(reminders, for: toShare), for: toShare.id)
                    }
                    onStart(toShare, shareMode, pickedExisting != nil, choosesRights ? (viewOnly ? .viewOnly : .canChange) : nil)
                } label: {
                    Label(pickedExisting == nil ? "Start & Share" : "Share", systemImage: "paperplane.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                .disabled(!canStart(at: context.date))
            }
            }
            .padding()
            .background(Sky.room.opacity(0.92))
        }
        .onAppear(perform: reloadLists)
        // Messages reactivated, or the store changed: a timer started in the app since
        // the form opened was missing from "Share a running timer" (and got composed a
        // second time); a picked one deleted elsewhere made Share silently do nothing.
        .onReceive(NotificationCenter.default.publisher(for: TimerRunningView.storeChange)) { _ in
            reloadLists()
        }
    }

    private func reloadLists() {
        let stored = TimerStore.loadAll()
        activeTimers = stored.map { $0.advancedSequence() }.filter { !$0.isExpired }
        savedSequences = SavedSequenceStore.loadAll()
        if let picked = pickedExisting, !stored.contains(where: { $0.id == picked.id }) {
            pickedExisting = nil
        }
    }

    /// The live preview of the sky the composed timer will get.
    private var previewPayload: TimerPayload {
        pickedExisting ?? composedPayload
    }

    private var composedPayload: TimerPayload {
        ComposeRules.payload(label: label, kind: kind, minutes: minutes, targetDate: targetDate, repeatFrequency: repeatFrequency,
                             alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
    }

    /// A saved template: Start composes a fresh run from it and shares it like Start &
    /// Share. One too big for a share link is shown, but can't be started here.
    private func savedSequenceRow(_ saved: SavedSequence) -> some View {
        let payload = saved.shareablePayload()
        return Button {
            guard let fresh = saved.shareablePayload() else { return }
            labelFocused = false
            onStart(fresh, shareMode, false, viewOnly ? .viewOnly : .canChange)
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(payload.map { Sky.gradient(for: $0) } ?? Sky.gradient(for: previewPayload))
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved.name).font(.body).lineLimit(1)
                    Text(payload == nil
                         ? String(localized: "Too long to send in Messages")
                         : String(localized: "Phases per loop: \(saved.phases.count) · Loops: \(saved.loopCount)"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if payload != nil {
                    Text("Start").fontWeight(.semibold).foregroundStyle((payload?.kind ?? .timer).accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .disabled(payload == nil)
    }

    /// Ticks every second (it used to show the time left when the sheet opened), follows
    /// a sequence into its next phase, and gives a scheduled sequence its start time —
    /// not "Ends" with phase 0's end and a countdown through the wait.
    private func existingRow(_ stored: TimerPayload) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let timer = stored.advancedSequence(at: context.date)
            let start = timer.isPending(at: context.date) ? timer.scheduledStartDate : nil
            let left = timer.pausedRemaining ?? max(0, timer.endDate.timeIntervalSince(context.date))
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Sky.gradient(for: timer))
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(timer.label)
                        .font(.body)
                        .lineLimit(1)
                    Group {
                        if let start {
                            Text(Sky.pendingStartText(for: start, at: context.date))
                        } else if timer.isPaused {
                            Text("Paused")
                        } else if timer.kind == .countdown {
                            Text(TimeFormat.dateDisplay(timer.endDate))
                        } else {
                            Text("Ends \(timer.endDate.formatted(date: .omitted, time: .shortened))")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                // A scheduled sequence shows its start time, never a countdown to it
                // (the pending state's rule, see CLAUDE.md).
                if start == nil {
                    Text(TimeFormat.display(left))
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
    }
}
