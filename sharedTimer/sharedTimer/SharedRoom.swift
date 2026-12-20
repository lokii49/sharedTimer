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
    /// A request to join this phone sent and is still waiting on (E3, owner's pick C).
    struct Waiting: Identifiable, Equatable {
        let id: String
        let label: String
        let ownerName: String?
    }

    /// Newest first: the one just asked for sits on top.
    static func waiting(_ requests: [String: ShareInvites.PendingRequests.Entry]) -> [Waiting] {
        requests.sorted { $0.value.askedAt > $1.value.askedAt }
            .map { Waiting(id: $0.key, label: $0.value.label, ownerName: $0.value.ownerName) }
    }

    /// "Waiting for Sam" when the owner's name is known.
    static func waitingTitle(_ waiting: Waiting) -> String {
        if let owner = waiting.ownerName, !owner.isEmpty { return String(localized: "Waiting for \(owner)") }
        return String(localized: "Waiting to join")
    }

    /// The note when a waiting request turns into the timer.
    static func joinedNote(label: String, ownerName: String?) -> String {
        if let owner = ownerName, !owner.isEmpty { return String(localized: "You're in: “\(label)”. \(owner) let you in.") }
        return String(localized: "You're in: “\(label)”.")
    }

    /// A timer you share shows in Mine and in Shared: each tab zooms from its own card.
    static func zoomID(_ timerID: String) -> String { "shared-" + timerID }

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

    /// The stored facts for one timer (the detail screen's people pill, G7).
    static func storedFacts(timerID: String) -> BaseFacts? {
        facts(from: CloudSyncController.SyncBase.load(timerID: timerID))
    }

    /// G7 / G8: who's on it, then who changed it last. The owner reads "You, Maya ·
    /// Maya paused 2 min ago"; someone it was shared with "Shared by Sam · Sam added".
    /// The owner's part counts like the Shared tab's caption: a joined person with no
    /// name, and invites not opened yet, read as "You" alone after sharing, which
    /// looked like the share hadn't worked (deeper audit B2).
    static func detailLine(isOwner: Bool, summary: PeopleSummary?, ownerName: String?, change: String?) -> String {
        var parts: [String] = []
        // Someone waiting on the owner leads (owner's pick, 2026-12-20): the line is a
        // button to People, where the request is answered.
        if isOwner, let summary, summary.asking > 0 {
            if summary.asking == 1, let name = summary.askingNames.first, !name.isEmpty {
                parts.append(String(localized: "\(name) asks to join"))
            } else if summary.asking == 1 {
                parts.append(String(localized: "Someone asks to join"))
            } else {
                parts.append(String(localized: "\(summary.asking) people ask to join"))
            }
        }
        if isOwner {
            let named = summary?.joinedNames ?? []
            parts.append(([String(localized: "You")] + named).formatted(.list(type: .and, width: .narrow)))
            if let summary {
                if summary.joined > named.count { parts.append(String(localized: "\(summary.joined) joined")) }
                if summary.notOpened > 0 { parts.append(String(localized: "\(summary.notOpened) invites not opened")) }
            }
        } else if let ownerName {
            parts.append(String(localized: "Shared by \(ownerName)"))
        }
        if let change { parts.append(change) }
        return parts.joined(separator: " · ")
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
            // G3's "4 joined · 1 invite not opened", through the catalog's plural variations.
            if summary.joined > 0 { parts.append(String(localized: "\(summary.joined) joined")) }
            if summary.notOpened > 0 { parts.append(String(localized: "\(summary.notOpened) invites not opened")) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The Review row's text, while someone asks to join.
    static func askText(_ summary: PeopleSummary?) -> String? {
        guard let summary, summary.asking > 0 else { return nil }
        if summary.asking == 1 {
            return summary.askingNames.first.map { String(localized: "\($0) asks to join") } ?? String(localized: "Someone asks to join")
        }
        return String(localized: "\(summary.asking) people ask to join")
    }

    /// Up to four initials for the avatar row.
    static func initials(_ names: [String]) -> [String] {
        Array(names.compactMap { $0.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } }.prefix(4))
    }

    /// The owner's avatar row: an initial per named person, then "+2" for everyone else
    /// who joined (iCloud gives no name, or there are more than fit), so a shared timer
    /// never reads as yours alone once people joined (owner's pick 5, 2026-12-20). Pure.
    static func ownerAvatars(_ summary: PeopleSummary?) -> [String] {
        guard let summary, summary.joined > 0 else { return [] }
        let shown = initials(summary.joinedNames.prefix(3).map { $0 })
        let rest = summary.joined - shown.count
        return shown + (rest > 0 ? ["+\(rest)"] : [])
    }

    /// Stored copies whose live link is still joining: an accept retry, no link yet. Pure.
    static func joining(retries: Set<String>, links: [String: CloudLink], stored: Set<String>) -> Set<String> {
        retries.filter { links[$0] == nil && stored.contains($0) }
    }

    /// What the tab reads from the App Group, loaded off the main thread.
    struct Snapshot {
        var links: [String: CloudLink] = [:]
        var facts: [String: BaseFacts] = [:]
        var memory: [String: ShareInviteMemory] = [:]
        var readOnly: Set<String> = []
        /// Copies kept while their live link waits for iCloud to join (an accept retry):
        /// Shared shows them as "Joining…" instead of nothing (owner's pick 5, 2026-12-20).
        var joining: Set<String> = []

        static func load(for timers: [TimerPayload]) -> Snapshot {
            var snapshot = Snapshot()
            snapshot.links = CloudLinkStore.all()
            snapshot.joining = SharedRoom.joining(retries: Set(CloudLinkStore.acceptRetries().keys), links: snapshot.links,
                                                  stored: Set(timers.map(\.id)))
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
/// `snapshot` is ContentView's: Mine's cards read the same facts.
struct SharedRoomView: View {
    let timers: [TimerPayload]
    let snapshot: SharedRoom.Snapshot
    let loaded: Bool
    let onReview: (TimerPayload) -> Void
    let onShareATimer: () -> Void
    let onHowInvitesWork: () -> Void
    /// iPad (G13): a tap selects the timer for the detail column instead of pushing it.
    var onOpen: ((String) -> Void)? = nil
    var selectedID: String? = nil
    /// iPhone: the namespace a pushed row zooms from, as Mine's cards do.
    var zoom: Namespace.ID? = nil
    /// Requests to join this phone is waiting on (E3).
    var waiting: [SharedRoom.Waiting] = []
    var onStopWaiting: (String) -> Void = { _ in }

    var body: some View {
        let sections = SharedRoom.sections(timers, links: snapshot.links)
        Group {
            if !loaded {
                Color.clear
            } else if sections.youShare.isEmpty && sections.withYou.isEmpty && waiting.isEmpty && joiningTimers.isEmpty {
                emptyState
            } else {
                List {
                    if !waiting.isEmpty {
                        Section { ForEach(waiting) { waitingRow($0) } } header: { header("Asked to join") }
                    }
                    if !joiningTimers.isEmpty {
                        Section { ForEach(joiningTimers) { joiningRow($0) } } header: { header("Joining") }
                    }
                    if !sections.youShare.isEmpty {
                        Section { ForEach(sections.youShare) { row($0, side: .youShare) } } header: { header("You share") }
                    }
                    if !sections.withYou.isEmpty {
                        Section { ForEach(sections.withYou) { row($0, side: .withYou) } } header: { header("Shared with you") }
                    }
                    // Owner's pick 5: the next timer to share, without going back to Mine.
                    Button { onShareATimer() } label: {
                        Label("Share Another Timer", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
                    .accessibilityIdentifier("shareAnother")
                    Text("Copies opened from a plain link or a QR code are yours alone: they stay in Mine.")
                        .font(.footnote)
                        .foregroundStyle(GlassRoom.sub)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 22, bottom: 12, trailing: 22))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(GlassRoomBackground())
    }

    private var joiningTimers: [TimerPayload] {
        timers.filter { snapshot.joining.contains($0.id) }
    }

    /// A copy whose live link waits for iCloud: it joins on its own, so no button.
    private func joiningRow(_ payload: TimerPayload) -> some View {
        JoiningRowText(label: payload.label)
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .modifier(SharedRowOpen(id: payload.id, onOpen: onOpen, selected: selectedID == payload.id, zoom: nil))
        .accessibilityIdentifier("joining-\(payload.id)")
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .glassSectionTitle()
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ payload: TimerPayload, side: SharedRoom.Side) -> some View {
        let memory = snapshot.memory[payload.id]
        let change = SharedRoom.lastChange(snapshot.facts[payload.id], stored: payload)
        let avatars = side == .youShare ? SharedRoom.ownerAvatars(memory?.summary) : SharedRoom.initials(memory?.ownerName.map { [$0] } ?? [])
        let badge: String? = side == .withYou
            ? (snapshot.readOnly.contains(payload.id) ? String(localized: "View only") : String(localized: "Can change"))
            : nil
        return LiveGlassCard(payload: payload, change: nil, badge: badge, people: avatars,
                             caption: { date in
                                 SharedRoom.caption(side: side, change: change, ownerName: memory?.ownerName, summary: memory?.summary, now: date)
                             }) {
            if side == .youShare, let ask = SharedRoom.askText(memory?.summary) {
                AskRow(text: ask) { reviewButton(payload) }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GlassRoom.peach.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .modifier(SharedRowOpen(id: payload.id, onOpen: onOpen, selected: selectedID == payload.id, zoom: zoom))
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
    }

    private func waitingRow(_ waiting: SharedRoom.Waiting) -> some View {
        AskRow(text: SharedRoom.waitingTitle(waiting) + " · " + waiting.label, icon: "hourglass") {
            // Solid, as Review: no glass on the row's glass.
            Button("Stop Waiting") { onStopWaiting(waiting.id) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(GlassRoom.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Capsule().fill(.white))
                .buttonStyle(.plain)
                .accessibilityIdentifier("stopWaiting-\(waiting.id)")
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("waiting-\(waiting.id)")
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
    }

    /// Icon beside the text; above it at accessibility sizes, where a Label's icon
    /// pushed the second line in under it.
    private struct JoiningRowText: View {
        let label: String
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            let icon = Image(systemName: "arrow.triangle.2.circlepath.icloud").font(.subheadline)
            let text = VStack(alignment: .leading, spacing: 2) {
                Text("Joining “\(label)”…").font(.subheadline.weight(.semibold))
                Text("It joins once this phone is online and signed in to iCloud. Until then it's your own copy, in Mine.")
                    .font(.footnote)
                    .foregroundStyle(GlassRoom.sub)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { icon; text }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) { icon; text }
            }
        }
    }

    /// Side by side; stacked at accessibility sizes, where "Review" broke mid-word.
    private struct AskRow<Action: View>: View {
        let text: String
        var icon = "bell"
        @ViewBuilder var action: () -> Action
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            let label = Label { Text(text).frame(maxWidth: .infinity, alignment: .leading) } icon: { Image(systemName: icon) }
                .font(.subheadline)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { label; action() }
            } else {
                HStack(spacing: 8) { label; action() }
            }
        }
    }

    private func reviewButton(_ payload: TimerPayload) -> some View {
        Button("Review") { onReview(payload) }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(GlassRoom.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Capsule().fill(.white))
            .buttonStyle(.plain)
            .accessibilityIdentifier("reviewRequest-\(payload.id)")
    }

    /// G4.
    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZStack {
                    ring(GlassRoom.ember).offset(x: -23)
                    ring(GlassRoom.dusk).offset(x: 23)
                }
                .frame(width: 150, height: 96)
                .accessibilityHidden(true)
                Text("One timer, many phones")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Share a timer live and everyone sees the same time. You choose who can only watch and who can pause or add time.")
                    .font(.body)
                    .foregroundStyle(GlassRoom.sub)
                Button { onShareATimer() } label: {
                    Label("Share a Timer", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundStyle(GlassRoom.ink)
                        .padding(.horizontal, 22)
                        .frame(minHeight: 52)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shareATimer")
                Button("How invites work") { onHowInvitesWork() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 1, green: 0.83, blue: 0.69))
                    .padding(12)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.top, 110)
            .frame(maxWidth: .infinity)
        }
    }

    private func ring(_ color: Color) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: 8)
            Circle().trim(from: 0, to: 0.63).stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: 76, height: 76)
    }
}

/// G4's "How invites work": what People already says, in one place.
struct HowInvitesWorkSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    point("person.badge.plus", "Each invite link is for one person. You choose whether they can only watch or can also pause and add time.")
                    point("hand.raised", "Anyone else who gets the link asks you to join, and you choose what they can do.")
                    point("arrow.triangle.2.circlepath", "Everyone on a timer sees the same time. A pause or extra time reaches everyone.")
                    point("doc.on.doc", "Copy and QR send a copy, not the live timer: whoever opens it gets their own.")
                }
                .padding(20)
            }
            .background(GlassRoomBackground())
            .navigationTitle(Text("How invites work"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(GlassRoom.peach).frame(width: 28).accessibilityHidden(true)
            Text(text).font(.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// G4's "Share a Timer": pick one of this person's running timers, then People.
struct PickTimerToShareSheet: View {
    let timers: [TimerPayload]
    let onPick: (TimerPayload) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if timers.isEmpty {
                    ContentUnavailableView("No running timers", systemImage: "timer",
                                           description: Text("Start a timer, then share it from here or from its screen."))
                } else {
                    List(timers) { payload in
                        Button { dismiss(); onPick(payload) } label: { LiveGlassCard(payload: payload) }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(GlassRoomBackground())
            .navigationTitle(Text("Share a Timer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

/// How a Shared row opens: pushed on iPhone, selected for the detail column on iPad
/// (outlined while shown, as Mine's cards are).
private struct SharedRowOpen: ViewModifier {
    let id: String
    let onOpen: ((String) -> Void)?
    let selected: Bool
    let zoom: Namespace.ID?

    func body(content: Content) -> some View {
        if let onOpen {
            content
                .contentShape(Rectangle())
                .onTapGesture { onOpen(id) }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
        } else if let zoom {
            content
                .matchedTransitionSource(id: SharedRoom.zoomID(id), in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) }
                .background(NavigationLink("", value: id).opacity(0))
        } else {
            content.background(NavigationLink("", value: id).opacity(0))
        }
    }
}
