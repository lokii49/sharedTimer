//
//  DisplayStandPane.swift
//  sharedTimer
//
//  Show on Screen on the open iPhone Duo (1.0.17, owner's picks A + 1A + 2C, 2026-12-21,
//  canvas https://claude.ai/artifact/SwVUpv4SC6nPaqma1UDiy3, iPhone Duo page): one half
//  is the screen's own Portrait layout, unchanged; the other half has the timer's
//  controls. Open flat or bent it's the same two halves (Apple's split arrangement,
//  `DuoSplit`), so nothing jumps as the phone folds; closed it's the cover's Portrait.
//
//  The only place Show on Screen changes a timer. Every change goes through
//  `LiveActivityActions`, the Lock Screen card's path (save, arm, push, Watch, the open
//  list's refresh), which refuses a view-only share. A shared timer gets the same
//  buttons as the detail screen and they change it for everyone (pick 1A); the people
//  line above them says who it reaches.
//

import SwiftUI

/// Which buttons the controls half shows. Pure, table-tested (`DisplayStandTests`).
enum DisplayStandControls: Equatable {
    /// A scheduled sequence that hasn't started: nothing to pause or add to yet.
    case waiting
    /// Someone else's view-only share: no buttons, "Only Sam can change this timer."
    /// At its end it still gets Stop or Done, which only quiet this phone (as on the
    /// detail screen), never Repeat.
    case viewOnly
    /// Running or paused. `canExtend`: plain timers and countdowns (+1:00 pill);
    /// `canNext`: a sequence, the same pair as its Lock Screen card.
    case live(isPaused: Bool, canExtend: Bool, canNext: Bool)
    /// At zero: Stop while it rings here, Done while overtime counts, Repeat for a
    /// plain timer, countdown or sequence (a yearly countdown rolls on by itself).
    case finished(primary: FinishPrimary?, canRepeat: Bool)

    enum FinishPrimary: Equatable { case stop, done }

    static func make(_ stored: TimerPayload, at now: Date, readOnly: Bool, ringing: Bool,
                     acknowledged: Bool) -> DisplayStandControls {
        let payload = stored.advancedSequence(at: now)
        let left = payload.pausedRemaining ?? payload.endDate.timeIntervalSince(now)
        if readOnly {
            guard left <= 0 else { return .viewOnly }
            let primary: FinishPrimary? = ringing ? .stop
                : (!acknowledged && payload.overtime(at: now) != nil ? .done : nil)
            return primary.map { .finished(primary: $0, canRepeat: false) } ?? .viewOnly
        }
        if payload.isPending(at: now) { return .waiting }
        if left > 0 {
            return .live(isPaused: payload.isPaused,
                         canExtend: payload.sequence == nil,
                         canNext: payload.sequence != nil)
        }
        let primary: FinishPrimary? = ringing ? .stop
            : (!acknowledged && payload.overtime(at: now) != nil ? .done : nil)
        return .finished(primary: primary, canRepeat: payload.recurrence == nil)
    }
}

/// The controls half: Done (and the QR switch) at the top, who it's shared with, then
/// the buttons `DisplayStandControls` picks, on the Glass Room.
struct DisplayStandPane: View {
    let payload: TimerPayload
    @Binding var showsQR: Bool
    @Binding var acknowledgedEnd: Date?
    let onDone: () -> Void

    @ObservedObject private var ringing = InAppRinging.shared
    @State private var showingCustomExtend = false
    @State private var people: People?

    /// What the people line says, read from this phone's stores (as the detail screen).
    struct People: Equatable {
        let initials: [String]
        let line: String
        let readOnlyNote: String?
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let controls = DisplayStandControls.make(
                payload, at: context.date, readOnly: TimerStore.isReadOnly(id: payload.id),
                ringing: ringing.isRinging(payload.id),
                acknowledged: acknowledgedEnd.map { abs($0.timeIntervalSince(payload.advancedSequence(at: context.date).endDate)) < 1 } ?? false
                    || TimerStore.isFinishAcknowledged(id: payload.id))
            VStack(alignment: .leading, spacing: 18) {
                topRow
                Spacer(minLength: 0)
                if let people, !people.line.isEmpty { peopleLine(people) }
                buttons(controls)
                Spacer(minLength: 0)
                if ringing.rings.keys.contains(where: { $0 != payload.id }) { otherRinging }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(GlassRoomBackground())
        .foregroundStyle(.white)
        .sheet(isPresented: $showingCustomExtend) {
            CustomExtendSheet(onAdd: { interval in act { await LiveActivityActions.extend(timerID: $0, by: interval) } })
        }
        .onAppear { people = Self.people(for: payload.id) }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in people = Self.people(for: payload.id) }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in people = Self.people(for: payload.id) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("DisplayStandPane")
    }

    private var topRow: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            if DisplayQR.url(for: payload) != nil {
                Button { showsQR.toggle() } label: {
                    Image(systemName: showsQR ? "qrcode" : "qrcode.viewfinder")
                        .frame(width: 44, height: 44)
                        .background(showsQR ? Color.white.opacity(0.25) : Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show QR code")
                .accessibilityValue(showsQR ? Text("On") : Text("Off"))
            }
            Button("Done", action: onDone)
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("DisplayDone")
        }
    }

    private func peopleLine(_ people: People) -> some View {
        HStack(spacing: 10) {
            GlassAvatars(initials: people.initials, size: 28)
            Text(people.line)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("DisplayStandPeople")
    }

    @ViewBuilder private func buttons(_ controls: DisplayStandControls) -> some View {
        switch controls {
        case .waiting:
            EmptyView()
        case .viewOnly:
            Label(people?.readOnlyNote ?? String(localized: "Only the owner can change this timer."), systemImage: "lock.fill")
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityIdentifier("DisplayStandViewOnly")
        case .live(let isPaused, let canExtend, let canNext):
            VStack(spacing: 14) {
                Button {
                    act { await LiveActivityActions.setPaused(timerID: $0, paused: !isPaused) }
                } label: {
                    Label(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlassPrimaryPill())
                .accessibilityIdentifier("DisplayStandPause")
                if canExtend {
                    ExtendTimeMenu(onExtend: { interval in act { await LiveActivityActions.extend(timerID: $0, by: interval) } },
                                   onCustom: { showingCustomExtend = true }, wide: true)
                }
                if canNext {
                    Button {
                        // The phase on screen, as the Lock Screen card passes: a stored
                        // copy behind the clock would otherwise restart the phase showing.
                        let shown = payload.advancedSequence().sequenceGlobalIndex ?? -1
                        act { await LiveActivityActions.advanceSequence(timerID: $0, phaseIndex: shown) }
                    } label: {
                        Label("Next", systemImage: "forward.end.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassDarkPill())
                    .accessibilityIdentifier("DisplayStandNext")
                }
            }
        case .finished(let primary, let canRepeat):
            VStack(spacing: 14) {
                if let primary {
                    Button {
                        finish(primary)
                    } label: {
                        Text(primary == .stop ? "Stop" : "Done").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassPrimaryPill())
                    .accessibilityIdentifier("DisplayStandStop")
                }
                if canRepeat {
                    Button {
                        ringing.release(payload.id)
                        act { await LiveActivityActions.repeatTimer(timerID: $0) }
                    } label: {
                        Label("Repeat", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassDarkPill())
                    .accessibilityIdentifier("DisplayStandRepeat")
                }
            }
        }
    }

    /// Another timer rings meanwhile (its banner is behind this cover): its Stop here,
    /// as the one-screen layout's bar.
    private var otherRinging: some View {
        HStack {
            Label("Time's up", systemImage: "alarm.fill").font(.headline)
            Spacer()
            Button("Stop") { InAppRinging.shared.stopAll(acknowledging: true) }
                .buttonStyle(.glassPill)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
    }

    /// Stop while it rings here, or Done on its overtime: the detail screen's own
    /// acknowledgments (`TimerDetailView.finishButtons`/`finishOvertime`). This phone
    /// only; nothing is saved or pushed.
    private func finish(_ primary: DisplayStandControls.FinishPrimary) {
        acknowledgedEnd = payload.advancedSequence().endDate
        switch primary {
        case .stop:
            TimerStore.acknowledgeFinishIfStillFinished(id: payload.id)
            ringing.release(payload.id)
        case .done:
            TimerStore.acknowledgeFinish(id: payload.id)
            LiveActivityController.end(id: payload.id)
            let id = payload.id
            Task { await AlarmController.dismissRinging(timerID: id, reason: "done") }
        }
    }

    private func act(_ work: @escaping (String) async -> Void) {
        let id = payload.id
        Task { await work(id) }
    }

    /// The detail screen's people line for this timer, from this phone's stores.
    static func people(for id: String) -> People? {
        let link = CloudLinkStore.get(timerID: id)
        guard link?.isShared == true else { return nil }
        let participant = link?.isOwner == false
        let memory = ShareInviteMemoryStore.get(id)
        let me = DisplayNameStore.name
        let line = SharedRoom.detailLine(isOwner: !participant, summary: memory.summary, ownerName: memory.ownerName, change: nil)
        let initials = SharedRoom.initials(participant ? [memory.ownerName].compactMap { $0 }
                                           : [me ?? String(localized: "You")] + (memory.summary?.joinedNames ?? []))
        let note = memory.ownerName.map { String(localized: "Only \($0) can change this timer.") }
        return People(initials: initials, line: line, readOnlyNote: note)
    }
}
