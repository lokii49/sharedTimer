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
    /// What the share sheet shows above People (SharePlay, the too-long note): this
    /// view is the sheet's whole list, so it takes them as its first rows.
    var leading: AnyView? = nil

    enum LoadState: Equatable {
        case loading
        case failed
        case loaded(ShareInvites.Mode)
    }

    @State private var state: LoadState = .loading
    /// Why iCloud couldn't be reached when loading failed (signed out, restricted…).
    @State private var accountProblem: ShareInvites.ICloudProblem?
    @State private var inviting: InviteDraft?
    @State private var showingCopy = false
    @State private var confirmingSwitch = false
    @State private var switching = false
    @State private var busy: Set<String> = []
    @State private var removing: ShareInvites.Person?
    @State private var problem: String?
    @State private var activity: ActivityItems?
    @State private var confirmingStop = false
    @State private var showingScreen = false
    /// E1 (owner's pick B): the first Share on a timer nobody's on opens the invite card
    /// at once; People stays underneath (Copy, QR, Screen, and the invite once sent).
    @State private var offeredFirstInvite = false
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The sheet's whole body: a real inset-grouped list (the system draws People's rows,
    /// as Settings does), with the actions on clear rows between its sections. Every
    /// button in a row carries its own style: a default-style button in a List row fires
    /// on a tap anywhere in the row, and every one in it fires.
    var body: some View {
        List {
            if let leading {
                Section { leading.clearListRow() }
            }
            switch state {
            case .loading:
                Section {
                    ProgressView("Checking who has it…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .clearListRow()
                }
            case .failed:
                failedCard
            case .loaded(.notShared):
                peopleList([])
            case .loaded(.invites(let people)):
                peopleList(people)
            case .loaded(.everyone(let access, let joined, let url)):
                everyoneCard(access: access, joined: joined, url: url)
            }
            Section { copySection }
            if isShared {
                Section {
                    // No destructive role here: it paints the text system red over the
                    // board's pink. The confirmation it opens carries the role.
                    Button("Stop Sharing") { confirmingStop = true }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GlassRoom.dangerInk)
                        .frame(maxWidth: .infinity)
                        .clearListRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .accessibilityIdentifier("peopleList")
        .task { await openFirstInviteIfNobodysOn() }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { note in
            guard note.object as? String == payload.id else { return }
            Task { await reload(quietly: true) }
        }
        .sheet(item: $inviting) { draft in
            InviteSheet(payload: payload, current: current, draft: draft) { kept in
                // Only when the new invite stays: one cancelled on close took the
                // "Removed it" row with it (sharing audit #5).
                if kept, let replacing = draft.replacing { ShareInvites.forgetRemoved(replacing, in: payload.id) }
                Task { await reload(quietly: true) }
            }
            .inAppAlarmStop()
        }
        // Here, not on the Copy / QR / Screen row: a sheet takes its presenter's
        // environment, and the row's one-line limit and pill style broke Show on Screen.
        .sheet(isPresented: $showingScreen) { ShowOnScreenSheet(payload: payload).inAppAlarmStop() }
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
                Task { await run(person.id) { await ShareInvites.remove(person.id, from: current()) != .failed } }
            }
            Button("Keep", role: .cancel) {}
        } message: { person in
            Text(person.status == .notOpened ? "The link stops working." : "They lose the timer, and their link stops working.")
        }
        .alert("Stop sharing?", isPresented: $confirmingStop) {
            Button("Stop Sharing", role: .destructive) {
                Task {
                    let stopped = await ShareInvites.withTimeout(8) { await ShareInvites.stopSharing(current()) }
                    problem = Self.problem(after: stopped, account: stopped == true ? nil : await ShareInvites.iCloudProblem())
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
        // A share with only its owner left (the last invite cancelled) is still shared:
        // Stop Sharing is the way back (it was hidden, audit H4).
        case .loaded(.invites): true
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
            // Signed out says so, not "couldn't reach" forever (cross-check M2).
            accountProblem = await ShareInvites.iCloudProblem()
            state = .failed
        }
    }

    /// Runs a change for one row; on failure says so (the list re-reads either way).
    private func run(_ id: String, _ change: @escaping () async -> Bool) async {
        busy.insert(id)
        let ok = await ShareInvites.withTimeout(8) { await change() }
        busy.remove(id)
        // Timed out: it may still land, so not "couldn't reach" (O3).
        if ok == nil { problem = String(localized: "iCloud is slow. The change may still go through.") }
        else if ok == false { problem = ShareInvites.failureText(for: await ShareInvites.iCloudProblem()) }
        await reload(quietly: true)
    }

    // MARK: People

    @ViewBuilder
    private func peopleList(_ people: [ShareInvites.Person]) -> some View {
        let listed = people.filter { $0.status != .asked }
        let tints = Self.tints(for: people)
        Section {
            if listed.isEmpty {
                ownerRow(name: nil, tint: GlassRoom.avatarColors[0])
            }
            ForEach(listed) { person in
                row(person, tint: tints[person.id])
            }
        } header: {
            Text("People")
                .glassSectionTitle()
        }

        // G9: each request is its own peach card under the list.
        ForEach(people.filter { $0.status == .asked }) { person in
            Section {
                requestCard(person)
                    .listRowBackground(GlassRoom.peach.opacity(0.16))
            }
        }

        Section {
            inviteButton.clearListRow()
        }
    }

    /// Known here without iCloud: no share on the link and no invite this phone made.
    /// Never for a copy still joining someone else's share (cross-check N2).
    static func opensInviteFirst(link: CloudLink?, hasInviteMemory: Bool, fits: Bool, joiningElsewhere: Bool = false) -> Bool {
        fits && link?.shareRecordName == nil && !hasInviteMemory && !joiningElsewhere
    }

    /// After People read the share: the card only for a share nobody is on. A read that
    /// failed (offline) still offers it, as before; the invite then says what's wrong.
    static func firstInviteAfterLoad(_ state: LoadState) -> Bool {
        switch state {
        case .loaded(let mode): return mode == .notShared
        case .loading: return false
        default: return true
        }
    }

    static func hasInvites(_ memory: ShareInviteMemory) -> Bool {
        !memory.labels.isEmpty || !memory.pendingInvites.isEmpty || !memory.joined.isEmpty || !memory.removed.isEmpty
    }

    private func openFirstInviteIfNobodysOn() async {
        guard !offeredFirstInvite else { return }
        offeredFirstInvite = true
        guard Self.opensInviteFirst(link: CloudLinkStore.get(timerID: payload.id),
                                    hasInviteMemory: Self.hasInvites(ShareInviteMemoryStore.get(payload.id)),
                                    fits: current().linkCarriesWholeSequence,
                                    joiningElsewhere: ShareInvites.isJoiningElsewhere(timerID: payload.id)) else { return }
        // After the share sheet has settled: a sheet presented while its parent
        // animates in is dropped.
        try? await Task.sleep(for: .milliseconds(450))
        // In iCloud already: a share made on another of this person's devices isn't on
        // this phone's link until a pull, so wait for People's own read of the share
        // and open the card only if nobody's on it (E1 M1).
        if CloudLinkStore.get(timerID: payload.id) != nil {
            let waitUntil = Date().addingTimeInterval(9)
            while state == .loading, Date() < waitUntil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard Self.firstInviteAfterLoad(state) else { return }
        }
        // Not over something the person opened meanwhile (Copy, QR, Show on Screen).
        guard inviting == nil, activity == nil, !showingScreen, !showingCopy, !confirmingStop else { return }
        inviting = InviteDraft(label: "", access: .viewOnly, replacing: nil, firstShare: true)
    }

    private var inviteButton: some View {
        Button {
            inviting = InviteDraft(label: "", access: .viewOnly, replacing: nil)
        } label: {
            Label("Invite Someone", systemImage: "plus")
                .frame(maxWidth: .infinity)
        }
        // G9: the one white action.
        .buttonStyle(GlassPrimaryPill())
        .accessibilityIdentifier("InviteSomeone")
    }

    /// G9: people on the timer take the boards' colours in list order; an unopened
    /// invite and someone who removed it stay grey.
    static func tints(for people: [ShareInvites.Person]) -> [String: Color] {
        var tints: [String: Color] = [:]
        var next = 0
        for person in people where [.owner, .opened, .letIn, .asked].contains(person.status) {
            tints[person.id] = GlassRoom.avatarColors[next % GlassRoom.avatarColors.count]
            next += 1
        }
        return tints
    }

    @ViewBuilder
    private func row(_ person: ShareInvites.Person, tint: Color?) -> some View {
        switch person.status {
        case .owner:
            ownerRow(name: person.name, tint: tint)
        case .opened:
            PersonRow(initial: initial(person), tint: tint, title: person.displayName ?? String(localized: "Someone"),
                      subtitle: String(localized: "Opened")) {
                accessToggle(person)
            }
            .contextMenu { Button("Remove…", systemImage: "person.badge.minus", role: .destructive) { removing = person } }
        case .notOpened:
            PersonRow(initial: person.label?.first.map { String($0).uppercased() }, tint: nil, title: person.label.map { String(localized: "For \($0)") } ?? String(localized: "Invite"),
                      subtitle: person.access == .canChange ? String(localized: "Can make changes · not opened yet")
                                                            : String(localized: "View only · not opened yet")) {
                HStack(spacing: 6) {
                    Button("Invite…") { Task { await resend(person) } }
                        .buttonStyle(.glassPill)
                        .controlSize(.small)
                        .disabled(busy.contains(person.id))
                    Menu {
                        if person.access == .canChange {
                            Button("Make View Only", systemImage: "eye") { Task { await run(person.id) { await ShareInvites.changeAccess(.viewOnly, for: person.id, in: current()) != .failed } } }
                        } else {
                            Button("Allow Changes", systemImage: "pencil") { Task { await run(person.id) { await ShareInvites.changeAccess(.canChange, for: person.id, in: current()) != .failed } } }
                        }
                        Button("Cancel Invite…", systemImage: "xmark", role: .destructive) { removing = person }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .accessibilityLabel("More")
                }
            }
        case .letIn:
            PersonRow(initial: initial(person), tint: tint, title: person.displayName ?? String(localized: "Someone"),
                      subtitle: String(localized: "Let in · not joined yet")) {
                accessToggle(person)
            }
            .contextMenu { Button("Remove…", systemImage: "person.badge.minus", role: .destructive) { removing = person } }
        case .removed:
            PersonRow(initial: initial(person), tint: tint, title: person.displayName ?? String(localized: "Someone"),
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
            EmptyView()
        }
    }

    /// G9: "Sam asks to join", the two ways in, and Don't Allow.
    private func requestCard(_ person: ShareInvites.Person) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(person.displayName ?? String(localized: "Someone")) asks to join")
                .font(.headline)
                // The pills below answer to touches up to ~24 pt outside them (seen on the
                // iPad simulator): a tap on this line let the person in. The line keeps
                // its own taps.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityAddTraits(.isHeader)
            if let rid = person.requesterID {
                // In a row when they fit; stacked otherwise (they broke mid-word at
                // large text sizes).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { requestButtons(person: person, requesterID: rid) }
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 8) { requestButtons(person: person, requesterID: rid) }
                }
                .disabled(busy.contains(person.id))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    @ViewBuilder private func requestButtons(person: ShareInvites.Person, requesterID rid: String) -> some View {
        // `.gone`: answered already (another device) or withdrawn — the list re-reads, no error.
        Button("Let Them View") { Task { await run(person.id) { await ShareInvites.approve(rid, access: .viewOnly, in: current()) != .failed } } }
            .buttonStyle(.glassPill).controlSize(.small)
        Button("Let Them Change") { Task { await run(person.id) { await ShareInvites.approve(rid, access: .canChange, in: current()) != .failed } } }
            .buttonStyle(.glassPill).controlSize(.small)
        Button("Don't Allow") { Task { await run(person.id) { await ShareInvites.deny(rid, in: current()) != .failed } } }
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(GlassRoom.dangerInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
    }

    private func ownerRow(name: String?, tint: Color?) -> some View {
        let shown = ShareInvites.ownerShownName(live: name, remembered: ShareInvites.OwnICloudName.get(),
                                                typed: DisplayNameStore.name)
        return PersonRow(initial: shown.flatMap { $0.first.map(String.init) } ?? String(localized: "You").first.map(String.init), tint: tint,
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
                Task { await run(person.id) { await ShareInvites.changeAccess(wanted, for: person.id, in: current()) != .failed } }
            })
        // G9: a pill naming what they can do; the menu switches it.
        return Menu {
            Picker("What they can do", selection: access) { accessChoices }
        } label: {
            HStack(spacing: 6) {
                Text(person.access == .canChange ? "Can change" : "View only")
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .glassEffect(.regular.interactive(), in: Capsule())
            .lineLimit(1)
            // Past this "Can change" broke over two lines inside the pill.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .accessibilityLabel("What they can do")
        .accessibilityValue(person.access == .canChange ? "Can change" : "View only")
        .disabled(busy.contains(person.id))
    }

    @ViewBuilder private var accessChoices: some View {
        Text("View only").tag(CloudSyncController.ShareAccess.viewOnly)
        Text("Can change").tag(CloudSyncController.ShareAccess.canChange)
    }

    private func removeTitle(_ person: ShareInvites.Person) -> String {
        let who = person.displayName ?? String(localized: "this person")
        return person.status == .notOpened ? String(localized: "Cancel the invite for \(who)?") : String(localized: "Remove \(who)?")
    }

    /// Sends an unused invite again. Gone (someone joined meanwhile): the list re-reads.
    private func resend(_ person: ShareInvites.Person) async {
        busy.insert(person.id)
        let found = await ShareInvites.withTimeout(8) { await ShareInvites.inviteLink(for: current(), participantID: person.id) } ?? .unreachable
        busy.remove(person.id)
        guard case .link(let url) = found else {
            problem = found == .used ? String(localized: "That invite can't be sent again. Someone may have opened it.")
                : ShareInvites.failureText(for: await ShareInvites.iCloudProblem())
            await reload(quietly: true)
            return
        }
        let copy = current()
        activity = ActivityItems(items: [copy.shareMessage, copy.url(liveShare: url)])
    }

    /// What to say after a change that's all or nothing. Timed out (nil): it may still
    /// land, so never "Nothing changed" — the list re-reads when it does.
    /// `account`: a reason iCloud can't be used at all (signed out…), said instead.
    static func problem(after result: Bool?, account: ShareInvites.ICloudProblem? = nil) -> String? {
        if result != true, let account { return ShareInvites.failureText(for: account) }
        return switch result {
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

    @ViewBuilder
    private func everyoneCard(access: CloudSyncController.ShareAccess?, joined: Int, url: URL?) -> some View {
        Section {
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
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        }
        Section {
            if let url {
                let copy = current()
                ShareLink(item: copy.url(liveShare: url), subject: Text(copy.label), message: Text(copy.shareMessage),
                          preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                    Label("Share Link…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                .clearListRow()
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
            .clearListRow()
        }
    }

    private func switchToInvites() async {
        switching = true
        let switched = await ShareInvites.withTimeout(8) { await ShareInvites.switchToInvites(current()) }
        switching = false
        problem = Self.problem(after: switched, account: switched == true ? nil : await ShareInvites.iCloudProblem())
        await reload()
    }

    // MARK: iCloud unreachable

    @ViewBuilder
    private var failedCard: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn't reach iCloud", systemImage: "icloud.slash")
                    .font(.headline)
                if let accountProblem {
                    Text(ShareInvites.failureText(for: accountProblem))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Timer can't check who has this timer or make an invite right now. A copy works without iCloud, but whoever gets one can change their own version.")
                    .font(.subheadline)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .listRowBackground(Color.orange.opacity(0.14))
        }
        Section {
            Button {
                Task { await reload() }
            } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)
            .clearListRow()

            // A share from before invites, last link known: offer it, saying what's known.
            if CloudLinkStore.get(timerID: payload.id)?.isShared == true, let cached = CloudLinkStore.shareURL(timerID: payload.id) {
                let copy = current()
                ShareLink(item: copy.url(liveShare: cached), subject: Text(copy.label), message: Text(copy.shareMessage),
                          preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                    Text("Share the Last Link").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                .clearListRow()
                Label(CloudLinkStore.isShareViewOnly(timerID: payload.id) ? "Last link · only you can change it" : "Last link · couldn't check who can change it",
                      systemImage: "icloud")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .clearListRow()
            }
        }
    }

    /// An older "everyone on the link" share: the per-invite note doesn't apply.
    private var isEveryoneShare: Bool {
        if case .loaded(.everyone) = state { return true }
        return false
    }

    // MARK: A copy

    @ViewBuilder
    private var copySection: some View {
        let copy = current()
        let snapshot = copy.url()
        // A sequence too long to share never reaches here: ShareTimerSheet shows
        // TooLongToShareNote instead of this section (core F7).
        // G9: Copy, QR and Screen side by side (stacked at accessibility sizes).
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            ShareLink(item: snapshot, subject: Text(copy.label), message: Text(copy.shareMessage),
                      preview: SharePreview(copy.label, image: previewImage ?? Image(systemName: "timer"))) {
                Label("Copy", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Send a Copy")
            .accessibilityIdentifier("SendCopy")
            if QRCode.image(for: snapshot) != nil {
                Button {
                    withAnimation { showingCopy.toggle() }
                } label: {
                    Label("QR", systemImage: "qrcode").frame(maxWidth: .infinity)
                }
                .accessibilityLabel("QR Code")
                .accessibilityValue(showingCopy ? "Shown" : "")
                .accessibilityIdentifier("QRCodeButton")
            }
            Button {
                showingScreen = true
            } label: {
                Label("Screen", systemImage: "tv").frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Show on Screen")
            .accessibilityIdentifier("ShowOnScreen")
        }
        .buttonStyle(.glassPill)
        // In a List a Label gets the list's wide icon column ("Screen" truncated to
        // "Scr…"): icon and title side by side, as outside one.
        .labelStyle(PillLabelStyle())
        // One line each: "Screen" broke into "Scre / en" in a third of the width.
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .clearListRow()

        if showingCopy, let image = QRCode.image(for: snapshot) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 220, height: 220)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("QR code for \(payload.label)")
                .transition(.opacity)
                .frame(maxWidth: .infinity)
                .clearListRow()
        }

        Text(isEveryoneShare
             ? "Each person has their own rights; they see a change at once. A copy is their own timer: changes don't reach it."
             : "Each invite link is for one person. Others who get it ask you to join. Copy and QR send a copy, not the live timer.")
            .font(.footnote)
            .foregroundStyle(GlassRoom.sub)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // A row inset of 0 clipped the first glyph of each line.
            .padding(.horizontal, 4)
            .clearListRow()
    }
}

private struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

private extension View {
    /// A row with no card behind it (People's actions between its sections).
    func clearListRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }
}

/// One row: initial, name, status, trailing control.
private struct PersonRow<Trailing: View>: View {
    let initial: String?
    /// The avatar's colour; nil is grey (an unopened invite, someone who left).
    var tint: Color? = nil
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
            .padding(.vertical, 2)
        } else {
            HStack(spacing: 12) {
                avatar
                text
                Spacer(minLength: 8)
                trailing().fixedSize()
            }
        }
    }

    private var avatar: some View {
            // G9: each person their own colour (the boards' avatar set), dark initial.
            ZStack {
                Circle().fill(tint ?? Color.white.opacity(0.16))
                if let initial {
                    Text(initial).font(.subheadline.weight(.semibold)).foregroundStyle(tint == nil ? .white : GlassRoom.ink)
                } else {
                    Image(systemName: "envelope").font(.footnote)
                }
            }
            .frame(width: 34, height: 34)
            // The circle is fixed; past this the initial outgrew it and was cut.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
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
    /// Opened by itself on the first Share (E1): offers the way back to People's Copy,
    /// QR code and Show on Screen.
    var firstShare = false
}

/// "Invite someone": who it's for (this phone only), what they can do, then Send.
struct InviteSheet: View {
    let payload: TimerPayload
    let current: () -> TimerPayload
    /// Called as the sheet closes; `kept`: false when the invite was just cancelled
    /// (closed without picking anything).
    let onSent: (_ kept: Bool) -> Void
    private let firstShare: Bool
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
    @State private var iCloudProblem: ShareInvites.ICloudProblem?
    @State private var activity: ActivityItems?
    /// Invites whose rights switch failed or timed out: what they carry is unknown (a
    /// timed-out switch can still land), so the next send switches them explicitly, even
    /// back to the rights they were made with (sharing audit #2).
    @State private var rightsUnknown: Set<String> = []
    /// iOS reported a pick or a completed share for the open share sheet. Kept across its
    /// reports: a later "nothing picked" (some closes report again) must not cancel an
    /// invite already sent (sharing audit #4).
    @State private var picked = false
    /// The rights the attempt in `pending` was made with: changed after a failure, the
    /// invite that turns up is switched to the new rights (the picker used to lock).
    @State private var pendingAccess: CloudSyncController.ShareAccess?
    @State private var delivered: String?

    init(payload: TimerPayload, current: @escaping () -> TimerPayload, draft: InviteDraft, onSent: @escaping (_ kept: Bool) -> Void) {
        self.payload = payload
        self.current = current
        self.onSent = onSent
        firstShare = draft.firstShare
        _label = State(initialValue: draft.label)
        _access = State(initialValue: draft.access)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (only you see it)", text: $label)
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
                // An invite that may still be on its way carries these rights.
                .disabled(sending || (pending != nil && slow))
                Section {
                    Label("This link is for one person: the first to open it joins. Send it to them directly.", systemImage: "person")
                        .font(.footnote)
                    if failed {
                        // Its own reason, not "iCloud didn't answer" for all of them (holes L2).
                        Label(failure == .notOwner ? String(localized: "Only the timer's owner can invite people. People who get its link ask the owner to join.")
                              : failure == .everyoneShare ? String(localized: "This timer is shared the older way, with the same rights for everyone. Tap Give People Different Rights… first.")
                              // A copy still joining someone's share isn't deleted: say what it is
                              // (sharing audit #6).
                              : failure == .timerUnavailable && CloudLinkStore.isJoiningSomeoneElses(timerID: payload.id)
                                ? String(localized: "You're joining this timer. Once you're in, only its owner can invite people.")
                              : failure == .timerUnavailable ? String(localized: "This timer was deleted, or is being changed elsewhere. Close this and try again.")
                              : slow ? String(localized: "iCloud is slow. The invite may still be on its way: Try Again sends it once it arrives.")
                              : ShareInvites.failureText(for: iCloudProblem),
                              systemImage: failure == .notOwner || failure == .everyoneShare ? "person.crop.circle.badge.exclamationmark" : "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        // Owner's pick 5 (2026-12-20): a way out right on the error, the
                        // copy People's Copy sends (the snapshot link), when one fits.
                        if Self.offersCopyInstead(after: failure), current().linkCarriesWholeSequence {
                            let copy = current()
                            ShareLink(item: copy.url(), subject: Text(copy.label), message: Text(copy.shareMessage)) {
                                Label("Send a Copy Instead", systemImage: "doc.on.doc")
                            }
                            .disabled(sending)
                            .accessibilityHint("They get their own copy. Changes you make later don't reach it.")
                            .accessibilityIdentifier("sendCopyInstead")
                        }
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
                if firstShare {
                    Section {
                        Button("Other Ways to Share") { dismiss() }
                            .disabled(sending)
                            .accessibilityIdentifier("otherWaysToShare")
                    } footer: {
                        Text("Send a copy, show a QR code, or put it on a big screen.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassRoomBackground())
            .navigationTitle("Invite Someone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Not while sending: an invite that lands after the sheet closed sat in
                // People with a working link nobody has (sharing audit #7).
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(sending)
        // Closed (Cancel, swipe, Other Ways to Share) with an invite still on its way
        // after a timeout or failure: it would land later with a working link nobody
        // has, and the timer read as shared (deeper audit B1). A delivered invite has no
        // `pending`; its share sheet decides.
        .onDisappear { ShareInvites.abandon(pending, of: current()) }
        .sheet(item: $activity, onDismiss: {
            // Nothing is decided here: closing can come before or after iOS reports what
            // happened, and a sent invite cancelled by a wrong guess is a dead link nobody
            // is told about (cross-check S-N4). The report itself decides, below.
            // Only a reported pick forgets "Removed it": the close can come before iOS
            // reports, and a later cancel then left the row gone (sharing #5).
            onSent(picked)
            dismiss()
        }) { items in
            let participantID = delivered
            let copy = current()
            ActivityView(items: items.items) { completed, chosen in
                #if DEBUG
                NSLog("InviteShareSheet completed=\(completed) chosen=\(chosen) cancels=\(Self.cancelsInvite(activityChosen: chosen, completed: completed))")
                #endif
                // Closed without picking anything: the invite would sit in People as "not
                // opened yet" with a working link nobody has (audit E2). Cancel it. Any
                // pick keeps it, even one that reports "not sent" (some apps do after
                // sending); a stray row is the owner's to cancel, a dead link isn't.
                // Told here too: iOS can report after the sheet closed, and the close
                // alone forgot the "Removed it" row only on a cancel (sharing #5).
                if chosen || completed { picked = true; onSent(true) }
                guard !picked, Self.cancelsInvite(activityChosen: chosen, completed: completed), let participantID else { return }
                // Noted first: if the withdraw fails (offline), `reconcile` cancels it
                // later instead of leaving the link working for good (B1).
                ShareInvites.abandonInvite(participantID, of: copy)
                Task { _ = await ShareInvites.withTimeout(8) { await ShareInvites.withdraw(participantID, from: copy) } }
            }
            .ignoresSafeArea()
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
        case .notOwner, .everyoneShare, .timerUnavailable: false
        default: true
        }
    }

    /// Whether the error offers Send a Copy Instead: every refusal but a timer that's
    /// gone or being joined (no copy of it to send). Pure.
    static func offersCopyInstead(after outcome: ShareInvites.InviteOutcome?) -> Bool {
        switch outcome {
        case .timerUnavailable: false
        default: true
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let copy = current()
        let chosen = access
        let earlier = pending.map { ($0.participantID, pendingAccess ?? chosen) }
        let (outcome, stillPending) = await ShareInvites.sendInvite(
            retrying: pending, timeout: 8,
            lookup: { id in await ShareInvites.withTimeout(8) { await ShareInvites.inviteLink(for: copy, participantID: id) } ?? .unreachable },
            start: { ShareInvites.startInvite(for: copy, access: chosen, label: label) })
        func rights(of participantID: String) -> CloudSyncController.ShareAccess {
            earlier?.0 == participantID ? earlier!.1 : chosen
        }
        pendingAccess = stillPending.map { rights(of: $0.participantID) }
        pending = stillPending
        if case .timedOut = outcome { slow = true } else { slow = false }
        failure = outcome
        iCloudProblem = outcome == .failed ? await ShareInvites.iCloudProblem() : nil
        if case .link(let url, let participantID) = outcome {
            // An earlier try that turned up was made with other rights: switch it.
            // If the switch fails, nothing is sent: the person would get rights the owner
            // didn't choose (cross-check S-N2). Try Again finds this invite and switches it.
            if rightsUnknown.contains(participantID) || rights(of: participantID) != chosen {
                let switched = await ShareInvites.withTimeout(8) { await ShareInvites.setAccess(chosen, for: participantID, in: copy) }
                guard switched == true else {
                    rightsUnknown.insert(participantID)
                    pending = ShareInvites.InviteAttempt(participantID: participantID) { .link(url, participantID: participantID) }
                    pendingAccess = rights(of: participantID)
                    failure = .failed
                    iCloudProblem = await ShareInvites.iCloudProblem()
                    failed = true
                    return
                }
                rightsUnknown.remove(participantID)
            }
            deliver(url, copy, participantID: participantID)
        } else {
            failed = true
        }
    }

    /// Whether an invite whose share sheet just closed is cancelled: only when iOS reports
    /// that nothing was picked. Never when its report doesn't come (it keeps the invite).
    static func cancelsInvite(activityChosen: Bool, completed: Bool) -> Bool {
        !activityChosen && !completed
    }

    private func deliver(_ url: URL, _ copy: TimerPayload, participantID: String) {
        failed = false
        failure = nil
        pending = nil
        pendingAccess = nil
        slow = false
        delivered = participantID
        picked = false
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
    @State private var failureReason: ShareInvites.ICloudProblem?

    private var owner: String { request.ownerName ?? String(localized: "the owner") }
    private var label: String { request.label.isEmpty ? (preview?.label ?? "") : request.label }

    var body: some View {
        NavigationStack {
            // Scrolls with the buttons pinned below (it ran off a half sheet at the
            // largest text sizes and on iPad; audit 2026-12-19, A3).
            ScrollView {
                VStack(spacing: 18) {
                    if let preview {
                        SkyCard(payload: preview, date: Date())
                            .padding(.horizontal, 20)
                    }
                    VStack(spacing: 8) {
                        Text(sent ? "Asked to join" : "Ask to join")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(sent ? String(localized: "Waiting for \(owner). It shows up in your timers when they let you in.")
                                  : String(localized: "Each invite to “\(label)” is for one person. Ask \(owner) to let you in; they choose what you can do."))
                            .font(.subheadline)
                            .foregroundStyle(Sky.roomInk)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if sent {
                            // Nothing tells the asker about a refusal, so asking again
                            // stays possible (it waited two weeks with no way out).
                            Text("Not heard back? Ask again, or stop waiting.")
                                .font(.footnote)
                                .foregroundStyle(Sky.roomInk.opacity(0.8))
                                .multilineTextAlignment(.center)
                        }
                        if failed {
                            Label(ShareInvites.failureText(for: failureReason), systemImage: "icloud.slash")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 28)
                }
                .padding(.top, 26)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    if sent {
                        Button { dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassPill)
                            .padding(.horizontal, 20)
                        HStack(spacing: 8) {
                            Button { Task { await ask() } } label: {
                                FootnoteTarget { if sending { ProgressView() } else { Text("Ask Again") } }
                            }
                            .buttonStyle(.plain)
                            .disabled(sending)
                            Button {
                                ShareInvites.PendingRequests.stopWaiting(timerID: request.timerID)
                                dismiss()
                            } label: {
                                FootnoteTarget { Text("Stop Waiting") }
                            }
                            .buttonStyle(.plain)
                        }
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                        .padding(.top, 4)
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
                        Button { dismiss() } label: { FootnoteTarget { Text("Not Now") } }
                            .buttonStyle(.plain)
                            .font(.footnote)
                            .foregroundStyle(Sky.roomInk)
                            .padding(.top, 4)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .background(GlassRoomBackground())
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents(UIDevice.current.userInterfaceIdiom == .pad ? [.large] : [.medium, .large])
        .onAppear { sent = ShareInvites.PendingRequests.all()[request.timerID] != nil }
    }

    private func ask() async {
        sending = true
        failureReason = await ShareInvites.iCloudProblem()
        let ok = failureReason == nil ? await ShareInvites.withTimeout(10) { await ShareInvites.requestAccess(request.shareURL) } ?? false : false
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
    /// iOS's report: whether it says the items were used, and whether an activity was
    /// picked at all (false for both: closed without choosing anything).
    var onComplete: ((_ completed: Bool, _ activityChosen: Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let onComplete {
            controller.completionWithItemsHandler = { type, completed, _, _ in onComplete(completed, type != nil) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
