import SwiftUI
import CloudKit

/// Glass Room stage 2: the Shared tab. Timers this person shares live (an owner link
/// with a share) and ones shared with them (a participant link); a copy opened from a
/// plain link or a QR code has no link and stays in Mine only. Shared timers also stay
/// in Mine (owner, 2026-12-17).
///
/// Everything here is read from this phone (owner, 2026-12-17): who changed it last
/// from the timer's sync base (`SyncBase`, the last server record this phone agreed
/// with), who is on it from the summary People keeps (`ShareInviteMemory.summary`), and
/// the owner's name from the accept (`ownerName`). Nothing here reaches iCloud.
enum SharedRoom {
    enum Side: Equatable { case youShare, withYou }

    /// `CloudLink.isShared` decides: a participant always, an owner once a share exists.
    static func side(of link: CloudLink?) -> Side? {
        guard let link, link.isShared else { return nil }
        return link.isOwner ? .youShare : .withYou
    }

    /// The two sections, each running (and scheduled, and paused) first by end, then
    /// finished.
    static func sections(_ timers: [TimerPayload], links: [String: CloudLink], at date: Date = Date())
        -> (youShare: [TimerPayload], withYou: [TimerPayload]) {
        let ordered = timers.sorted { a, b in
            func done(_ p: TimerPayload) -> Bool { p.pausedRemaining.map { $0 <= 0 } ?? (p.endDate <= date) }
            let aDone = done(a), bDone = done(b)
            if aDone != bDone { return !aDone }
            return aDone ? a.endDate > b.endDate : a.endDate < b.endDate
        }
        return (ordered.filter { side(of: links[$0.id]) == .youShare },
                ordered.filter { side(of: links[$0.id]) == .withYou })
    }

    /// What the base record says about the last change.
    struct BaseFacts: Equatable {
        let name: String
        let action: String
        let updatedAt: Date?
        /// nil when the record carries no modifier.
        let byThisAccount: Bool?
    }

    static func facts(from record: CKRecord?) -> BaseFacts? {
        guard let record, let actor = CloudSyncController.lastActor(from: record) else { return nil }
        return BaseFacts(name: actor.name, action: actor.action, updatedAt: record["updatedAt"] as? Date,
                         byThisAccount: CloudSyncController.changedByThisAccount(record))
    }

    struct LastChange: Equatable {
        let phrase: String
        let at: Date
    }

    /// "Maya paused", only while the stored copy is the one that change made (its stamp
    /// matches within a second: CloudKit keeps milliseconds). A change made on this
    /// phone since moves the stored stamp, so someone else's name never sits on it. This
    /// account's own changes (any of its devices) aren't shown, by CloudKit's modifier.
    static func lastChange(_ facts: BaseFacts?, stored: TimerPayload) -> LastChange? {
        guard let facts, facts.byThisAccount != true, let at = facts.updatedAt, let mine = stored.updatedAt,
              abs(at.timeIntervalSince(mine)) < 1 else { return nil }
        return LastChange(phrase: CloudSyncController.attributionPhrase(name: facts.name, action: facts.action), at: at)
    }

    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    /// The line under a row's card.
    static func caption(side: Side, change: LastChange?, ownerName: String?, summary: PeopleSummary?, now: Date) -> String? {
        var parts: [String] = []
        if side == .withYou, let ownerName { parts.append(String(localized: "From \(ownerName)")) }
        if let change {
            parts.append(change.phrase)
            parts.append(relative(change.at, now: now))
        } else if side == .youShare, let summary {
            if summary.joined == 0 && summary.notOpened == 0 { return String(localized: "No one has joined yet") }
            if summary.joined > 0 { parts.append(String(localized: "Joined: \(summary.joined)")) }
            if summary.notOpened > 0 { parts.append(String(localized: "Not opened: \(summary.notOpened)")) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The Review row's text, while someone asks to join.
    static func askText(_ summary: PeopleSummary?) -> String? {
        guard let summary, summary.asking > 0 else { return nil }
        if summary.asking == 1 {
            return summary.askingNames.first.map { String(localized: "\($0) asks to join") } ?? String(localized: "Someone asks to join")
        }
        return String(localized: "Asking to join: \(summary.asking)")
    }

    /// Up to four initials for the avatar row.
    static func initials(_ names: [String]) -> [String] {
        Array(names.compactMap { $0.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } }.prefix(4))
    }

    /// What the tab reads from the App Group, loaded off the main thread.
    struct Snapshot {
        var links: [String: CloudLink] = [:]
        var facts: [String: BaseFacts] = [:]
        var memory: [String: ShareInviteMemory] = [:]
        var readOnly: Set<String> = []

        static func load(for timers: [TimerPayload]) -> Snapshot {
            var snapshot = Snapshot()
            snapshot.links = CloudLinkStore.all()
            for payload in timers where side(of: snapshot.links[payload.id]) != nil {
                snapshot.facts[payload.id] = SharedRoom.facts(from: CloudSyncController.SyncBase.load(timerID: payload.id))
                snapshot.memory[payload.id] = ShareInviteMemoryStore.get(payload.id)
                if TimerStore.isReadOnly(id: payload.id) { snapshot.readOnly.insert(payload.id) }
            }
            return snapshot
        }
    }
}

/// The Shared tab's list (G3) or, with nothing shared, its first-run screen (G4).
struct SharedRoomView<Card: View>: View {
    let timers: [TimerPayload]
    let card: (TimerPayload) -> Card
    let onReview: (TimerPayload) -> Void
    let onShareATimer: () -> Void

    @State private var snapshot = SharedRoom.Snapshot()
    @State private var loaded = false
    @State private var reloads = 0

    private var loadKey: String {
        timers.map { "\($0.id)|\($0.updatedAt?.timeIntervalSince1970 ?? 0)" }.joined(separator: ",") + "#\(reloads)"
    }

    var body: some View {
        let sections = SharedRoom.sections(timers, links: snapshot.links)
        Group {
            if !loaded {
                Color.clear
            } else if sections.youShare.isEmpty && sections.withYou.isEmpty {
                emptyState
            } else {
                List {
                    if !sections.youShare.isEmpty {
                        Section { ForEach(sections.youShare) { row($0, side: .youShare) } } header: { header("You share") }
                    }
                    if !sections.withYou.isEmpty {
                        Section { ForEach(sections.withYou) { row($0, side: .withYou) } } header: { header("Shared with you") }
                    }
                    Text("Copies opened from a plain link or a QR code are yours alone: they stay in Mine.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Sky.room)
        .task(id: loadKey) {
            let timers = timers
            snapshot = await Task.detached(priority: .userInitiated) { SharedRoom.Snapshot.load(for: timers) }.value
            loaded = true
        }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in reloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.sharingChanged)) { _ in reloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.revertedToServer)) { _ in reloads += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in reloads += 1 }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(1.4)
            .textCase(.uppercase)
            .foregroundStyle(.white.opacity(0.72))
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ payload: TimerPayload, side: SharedRoom.Side) -> some View {
        let memory = snapshot.memory[payload.id]
        let change = SharedRoom.lastChange(snapshot.facts[payload.id], stored: payload)
        let names = side == .youShare ? (memory?.summary?.joinedNames ?? []) : (memory?.ownerName.map { [$0] } ?? [])
        return VStack(alignment: .leading, spacing: 8) {
            card(payload)
                .background(NavigationLink("", value: payload.id).opacity(0))
            HStack(spacing: 8) {
                AvatarStack(initials: SharedRoom.initials(names))
                // Minute ticks: "2 min ago" moves on.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    if let caption = SharedRoom.caption(side: side, change: change, ownerName: memory?.ownerName,
                                                         summary: memory?.summary, now: context.date) {
                        Text(caption)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if side == .withYou { SharePermissionBadge(readOnly: snapshot.readOnly.contains(payload.id)).fixedSize() }
            }
            .padding(.horizontal, 6)
            if side == .youShare, let ask = SharedRoom.askText(memory?.summary) {
                HStack(spacing: 8) {
                    Image(systemName: "bell.fill").accessibilityHidden(true)
                    Text(ask).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Review") { onReview(payload) }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                        .accessibilityIdentifier("reviewRequest")
                }
                .padding(10)
                .background(Color(red: 1, green: 0.78, blue: 0.62).opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: -34) {
                    Circle().trim(from: 0, to: 0.62).stroke(Color(red: 1, green: 0.6, blue: 0.32), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .background(Circle().stroke(.white.opacity(0.16), lineWidth: 8))
                    Circle().trim(from: 0, to: 0.62).stroke(Color(red: 0.42, green: 0.62, blue: 0.8), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .background(Circle().stroke(.white.opacity(0.16), lineWidth: 8))
                }
                .frame(width: 150, height: 76)
                .accessibilityHidden(true)
                Text("One timer, many phones")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Share a timer live and everyone sees the same time. You choose who can only watch and who can pause or add time.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.78))
                Button { onShareATimer() } label: {
                    Label("Share a Timer", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: 320)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .accessibilityIdentifier("shareATimer")
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .padding(.top, 120)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Overlapping initials of the people on a share.
private struct AvatarStack: View {
    let initials: [String]

    var body: some View {
        if !initials.isEmpty {
            HStack(spacing: -8) {
                ForEach(Array(initials.enumerated()), id: \.offset) { _, letter in
                    Text(letter)
                        .font(.caption2.weight(.bold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color(white: 0.32)))
                        .overlay(Circle().stroke(Color(white: 0.08), lineWidth: 1.5))
                }
            }
            .foregroundStyle(.white)
            .accessibilityHidden(true)
        }
    }
}
