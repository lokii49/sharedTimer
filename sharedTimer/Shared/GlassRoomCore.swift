import SwiftUI
import WidgetKit

// Glass Room's core (owner's sign-off 2026-12-17): the colors, the room and the ring,
// shared by the app and the widget (All Timers draws the same cards as Mine).
// Compiled by sharedTimer and sharedTimerWidget only.

/// Glass Room (canvas https://claude.ai/artifact/K3XpwZutjdJD8dSyy1aLt5#page-glass): the tokens
/// and pieces of the approved boards G1–G13, taken from the mockups' own source (`GLASS`,
/// `GLASS_LIGHT`, `RING`, `SKY.room`, `SUB`). Every screen draws with these, so a change of
/// look happens here once.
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
    /// The sidebar's selection fill: ember deep enough for white text (about 4.6:1).
    static let emberDeep = Color(red: 0.76, green: 0.33, blue: 0.12)    // #C2541F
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

// MARK: - Ring

/// The progress ring at the head of every card: the time left in the timer's color,
/// a dark hole with its kind's icon (or ⏸ while paused).
struct GlassRing: View {
    let color: Color
    let fraction: Double
    let symbol: String
    var size: CGFloat = 56
    /// A widget's tinted Home Screen and StandBy night draw by opacity: an opaque hole
    /// would become a solid disc over the icon there, so it's left out.
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let line = size * 6 / 56
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .butt))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
            if renderingMode == .fullColor {
                Circle().fill(GlassRoom.hole).padding(line)
            }
            Image(systemName: symbol)
                .font(.system(size: size * 18 / 56, weight: .semibold))
                .foregroundStyle(color)
                .widgetAccentable()
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension GlassRoom {
    static func symbol(for payload: TimerPayload) -> String {
        if payload.isPaused { return "pause.fill" }
        if payload.sequence != nil { return "arrow.triangle.2.circlepath" }
        if payload.celebration != nil { return "sparkles" }
        return payload.kind == .countdown ? "calendar" : "timer"
    }

    /// The ring's fill: time left over the whole run; empty while scheduled or done.
    static func fraction(for payload: TimerPayload, at date: Date) -> Double {
        if payload.isPending(at: date) { return 0 }
        return payload.progress(at: date)
    }
    /// "Ends 7:42 PM" from the sky's "ends 7:42 PM": the boards write it in sentence case.
    static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
    }

}

// MARK: - Widget (All Timers)

/// The ring at the head of a widget card. Widgets can't redraw each second, so a running
/// timer's ring is the system's live circular progress; paused, scheduled and done ones
/// are Mine's own ring, frozen. `live: false` freezes a running one too (render tests:
/// ImageRenderer can't draw a live ring).
struct GlassLiveRing: View {
    let payload: TimerPayload
    let date: Date
    var size: CGFloat = 34
    var live = true

    var body: some View {
        let snapshot = TimerWidgetSnapshot(payload: payload, at: date)
        let shown = snapshot.payload ?? payload
        let color = GlassRoom.ringColor(for: shown, at: date)
        Group {
            if live, let interval = snapshot.timerInterval {
                ZStack {
                    ProgressView(timerInterval: interval, countsDown: true, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        .tint(color)
                        .widgetAccentable()
                    Image(systemName: GlassRoom.symbol(for: shown))
                        .font(.system(size: size * 0.36, weight: .semibold))
                        .foregroundStyle(color)
                        .widgetAccentable()
                }
                .frame(width: size, height: size)
            } else {
                GlassRing(color: color, fraction: snapshot.progress, symbol: GlassRoom.symbol(for: shown), size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// `GLASS` painted for a widget, which draws no blur: the dark tinted pane, its hairline
/// and top highlight. Outlined (tinted Home Screen, StandBy night) keeps only the line.
struct WidgetGlassPane: View {
    var radius: CGFloat
    var outlined = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if outlined {
            shape.strokeBorder(.white.opacity(0.55), lineWidth: 1.5)
        } else {
            shape.fill(Color(red: 0.086, green: 0.071, blue: 0.125).opacity(0.62))
                .overlay(shape.fill(Color.white.opacity(0.05)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                .overlay(alignment: .top) {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                }
        }
    }
}

/// One All Timers row: Mine's card in miniature — ring, name and end line, the time.
/// `time` and `trailing` come from the widget (live text, its Pause button).
struct GlassWidgetRow<Time: View, Trailing: View>: View {
    let payload: TimerPayload
    let date: Date
    var outlined = false
    /// Opens the timer: the card, never its button.
    var link: URL?
    var liveRing = true
    @ViewBuilder var time: () -> Time
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            linked(HStack(spacing: 10) {
                GlassLiveRing(payload: payload, date: date, size: 34, live: liveRing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(payload.label)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white.opacity(outlined ? 0.8 : 1))
                    Text(GlassRoom.sentence(Sky.endText(for: payload, at: date)))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(outlined ? .white.opacity(0.6) : GlassRoom.sub)
                }
                Spacer(minLength: 6)
                time()
                    .font(.system(size: 22, weight: .light))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.white)
                    .widgetAccentable()
                    .frame(maxWidth: 92, alignment: .trailing)
            })
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background { WidgetGlassPane(radius: 16, outlined: outlined) }
    }

    @ViewBuilder private func linked(_ content: some View) -> some View {
        if let link { Link(destination: link) { content } } else { content }
    }
}

/// The iPad extra-large widget's card: ring and name on top, the big time below.
struct GlassWidgetCard<Time: View, Trailing: View>: View {
    let payload: TimerPayload
    let date: Date
    var outlined = false
    /// Opens the timer: the card, never its button.
    var link: URL?
    var liveRing = true
    @ViewBuilder var time: () -> Time
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ZStack(alignment: .topTrailing) {
            linked(VStack(alignment: .leading, spacing: 6) {
                GlassLiveRing(payload: payload, date: date, size: 40, live: liveRing)
                Text(payload.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(outlined ? 0.8 : 1))
                    .padding(.trailing, 30)
                Text(GlassRoom.sentence(Sky.endText(for: payload, at: date)))
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(outlined ? .white.opacity(0.6) : GlassRoom.sub)
                Spacer(minLength: 0)
                time()
                    .font(.system(size: 32, weight: .light))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .widgetAccentable()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(12))
            trailing().padding(8)
        }
        .background { WidgetGlassPane(radius: 18, outlined: outlined) }
    }

    @ViewBuilder private func linked(_ content: some View) -> some View {
        if let link { Link(destination: link) { content } } else { content }
    }
}
