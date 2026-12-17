import SwiftUI
import UIKit

/// Glass Room (owner's sign-off 2026-12-17, canvas https://claude.ai/artifact/K3XpwZutjdJD8dSyy1aLt5#page-glass):
/// the tokens and pieces of the approved boards G1–G13, taken from the mockups' own
/// source (`GLASS`, `GLASS_LIGHT`, `RING`, `SKY.room`, `SUB`). Every screen of the
/// redesign draws with these, so a change of look happens here once.
enum GlassRoom {
    // MARK: Colors

    /// `SUB`: secondary text on glass.
    static let sub = Color.white.opacity(0.80)
    /// Section titles ("ACTIVE").
    static let sectionInk = Color.white.opacity(0.72)
    /// The selected tab's icon and label.
    static let peach = Color(red: 1.0, green: 0.78, blue: 0.62)        // #FFC79E
    /// The "+" button, the ember ring, the Time's up banner.
    static let ember = Color(red: 1.0, green: 0.6, blue: 0.32)          // #FF9952
    static let emberInk = Color(red: 0.165, green: 0.059, blue: 0.008)  // #2A0F02
    static let dusk = Color(red: 0.42, green: 0.62, blue: 0.80)         // #6B9ECC
    static let night = Color(red: 0.56, green: 0.64, blue: 0.88)        // #8FA2E0
    static let mist = Color(red: 0.50, green: 0.82, blue: 0.71)         // #7FD1B5
    static let done = Color(red: 0.73, green: 0.70, blue: 0.77)         // #B9B3C4
    /// The ring's hole.
    static let hole = Color(red: 0.086, green: 0.071, blue: 0.122)      // #16121F
    /// Dark text on a white or ember fill.
    static let ink = Color(red: 0.10, green: 0.08, blue: 0.125)         // #1A1420
    static let avatarColors = [ember, dusk, mist, Color(red: 0.79, green: 0.64, blue: 1.0)]
    /// Pink text of a remove or stop action (G7, G9).
    static let dangerInk = Color(red: 1, green: 0.71, blue: 0.71)

    /// The ring's color: the timer's sky family (ember under an hour, dusk under a day,
    /// night beyond), mist while paused, grey once done.
    static func ringColor(for payload: TimerPayload, at date: Date = Date()) -> Color {
        if payload.isPaused { return mist }
        if payload.pausedRemaining == nil && payload.endDate <= date && !payload.isPending(at: date) { return done }
        return payload.duration < 3600 ? ember : (payload.duration < 86400 ? dusk : night)
    }
}

// MARK: - The room

/// `SKY.room`: near-black with a violet glow top-left and a wine glow bottom-right —
/// CSS `radial-gradient(120% 55% at 15% 0%, #3A1E6B, transparent 60%)` and
/// `radial-gradient(110% 55% at 100% 100%, #6E2448, transparent 60%)`.
struct GlassRoomBackground: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                Color(red: 0.039, green: 0.039, blue: 0.055)
                glow(Color(red: 0.227, green: 0.118, blue: 0.42), rx: 1.2 * w, ry: 0.55 * h)
                    .position(x: 0.15 * w, y: 0)
                glow(Color(red: 0.43, green: 0.14, blue: 0.28), rx: 1.1 * w, ry: 0.55 * h)
                    .position(x: w, y: h)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// An ellipse of radii `rx`×`ry`, `color` at its centre fading out by 60%.
    private func glow(_ color: Color, rx: CGFloat, ry: CGFloat) -> some View {
        EllipticalGradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0), location: 0.6)],
                           center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
            .frame(width: 2 * rx, height: 2 * ry)
    }
}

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

// MARK: - Ring

/// The progress ring at the head of every card: the time left in the timer's color,
/// a dark hole with its kind's icon (or ⏸ while paused).
struct GlassRing: View {
    let color: Color
    let fraction: Double
    let symbol: String
    var size: CGFloat = 56

    var body: some View {
        let line = size * 6 / 56
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .butt))
                .rotationEffect(.degrees(-90))
            Circle().fill(GlassRoom.hole).padding(line)
            Image(systemName: symbol)
                .font(.system(size: size * 18 / 56, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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
                            subtitleText.lineLimit(2)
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
        .glassPane()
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
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(GlassRoom.sub)
                .fixedSize(horizontal: false, vertical: true)
        }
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
    }

    /// "Ends 7:42 PM" from the sky's "ends 7:42 PM": the boards write it in sentence case.
    static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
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
            if let caption = payload.sequenceCaption { parts.append(caption) }
        }
        if let change { parts.append(change) }
        text.subtitle = parts.joined(separator: " · ")
        return text
    }

    static func symbol(for payload: TimerPayload) -> String {
        if payload.isPaused { return "pause.fill" }
        if payload.sequence != nil { return "arrow.triangle.2.circlepath" }
        return payload.kind == .countdown ? "calendar" : "timer"
    }

    /// The ring's fill: time left over the whole run; empty while scheduled or done.
    static func fraction(for payload: TimerPayload, at date: Date) -> Double {
        if payload.isPending(at: date) { return 0 }
        return payload.progress(at: date)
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
                      subtitle: captionText ?? text.subtitle, shared: shared, tags: tags, badge: badge, people: people,
                      photo: TimerPhotos.image(for: payload.id),
                      speech: (SkyCard.accessibilityTitle(for: payload, at: date, tags: tags), spokenValue),
                      below: below)
        }
    }
}

extension LiveGlassCard where Below == EmptyView {
    init(payload: TimerPayload, tags: [String] = [], shared: Bool = false, change: SharedRoom.LastChange? = nil) {
        self.init(payload: payload, tags: tags, shared: shared, change: change, below: { EmptyView() })
    }
}

// MARK: - Tab bar

/// G1's bar: a glass pill with the three tabs, the selected one lit in peach, and the
/// orange "+" beside it. Icons only at accessibility sizes (G6).
struct GlassTabBar: View {
    @Binding var selection: AppTab
    /// G2: "+" opens the glass New panel above the bar and turns into ×.
    @Binding var newOpen: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The selected tab's glass pill slides between tabs, as in the system bar.
    @Namespace private var pill

    var body: some View {
        let large = typeSize.isAccessibilitySize
        let height: CGFloat = large ? 68 : 62
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                tab(.mine, "Mine", "timer", large: large)
                tab(.shared, "Shared", "person.2", large: large)
                tab(.history, "History", "clock.arrow.circlepath", large: large)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: selection)
            .padding(.horizontal, 7)
            .frame(height: height)
            .glassPane(radius: height / 2)
            Button {
                withAnimation(GlassMotion.panel(reduceMotion)) { newOpen.toggle() }
            } label: {
                Image(systemName: newOpen ? "xmark" : "plus")
                    .font(.system(size: large ? 28 : 24, weight: .bold))
                    .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer)))
                    .foregroundStyle(newOpen ? .white : GlassRoom.emberInk)
                    .frame(width: height, height: height)
                    .background(Circle().fill(newOpen ? Color(red: 0.31, green: 0.24, blue: 0.29) : GlassRoom.ember))
                    .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassPressStyle(scale: 0.92))
            .accessibilityLabel(newOpen ? Text("Close") : Text("New"))
            .accessibilityIdentifier("newButton")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .sensoryFeedback(.selection, trigger: selection)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: newOpen)
    }

    private func tab(_ value: AppTab, _ title: LocalizedStringKey, _ symbol: String, large: Bool) -> some View {
        let on = selection == value
        // The tab's content swaps at once (a tap there mid-crossfade was lost, and
        // Apple's bar doesn't fade it); only the pill below glides.
        return Button {
            if newOpen { withAnimation(GlassMotion.panel(reduceMotion)) { newOpen = false } }
            selection = value
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: large ? 26 : 19, weight: .semibold))
                if !large { Text(title).font(.system(size: 11, weight: .semibold)) }
            }
            .foregroundStyle(on ? GlassRoom.peach : .white.opacity(0.82))
            .frame(maxWidth: .infinity)
            .frame(height: large ? 54 : 48)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white.opacity(0.14))
                        .matchedGeometryEffect(id: "selectedTab", in: pill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("tab-\(value)")
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: symbol)
        }
    }
}

/// G2: the New panel. Four big choices (Celebration joins when it's built, stage 9),
/// then three small ones. Laid over the dimmed screen, just above the tab bar.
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: String?

    var body: some View {
        ViewThatFits(in: .vertical) {
            panel
            ScrollView { panel }.scrollBounceBehavior(.basedOnSize)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .onAppear { focused = big.first?.id }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            ForEach(big) { item in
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
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 66)
                    .glassPane(radius: 20, light: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressStyle(scale: 0.97))
                .accessibilityIdentifier(item.id)
                .accessibilityFocused($focused, equals: item.id)
            }
            Rectangle().fill(.white.opacity(0.14)).frame(height: 1).padding(.vertical, 2).accessibilityHidden(true)
            let tiles = ForEach(small) { item in
                Button(action: item.action) {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbol).font(.system(size: 17, weight: .semibold)).accessibilityHidden(true)
                        Text(item.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .padding(.horizontal, 6)
                    .glassPane(radius: 18, light: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressStyle())
                .accessibilityIdentifier(item.id)
            }
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) { tiles }
            } else {
                HStack(spacing: 8) { tiles }
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .glassPane(radius: 28)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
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

/// The press feel Apple's own controls have: a slight shrink that springs back,
/// none under Reduce Motion (the dim alone says it was pressed).
struct PressFeel: ViewModifier {
    let pressed: Bool
    var scale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed && !reduceMotion ? scale : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: pressed)
    }
}

extension View {
    func pressFeel(_ pressed: Bool, scale: CGFloat = 0.96) -> some View { modifier(PressFeel(pressed: pressed, scale: scale)) }
}

/// A plain button with the press feel: tab bar items, the New panel's tiles, cards.
struct GlassPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .pressFeel(configuration.isPressed, scale: scale)
    }
}

/// G7's primary action: a white capsule with dark text ("Pause", "Done").
struct GlassPrimaryPill: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(GlassRoom.ink)
            .padding(.horizontal, 26)
            .frame(minHeight: 52)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.8 : 1)))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
            .contentShape(Capsule())
            .pressFeel(configuration.isPressed)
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
            .background(Capsule().fill(Color(red: 0.1, green: 0.07, blue: 0.11).opacity(configuration.isPressed ? 0.6 : 0.85)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
            .contentShape(Capsule())
            .pressFeel(configuration.isPressed)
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
            .background(Capsule().fill(Color(red: 0.25, green: 0.1, blue: 0.11).opacity(configuration.isPressed ? 0.6 : 0.82)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
            .contentShape(Capsule())
            .pressFeel(configuration.isPressed)
    }
}
