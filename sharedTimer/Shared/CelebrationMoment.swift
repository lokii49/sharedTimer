import SwiftUI
import UIKit

/// The moment a celebration countdown reaches zero (Glass Room stage 9, canvas
/// "The moment at zero"): the effect plays once, the message rises in, and Play again /
/// Next year / Done sit at the bottom. App, Messages and Clip; never the widget or the
/// notification service (excluded in the project).
struct CelebrationMomentView: View {
    let payload: TimerPayload
    /// The person's own photo (stays on their phone, owner's P4); others see the sky.
    var photo: UIImage? = nil
    /// "From Sam", only when someone else made it.
    var fromName: String? = nil
    var onNextYear: (() -> Void)? = nil
    let onDone: () -> Void
    var onBack: (() -> Void)? = nil

    @State private var playStart = Date()
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var celebration: Celebration { payload.celebration ?? Celebration(message: "", emoji: [], effect: .confetti, floating: false) }

    var body: some View {
        ZStack {
            background
            CelebrationEffect(effect: celebration.effect, emoji: celebration.emoji, start: playStart)
                .id(playStart)
                .ignoresSafeArea()
            message
                .padding(.horizontal, 24)
                .offset(y: shown || reduceMotion ? 0 : 24)
                .scaleEffect(shown || reduceMotion ? 1 : 0.96)
                .opacity(shown ? 1 : 0)
        }
        .overlay(alignment: .topLeading) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(.black.opacity(0.25)))
                }
                .foregroundStyle(.white)
                .accessibilityLabel("Back")
                .padding(.leading, 20)
                .padding(.top, 8)
            }
        }
        .overlay(alignment: .bottom) { buttons }
        .preferredColorScheme(.dark)
        .onAppear {
            // Shown once per occurrence on this phone (a yearly one's finish moves on at
            // once, so the finish acknowledgment can't say it was seen).
            TimerStore.markCelebrationSeen(id: payload.id, end: payload.endDate)
            play()
        }
        // Contain first: an identifier on a plain container is given to every
        // child, which hid Done / Next year's own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("CelebrationMoment")
    }

    private func play() {
        shown = false
        playStart = Date()
        withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(response: 0.9, dampingFraction: 0.72).delay(0.15)) {
            shown = true
        }
    }

    @ViewBuilder private var background: some View {
        if let photo {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .overlay(Color.black.opacity(0.35))
                .ignoresSafeArea()
                .accessibilityHidden(true)
        } else {
            CelebrationSky().ignoresSafeArea()
        }
    }

    /// Whether a zone names a city ("Asia/Kolkata"), not an offset ("GMT", "Etc/GMT+5"). Pure.
    static func hasCity(_ zone: TimeZone) -> Bool {
        let id = zone.identifier
        return id.contains("/") && !id.hasPrefix("Etc/") && !id.hasPrefix("SystemV/")
    }

    /// The zone's city in the reader's language ("VVV": Kolkata, कोलकाता, كولكاتا), nil for
    /// a zone with no city.
    static func cityName(of zone: TimeZone, at date: Date = Date(), locale: Locale = .current) -> String? {
        guard hasCity(zone) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.dateFormat = "VVV"
        return formatter.string(from: date)
    }

    private var caption: String {
        var shown = payload.endDate
        #if DEBUG
        // Store screenshots (DEBUG only): the moment reads as midnight, in every language,
        // though the capture can't run at a real midnight.
        if ProcessInfo.processInfo.arguments.contains("-CelebrationShowsMidnight") {
            shown = Calendar.current.startOfDay(for: shown)
        }
        #endif
        let time = shown.formatted(date: .omitted, time: .shortened)
        // A clock set to a zone with no city (GMT, UTC, Etc/GMT+5): "VVV" said
        // "Unknown City" there (cross-check W8). Just the name and time.
        guard let city = Self.cityName(of: .current, at: payload.endDate) else { return "\(payload.label) · \(time)" }
        return String(localized: "\(payload.label) · \(time) in \(city)")
    }

    private var message: some View {
        VStack(spacing: 12) {
            Text(caption)
                .font(.caption.weight(.medium))
                .tracking(2)
                .textCase(.uppercase)
                .opacity(0.85)
                .multilineTextAlignment(.center)
            if !celebration.message.isEmpty {
                Text(celebration.message)
                    .font(.system(size: 44, weight: .light))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            if !celebration.emoji.isEmpty {
                Text(celebration.emoji.joined(separator: " "))
                    .font(.system(size: 40))
                    .accessibilityLabel(celebration.emoji.joined(separator: ", "))
            }
            if let fromName {
                Text("From \(fromName)")
                    .font(.subheadline)
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttonRow }
            VStack(spacing: 10) { buttonRow }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var buttonRow: some View {
        Button("Play again") { play() }
            .buttonStyle(MomentGlassButton())
            .accessibilityIdentifier("celebrationPlayAgain")
        if let onNextYear {
            Button("Next year", action: onNextYear)
                .buttonStyle(MomentGlassButton())
                .accessibilityIdentifier("celebrationNextYear")
        }
        Button("Done", action: onDone)
            .buttonStyle(MomentDoneButton())
            .accessibilityIdentifier("celebrationDone")
    }
}

private struct MomentGlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .contentShape(Capsule())
            // Real Liquid Glass: iOS gives it the touch response.
            .glassEffect(.regular.interactive(), in: Capsule())
    }
}

private struct MomentDoneButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(Color(red: 0.165, green: 0.07, blue: 0.25))
            .padding(.horizontal, 24)
            .frame(minHeight: 48)
            .contentShape(Capsule())
            .glassEffect(.regular.tint(.white.opacity(0.95)).interactive(), in: Capsule())
    }
}

/// The moment's sky: `radial-gradient(120% 70% at 50% 100%, #FFB36B, #E0577A 30%,
/// #5B2A86 62%, #140F35)`.
struct CelebrationSky: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Color(red: 0.078, green: 0.059, blue: 0.208)
                EllipticalGradient(stops: [.init(color: Color(red: 1, green: 0.70, blue: 0.42), location: 0),
                                           .init(color: Color(red: 0.88, green: 0.34, blue: 0.48), location: 0.30),
                                           .init(color: Color(red: 0.36, green: 0.16, blue: 0.53), location: 0.62),
                                           .init(color: Color(red: 0.078, green: 0.059, blue: 0.208), location: 1)],
                                   center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                    .frame(width: 2.4 * w, height: 1.4 * h)
                    .position(x: w / 2, y: h)
            }
        }
        .accessibilityHidden(true)
    }
}

/// One play of an effect, drawn from `start`: confetti and emoji fall once, fireworks
/// burst once, the glow rises and settles. Nothing repeats; Reduce Motion draws the
/// resting frame instead.
struct CelebrationEffect: View {
    let effect: Celebration.Effect
    let emoji: [String]
    let start: Date
    static let length: TimeInterval = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var running = true

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion || !running)) { context in
            // Once stopped, the last frame is the settled one (nothing falling, the glow at rest).
            let t = reduceMotion ? -1 : running ? context.date.timeIntervalSince(start) : Self.length
            Canvas { canvas, size in
                draw(in: &canvas, size: size, t: t)
            }
        }
        .task(id: start) {
            running = true
            try? await Task.sleep(for: .seconds(Self.length))
            running = false
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let colors: [Color] = [
        Color(red: 1, green: 0.82, blue: 0.4), Color(red: 1, green: 0.54, blue: 0.3), Color(red: 0.94, green: 0.28, blue: 0.44),
        Color(red: 0.55, green: 0.88, blue: 1), Color(red: 0.71, green: 0.61, blue: 1), .white
    ]

    /// A repeatable pseudo-random number in 0..<1 for piece `i`, channel `k`.
    private static func r(_ i: Int, _ k: Int) -> Double {
        let x = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43758.5453
        return x - x.rounded(.down)
    }

    /// `t < 0` is the resting frame (Reduce Motion).
    private func draw(in canvas: inout GraphicsContext, size: CGSize, t: Double) {
        switch effect {
        case .confetti, .emojiRain:
            let isEmoji = effect == .emojiRain && !emoji.isEmpty
            let count = isEmoji ? 28 : 60
            let glyphs = isEmoji ? emoji.map { canvas.resolve(Text($0).font(.system(size: 26))) } : []
            for i in 0..<count {
                let x = Self.r(i, 1) * size.width
                let delay = Self.r(i, 2) * 1.6
                let fall = 2.8 + Self.r(i, 3) * 1.4
                let p: Double
                if t < 0 { p = 0.1 + Self.r(i, 4) * 0.8 } else { p = (t - delay) / fall }
                guard p >= 0, p <= 1 else { continue }
                let y = -60 + p * (size.height + 100)
                let sway = sin(p * .pi * 3 + Self.r(i, 5) * 6) * 14
                var piece = canvas
                piece.translateBy(x: x + sway, y: y)
                piece.rotate(by: .degrees(p * 720 * (Self.r(i, 6) > 0.5 ? 1 : -1)))
                piece.opacity = t < 0 ? 0.55 : 1 - max(0, p - 0.8) * 4
                if isEmoji {
                    piece.draw(glyphs[i % glyphs.count], at: .zero)
                } else {
                    piece.fill(Path(roundedRect: CGRect(x: -4, y: -7, width: 8, height: 14), cornerRadius: 2),
                               with: .color(Self.colors[i % Self.colors.count]))
                }
            }
        case .fireworks:
            for b in 0..<6 {
                let cx = (0.15 + Self.r(b, 7) * 0.7) * size.width
                let cy = (0.12 + Self.r(b, 8) * 0.35) * size.height
                let delay = Double(b) * 0.55
                let p = t < 0 ? 0.6 : (t - delay) / 1.8
                guard p >= 0, p <= 1, t >= 0 || b < 3 else { continue }
                let eased = 1 - pow(1 - p, 3)
                let color = Self.colors[b % Self.colors.count]
                for k in 0..<18 {
                    let angle = Double(k) / 18 * 2 * .pi + Self.r(b, k) * 0.2
                    let radius = eased * 110
                    let point = CGPoint(x: cx + cos(angle) * radius, y: cy + sin(angle) * radius + p * p * 30)
                    var spark = canvas
                    spark.opacity = t < 0 ? 0.6 : 1 - p
                    spark.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)), with: .color(color))
                }
            }
        case .calm:
            let level = t < 0 ? 0.45 : min(1, t / 1.6) * (t < 1.6 ? 1 : max(0.45, 1 - (t - 1.6) / 2.4 * 0.55))
            let rect = CGRect(x: -size.width * 0.3, y: size.height * 0.35, width: size.width * 1.6, height: size.height)
            canvas.opacity = level
            canvas.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [Color(red: 1, green: 0.78, blue: 0.55).opacity(0.75), .clear]),
                center: CGPoint(x: rect.midX, y: rect.midY), startRadius: 0, endRadius: rect.width / 2))
        }
    }
}
