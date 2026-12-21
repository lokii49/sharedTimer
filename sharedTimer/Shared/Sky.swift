//
//  Sky.swift
//  Shared
//
//  "Horizon" — time as light. Every timer renders as a living gradient sky that drains
//  toward sunrise as the clock runs: a short timer burns like an ember, an hours-long one
//  sits at dusk, a far-off countdown rests in deep night and brightens as the day nears.
//  Paused timers hold in a green mist; finished ones go overcast. The sky IS the state —
//  you feel how much time is left before you read it.
//
//  Lives in Shared/, compiled by every target that needs it, the same way TimerModel.swift
//  is — see CLAUDE.md. The app chrome is dark-first (skies need a dark room); text placed ON a
//  sky is always white — the fresh ends of every family are deep enough to carry it.
//

import SwiftUI

enum Sky {

    // MARK: Families

    /// One gradient stop, in plain RGB so stops can be lerped.
    struct Stop {
        let r: Double, g: Double, b: Double

        var color: Color { Color(red: r, green: g, blue: b) }

        func mixed(toward other: Stop, by t: Double) -> Stop {
            let k = min(1, max(0, t))
            return Stop(r: r + (other.r - r) * k,
                        g: g + (other.g - g) * k,
                        b: b + (other.b - b) * k)
        }
    }

    /// A family is a fresh sky (full time remaining) and the sunrise it drains toward.
    struct Family {
        let fresh: [Stop]
        let drained: [Stop]

        func stops(drain: Double) -> [Color] {
            // Ease the drain so most of the shift happens in the back half — the sky
            // holds its mood for a while, then visibly turns as the end approaches.
            let eased = drain * drain
            return zip(fresh, drained).map { $0.mixed(toward: $1, by: eased).color }
        }
    }

    /// Under an hour: ember — violet dusk burning down to hot orange.
    static let ember = Family(
        fresh: [Stop(r: 0.20, g: 0.07, b: 0.35), Stop(r: 0.65, g: 0.19, b: 0.34), Stop(r: 1.00, g: 0.60, b: 0.32)],
        drained: [Stop(r: 0.48, g: 0.18, b: 0.39), Stop(r: 0.88, g: 0.42, b: 0.34), Stop(r: 1.00, g: 0.82, b: 0.54)]
    )

    /// Under a day: dusk — deep blue lifting toward a pale warm horizon.
    static let dusk = Family(
        fresh: [Stop(r: 0.05, g: 0.12, b: 0.31), Stop(r: 0.20, g: 0.33, b: 0.61), Stop(r: 0.42, g: 0.62, b: 0.80)],
        drained: [Stop(r: 0.24, g: 0.43, b: 0.66), Stop(r: 0.50, g: 0.65, b: 0.85), Stop(r: 1.00, g: 0.85, b: 0.66)]
    )

    /// Days and beyond: night — near-black indigo that only begins to dawn late.
    static let night = Family(
        fresh: [Stop(r: 0.03, g: 0.05, b: 0.18), Stop(r: 0.11, g: 0.18, b: 0.43), Stop(r: 0.25, g: 0.33, b: 0.61)],
        drained: [Stop(r: 0.11, g: 0.18, b: 0.43), Stop(r: 0.29, g: 0.40, b: 0.72), Stop(r: 0.94, g: 0.66, b: 0.41)]
    )

    /// Paused: mist — held, green, going nowhere. The light end stays deep enough to
    /// carry white text.
    static let mist = [
        Stop(r: 0.07, g: 0.18, b: 0.17).color,
        Stop(r: 0.16, g: 0.38, b: 0.34).color,
        Stop(r: 0.38, g: 0.64, b: 0.55).color
    ]

    /// Finished: overcast — the color has left the sky.
    static let overcast = [
        Stop(r: 0.13, g: 0.13, b: 0.15).color,
        Stop(r: 0.22, g: 0.22, b: 0.26).color,
        Stop(r: 0.35, g: 0.35, b: 0.40).color
    ]

    // MARK: The one entry point

    static func colors(for payload: TimerPayload, at date: Date = Date()) -> [Color] {
        if payload.isExpired {
            return overcast
        }
        if payload.isPaused {
            return mist
        }
        let family: Family = payload.duration < 3600 ? ember : (payload.duration < 86400 ? dusk : night)
        return family.stops(drain: 1 - payload.progress(at: date))
    }

    static func gradient(for payload: TimerPayload, at date: Date = Date()) -> LinearGradient {
        LinearGradient(colors: colors(for: payload, at: date), startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Day-aware "when" for the pending state: "Today 3:00 PM" / "Tomorrow 7:00 AM" /
    /// "Sun 3:00 PM" within a week / "Sep 27 at 3:00 PM" beyond that, each in the
    /// system's format for the person's language (glued together in code they took a
    /// Latin comma in Arabic and an extra one in Chinese; UI audit B21, owner's pick
    /// 2026-12-17). "Today"/"Tomorrow" keep their catalog keys. Deliberately not a
    /// relative "in 3 days" -- that's the ticking-countdown framing the pending state
    /// was built to avoid (see CLAUDE.md). Non-private (unlike most of this file's
    /// per-view helpers) so TimerDetailView can share it instead of re-deriving its own.
    static func pendingStartText(for start: Date, at now: Date) -> String {
        let calendar = Calendar.current
        let time = start.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(start, inSameDayAs: now) {
            return String(localized: "Today \(time)")
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(start, inSameDayAs: tomorrow) {
            return String(localized: "Tomorrow \(time)")
        }
        if let sixDaysOut = calendar.date(byAdding: .day, value: 6, to: now), start < sixDaysOut {
            return start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return start.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// "2 phases · 7 loops" -- the pending-state caption for a sequence not yet
    /// started. `TimerPayload.sequenceCaption`'s "Phase 1 of 2 · Loop 1 of 7" reads as
    /// already running, so this is a separate function rather than a change to it.
    static func pendingSequenceCaption(_ sequence: SequenceInfo) -> String {
        String(localized: "Phases per loop: \(sequence.phases.count) · Loops: \(sequence.loopCount)")
    }

    /// "FAST · 16H" -- what phase 0 actually is, for the secondary slot next to the
    /// big start date/time. Picked over "ends ..." (start + every phase*loop) for
    /// space: the digit/secondary HStack has to fit "Tomorrow 10:21 PM" and this next
    /// to it, and this is the shorter of the two candidates.
    static func pendingFirstPhaseText(_ sequence: SequenceInfo) -> String? {
        guard let first = sequence.phases.first else { return nil }
        return "\(first.label) · \(TimeFormat.phaseLength(first.duration))"
    }

    /// Live Activity variant: the activity state carries no original duration, so the
    /// family is picked from what REMAINS and shown fresh (no drain) — close enough for a
    /// glance surface, and it never lies about scale.
    static func colors(endDate: Date, pausedRemaining: TimeInterval?, at date: Date = Date()) -> [Color] {
        if pausedRemaining != nil {
            return mist
        }
        let remaining = endDate.timeIntervalSince(date)
        if remaining <= 0 {
            return overcast
        }
        let family: Family = remaining < 3600 ? ember : (remaining < 86400 ? dusk : night)
        return family.stops(drain: 0)
    }

    static func gradient(endDate: Date, pausedRemaining: TimeInterval?, at date: Date = Date()) -> LinearGradient {
        LinearGradient(colors: colors(endDate: endDate, pausedRemaining: pausedRemaining, at: date),
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // MARK: Chrome

    /// The dark room the skies hang in — the app's fixed background.
    static let room = Color(red: 0.039, green: 0.039, blue: 0.055) // #0A0A0E

    /// Secondary text on the room.
    static let roomInk = Color.white.opacity(0.55)
}

// MARK: - Type voice

extension Text {
    /// Small-caps label voice used on skies and chrome: uppercase, tracked, semibold.
    func skyLabel(_ size: CGFloat = 11) -> some View {
        modifier(SkyLabelStyle(size: size))
    }

    /// The thin digits that glow against a sky.
    func skyDigits(_ size: CGFloat, weight: Font.Weight = .thin) -> Text {
        self.font(.system(size: size, weight: weight))
            .monospacedDigit()
    }
}

/// Small caps that follow the person's text size, capped so a fixed-height sky card
/// (SkyCard is 104pt) can't overflow at the largest accessibility sizes.
private struct SkyLabelStyle: ViewModifier {
    @ScaledMetric private var scaled: CGFloat
    private let base: CGFloat

    init(size: CGFloat) {
        base = size
        _scaled = ScaledMetric(wrappedValue: size, relativeTo: .caption)
    }

    func body(content: Content) -> some View {
        let size = min(scaled, base * 1.6)
        content
            .font(.system(size: size, weight: .semibold))
            .tracking(size * 0.16)
            .textCase(.uppercase)
    }
}

// MARK: - Glass pill button

/// Frosted capsule for controls that sit on a sky — translucent, never opaque chrome.
/// Real Liquid Glass since 1.0.7 (C8 · A): picks up the sky's color, matches the
/// system bars, and the system handles Reduce Transparency / Increase Contrast. Pills
/// that sit side by side go in a `GlassEffectContainer` so they merge into one shape.
/// Scales with Dynamic Type (`.subheadline` is the old fixed 15 pt at the default
/// size), capped where a row of three pills still fits a phone. A destructive role gets
/// a red tint, so Delete doesn't look like Pause. Labels stay pinned white.
struct GlassPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        configuration.label
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .glassEffect(destructive ? .regular.tint(.red.opacity(0.5)).interactive() : .regular.interactive(), in: Capsule())
    }
}

extension ButtonStyle where Self == GlassPillButtonStyle {
    static var glassPill: GlassPillButtonStyle { GlassPillButtonStyle() }
}

// MARK: - Sky card

/// The signature list row: one sky per timer. Label in small caps at the top, thin digits
/// glowing at the bottom edge, the end time opposite. The gradient itself carries the
/// state — ember/dusk/night by scale, mist when held, overcast when done.
struct SkyCard: View {
    let payload: TimerPayload
    let date: Date
    /// N5: this phone's tag names, shown as small pills by the label. Only the app's
    /// list passes them — share previews, Messages and the Edit sheet never do.
    var tags: [String] = []
    #if canImport(UIKit)
    /// N13: this phone's photo for the timer, in place of the sky. Like `tags`, only the
    /// app's list passes it — share previews and Messages never do.
    var photo: UIImage? = nil
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Digits grow with Dynamic Type on the large layout (C9 · A), capped so a long
    /// countdown still fits one line.
    @ScaledMetric(relativeTo: .largeTitle) private var largeDigits: CGFloat = 34

    /// C9 · A: at accessibility sizes the card grows — label wraps to two lines,
    /// digits get their own row, the end time goes under them — instead of squeezing
    /// everything into a fixed 104 pt.
    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let remaining = payload.remaining
        let pending = payload.isPending(at: date)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(payload.label)
                    .skyLabel(12)
                    .lineLimit(large ? 2 : 1)
                    .layoutPriority(1)
                ForEach(tags.prefix(2), id: \.self) { name in
                    Text(name)
                        .font(.caption2.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.22), in: Capsule())
                }
                Spacer()
                if pending {
                    Text("Scheduled").skyLabel(12)
                } else if payload.isPaused {
                    Text("Paused").skyLabel(12)
                } else if payload.isExpired {
                    Text("Time's up").skyLabel(12)
                }
            }
            .foregroundStyle(.white.opacity(0.85))

            // "Phase 1 of 2 · Loop 1 of 7" would misread as already running while
            // pending -- a plain phase/loop count instead.
            if pending, let sequence = payload.sequence {
                Text(Sky.pendingSequenceCaption(sequence))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                    // Capped like skyLabel: the card is a fixed 104pt, and an uncapped
                    // accessibility size wrapped this line into the digits.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else if let caption = payload.sequenceCaption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                    // Capped like skyLabel: the card is a fixed 104pt, and an uncapped
                    // accessibility size wrapped this line into the digits.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: large ? 8 : 0)

            if large {
                digitsText(size: min(largeDigits, 64))
                endTextView.lineLimit(2)
            } else {
                HStack(alignment: .lastTextBaseline) {
                    digitsText(size: 34)
                    Spacer(minLength: 8)
                    // Wins the space over the digits (they shrink first); a scheduled
                    // sequence's phase name can be long, so it truncates rather than
                    // pushing out of the card.
                    endTextView
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
        .padding(14)
        .frame(minHeight: 104, maxHeight: large ? nil : 104)
        .background(
            ZStack { cardPhoto }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        )
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Sky.gradient(for: payload, at: date))
                // Reads as "not live yet" at a glance, not just via the "Scheduled"
                // label -- same sky family, visibly muted.
                .saturation(pending ? 0.35 : 1)
                .brightness(pending ? -0.1 : 0)
                .overlay(SkyCornerScrim())
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        )
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // One VoiceOver element instead of five fragments ("PASTA", "04:12", "ENDS 7:40"),
        // with the digits spoken as words.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityStatus(remaining: remaining, pending: pending))
    }

    /// The photo, darkened so the white text reads on a bright picture; empty without one.
    @ViewBuilder private var cardPhoto: some View {
        #if canImport(UIKit)
        if let photo {
            GeometryReader { geo in
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
            .overlay(LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
        }
        #endif
    }

    private var accessibilityTitle: String { Self.accessibilityTitle(for: payload, at: date, tags: tags) }

    private func accessibilityStatus(remaining: TimeInterval, pending: Bool) -> String {
        Self.accessibilityStatus(for: payload, remaining: remaining, pending: pending)
    }

    /// What VoiceOver says for a timer's card, shared with the app's Glass Room cards.
    static func accessibilityTitle(for payload: TimerPayload, at date: Date, tags: [String]) -> String {
        let kind = payload.sequence != nil ? String(localized: "sequence") : payload.kind == .countdown ? String(localized: "countdown") : String(localized: "timer")
        let tagged = tags.isEmpty ? "" : ", " + tags.joined(separator: ", ")
        if let caption = payload.sequenceCaption, !payload.isPending(at: date) {
            return "\(payload.label), \(kind), \(caption)\(tagged)"
        }
        return "\(payload.label), \(kind)\(tagged)"
    }

    static func accessibilityStatus(for payload: TimerPayload, remaining: TimeInterval, pending: Bool) -> String {
        if pending, let start = payload.scheduledStartDate {
            return String(localized: "Scheduled, starts \(start.formatted(date: .abbreviated, time: .shortened))")
        }
        if payload.isExpired { return String(localized: "Time's up") }
        let left = Duration.seconds(max(1, remaining.rounded()))
            .formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
        if payload.isPaused { return String(localized: "Paused, \(left) left") }
        if payload.kind == .countdown {
            return String(localized: "\(left) left, until \(payload.endDate.formatted(date: .abbreviated, time: .shortened))")
        }
        return String(localized: "\(left) left, ends \(payload.endDate.formatted(date: .omitted, time: .shortened))")
    }

    /// The start date/time itself, day-aware, not a ticking countdown to it -- a live
    /// countdown in the big digit slot read as urgent/already-running, which is what
    /// the "Scheduled" state exists to avoid. Once the start passes, `isPending` goes
    /// false on its own and this stops applying.
    private var pendingDigits: String? {
        guard let start = payload.scheduledStartDate, payload.isPending(at: date) else { return nil }
        return Sky.pendingStartText(for: start, at: date)
    }

    private var endText: String { Sky.endText(for: payload, at: date) }

    private func digitsText(size: CGFloat) -> some View {
        Text(pendingDigits ?? overtimeDigits ?? TimeFormat.display(payload.remaining > 0 ? payload.remaining : payload.duration))
            .skyDigits(size, weight: .regular)
            .foregroundStyle(overtimeDigits == nil ? Color.white : Sky.overtimeInk)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    /// Same small-caps voice as the label — every word on a sky speaks it. Full white
    /// over the corner scrim (C6).
    private var endTextView: some View {
        Text(endText)
            .skyLabel(12)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 3)
    }

    /// Only a finished card under an hour reads the acknowledgement registry.
    private var overtimeDigits: String? {
        guard payload.overtime(at: date) != nil else { return nil }
        return Sky.overtimeText(for: payload, at: date, acknowledged: TimerStore.isFinishAcknowledged(id: payload.id))
    }
}

extension Sky {
    /// The overtime count's color: the ember sky's hot-orange horizon, on the overcast
    /// sky a finished timer already shows (1.0.7 mockup D2 · A).
    static let overtimeInk = Color(red: 1.0, green: 0.6, blue: 0.32)

    /// "+2:13" while a finished timer counts up (see `TimerPayload.overtime`), else nil.
    static func overtimeText(for payload: TimerPayload, at date: Date, acknowledged: Bool) -> String? {
        guard !acknowledged, let over = payload.overtime(at: date) else { return nil }
        // "+0:12", as on the Glass Room boards (G1, G11): minutes unpadded. Overtime
        // stops at an hour, so there are no hours to show.
        let total = max(0, Int(over))
        guard total < 3600 else { return "+" + TimeFormat.display(over) }
        return String(format: "+%d:%02d", total / 60, total % 60)
    }

    /// Spoken form of the overtime count: "2 minutes, 13 seconds over".
    static func overtimeAccessibilityText(for payload: TimerPayload, at date: Date) -> String {
        let over = Duration.seconds((payload.overtime(at: date) ?? 0).rounded())
        return String(localized: "\(over.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))) over")
    }

    /// The small line under the digits — "held", "finished 3:05 PM", "ends 3:05 PM", a
    /// countdown's target date, or a scheduled sequence's first phase. Shared by SkyCard
    /// and the home-screen widgets so every surface says (and translates) the same thing.
    static func endText(for payload: TimerPayload, at date: Date) -> String {
        // What phase 0 actually is, not the start time again (the big digits already
        // show that) -- e.g. "Fast · 16h".
        if payload.isPending(at: date), let sequence = payload.sequence, let phaseText = Sky.pendingFirstPhaseText(sequence) {
            return phaseText
        }
        if payload.isPaused {
            return String(localized: "held")
        }
        if payload.isExpired {
            return String(localized: "finished \(payload.endDate.formatted(date: .omitted, time: .shortened))")
        }
        if payload.kind == .countdown {
            return TimeFormat.dateDisplay(payload.endDate)
        }
        return String(localized: "ends \(payload.endDate.formatted(date: .omitted, time: .shortened))")
    }
}

#if canImport(UIKit)
import UIKit
import Combine

/// The full-screen detail sky with its slow sway (the gradient anchors drift on a ~2 min
/// sine). It used to be a SwiftUI `LinearGradient` whose anchors were re-animated over
/// 1s on every tick — in practice a never-ending animation the app drew frame by frame,
/// up to 120 Hz. Here the sway is a single looping Core Animation keyframe animation run
/// by the render server at ~10 fps (the drift is sub-pixel per frame), so the app does no
/// per-frame work; only the colors change, once a second, as the timer drains.
/// Still when `swaying` is false (Reduce Motion, Low Power Mode).
struct SwayingSkyGradient: UIViewRepresentable {
    /// Low Power Mode, for callers' `swaying:` — updated by `lowPowerPublisher`.
    static var isLowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    static var lowPowerPublisher: some Publisher<Bool, Never> {
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .map { _ in ProcessInfo.processInfo.isLowPowerModeEnabled }
            .receive(on: DispatchQueue.main)
    }

    let colors: [Color]
    let swaying: Bool

    /// Same curve the SwiftUI version used: x = 0.15 ± 0.1·sin(t / 19).
    private static let period = 2 * Double.pi * 19

    final class GradientView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
        var gradient: CAGradientLayer { layer as! CAGradientLayer }
    }

    func makeUIView(context: Context) -> GradientView {
        let view = GradientView()
        view.isUserInteractionEnabled = false
        view.gradient.startPoint = CGPoint(x: 0.15, y: 0)
        view.gradient.endPoint = CGPoint(x: 0.85, y: 1)
        return view
    }

    func updateUIView(_ view: GradientView, context: Context) {
        let layer = view.gradient
        // Steps once a second (a view's backing layer has no implicit animations); the
        // per-second drain change is too small to see.
        layer.colors = colors.map { UIColor($0).cgColor }

        let isSwaying = layer.animation(forKey: "sway") != nil
        guard swaying != isSwaying else { return }
        if swaying {
            layer.add(Self.sway(base: 0.15, sign: 1, keyPath: "startPoint"), forKey: "sway")
            layer.add(Self.sway(base: 0.85, sign: -1, keyPath: "endPoint"), forKey: "swayEnd")
        } else {
            layer.removeAnimation(forKey: "sway")
            layer.removeAnimation(forKey: "swayEnd")
        }
    }

    private static func sway(base: Double, sign: Double, keyPath: String) -> CAKeyframeAnimation {
        let steps = 32
        let y: Double = keyPath == "startPoint" ? 0 : 1
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...steps).map { step in
            let angle = Double(step) / Double(steps) * 2 * .pi
            return NSValue(cgPoint: CGPoint(x: base + sign * 0.1 * sin(angle), y: y))
        }
        animation.calculationMode = .cubic
        animation.duration = period
        animation.repeatCount = .infinity
        // Start where the wall-clock curve is now, as the TimelineView version did.
        animation.timeOffset = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 15, preferred: 10)
        return animation
    }
}
#endif

/// C6 · A (1.0.7 mockup, https://claude.ai/artifact/PYNWKUeoSA8sezNDGfossk): a soft
/// dark ellipse behind the bright end of a sky, where the small text sits. Every sky
/// brightens toward its bottom-trailing corner, and white 12 pt text there measured
/// 1.3–2.1:1; with this it's 4.8–7:1 (7.7–10:1 with Increase Contrast). Decorative —
/// never hit-testable.
struct SkyCornerScrim: View {
    /// Semi-axes as a fraction of the view's width/height, and where (0…1) the ellipse
    /// is centered vertically on the trailing edge.
    var widthFraction: CGFloat = 0.62
    var heightFraction: CGFloat = 0.95
    var anchorY: CGFloat = 1
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geo in
            let high = contrast == .increased
            EllipticalGradient(
                stops: high
                    ? [.init(color: .black.opacity(0.62), location: 0), .init(color: .black.opacity(0.34), location: 0.45), .init(color: .clear, location: 0.80)]
                    : [.init(color: .black.opacity(0.48), location: 0), .init(color: .black.opacity(0.26), location: 0.45), .init(color: .clear, location: 0.78)],
                center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
            )
            .frame(width: geo.size.width * (widthFraction + (high ? 0.04 : 0)) * 2,
                   height: geo.size.height * (heightFraction + (high ? 0.05 : 0)) * 2)
            .position(x: geo.size.width, y: geo.size.height * anchorY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The detail screen's softer, centered version behind the digits and captions.
struct SkyCenterScrim: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let high = contrast == .increased
        EllipticalGradient(
            stops: [.init(color: .black.opacity(high ? 0.45 : 0.35), location: 0),
                    .init(color: .black.opacity(high ? 0.25 : 0.18), location: 0.6),
                    .init(color: .clear, location: 1)],
            center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Sky {
    /// Secondary text on a sky: 85%, or full white with Increase Contrast.
    static func captionOpacity(_ contrast: ColorSchemeContrast) -> Double {
        contrast == .increased ? 1 : 0.85
    }
}
