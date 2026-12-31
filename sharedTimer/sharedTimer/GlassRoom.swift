import SwiftUI
import UIKit

// Glass Room's app-only pieces; the colors, the room and the ring are in
// Shared/GlassRoomCore.swift (shared with the widget).

// MARK: - Glass

/// `GLASS`: a dark tinted pane over a blur, a hairline border and a top highlight.
struct GlassPane: ViewModifier {
    var radius: CGFloat = 24
    var light = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(light ? Color.white.opacity(0.14) : Color(red: 0.086, green: 0.071, blue: 0.125).opacity(0.52)))
                    .overlay(shape.strokeBorder(Color.white.opacity(light ? 0.28 : 0.20), lineWidth: 1))
                    .overlay(alignment: .top) {
                        shape.strokeBorder(LinearGradient(colors: [.white.opacity(light ? 0.3 : 0.22), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(light ? 0 : 0.25), radius: 12, y: 8)
            }
    }
}

extension View {
    func glassPane(radius: CGFloat = 24, light: Bool = false) -> some View {
        modifier(GlassPane(radius: radius, light: light))
    }

    /// Section titles: 12 pt semibold, tracked, upper case.
    func glassSectionTitle() -> some View {
        font(.caption.weight(.semibold))
            .tracking(1.4)
            .textCase(.uppercase)
            .foregroundStyle(GlassRoom.sectionInk)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Overlapping initials (`avatars` in the boards).
struct GlassAvatars: View {
    let initials: [String]
    var size: CGFloat = 26

    var body: some View {
        if !initials.isEmpty {
            HStack(spacing: -8) {
                ForEach(Array(initials.enumerated()), id: \.offset) { index, letter in
                    Text(letter)
                        .font(.system(size: size * 12 / 26, weight: .bold))
                        // "+12" (the people beyond the initials) fits the circle.
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 2)
                        .foregroundStyle(GlassRoom.ink)
                        .frame(width: size, height: size)
                        .background(Circle().fill(GlassRoom.avatarColors[index % GlassRoom.avatarColors.count]))
                        .overlay(Circle().stroke(GlassRoom.ink, lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// The small text button under a sheet's glass pill (Not Now, Stop Waiting): a 44 pt
/// target kept clear of the pill. Interactive glass takes touches ~24 pt outside its
/// edges, and a footnote-sized button 12 pt below one never got a tap (13-inch iPad
/// simulator, 2026-12-24).
struct FootnoteTarget<Label: View>: View {
    @ViewBuilder var label: Label

    var body: some View {
        label
            .frame(minWidth: 120, minHeight: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - Card

/// A timer as the boards draw it (`card` / `scard`): ring, name, a line or two about
/// it, the time on the right. At accessibility sizes it stacks (G6): ring and name,
/// then the digits on their own line, then the line under them.
struct GlassCard<Below: View>: View {
    let title: String
    let symbol: String
    let ringColor: Color
    let fraction: Double
    /// The time on the right: digits, a date, "12 days".
    let time: String
    var timeColor: Color = .white
    /// Smaller for words and dates (the boards use 18–20 pt there, 28 for digits).
    var timeIsDigits = true
    var subtitle: String?
    /// Shown instead of `subtitle` when that doesn't fit on one line (CardText).
    var twoLineSubtitle: String? = nil
    var shared = false
    var tags: [String] = []
    /// "View only" / "Can make changes", beside the name (G3).
    var badge: String?
    /// Initials under the name (G3).
    var people: [String] = []
    var photo: UIImage?
    /// The card speaks as one element (SkyCard's words); `below` stays separate.
    var speech: (label: String, value: String)?
    @ViewBuilder var below: () -> Below

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    spoken(VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            GlassRing(color: ringColor, fraction: fraction, symbol: symbol, size: 40)
                            // G6's sizes: name 28, digits 58, line 22, already larger
                            // than the default sizes, so they don't grow further.
                            titleText.font(.system(size: 28, weight: .semibold)).lineLimit(3)
                        }
                        if !people.isEmpty { GlassAvatars(initials: people) }
                        Text(time)
                            // G6: 58 pt at every accessibility size.
                            .font(.system(size: timeIsDigits ? 58 : 34, weight: .light))
                            .monospacedDigit()
                            .foregroundStyle(timeColor)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 22))
                                .foregroundStyle(GlassRoom.sub)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading))
                    below()
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    spoken(HStack(spacing: 12) {
                        GlassRing(color: ringColor, fraction: fraction, symbol: symbol)
                        VStack(alignment: .leading, spacing: 3) {
                            titleText.font(.body.weight(.semibold)).lineLimit(1)
                            if !people.isEmpty { GlassAvatars(initials: people).padding(.vertical, 2) }
                            subtitleText
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(time)
                            .font(.system(size: timeIsDigits ? 28 : 19, weight: timeIsDigits ? .light : .regular))
                            .monospacedDigit()
                            .foregroundStyle(timeColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .layoutPriority(1)
                    })
                    below()
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { photoLayer }
        .modifier(CardSurface(real: GlassRoom.realGlassCards))
    }

    @ViewBuilder private func spoken<V: View>(_ content: V) -> some View {
        if let speech {
            content
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(speech.label)
                .accessibilityValue(speech.value)
                .accessibilityAddTraits(.isButton)
        } else {
            content
        }
    }

    private var titleText: some View {
        HStack(spacing: 6) {
            Text(title)
            if shared {
                Image(systemName: "person.2.fill")
                    .font(.footnote)
                    .foregroundStyle(GlassRoom.sub)
                    .accessibilityHidden(true)
                    // Small marks beside the name: at the largest sizes they crowded it out.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            if let badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.18), in: Capsule())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            ForEach(tags.prefix(2), id: \.self) { name in
                Text(name)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.18), in: Capsule())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
    }

    @ViewBuilder private var subtitleText: some View {
        if let subtitle {
            if let twoLineSubtitle {
                ViewThatFits(in: .horizontal) {
                    subtitleLine(subtitle).lineLimit(1)
                    subtitleLine(twoLineSubtitle).lineLimit(2)
                    subtitleLine(twoLineSubtitle).lineLimit(3)
                }
            } else {
                subtitleLine(subtitle).lineLimit(2)
            }
        }
    }

    private func subtitleLine(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(GlassRoom.sub)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Owner's pick (2026-12-17): the photo fills the card, darkened, under the glass.
    @ViewBuilder private var photoLayer: some View {
        if let photo {
            GeometryReader { geo in
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
            .overlay(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityHidden(true)
        }
    }
}

extension GlassCard where Below == EmptyView {
    init(title: String, symbol: String, ringColor: Color, fraction: Double, time: String, timeColor: Color = .white,
         timeIsDigits: Bool = true, subtitle: String? = nil, shared: Bool = false, tags: [String] = [], badge: String? = nil,
         people: [String] = [], photo: UIImage? = nil, speech: (label: String, value: String)? = nil) {
        self.init(title: title, symbol: symbol, ringColor: ringColor, fraction: fraction, time: time, timeColor: timeColor,
                  timeIsDigits: timeIsDigits, subtitle: subtitle, shared: shared, tags: tags, badge: badge, people: people,
                  photo: photo, speech: speech, below: { EmptyView() })
    }
}

// MARK: - A timer's card

extension GlassRoom {
    /// What a timer's card says, pure (`GlassRoomTests`).
    struct CardText: Equatable {
        var time: String
        var timeIsDigits = true
        var overtime = false
        var subtitle: String?
        /// A sequence's line broken in two at the phase ("Ends 16:12" / "Phase 1 of 2 ·
        /// Loop 2 of 4"), shown when the full line doesn't fit on one line (owner's pick B,
        /// 2026-12-22): it never wraps inside "Loop 2 of 4" and keeps the end time.
        var twoLineSubtitle: String?
    }

    static func cardText(for payload: TimerPayload, at date: Date, acknowledged: Bool, change: String? = nil) -> CardText {
        var parts: [String] = []
        var text: CardText
        if payload.isPending(at: date), let start = payload.scheduledStartDate {
            text = CardText(time: Sky.pendingStartText(for: start, at: date), timeIsDigits: false)
            if let sequence = payload.sequence { parts.append(Sky.pendingSequenceCaption(sequence)) }
            parts.append(sentence(Sky.endText(for: payload, at: date)))
        } else {
            if let over = Sky.overtimeText(for: payload, at: date, acknowledged: acknowledged) {
                text = CardText(time: over, overtime: true)
            } else {
                text = CardText(time: TimeFormat.display(payload.remaining > 0 ? payload.remaining : payload.duration))
            }
            if payload.isPaused {
                // G1: "Paused · 18 min left".
                parts.append(String(localized: "Paused"))
                if let left = payload.pausedRemaining, left >= 1 {
                    // Whole seconds down, as the digits beside it (`TimeFormat.remaining`).
                    let amount = Duration.seconds(left.rounded(.down)).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
                    parts.append(String(localized: "\(amount) left"))
                }
            } else {
                parts.append(sentence(Sky.endText(for: payload, at: date)))
            }
            if let caption = payload.sequenceCaption {
                let rest = ([caption] + (change.map { [$0] } ?? [])).joined(separator: " · ")
                text.twoLineSubtitle = parts.isEmpty ? nil : parts.joined(separator: " · ") + "\n" + rest
                parts.append(caption)
            }
        }
        if let change { parts.append(change) }
        text.subtitle = parts.joined(separator: " · ")
        return text
    }

}

// MARK: - Mine's status line

extension GlassRoom {
    /// The line under Mine's title (in-app header D, owner's pick 2026-12-21):
    /// "5 running · Pasta ends 3:44 PM". Pure (`GlassRoomTests`).
    struct StatusLine {
        /// Running now: not paused, not waiting for a scheduled start, not ended.
        var running: Int
        /// The running timer that ends soonest.
        var next: TimerPayload
    }

    /// Counts the timers the list shows (with a tag filter on, only those: owner's
    /// "Go with 1"). Nil when none is running (all paused, scheduled or finished):
    /// the line is hidden then. Days Since and the stopwatch aren't timers, so they
    /// never count.
    static func statusLine(for shown: [TimerPayload], at date: Date) -> StatusLine? {
        let running = shown.filter { !$0.isPaused && !$0.isPending(at: date) && $0.endDate > date }
        guard let next = running.min(by: { ($0.endDate, $0.id) < ($1.endDate, $1.id) }) else { return nil }
        return StatusLine(running: running.count, next: next)
    }

    /// "Pasta ends 3:44 PM"; a countdown says its day instead ("Trip to Goa · 22 Jan
    /// 2027"), as its card does.
    static func statusNext(_ payload: TimerPayload) -> String {
        if payload.kind == .countdown {
            return String(localized: "\(payload.label) · \(TimeFormat.dateDisplay(payload.endDate))", comment: "Mine's status line: a countdown's name and day")
        }
        return String(localized: "\(payload.label) ends \(payload.endDate.formatted(date: .omitted, time: .shortened))", comment: "Mine's status line: the soonest timer's name and end time")
    }
}

extension GlassRoom {
    /// The status line as one Text (nil when nothing runs).
    static func statusText(for shown: [TimerPayload], at date: Date) -> Text? {
        guard let line = statusLine(for: shown, at: date) else { return nil }
        let lead = String(localized: "\(line.running) running", comment: "Mine's status line: how many timers are running")
        let next = statusNext(line.next)
        // One Text, so a right-to-left language keeps the order its catalog gives.
        return Text("\(Text(lead).foregroundStyle(GlassRoom.sectionInk)) · \(Text(next).foregroundStyle(GlassRoom.ember).fontWeight(.semibold))")
    }
}

/// Mine's status line, ticking each second so the count drops as a timer ends.
struct MineStatusLine: View {
    let shown: [TimerPayload]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let text = GlassRoom.statusText(for: shown, at: context.date) {
                text
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("mineStatusLine")
            }
        }
    }
}

/// A timer's Glass Room card, ticking on its own (each second while it counts, each
/// minute while paused or done).
struct LiveGlassCard<Below: View>: View {
    let payload: TimerPayload
    var tags: [String] = []
    var shared = false
    /// "Maya paused 2 min ago", when someone else made the stored copy's last change.
    var change: SharedRoom.LastChange?
    var badge: String?
    var people: [String] = []
    /// The Shared tab's line in place of "Ends 7:42 PM" (G3).
    var caption: ((Date) -> String?)?
    @ViewBuilder var below: () -> Below

    var body: some View {
        TimelineView(.periodic(from: .now, by: payload.isPaused || (payload.isFinished && payload.overtime() == nil) ? 60 : 1)) { context in
            let date = context.date
            let changeText = change.map { "\($0.phrase) \(SharedRoom.relative($0.at, now: date))" }
            let acknowledged = payload.overtime(at: date) != nil && TimerStore.isFinishAcknowledged(id: payload.id)
            let text = GlassRoom.cardText(for: payload, at: date, acknowledged: acknowledged, change: changeText)
            let captionText = caption.map { $0(date) } ?? nil
            // The card speaks as one element: its rights badge and the Shared tab's line
            // (who's on it, who changed it) go in the value, or VoiceOver never hears them.
            let spokenValue = ([SkyCard.accessibilityStatus(for: payload, remaining: payload.remaining, pending: payload.isPending(at: date)),
                                badge, captionText ?? changeText].compactMap { $0 }).joined(separator: ", ")
            GlassCard(title: payload.label, symbol: GlassRoom.symbol(for: payload),
                      ringColor: GlassRoom.ringColor(for: payload, at: date), fraction: GlassRoom.fraction(for: payload, at: date),
                      time: text.time, timeColor: text.overtime ? Sky.overtimeInk : .white, timeIsDigits: text.timeIsDigits,
                      subtitle: captionText ?? text.subtitle, twoLineSubtitle: captionText == nil ? text.twoLineSubtitle : nil, shared: shared, tags: tags, badge: badge, people: people,
                      photo: TimerPhotos.image(for: payload.id),
                      speech: (SkyCard.accessibilityTitle(for: payload, at: date, tags: tags), spokenValue),
                      below: below)
        }
    }
}

/// A card's glass: the painted pane, or real Liquid Glass (`GlassRoom.realGlassCardsKey`).
/// The photo layer sits above either, as it did on the pane.
private struct CardSurface: ViewModifier {
    let real: Bool

    func body(content: Content) -> some View {
        if real {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            content.glassPane()
        }
    }
}

extension GlassRoom {
    static let realGlassCardsKey = "realGlassCards"
    /// Real Liquid Glass behind Mine's and Shared's cards (owner, 2026-12-18), not the
    /// painted pane: on the 14 Pro it scrolled with fewer hitches (0–3 vs 15–22 per five
    /// fast scrolls of 21 cards) at the same idle CPU; the pane's per-card shadow was the
    /// cost. `-realGlassCards NO` brings the pane back for a launch (comparisons). Read once.
    /// (`bool(forKey:)`, not `as? Bool`: a launch argument arrives as the string "NO".)
    static let realGlassCards = UserDefaults.standard.object(forKey: realGlassCardsKey) == nil
        || UserDefaults.standard.bool(forKey: realGlassCardsKey)
}

#if DEBUG || GLASS_BENCH
/// `-GlassBench <n>`: n Mine cards made up in memory (never stored, armed or synced),
/// ticking each second in Mine's own List, to measure painted against real glass on a
/// device (`-realGlassCards NO` for the painted pane). DEBUG, or a Release build with `GLASS_BENCH` for the
/// measurement.
struct GlassBenchView: View {
    let count: Int
    private let start = Date()

    private var payloads: [TimerPayload] {
        (0..<count).map { i in
            let minutes = Double(5 + i * 7)
            var p = TimerPayload(id: "bench-\(i)", label: ["Pasta", "Laundry", "Focus", "Tea", "Bread proof"][i % 5] + " \(i + 1)",
                                 endDate: start.addingTimeInterval(minutes * 60), duration: minutes * 60 + 120, kind: i % 4 == 3 ? .countdown : .timer)
            if i % 6 == 5 { p = p.paused(at: start) }
            return p
        }
    }

    private static let photo: UIImage = {
        let size = CGSize(width: 600, height: 300)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor, UIColor.systemTeal.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
    }()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        GlassCard(title: "Photo card", symbol: "timer", ringColor: GlassRoom.ember,
                                  fraction: 0.6, time: Duration.seconds(Int(start.addingTimeInterval(900).timeIntervalSince(context.date))).formatted(.time(pattern: .minuteSecond)),
                                  subtitle: "Ends soon", photo: Self.photo, below: { EmptyView() })
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    ForEach(payloads) { payload in
                        LiveGlassCard(payload: payload)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                } header: {
                    Text("Active").glassSectionTitle()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("glassBench")
            .background(GlassRoomBackground())
            .navigationTitle(GlassRoom.realGlassCards ? "Real glass" : "Painted")
        }
    }
}
#endif

extension LiveGlassCard where Below == EmptyView {
    init(payload: TimerPayload, tags: [String] = [], shared: Bool = false, change: SharedRoom.LastChange? = nil) {
        self.init(payload: payload, tags: tags, shared: shared, change: change, below: { EmptyView() })
    }
}

// MARK: - Tab bar

/// G2: the New panel. Four big choices (Celebration joins when it's built, stage 9),
/// then three small ones. Laid over the dimmed screen, just above the tab bar.
/// One big choice on real glass: a tinted icon, its name and a line under it. The New
/// panel's rows, and the empty Mine tab's (with their own identifiers).
struct GlassChoiceRow: View {
    let item: GlassNewMenu.Item
    var identifier: String?

    var body: some View {
        Button(action: item.action) {
            HStack(spacing: 14) {
                Image(systemName: item.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(GlassRoom.emberInk)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(item.tint))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.body.weight(.semibold))
                    if let detail = item.detail {
                        Text(detail).font(.footnote).foregroundStyle(GlassRoom.sub)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 66)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier ?? item.id)
    }
}

struct GlassNewMenu: View {
    struct Item: Identifiable {
        let id: String
        let title: LocalizedStringKey
        var detail: LocalizedStringKey?
        let symbol: String
        var tint = GlassRoom.ember
        let action: () -> Void
    }

    let big: [Item]
    let small: [Item]
    /// 1.0.18's typing bar, above the choices (nil: the choices alone).
    var header: AnyView? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: String?

    var body: some View {
        VStack(spacing: 10) {
            // Outside ViewThatFits: the keyboard shrinks the room, and a field rebuilt in
            // the other branch would lose focus and close the keyboard again.
            if let header {
                header.padding(.horizontal, 16)
                Text("Or pick")
                    .glassSectionTitle()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            // At its ideal height, or the glass container reports a flexible one and always
            // "fits": at accessibility sizes and in landscape the tiles went under the tab bar.
            ViewThatFits(in: .vertical) {
                panel.fixedSize(horizontal: false, vertical: true)
                ScrollView { panel.padding(.vertical, 8) }
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityIdentifier("newPanelScroll")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        // Modal for VoiceOver as a whole, the typing bar included (on the choices alone it
        // left the field out of reach).
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear { focused = big.first?.id }
    }

    // Each choice is its own piece of Liquid Glass, grouped in one container so they
    // render and respond together (no glass laid on glass).
    private var panel: some View {
        GlassEffectContainer(spacing: 10) {
        VStack(spacing: 10) {
            ForEach(big) { item in
                GlassChoiceRow(item: item)
                    .accessibilityFocused($focused, equals: item.id)
            }
            let tiles = ForEach(small) { item in
                Button(action: item.action) {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbol).font(.system(size: 17, weight: .semibold)).accessibilityHidden(true)
                        Text(item.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .padding(.horizontal, 6)
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(item.id)
            }
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) { tiles }
            } else {
                HStack(spacing: 8) { tiles }
            }
        }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
    }
}

/// The app's motion, in one place so every surface moves alike.
enum GlassMotion {
    /// The New panel opening and closing from "+".
    static func panel(_ reduceMotion: Bool) -> Animation? { reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.38, bounce: 0.18) }
    /// Rows moving between sections, cards appearing.
    static func list(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .snappy(duration: 0.35) }
    /// Toasts and the Time's up banner rising from the bottom.
    static func toast(_ reduceMotion: Bool) -> Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0.22) }
    /// A card changing state in place (running → finished).
    static func card(_ reduceMotion: Bool) -> Animation { reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.45) }
}

/// G7's primary action: a white capsule with dark text ("Pause", "Done").
struct GlassPrimaryPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(GlassRoom.ink)
            .padding(.horizontal, 26)
            .frame(minHeight: 52)
            .contentShape(Capsule())
            // Real Liquid Glass, tinted white: iOS gives it the touch response.
            .glassEffect(.regular.tint(.white.opacity(0.92)).interactive(), in: Capsule())
    }
}

/// G11's second action: dark glass with white text ("Repeat").
struct GlassDarkPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 52)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// G7's remove button: a dark red capsule with pink text.
struct GlassDangerPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(GlassRoom.dangerInk)
            .padding(.horizontal, 22)
            .frame(minHeight: 44)
            .contentShape(Capsule())
            .glassEffect(.regular.tint(.red.opacity(0.35)).interactive(), in: Capsule())
    }
}

/// The in-app alarm's Stop over a cover or large sheet (Stopwatch, Days Since, the
/// tour, New…, Settings, Share): the list's "Time's up" banner sits under them, so a
/// quiet timer's loop rang on with nothing to stop it (audit 2026-12-19, A6).
struct InAppAlarmStop: ViewModifier {
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if alarm.isPlaying || vibration.isVibrating {
                HStack(spacing: 10) {
                    Image(systemName: "bell.fill").accessibilityHidden(true)
                    Text("Time's up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        InAppRinging.shared.stopAll(acknowledging: true)
                        for payload in TimerStore.loadAll() where payload.isExpired {
                            TimerStore.acknowledgeFinish(id: payload.id)
                        }
                    } label: {
                        Text("Stop")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(red: 1, green: 0.89, blue: 0.81))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .background(Capsule().fill(GlassRoom.emberInk))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inAppAlarmStop")
                }
                .foregroundStyle(GlassRoom.emberInk)
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .padding(.vertical, 10)
                .glassEffect(.regular.tint(GlassRoom.ember.opacity(0.9)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(GlassMotion.toast(reduceMotion), value: alarm.isPlaying || vibration.isVibrating)
    }
}

extension View {
    func inAppAlarmStop() -> some View { modifier(InAppAlarmStop()) }
}
