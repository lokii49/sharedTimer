//
//  ShareSheets.swift
//  sharedTimer
//

import SwiftUI
import UIKit
import CloudKit
import CoreImage.CIFilterBuiltins

/// Sheet shown from a row's context-menu Share action. `ShareLink` inside `.contextMenu`
/// is unreliable, so this presents the timer's sky with the real `ShareLink` on it.
struct ShareTimerSheet: View {
    let payload: TimerPayload
    @Environment(\.dismiss) private var dismiss
    @State private var preparedURL: URL?
    /// The copy the link was built from: the newest stored one when the sheet prepared
    /// it. The text and thumbnail used the copy the sheet opened with, so a rename or
    /// pause meanwhile sent words that didn't match the link.
    @State private var prepared: TimerPayload?
    /// The same timer without its iCloud share: view-only, so a QR code shown across a
    /// room (or photographed) can't be used to pause or extend the timer for everyone.
    @State private var snapshotURL: URL?
    /// Whether the link carries a CloudKit share (stays in sync) or is a snapshot.
    @State private var isLive = false
    @State private var previewImage: Image?
    @State private var showingQR = false
    @State private var cloudShare: CloudShareItem?
    @State private var loadingShare = false
    /// Who can change it, as iCloud last confirmed it (nil: not known — no live link, or a
    /// share set up by invitation only). The picker only shows once it's known.
    @State private var access: CloudSyncController.ShareAccess?
    /// The picker's selection. Differs from `access` while a change runs or after it failed.
    @State private var choice: CloudSyncController.ShareAccess = .canChange
    @State private var changingAccess = false
    @State private var accessChangeFailed = false
    /// Only the owner (or a timer not shared yet) decides who can change it.
    @State private var canChooseAccess = false
    /// A live link from the cache whose permission iCloud couldn't confirm (a share made
    /// view only elsewhere carries no mark): offered without a picker or QR code, and
    /// without saying who can change it. iCloud still enforces whatever the share says.
    @State private var accessUnknown = false
    @ObservedObject private var sharePlay = SharePlayController.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    SkyCard(payload: payload, date: Date())
                        .padding(.horizontal, 20)

                    // D11 · B: only during a FaceTime call, never for a view-only share —
                    // nor one already shared live through iCloud: its owner's device
                    // ignores changes arriving from the call (CloudKit is authoritative
                    // there), so a call member's Pause would only pause their own copy.
                    if sharePlay.isEligible && !TimerStore.isReadOnly(id: payload.id)
                        && CloudLinkStore.get(timerID: payload.id)?.isShared != true {
                        Button {
                            Task { await sharePlay.start(payload) }
                        } label: {
                            Label(sharePlay.sharedTimerID == payload.id ? "Shared with the Call" : "Start SharePlay", systemImage: "shareplay")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassPill)
                        .disabled(sharePlay.sharedTimerID == payload.id)
                        .padding(.horizontal, 20)
                    }

                    if isLive && canChooseAccess && access != nil {
                        accessPicker
                    }

                    if accessChangeFailed {
                        accessFailure
                    } else if changingAccess {
                        ProgressView()
                            .padding(.vertical, 8)
                    } else if let preparedURL {
                        Label(isLive ? (accessUnknown ? "Live link · couldn't check who can change it"
                                        : access == .viewOnly ? "Live link · only you can change it"
                                        : !canChooseAccess && TimerStore.isReadOnly(id: payload.id) ? "Live link · view only"
                                        : "Live link · changes sync for everyone") : "Snapshot · won't update after sending",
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
                            if access != .viewOnly, !accessUnknown, let snapshotURL, QRCode.fits(snapshotURL) {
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

                        if access == .viewOnly {
                            Text("A QR code is always a copy anyone can change, so it's off for view only.")
                                .font(.footnote)
                                .foregroundStyle(Sky.roomInk)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }

                        if showingQR, access != .viewOnly, !accessUnknown, let snapshotURL, let image = QRCode.image(for: snapshotURL) {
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
                .padding(.top, 26)
                .padding(.bottom, 20)
            }
            .background(Sky.room)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(item: $cloudShare, onDismiss: {
            // Manage Sharing can switch "view only" itself: show what the share has now.
            if isLive { Task { await prepare() } }
        }) { item in
            CloudSharingView(item: item, title: payload.label) {
                CloudSyncController.didStopSharing(timerID: payload.id)
                isLive = false
                access = nil
                accessUnknown = false
                // Snapshot only: re-preparing a live link here silently created a fresh
                // read-write share right after the person stopped sharing.
                Task { await prepare(live: false) }
            }
            .ignoresSafeArea()
        }
        .task {
            // Start the CloudKit share first: the 3× render below blocks the main actor
            // for a moment, and used to delay the share request by that much.
            let preparing = Task { await prepare() }
            await Task.yield()
            previewImage = renderPreview()
            await preparing.value
            if let prepared, prepared.label != payload.label || prepared.isPaused != payload.isPaused || prepared.endDate != payload.endDate {
                previewImage = renderPreview()
            }
        }
    }

    /// `requested` nil only reads the share (creating a "can make changes" one for a timer
    /// not shared yet); never changes an existing share's permission.
    private func prepare(live: Bool = true, access requested: CloudSyncController.ShareAccess? = nil) async {
        let current = (TimerStore.loadAll().first { $0.id == payload.id } ?? payload).advancedSequence()
        let link = CloudLinkStore.get(timerID: payload.id)
        canChooseAccess = link == nil || link?.isOwner == true
        guard canChooseAccess else {
            // Someone else's timer: no choice to make, so the old instant path (cached
            // link first); the label comes from this phone's permission.
            let shareURL: URL? = live ? await withCheckedContinuation { continuation in
                CloudSyncController.createShare(for: current) { continuation.resume(returning: $0) }
            } : nil
            access = nil
            isLive = shareURL != nil
            prepared = current
            snapshotURL = current.url()
            preparedURL = current.url(liveShare: shareURL)
            return
        }
        let share: CloudSyncController.PreparedShare? = live ? await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: current, access: requested) { continuation.resume(returning: $0) }
        } : nil
        // A failed change keeps the last confirmed link: the failure card shows instead.
        if requested != nil && share == nil { return }
        // Couldn't reach iCloud for a share last confirmed view only: never fall back to a
        // copy anyone can change without saying so.
        if live, requested == nil, share == nil, CloudLinkStore.isShareViewOnly(timerID: payload.id) {
            prepared = current
            snapshotURL = current.url()
            choice = .viewOnly
            accessChangeFailed = true
            return
        }
        if live, requested == nil, share == nil, link?.isShared == true, let cached = CloudLinkStore.shareURL(timerID: payload.id) {
            access = nil
            accessUnknown = true
            isLive = true
            prepared = current
            snapshotURL = current.url()
            preparedURL = current.url(liveShare: cached)
            return
        }
        accessUnknown = false
        let shareURL = share?.url
        access = share?.access
        if let confirmed = share?.access { choice = confirmed }
        isLive = shareURL != nil
        prepared = current
        snapshotURL = current.url()
        // `url(liveShare:)` keeps `url()`'s encoding (re-setting `queryItems` turned a
        // label's `%2B` back into `+`, a space on the web page).
        preparedURL = current.url(liveShare: shareURL)
    }

    private var accessPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who can change it")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(Sky.roomInk)
            Picker("Who can change it", selection: $choice) {
                Text("Can make changes").tag(CloudSyncController.ShareAccess.canChange)
                Text("View only").tag(CloudSyncController.ShareAccess.viewOnly)
            }
            .pickerStyle(.segmented)
            .disabled(changingAccess)
            Text(choice == .viewOnly
                 ? "They see it count down. Only you can pause, add time or edit. It rings for them only if they have Timer and allow alerts."
                 : "Anyone who opens the link can pause, add time or edit, and everyone sees the change.")
                .font(.footnote)
                .foregroundStyle(Sky.roomInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .onChange(of: choice) { _, newValue in
            guard !changingAccess else { return }
            if newValue != access {
                Task { await changeAccess(to: newValue) }
            } else if accessChangeFailed {
                // Back to what iCloud last confirmed — but a timed-out change may still
                // have landed, so read the share again before offering its link.
                Task {
                    changingAccess = true
                    accessChangeFailed = false
                    await prepare()
                    changingAccess = false
                }
            }
        }
    }

    /// The share link only comes back once iCloud confirms the new permission, so a link
    /// is never sent with a label it doesn't match.
    private func changeAccess(to wanted: CloudSyncController.ShareAccess) async {
        changingAccess = true
        accessChangeFailed = false
        await prepare(access: wanted)
        changingAccess = false
        accessChangeFailed = access != wanted
    }

    private var accessFailure: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Label(choice == .viewOnly ? "Couldn't make a view-only link" : "Couldn't change who can make changes",
                      systemImage: "icloud.slash")
                    .font(.headline)
                Text("iCloud didn't answer. Without it, Timer can only send a copy, and whoever gets a copy can change their own version.")
                    .font(.subheadline)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .combine)

            Button {
                Task { await changeAccess(to: choice) }
            } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)

            if let snapshotURL {
                ShareLink(item: snapshotURL,
                          subject: Text((prepared ?? payload).label),
                          message: Text((prepared ?? payload).shareMessage),
                          preview: SharePreview((prepared ?? payload).label, image: previewImage ?? Image(systemName: "timer"))) {
                    Text("Send a Copy Anyway").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
            }
        }
        .padding(.horizontal, 20)
    }

    private func manageSharing() {
        loadingShare = true
        CloudSyncController.fetchShare(for: payload) { result in
            loadingShare = false
            if let (share, container) = result { cloudShare = CloudShareItem(share: share, container: container) }
        }
    }

    /// The sky card as the share sheet's thumbnail, instead of a generic link icon.
    @MainActor private func renderPreview() -> Image? {
        let renderer = ImageRenderer(content: SkyCard(payload: prepared ?? payload, date: Date()).frame(width: 340))
        renderer.scale = 3
        return renderer.uiImage.map(Image.init(uiImage:))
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

/// Apple's participants screen: see who has the timer, remove someone, or stop sharing.
struct CloudSharingView: UIViewControllerRepresentable {
    let item: CloudShareItem
    let title: String
    let onStopSharing: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(title: title, onStopSharing: onStopSharing) }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: item.share, container: item.container)
        controller.delegate = context.coordinator
        controller.availablePermissions = [.allowReadWrite, .allowReadOnly, .allowPublic]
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
    let payload: TimerPayload
    let onAdd: (TimerPayload) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                SkyCard(payload: payload, date: Date())
                    .padding(.horizontal, 20)

                VStack(spacing: 6) {
                    Text(payload.recurrence != nil ? "Shared yearly countdown from a link" : payload.sequence == nil ? "Shared timer from a link" : "Shared sequence from a link")
                        .font(.subheadline)
                        .foregroundStyle(Sky.roomInk)
                    if let sequence = payload.sequence {
                        Text("Phases: \(sequence.phases.count) · Loops: \(sequence.loopCount)")
                            .font(.footnote).foregroundStyle(Sky.roomInk)
                    } else if payload.kind == .timer {
                        Text("Ends at \(payload.endDate.formatted(date: .omitted, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(Sky.roomInk)
                    } else {
                        Text("Counting down to \(TimeFormat.targetDate(payload.endDate))")
                            .font(.footnote)
                            .foregroundStyle(Sky.roomInk)
                    }
                }

                Spacer()

                Button {
                    onAdd(payload)
                } label: {
                    Text("Add to My Timers")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                .padding(.horizontal, 20)

                Button("Not Now") {
                    onDismiss()
                }
                .font(.footnote)
                .foregroundStyle(Sky.roomInk)
                .padding(.bottom, 16)
            }
            .padding(.top, 26)
            .background(Sky.room)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

#Preview {
    ContentView()
}
