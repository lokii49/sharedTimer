//
//  ShareSheets.swift
//  sharedTimer
//

import SwiftUI
import UIKit
import CloudKit
import CoreImage.CIFilterBuiltins

/// Sheet shown from a row's (or the detail screen's) Share action. The owner, or a timer
/// not shared yet, gets the People list (`PeopleShareSection`): each person is invited
/// with their own rights. Someone a timer was shared with gets its live link: anyone
/// they send it to asks the owner to join (an invites share) or joins (an older share).
struct ShareTimerSheet: View {
    let payload: TimerPayload
    @Environment(\.dismiss) private var dismiss
    @State private var preparedURL: URL?
    /// The copy the link was built from: the newest stored one when the sheet prepared
    /// it. The text and thumbnail used the copy the sheet opened with, so a rename or
    /// pause meanwhile sent words that didn't match the link.
    @State private var prepared: TimerPayload?
    /// The same timer without its iCloud share, for the QR code: a code shown across a
    /// room (or photographed) can't be used to pause or extend the timer for everyone.
    @State private var snapshotURL: URL?
    /// Whether the link carries a CloudKit share (stays in sync) or is a snapshot.
    @State private var isLive = false
    @State private var previewImage: Image?
    @State private var showingQR = false
    @State private var cloudShare: CloudShareItem?
    @State private var loadingShare = false
    @State private var manageSharingProblem: String?
    /// A per-person share: whoever gets this link asks the owner to join.
    @State private var asksOwner = false
    @ObservedObject private var sharePlay = SharePlayController.shared

    /// Owner or not shared yet: People. Read once, so the sheet doesn't switch under the
    /// person when the first invite creates the link.
    @State private var isOwnerView: Bool

    init(payload: TimerPayload) {
        self.payload = payload
        let link = CloudLinkStore.get(timerID: payload.id)
        // A copy still joining someone else's share isn't this person's to invite to
        // (cross-check N2): it gets the participant's view, a copy to send.
        _isOwnerView = State(initialValue: (link == nil && !ShareInvites.isJoiningElsewhere(timerID: payload.id)) || link?.isOwner == true)
    }

    /// The owner's People list is what the sheet shows (not the too-long note alone).
    private var showsPeople: Bool {
        isOwnerView && (newest().linkCarriesWholeSequence || CloudLinkStore.get(timerID: payload.id)?.shareRecordName != nil)
    }

    private func newest() -> TimerPayload {
        (TimerStore.loadAll().first { $0.id == payload.id } ?? payload).advancedSequence()
    }

    var body: some View {
        NavigationStack {
            Group {
                if showsPeople {
                    // The owner's People sheet is one real List (PeopleShareSection), with
                    // SharePlay and the too-long note as its first rows.
                    PeopleShareSection(payload: payload, current: newest, previewImage: previewImage,
                                       leading: peopleLeading)
                } else {
                    scrollingBody
                }
            }
            .background(GlassRoomBackground())
            .navigationTitle(showsPeople ? Text("People · \(payload.label)") : Text(verbatim: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        // iPad: full height only. Its half-height sheet (compact inside, so the size
        // class can't tell) didn't scroll its list or grow from a drag on it, so Invite
        // Someone and Stop Sharing were out of reach (iOS 27.2 simulator, portrait).
        .presentationDetents(UIDevice.current.userInterfaceIdiom == .pad ? [.large] : [.medium, .large])
        .alert("Couldn't open Manage Sharing", isPresented: Binding(get: { manageSharingProblem != nil }, set: { if !$0 { manageSharingProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(manageSharingProblem ?? "")
        }
        .sheet(item: $cloudShare) { item in
            CloudSharingView(item: item, title: payload.label) {
                CloudSyncController.didStopSharing(timerID: payload.id)
                isLive = false
                // Snapshot only: re-preparing a live link here silently created a fresh
                // share right after the person left.
                Task { await prepare(live: false) }
            }
            .ignoresSafeArea()
        }
        .task {
            // Start the CloudKit share first: the 3× render below blocks the main actor
            // for a moment, and used to delay the share request by that much.
            let preparing = Task { if !isOwnerView { await prepare() } }
            await Task.yield()
            previewImage = renderPreview()
            await preparing.value
            if let prepared, prepared.label != payload.label || prepared.isPaused != payload.isPaused || prepared.endDate != payload.endDate {
                previewImage = renderPreview()
            }
        }
    }

    /// Everything but the owner's People: the sky card, Show on Screen's setup, and the
    /// participant's links, scrolling.
    private var scrollingBody: some View {
        ScrollView {
            VStack(spacing: 18) {
                SkyCard(payload: payload, date: Date())
                    .padding(.horizontal, 20)

                DisplayModeSetup(payload: payload)

                // D11 · B: only during a FaceTime call, never for a view-only share —
                // nor one already shared live through iCloud: its owner's device
                // ignores changes arriving from the call (CloudKit is authoritative
                // there), so a call member's Pause would only pause their own copy.
                if sharePlay.isEligible && !TimerStore.isReadOnly(id: payload.id)
                    && CloudLinkStore.get(timerID: payload.id)?.isShared != true {
                    sharePlayButton
                        .padding(.horizontal, 20)
                }

                if isOwnerView {
                    // Not People: a sequence too long to share, never shared.
                    TooLongToShareNote()
                } else {
                    participantSection
                }
            }
            .padding(.top, 26)
            .padding(.bottom, 20)
        }
    }

    /// SharePlay (during a call) and the too-long note, above People.
    private var peopleLeading: AnyView? {
        let note = !newest().linkCarriesWholeSequence
        let call = sharePlay.isEligible && !TimerStore.isReadOnly(id: payload.id)
            && CloudLinkStore.get(timerID: payload.id)?.isShared != true
        guard note || call else { return nil }
        return AnyView(VStack(spacing: 12) {
            if call { sharePlayButton }
            if note { TooLongToShareNote() }
        })
    }

    private var sharePlayButton: some View {
        Button {
            Task { await sharePlay.start(payload) }
        } label: {
            Label(sharePlay.sharedTimerID == payload.id ? "Shared with the Call" : "Start SharePlay", systemImage: "shareplay")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .disabled(sharePlay.sharedTimerID == payload.id)
    }

    @ViewBuilder
    private var participantSection: some View {
        // A sequence too long to encode arrives as one plain timer by link and by iCloud
        // alike; the builder no longer makes one, this is the backstop (core F7).
        let fits = (prepared ?? payload).linkCarriesWholeSequence
        if preparedURL != nil, !fits {
            TooLongToShareNote()
        } else if let preparedURL {
            Label(isLive ? (asksOwner ? "Live link · new people ask the owner to join"
                            : TimerStore.isReadOnly(id: payload.id) ? "Live link · view only" : "Live link · changes sync for everyone")
                         : "Snapshot · won't update after sending",
                  systemImage: isLive ? "icloud" : "camera.viewfinder")
                .font(.footnote)
                .foregroundStyle(Sky.roomInk)
                .accessibilityHint(isLive ? "" : "iCloud sharing isn't available right now")

            ShareLink(item: preparedURL,
                      subject: Text((prepared ?? payload).label),
                      message: Text((prepared ?? payload).shareMessage),
                      preview: SharePreview((prepared ?? payload).label, image: previewImage ?? Image(systemName: "timer"))) {
                Label("Share Link", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)
            .padding(.horizontal, 20)

            HStack(spacing: 12) {
                if let snapshotURL, fits, QRCode.fits(snapshotURL) {
                    Button {
                        withAnimation { showingQR.toggle() }
                    } label: {
                        Label(showingQR ? "Hide QR Code" : "QR Code", systemImage: "qrcode")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                }
                if isLive {
                    Button {
                        manageSharing()
                    } label: {
                        Label("Manage Sharing", systemImage: "person.2")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                    .disabled(loadingShare)
                }
            }
            .padding(.horizontal, 20)

            if showingQR, fits, let snapshotURL, let image = QRCode.image(for: snapshotURL) {
                VStack(spacing: 8) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel("QR code for \(payload.label)")
                    Text("A copy: people who scan this get their own timer. Their changes don't reach anyone, and it won't follow later pauses or extensions.")
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .transition(.opacity)
            }
        } else {
            ProgressView("Preparing link…")
        }
    }

    /// Someone else's timer: the old instant path (cached link first).
    private func prepare(live: Bool = true) async {
        let current = newest()
        let shareURL: URL? = live ? await withCheckedContinuation { continuation in
            CloudSyncController.createShare(for: current) { continuation.resume(returning: $0) }
        } : nil
        isLive = shareURL != nil
        prepared = current
        snapshotURL = current.url()
        // `url(liveShare:)` keeps `url()`'s encoding (re-setting `queryItems` turned a
        // label's `%2B` back into `+`, a space on the web page).
        preparedURL = current.url(liveShare: shareURL)
        // Only the caption waits on this second fetch (it used to hold back the link,
        // with no timeout). "Not public", as in `acceptShare`: a member may read the
        // permission as unknown.
        if isLive {
            let share: CKShare? = await ShareInvites.withTimeout(8) {
                await withCheckedContinuation { continuation in
                    CloudSyncController.fetchShare(for: current) { continuation.resume(returning: $0?.0) }
                }
            } ?? nil
            if let share {
                asksOwner = share.publicPermission != .readOnly && share.publicPermission != .readWrite
            }
        }
    }

    private func manageSharing() {
        loadingShare = true
        CloudSyncController.fetchShare(for: payload) { result in
            loadingShare = false
            if let (share, container) = result {
                cloudShare = CloudShareItem(share: share, container: container)
            } else {
                // It did nothing before (audit L3).
                Task { @MainActor in manageSharingProblem = ShareInvites.failureText(for: await ShareInvites.iCloudProblem()) }
            }
        }
    }

    /// The sky card as the share sheet's thumbnail, instead of a generic link icon.
    @MainActor private func renderPreview() -> Image? {
        let renderer = ImageRenderer(content: SkyCard(payload: prepared ?? payload, date: Date()).frame(width: 340))
        renderer.scale = 3
        return renderer.uiImage.map(Image.init(uiImage:))
    }
}

/// A sequence too long for links and iCloud (core F7): only this phone's screen or a
/// TV with AirPlay show all its phases.
struct TooLongToShareNote: View {
    var body: some View {
        Label("Too long to share: show it on this screen or a TV.", systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(Sky.roomInk)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)
    }
}

/// QR codes for in-person sharing (CoreImage, no package). Always the snapshot link,
/// never the iCloud share — see `ShareTimerSheet.snapshotURL`. Long links (a big
/// sequence) don't fit a scannable code, so the button hides.
enum QRCode {
    private static let maxBytes = 1_200

    static func fits(_ url: URL) -> Bool {
        url.absoluteString.utf8.count <= maxBytes
    }

    /// One context for the app (they're expensive), and the last image: `image(for:)`
    /// is called from `body`, which re-evaluates while the sheet is open.
    private static let context = CIContext()
    private static var lastImage: (url: URL, image: UIImage)?

    static func image(for url: URL) -> UIImage? {
        guard fits(url) else { return nil }
        if let lastImage, lastImage.url == url { return lastImage.image }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        let image = UIImage(cgImage: cgImage)
        lastImage = (url, image)
        return image
    }
}

struct CloudShareItem: Identifiable {
    let share: CKShare
    let container: CKContainer
    var id: CKRecord.ID { share.recordID }
}

/// Apple's participants screen, for someone a timer was shared with (Remove Me). The
/// owner uses People (`PeopleShareSection`) instead: this screen could turn a per-person
/// share into "anyone with the link".
struct CloudSharingView: UIViewControllerRepresentable {
    let item: CloudShareItem
    let title: String
    let onStopSharing: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(title: title, onStopSharing: onStopSharing) }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: item.share, container: item.container)
        controller.delegate = context.coordinator
        controller.availablePermissions = [.allowReadWrite, .allowReadOnly, .allowPrivate]
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let title: String
        let onStopSharing: () -> Void

        init(title: String, onStopSharing: @escaping () -> Void) {
            self.title = title
            self.onStopSharing = onStopSharing
        }

        func itemTitle(for csc: UICloudSharingController) -> String? { title }

        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            print("SharedTimer: UICloudSharingController failed to save share: \(error)")
        }

        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) {
            onStopSharing()
        }
    }
}

/// Confirmation sheet for a timer arriving via universal link while the full app is
/// already installed — its sky, then what it is, then the choice.
struct AddSharedTimerSheet: View {
    /// The end time, with its day when that isn't today: a timer ending tomorrow read
    /// as ending at a time later today (deeper audit P11). Pure.
    static func joinText(_ problem: JoinProblem) -> LocalizedStringKey {
        switch problem {
        case .waiting: "Couldn't reach iCloud. Add keeps a copy for now; it joins the shared timer when iCloud answers."
        case .signedOut: "Sign in to iCloud to join this shared timer. Add keeps a copy for now; it joins once you're signed in."
        case .gone: "This timer is no longer shared. Add keeps your own copy."
        case .alreadyYours: "This timer is already on this phone, so this link can't join it."
        case .couldNotJoin: "This shared timer couldn't be joined. Add keeps your own copy."
        }
    }

    static func endText(_ end: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(end, inSameDayAs: now)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(date: .abbreviated, time: .shortened)
    }

    /// Why its live link didn't join (yet). Each says so: one "couldn't reach iCloud"
    /// text was shown for a signed-out phone and for a share that's gone, and a dead
    /// share was silently offered as if live (deeper audit P6, P7).
    enum JoinProblem: Equatable {
        /// Offline or iCloud slow: Add keeps a copy that joins later.
        case waiting
        /// No iCloud account: it joins once the person signs in.
        case signedOut
        /// The share was stopped or deleted: Add keeps a copy, nothing more.
        case gone
        /// This phone already follows another record with this id (its own timer, or
        /// one it joined another way).
        case alreadyYours
        /// Refused for another reason: Add keeps a copy, nothing more.
        case couldNotJoin
    }

    /// A live share this phone joined from the link: who invited and with what rights
    /// (owner's pick 5, 2026-12-20: the sheet says it's an invite).
    struct Invite: Equatable {
        var ownerName: String?
        var readOnly: Bool
    }

    /// The invite this offer is, read from what the accept stored: a participant link.
    static func invite(link: CloudLink?, ownerName: String?, readOnly: Bool) -> Invite? {
        guard let link, !link.isOwner else { return nil }
        return Invite(ownerName: ownerName.flatMap { $0.isEmpty ? nil : $0 }, readOnly: readOnly)
    }

    static func inviteHeadline(_ invite: Invite) -> String {
        invite.ownerName.map { String(localized: "\($0) invited you") } ?? String(localized: "You're invited to a shared timer")
    }

    let payload: TimerPayload
    var joinProblem: JoinProblem?
    var invite: Invite? = nil
    let onAdd: (TimerPayload) -> Void
    let onDismiss: () -> Void
    /// The Not Now button itself (a swipe down calls neither): it may leave a share
    /// this offer joined (owner's pick 1A).
    var onNotNow: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            // Scrolls, with the choice pinned below: at the largest text sizes, and on
            // iPad's half sheet, Add sat below the visible edge (audit 2026-12-19, A2).
            ScrollView {
                VStack(spacing: 18) {
                    SkyCard(payload: payload, date: Date())
                        .padding(.horizontal, 20)

                    VStack(spacing: 6) {
                        if let invite {
                            Text(Self.inviteHeadline(invite))
                                .font(.headline)
                                .foregroundStyle(Sky.roomInk)
                            Label(invite.readOnly ? "View only" : "Can make changes",
                                  systemImage: invite.readOnly ? "eye" : "hand.tap")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Sky.roomInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .glassEffect(.regular, in: Capsule())
                                .accessibilityIdentifier("inviteRights")
                        } else {
                            Text(payload.recurrence != nil ? "Shared yearly countdown from a link" : payload.sequence == nil ? "Shared timer from a link" : "Shared sequence from a link")
                                .font(.subheadline)
                                .foregroundStyle(Sky.roomInk)
                        }
                        if let sequence = payload.sequence {
                            Text("Phases: \(sequence.phases.count) · Loops: \(sequence.loopCount)")
                                .font(.footnote).foregroundStyle(Sky.roomInk)
                        } else if payload.isPaused || payload.isExpired {
                            // A paused copy's end is stale and a finished one's is past: the
                            // card above says which (deeper audit P11).
                            EmptyView()
                        } else if payload.kind == .timer {
                            Text("Ends at \(Self.endText(payload.endDate))")
                                .font(.footnote)
                                .foregroundStyle(Sky.roomInk)
                        } else {
                            Text("Counting down to \(TimeFormat.targetDate(payload.endDate))")
                                .font(.footnote)
                                .foregroundStyle(Sky.roomInk)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    if let joinProblem {
                        Label(Self.joinText(joinProblem), systemImage: joinProblem == .gone ? "person.crop.circle.badge.xmark" : "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 20)
                    }
                }
                .padding(.top, 26)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    Button {
                        onAdd(payload)
                    } label: {
                        Text("Add to My Timers")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                    .padding(.horizontal, 20)

                    // A full-height target clear of the Add pill: its glass answers to
                    // touches ~24 pt outside it, and on the 13-inch iPad simulator it
                    // swallowed every tap on a footnote-sized Not Now 12 pt below.
                    Button {
                        (onNotNow ?? onDismiss)()
                    } label: {
                        Text("Not Now")
                            .frame(minWidth: 120, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .padding(.top, 4)
                }
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .background(GlassRoomBackground())
            .navigationBarTitleDisplayMode(.inline)
        }
        // iPad: full height (its half sheet is compact inside and cut the column off).
        .presentationDetents(UIDevice.current.userInterfaceIdiom == .pad ? [.large] : [.medium, .large])
    }
}

#Preview {
    ContentView()
}
