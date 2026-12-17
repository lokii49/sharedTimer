//
//  PeopleSheets.swift
//  sharedTimer
//
//  The owner's side of per-person sharing (ShareInvites): the People list in the share
//  sheet, the Invite sheet, and an older "everyone on the link" share with its switch.
//  Mockups: canvas AToqhPSKMx8otVCHVW3sLP, row "Per person" (owner's picks 2026-12-09).
//  Opening any of these never creates an invite: only Send Invite does.
//

import SwiftUI
import UIKit

/// The owner's share sheet content (or a timer not shared yet), below the sky card.
struct PeopleShareSection: View {
    let payload: TimerPayload
    /// The copy to build links from (newest stored).
    let current: () -> TimerPayload
    let previewImage: Image?

    private enum LoadState: Equatable {
        case loading
        case failed
        case loaded(ShareInvites.Mode)
    }

    @State private var state: LoadState = .loading
    @State private var inviting: InviteDraft?
    @State private var showingCopy = false
    @State private var confirmingSwitch = false
    @State private var switching = false
    @State private var busy: Set<String> = []
    @State private var removing: ShareInvites.Person?
    @State private var problem: String?
    @State private var activity: ActivityItems?
    @State private var confirmingStop = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 16) {
            switch state {
            case .loading:
                ProgressView("Checking who has it…")
                    .padding(.vertical, 12)
            case .failed:
                failedCard
            case .loaded(.notShared):
                peopleList([])
            case .loaded(.invites(let people)):
                peopleList(people)
            case .loaded(.everyone(let access, let joined, let url)):
                everyoneCard(access: access, joined: joined, url: url)
            }
            copySection
            if isShared {
                Button("Stop Sharing", role: .destructive) { confirmingStop = true }
                    .font(.subheadline)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 20)
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { note in
            guard note.object as? String == payload.id else { return }
            Task { await reload(quietly: true) }
        }
        .sheet(item: $inviting) { draft in
            InviteSheet(payload: payload, current: current, draft: draft) {
                if let replacing = draft.replacing { ShareInvites.forgetRemoved(replacing, in: payload.id) }
                Task { await reload(quietly: true) }
            }
        }
        .sheet(item: $activity) { items in
            ActivityView(items: items.items).ignoresSafeArea()
        }
        .alert("Switch to invites?", isPresented: $confirmingSwitch) {
            Button("Switch", role: .destructive) { Task { await switchToInvites() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(switchMessage)
        }
        .alert(removing.map { removeTitle($0) } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { person in
            Button(person.status == .notOpened ? "Cancel Invite" : "Remove", role: .destructive) {
                Task { await run(person.id) { await ShareInvites.remove(person.id, from: current()) } }
            }
            Button("Keep", role: .cancel) {}
        } message: { person in
            Text(person.status == .notOpened ? "The link stops working." : "They lose the timer, and their link stops working.")
        }
        .alert("Stop sharing?", isPresented: $confirmingStop) {
            Button("Stop Sharing", role: .destructive) {
                Task {
                    let stopped = await ShareInvites.withTimeout(8) { await ShareInvites.stopSharing(current()) }
                    problem = Self.problem(after: stopped)
                    await reload()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everyone loses the timer, and every link to it stops working. It stays on this phone.")
        }
        .alert("Couldn't change it", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private var isShared: Bool {
        switch state {
        case .loaded(.everyone): true
        case .loaded(.invites(let people)): people.contains { $0.status != .owner }
        default: false
        }
    }

    // MARK: Loading

    private func reload(quietly: Bool = false) async {
        if !quietly { state = .loading }
        let mode = await ShareInvites.withTimeout(8) { await ShareInvites.load(for: current()) } ?? nil
        if let mode {
            state = .loaded(mode)
        } else if !quietly || state == .loading {
            state = .failed
        }
    }

    /// Runs a change for one row; on failure says so (the list re-reads either way).
    private func run(_ id: String, _ change: @escaping () async -> Bool) async {
        busy.insert(id)
        let ok = await ShareInvites.withTimeout(8) { await change() } ?? false
        busy.remove(id)
        if !ok { problem = String(localized: "iCloud didn't answer. Try again in a moment.") }
        await reload(quietly: true)
    }

    // MARK: People

    @ViewBuilder
    private func peopleList(_ people: [ShareInvites.Person]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("People")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(Sky.roomInk)
            VStack(spacing: 0) {
                if people.isEmpty {
                    ownerRow(name: nil)
                }
                ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                    if index > 0 || people.isEmpty { Divider().overlay(Color.white.opacity(0.08)) }
                    row(person)
                }
            }
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
        }

        Button {
            inviting = InviteDraft(label: "", access: .viewOnly, replacing: nil)
        } label: {
            Label("Invite Someone", systemImage: "person.badge.plus")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .accessibilityIdentifier("InviteSomeone")
    }

    @ViewBuilder
    private func row(_ person: ShareInvites.Person) -> some View {
        switch person.status {
        case .owner:
            ownerRow(name: person.name)
        case .opened:
            PersonRow(initial: initial(person), title: person.displayName ?? String(localized: "Someone"),
                      subtitle: String(localized: "Opened")) {
                accessToggle(person)
            }
            .contextMenu { Button("Remove…", systemImage: "person.badge.minus", role: .destructive) { removing = person } }
        case .notOpened:
            PersonRow(initial: nil, title: person.label.map { String(localized: "For \($0)") } ?? String(localized: "Invite"),
                      subtitle: person.access == .canChange ? String(localized: "Can make changes · not opened yet")
                                                            : String(localized: "View only · not opened yet")) {
                HStack(spacing: 6) {
                    Button("Invite…") { Task { await resend(person) } }
                        .buttonStyle(.glassPill)
                        .controlSize(.small)
                        .disabled(busy.contains(person.id))
                    Menu {
                        if person.access == .canChange {
                            Button("Make View Only", systemImage: "eye") { Task { await run(person.id) { await ShareInvites.setAccess(.viewOnly, for: person.id, in: current()) } } }
                        } else {
                            Button("Allow Changes", systemImage: "pencil") { Task { await run(person.id) { await ShareInvites.setAccess(.canChange, for: person.id, in: current()) } } }
                        }
                        Button("Cancel Invite…", systemImage: "xmark", role: .destructive) { removing = person }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .accessibilityLabel("More")
                }
            }
        case .letIn:
            PersonRow(initial: initial(person), title: person.displayName ?? String(localized: "Someone"),
                      subtitle: String(localized: "Let in · not joined yet")) {
                accessToggle(person)
            }
            .contextMenu { Button("Remove…", systemImage: "person.badge.minus", role: .destructive) { removing = person } }
        case .removed:
            PersonRow(initial: initial(person), title: person.displayName ?? String(localized: "Someone"),
                      subtitle: String(localized: "Removed it")) {
                Button("Invite Again") {
                    let last = ShareInvites.MemoryStore.get(payload.id).lastAccess[person.id]
                    inviting = InviteDraft(label: person.displayName ?? "", access: last == "change" ? .canChange : .viewOnly, replacing: person.id)
                }
                .buttonStyle(.glassPill)
                .controlSize(.small)
            }
            .contextMenu { Button("Clear", systemImage: "xmark") { ShareInvites.forgetRemoved(person.id, in: payload.id) } }
        case .asked:
            VStack(alignment: .leading, spacing: 10) {
                PersonRow(initial: initial(person), title: person.displayName ?? String(localized: "Someone"),
                          subtitle: String(localized: "Asked to join")) { EmptyView() }
                if let rid = person.requesterID {
                    // In a row only when all three fit on one line each; stacked otherwise
                    // (they broke mid-word at large text sizes).
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { requestButtons(person: person, requesterID: rid) }
                            .fixedSize()
                        VStack(alignment: .leading, spacing: 8) { requestButtons(person: person, requesterID: rid) }
                    }
                    .buttonStyle(.glassPill)
                    .controlSize(.small)
                    .disabled(busy.contains(person.id))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    @ViewBuilder private func requestButtons(person: ShareInvites.Person, requesterID rid: String) -> some View {
        // `.gone`: answered already (another device) or withdrawn — the list re-reads, no error.
        Button("Let Them View") { Task { await run(person.id) { await ShareInvites.approve(rid, access: .viewOnly, in: current()) != .failed } } }
        Button("Let Them Change") { Task { await run(person.id) { await ShareInvites.approve(rid, access: .canChange, in: current()) != .failed } } }
        Button("Don't Allow", role: .destructive) { Task { await run(person.id) { await ShareInvites.deny(rid, in: current()) != .failed } } }
    }

    private func ownerRow(name: String?) -> some View {
        let shown = name ?? DisplayNameStore.name
        return PersonRow(initial: shown.flatMap { $0.first.map(String.init) },
                         title: shown.map { String(localized: "\($0) (you)") } ?? String(localized: "You"),
                         subtitle: String(localized: "Owner")) { EmptyView() }
    }

    private func initial(_ person: ShareInvites.Person) -> String? {
        person.displayName?.first.map { String($0).uppercased() }
    }

    private func accessToggle(_ person: ShareInvites.Person) -> some View {
        let access = Binding(
            get: { person.access ?? .viewOnly },
            set: { (wanted: CloudSyncController.ShareAccess) in
                guard wanted != person.access else { return }
                Task { await run(person.id) { await ShareInvites.setAccess(wanted, for: person.id, in: current()) } }
            })
        return Group {
            // A segmented control keeps its small type at every text size; at the
            // accessibility sizes a menu that grows with the text shows the same choice.
            if typeSize.isAccessibilitySize {
                Picker("What they can do", selection: access) { accessChoices }
                    .pickerStyle(.menu)
                    .tint(.white)
            } else {
                Picker("What they can do", selection: access) { accessChoices }
                    .pickerStyle(.segmented)
                    .frame(width: 132)
            }
        }
        .disabled(busy.contains(person.id))
    }

    @ViewBuilder private var accessChoices: some View {
        Text("View").tag(CloudSyncController.ShareAccess.viewOnly)
        Text("Change").tag(CloudSyncController.ShareAccess.canChange)
    }

    private func removeTitle(_ person: ShareInvites.Person) -> String {
        let who = person.displayName ?? String(localized: "this person")
        return person.status == .notOpened ? String(localized: "Cancel the invite for \(who)?") : String(localized: "Remove \(who)?")
    }

    /// Sends an unused invite again. Gone (someone joined meanwhile): the list re-reads.
    private func resend(_ person: ShareInvites.Person) async {
        busy.insert(person.id)
        let url = await ShareInvites.withTimeout(8) { await ShareInvites.inviteURL(for: current(), participantID: person.id) } ?? nil
        busy.remove(person.id)
        guard let url else {
            problem = String(localized: "That invite can't be sent again. Someone may have opened it.")
            await reload(quietly: true)
            return
        }
        let copy = current()
        activity = ActivityItems(items: [copy.shareMessage, copy.url(liveShare: url)])
    }

    /// What to say after a change that's all or nothing. Timed out (nil): it may still
    /// land, so never "Nothing changed" — the list re-reads when it does.
    static func problem(after result: Bool?) -> String? {
        switch result {
        case true?: nil
        case false?: String(localized: "iCloud didn't answer. Nothing changed; try again in a moment.")
        case nil: String(localized: "iCloud didn't answer. Try again in a moment.")
        }
    }

    // MARK: Everyone on the link (shared before invites)

    private var switchMessage: String {
        if case .loaded(.everyone(_, let joined, _)) = state, joined > 0 {
            return String(localized: "The people on it now (\(joined)) lose it until you invite them again, each with their own rights. The old link stops working.")
        }
        return String(localized: "Anyone on it now loses it until you invite them again, each with their own rights. The old link stops working.")
    }

    private func everyoneCard(access: CloudSyncController.ShareAccess?, joined: Int, url: URL?) -> some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Everyone on this link", systemImage: "link")
                    .font(.headline)
                Text(access == .viewOnly ? String(localized: "People who joined: \(joined) · view only")
                                         : String(localized: "People who joined: \(joined) · all can make changes"))
                    .font(.subheadline)
                    .foregroundStyle(Sky.roomInk)
                Text(access == .viewOnly ? "Shared before invites existed. Anyone who opens this link can watch it."
                                         : "Shared before invites existed. Anyone who opens this link can make changes.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .combine)

            if let url {
                let copy = current()
                ShareLink(item: copy.url(liveShare: url), subject: Text(copy.label), message: Text(copy.shareMessage),
                          preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                    Label("Share Link…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
            }
            Button {
                confirmingSwitch = true
            } label: {
                Group {
                    if switching { ProgressView() } else { Text("Give People Different Rights…") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)
            .disabled(switching)
        }
    }

    private func switchToInvites() async {
        switching = true
        let switched = await ShareInvites.withTimeout(8) { await ShareInvites.switchToInvites(current()) }
        switching = false
        problem = Self.problem(after: switched)
        await reload()
    }

    // MARK: iCloud unreachable

    private var failedCard: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn't reach iCloud", systemImage: "icloud.slash")
                    .font(.headline)
                Text("Timer can't check who has this timer or make an invite right now. A copy works without iCloud, but whoever gets one can change their own version.")
                    .font(.subheadline)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .combine)

            Button {
                Task { await reload() }
            } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)

            // A share from before invites, last link known: offer it, saying what's known.
            if CloudLinkStore.get(timerID: payload.id)?.isShared == true, let cached = CloudLinkStore.shareURL(timerID: payload.id) {
                let copy = current()
                ShareLink(item: copy.url(liveShare: cached), subject: Text(copy.label), message: Text(copy.shareMessage),
                          preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                    Text("Share the Last Link").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                Label(CloudLinkStore.isShareViewOnly(timerID: payload.id) ? "Last link · only you can change it" : "Last link · couldn't check who can change it",
                      systemImage: "icloud")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
            }
        }
    }

    // MARK: A copy

    @ViewBuilder
    private var copySection: some View {
        let copy = current()
        let snapshot = copy.url()
        // A sequence too long to share never reaches here: ShareTimerSheet shows
        // TooLongToShareNote instead of this section (core F7).
        Button {
            withAnimation { showingCopy.toggle() }
        } label: {
            Label("Send a Copy or QR Code", systemImage: "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .accessibilityIdentifier("SendCopy")

        if showingCopy {
            VStack(spacing: 10) {
                ShareLink(item: snapshot, subject: Text(copy.label), message: Text(copy.shareMessage),
                          preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                    Label("Send a Copy", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                if let image = QRCode.image(for: snapshot) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel("QR code for \(payload.label)")
                }
            }
            .transition(.opacity)
        }

        Text("Each person has their own rights; they see a change at once. A copy is their own timer: changes don't reach it.")
            .font(.footnote)
            .foregroundStyle(Sky.roomInk)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One row: initial, name, status, trailing control.
private struct PersonRow<Trailing: View>: View {
    let initial: String?
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the controls go under the name: beside it, both broke
        // mid-word ("Opene / d", a vertical "Invite…").
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) { avatar; text }
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        } else {
            HStack(spacing: 12) {
                avatar
                text
                Spacer(minLength: 8)
                trailing().fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var avatar: some View {
            ZStack {
                Circle().fill(Color.white.opacity(0.12))
                if let initial {
                    Text(initial).font(.subheadline.weight(.semibold))
                } else {
                    Image(systemName: "envelope").font(.footnote)
                }
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body).lineLimit(2)
            Text(subtitle).font(.footnote).foregroundStyle(Sky.roomInk)
        }
        .accessibilityElement(children: .combine)
    }
}

struct InviteDraft: Identifiable {
    let id = UUID()
    var label: String
    var access: CloudSyncController.ShareAccess
    /// A "Removed it" row this invite replaces (cleared once it's sent).
    var replacing: String?
}

/// "Invite someone": who it's for (this phone only), what they can do, then Send.
struct InviteSheet: View {
    let payload: TimerPayload
    let current: () -> TimerPayload
    let onSent: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var access: CloudSyncController.ShareAccess
    @State private var sending = false
    @State private var failed = false
    /// An invite still on its way after a timeout: Try Again waits for it, never makes a
    /// second one.
    @State private var pending: ShareInvites.InviteAttempt?
    /// The last try timed out (the invite may still land), rather than failed. A failed
    /// try is kept in `pending` too, so Try Again looks it up first (holes L3).
    @State private var slow = false
    /// Why the last try didn't give a link (a wrong reason was shown for all, holes L2).
    @State private var failure: ShareInvites.InviteOutcome?
    @State private var activity: ActivityItems?

    init(payload: TimerPayload, current: @escaping () -> TimerPayload, draft: InviteDraft, onSent: @escaping () -> Void) {
        self.payload = payload
        self.current = current
        self.onSent = onSent
        _label = State(initialValue: draft.label)
        _access = State(initialValue: draft.access)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $label)
                        .textContentType(.name)
                        .accessibilityIdentifier("InviteName")
                } header: {
                    Text("Who's it for?")
                } footer: {
                    Text("Only you see this, until they join and their own name shows.")
                }
                Section {
                    choiceRow(.viewOnly, title: "View only", detail: "Sees it count down. Can't pause, add time or edit.")
                    choiceRow(.canChange, title: "Can make changes", detail: "Can pause, add time and edit. Everyone sees the change.")
                } header: {
                    Text("What can they do?")
                } footer: {
                    Text("You can change this later from People.")
                }
                // An invite on its way already carries these rights.
                .disabled(pending != nil)
                Section {
                    Label("This link is for one person: the first to open it joins. Send it to them directly.", systemImage: "person")
                        .font(.footnote)
                    if failed {
                        // Its own reason, not "iCloud didn't answer" for all of them (holes L2).
                        Label(failure == .notOwner ? "Only the timer's owner can invite people. People who get its link ask the owner to join."
                              : failure == .everyoneShare ? "This timer is shared the older way, with the same rights for everyone. Tap Give People Different Rights… first."
                              : slow ? "iCloud is slow. The invite may still be on its way: Try Again sends it once it arrives."
                              : "Couldn't make the invite. iCloud didn't answer.",
                              systemImage: failure == .notOwner || failure == .everyoneShare ? "person.crop.circle.badge.exclamationmark" : "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    // A refusal no retry can fix says only why (owner's pick, 2026-12-17).
                    if !failed || Self.offersRetry(after: failure) {
                        Button {
                            Task { await send() }
                        } label: {
                            HStack {
                                Spacer()
                                if sending { ProgressView() } else { Text(failed ? "Try Again" : "Send Invite…").bold() }
                                Spacer()
                            }
                        }
                        .disabled(sending)
                        .accessibilityIdentifier("SendInvite")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Sky.room)
            .navigationTitle("Invite Someone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .sheet(item: $activity, onDismiss: {
            onSent()
            dismiss()
        }) { items in
            ActivityView(items: items.items).ignoresSafeArea()
        }
    }

    private func choiceRow(_ value: CloudSyncController.ShareAccess, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        Button {
            access = value
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: access == value ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(access == value ? Color.accentColor : Sky.roomInk)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(Sky.roomInk)
                }
            }
        }
        .accessibilityAddTraits(access == value ? .isSelected : [])
    }

    /// Whether Try Again can help after `outcome`: not when this phone isn't the owner or
    /// the timer has an older "everyone" share, which no retry changes.
    static func offersRetry(after outcome: ShareInvites.InviteOutcome?) -> Bool {
        switch outcome {
        case .notOwner, .everyoneShare: false
        default: true
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let copy = current()
        let (outcome, stillPending) = await ShareInvites.sendInvite(
            retrying: pending, timeout: 8,
            lookup: { id in await ShareInvites.withTimeout(8) { await ShareInvites.inviteURL(for: copy, participantID: id) } ?? nil },
            start: { ShareInvites.startInvite(for: copy, access: access, label: label) })
        pending = stillPending
        if case .timedOut = outcome { slow = true } else { slow = false }
        failure = outcome
        if case .link(let url, _) = outcome {
            deliver(url, copy)
        } else {
            failed = true
        }
    }

    private func deliver(_ url: URL, _ copy: TimerPayload) {
        failed = false
        failure = nil
        pending = nil
        slow = false
        activity = ActivityItems(items: [copy.shareMessage, copy.url(liveShare: url)])
    }
}

/// Someone opened a link to a per-person share they aren't on (a used invite, or a
/// forwarded link): ask the owner to let them in. Mockup "Asked to join, waiting".
struct AskToJoinSheet: View {
    let request: CloudSyncController.AccessRequestNeeded
    /// What the link itself said (label, length), shown above the ask.
    let preview: TimerPayload?
    @Environment(\.dismiss) private var dismiss
    @State private var sending = false
    @State private var sent = false
    @State private var failed = false

    private var owner: String { request.ownerName ?? String(localized: "the owner") }
    private var label: String { request.label.isEmpty ? (preview?.label ?? "") : request.label }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let preview {
                    SkyCard(payload: preview, date: Date())
                        .padding(.horizontal, 20)
                }
                VStack(spacing: 8) {
                    Text(sent ? "Asked to join" : "Someone else joined with this link")
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(sent ? String(localized: "Waiting for \(owner). It shows up in your timers when they let you in.")
                              : String(localized: "Each invite to “\(label)” is for one person. Ask \(owner) to let you in; they choose what you can do."))
                        .font(.subheadline)
                        .foregroundStyle(Sky.roomInk)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if failed {
                        Label("Couldn't send the request. iCloud didn't answer.", systemImage: "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 28)
                Spacer()
                if sent {
                    Button { dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassPill)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                } else {
                    Button {
                        Task { await ask() }
                    } label: {
                        Group { if sending { ProgressView() } else { Text(failed ? "Try Again" : "Ask to Join") } }
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                    .disabled(sending)
                    .padding(.horizontal, 20)
                    Button("Not Now") { dismiss() }
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                        .padding(.bottom, 16)
                }
            }
            .padding(.top, 26)
            .background(Sky.room)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .onAppear { sent = ShareInvites.PendingRequests.all()[request.timerID] != nil }
    }

    private func ask() async {
        sending = true
        let ok = await ShareInvites.withTimeout(10) { await ShareInvites.requestAccess(request.shareURL) } ?? false
        sending = false
        failed = !ok
        guard ok else { return }
        ShareInvites.PendingRequests.set(.init(shareURL: request.shareURL, label: label, ownerName: request.ownerName, askedAt: Date()),
                                         timerID: request.timerID)
        withAnimation { sent = true }
    }
}

struct ActivityItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// The system share sheet for a link made on demand (`ShareLink` needs it up front).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
