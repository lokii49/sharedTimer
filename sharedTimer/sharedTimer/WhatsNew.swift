//
//  WhatsNew.swift
//  sharedTimer
//

import SwiftUI

/// Once-per-update "What's New" tour: one paged screen per feature. Since 1.0.15 the
/// celebration pages sit on the celebration moment's night sky and the rest on the Glass
/// Room (the dusk-to-ember "Walk" skies of 1.0.4–1.0.14 are in git history).
/// Main app only; also reachable any time from Settings → What's New → Replay.
enum WhatsNew {
    /// The version whose features the pages below describe. Bump it (and the pages)
    /// when a later release gets its own tour; a release without one shows nothing.
    static let contentVersion = "1.0.17"
    static let seenVersionKey = "whatsNewSeenVersion"
    /// UI tests and screenshots: present regardless of the stored version.
    static let forceShowArgument = "-ShowWhatsNew"

    /// Pure gate. Shows only to people updating into a version that has a tour:
    /// never on a fresh install (nothing to compare against; the empty state already
    /// explains the app), and never twice for the same tour. A pre-1.0.4 install
    /// never stored a seen version, so `isExistingInstall` (it has stored timer data)
    /// is what tells an update from a fresh install the first time.
    static func shouldShow(seenVersion: String?, currentVersion: String, isExistingInstall: Bool) -> Bool {
        guard compare(currentVersion, contentVersion) != .orderedAscending else { return false }
        if let seenVersion { return compare(seenVersion, contentVersion) == .orderedAscending }
        return isExistingInstall
    }

    /// Numeric dotted-version comparison ("1.0.10" > "1.0.9"); missing parts are 0.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Decides once per launch and records the current version as seen right away —
    /// at most one showing per update even if the app is killed mid-tour.
    static func consumeLaunchPresentation(defaults: UserDefaults = .standard) -> Bool {
        if ProcessInfo.processInfo.arguments.contains(forceShowArgument) { return true }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        #if DEBUG
        // A UI test's `-Seed…` argument writes the store before this runs, so a fresh
        // install would read as an update and the tour would cover the test.
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Seed") }) {
            defaults.set(current, forKey: seenVersionKey)
            return false
        }
        #endif
        let show = shouldShow(seenVersion: defaults.string(forKey: seenVersionKey),
                              currentVersion: current,
                              // Data the Clip or Messages wrote before the app was ever
                              // installed isn't an update.
                              isExistingInstall: TimerStore.hasStoredData && !TimerStore.wasCreatedOutsideApp)
        defaults.set(current, forKey: seenVersionKey)
        return show
    }

    /// What each page draws. One case per page, so a new page can't fall through to
    /// another page's picture (UI audit B20 crashed on a per-page array).
    enum Art {
        case floatOver, statusLine, duo

        /// A celebration page would sit on the moment's own sky (1.0.15's did); these
        /// sit on the room.
        var isCelebration: Bool {
            switch self {
            case .floatOver, .statusLine, .duo: false
            }
        }
    }

    struct Feature: Identifiable {
        let id: Int
        let title: String
        let body: String
        let art: Art
        /// Where to find it, as chips under the words ("Share › Screen › …").
        var path: [String] = []
    }

    /// 1.0.17 (owner's pick B, and C on an iPhone Duo, 2026-12-25, canvas
    /// https://claude.ai/artifact/8MF4tEfWqAmQUWk7xY3cxq): Picture in Picture, then
    /// Mine's status line; an iPhone Duo adds a third page on opening it up. 1.0.16's
    /// invite and people scenes are in git history.
    static func features(onDuo: Bool) -> [Feature] {
        var pages = [
            Feature(id: 0, title: String(localized: "Float it over other apps"),
                    body: String(localized: "The timer keeps counting in a small window while you use other apps. Pause or play it from there."),
                    art: .floatOver,
                    path: [String(localized: "Share"), String(localized: "Screen"), String(localized: "Float over other apps")]),
            Feature(id: 1, title: String(localized: "What's next, at a glance"),
                    body: String(localized: "Under Mine: how many timers are running, and which one ends next."),
                    art: .statusLine)
        ]
        if onDuo {
            pages.append(Feature(id: 2, title: String(localized: "Open it up"),
                                 body: String(localized: "On iPhone Duo, an open phone shows your timers beside the one you pick. Closed, it's the phone you know."),
                                 art: .duo))
        }
        return pages
    }

    #if DEBUG
    /// `-WhatsNewOnDuo`: the Duo page on any phone, for screenshots and tests.
    static var forcesDuoPage: Bool { ProcessInfo.processInfo.arguments.contains("-WhatsNewOnDuo") }
    #else
    static var forcesDuoPage: Bool { false }
    #endif
}

struct WhatsNewView: View {
    let onDone: () -> Void
    @State private var page = 0
    /// An iPhone Duo (the phone has a hinge) gets a third page. The hinge answers
    /// after the tour is on screen; its page goes last, so the page shown stays put.
    @State private var hasHinge = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var features: [WhatsNew.Feature] { WhatsNew.features(onDuo: hasHinge || WhatsNew.forcesDuoPage) }
    private var isLast: Bool { page == features.count - 1 }

    var body: some View {
        ZStack {
            // Fireworks need the dark: the celebration pages sit on the moment's own sky
            // (CelebrationSky), the rest on the room, crossfading as the pages turn.
            GlassRoomBackground()
            CelebrationSky()
                .ignoresSafeArea()
                .opacity(features[page].art.isCelebration ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: page)

            // The moment's sky is bright peach at the bottom; soft top and bottom scrims
            // keep the white text and the Continue pill readable.
            LinearGradient(stops: [.init(color: .black.opacity(0.32), location: 0),
                                   .init(color: .black.opacity(0), location: 0.45),
                                   .init(color: .black.opacity(0), location: 0.6),
                                   .init(color: .black.opacity(0.3), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button("Skip") { onDone() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .opacity(isLast ? 0 : 1)
                        .disabled(isLast)
                }
                .padding(.horizontal, 22)

                TabView(selection: $page) {
                    ForEach(features) { feature in
                        WhatsNewPage(feature: feature, count: features.count, isActive: feature.id == page)
                            .tag(feature.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 7) {
                    ForEach(features) { feature in
                        Capsule()
                            .fill(.white.opacity(feature.id == page ? 1 : 0.35))
                            .frame(width: feature.id == page ? 20 : 7, height: 7)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: page)
                .accessibilityElement()
                .accessibilityLabel("Page \(page + 1) of \(features.count)")

                Button(isLast ? "Start" : "Continue") {
                    if isLast {
                        onDone()
                    } else if reduceMotion {
                        page += 1
                    } else {
                        withAnimation(.easeInOut(duration: 0.35)) { page += 1 }
                    }
                }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("whatsNewNext")
                .padding(.bottom, 12)
            }
            .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .modifier(HingePresence(present: $hasHinge))
    }
}

/// Whether this phone has a hinge (iPhone Duo, iOS 27.1+). Never used for layout:
/// only to add the Duo page to the tour.
private struct HingePresence: ViewModifier {
    @Binding var present: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, new in
                if new.hinge != nil { present = true }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct WhatsNewPage: View {
    let feature: WhatsNew.Feature
    let count: Int
    let isActive: Bool

    var body: some View {
        // At the largest text sizes the words alone outgrow the page: it scrolls then,
        // instead of cutting the title off at the top.
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page.padding(.bottom, 12) }
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 10) {
            (count == 1 ? Text("New in \(WhatsNew.contentVersion)")
                        : Text("New in \(WhatsNew.contentVersion) · \(feature.id + 1) of \(count)"))
                .skyLabel(11)
                .foregroundStyle(.white.opacity(0.7))
            Text(feature.title)
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(feature.body)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            if !feature.path.isEmpty { WhatsNewPath(steps: feature.path).padding(.top, 2) }
            Spacer(minLength: 12)
            ScaledIllustration(art: feature.art, isActive: isActive)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 26)
    }
}

/// "Share › Screen › Float over other apps": the taps that reach a feature, the last
/// one lit. Wraps onto a second row when it doesn't fit.
private struct WhatsNewPath: View {
    let steps: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { chips }
            VStack(alignment: .leading, spacing: 6) { chips }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(steps.formatted(.list(type: .and, width: .narrow)))
    }

    @ViewBuilder private var chips: some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            let last = index == steps.count - 1
            HStack(spacing: 5) {
                Text(step)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(last ? GlassRoom.ink : .white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Capsule().fill(last ? Color.white.opacity(0.92) : Color.white.opacity(0.14)))
                if !last {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }
}

// MARK: - Illustrations

/// Each illustration is a pure function of its loop position `t` (0..<1), driven by a
/// TimelineView only while its page is on screen. Reduce Motion pins `t` to the
/// frame that best shows the finished feature, and nothing moves.
private struct WhatsNewIllustration: View {
    let art: WhatsNew.Art
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each time the page comes on screen its story starts from the beginning (a
    /// celebration counts down from 0:03), instead of wherever the clock happens to be.
    @State private var anchor = Date()

    /// A celebration counts its last three seconds, then plays its effect once
    /// (`CelebrationEffect.length`); the room pages loop every 8 s.
    private var period: Double { art.isCelebration ? 3 + CelebrationEffect.length : 8 }
    private var restingT: Double { 0.9 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !isActive)) { context in
            let seconds = max(0, context.date.timeIntervalSince(anchor))
            let t = reduceMotion ? restingT : (seconds.truncatingRemainder(dividingBy: period)) / period
            Group {
                switch art {
                case .floatOver:
                    FloatOverScene(t: t)
                case .statusLine:
                    StatusLineScene(t: t)
                case .duo:
                    DuoScene(t: t)
                }
            }
            .frame(width: 260, height: 210)
        }
        .onChange(of: isActive, initial: true) { _, active in
            if active { anchor = Date() }
        }
    }
}

/// Illustrations are drawn at a fixed 260×210 design size, then enlarged up to 1.3× —
/// less on narrow phones (an SE has ~323pt of content width), never overflowing.
private struct ScaledIllustration: View {
    let art: WhatsNew.Art
    let isActive: Bool

    var body: some View {
        GeometryReader { geo in
            let scale = min(1.3, geo.size.width / 260)
            WhatsNewIllustration(art: art, isActive: isActive)
                .scaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 273)
    }
}

/// 0→1 across [start, end], clamped.
private func ramp(_ t: Double, _ start: Double, _ end: Double) -> Double {
    min(1, max(0, (t - start) / (end - start)))
}

/// A sample timer for the pictures: "Pasta", ending at 4:45 PM today in this
/// phone's own clock format, and its time left counting down as the loop runs.
private enum SampleTimer {
    static var label: String { String(localized: "Pasta") }
    static var end: String {
        let date = Calendar.current.date(bySettingHour: 16, minute: 45, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
    static func digits(_ t: Double, from start: Int = 648) -> String {
        let left = start - Int(t * 8)
        return String(format: "%02d:%02d", left / 60, left % 60)
    }
    static var sky: LinearGradient { Sky.gradient(endDate: Date().addingTimeInterval(648), pausedRemaining: nil) }
}

/// Another app open, and the timer lifting into a small window over its corner.
private struct FloatOverScene: View {
    let t: Double

    var body: some View {
        let lift = ramp(t, 0.06, 0.2)
        ZStack {
            VStack(alignment: .leading, spacing: 9) {
                bar(0.5, 0.3)
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)).frame(height: 52)
                bar(0.92); bar(0.78); bar(0.86)
                bar(0.42, 0.26).padding(.top, 4)
                bar(0.88)
            }
            .padding(.horizontal, 14).padding(.top, 28)
            .frame(width: 150, height: 196, alignment: .top)
            .clipped()
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(white: 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 1))
            .offset(x: -26, y: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(SampleTimer.label).font(.system(size: 8, weight: .semibold)).lineLimit(1)
                Text(verbatim: SampleTimer.digits(t))
                    .font(.system(size: 28, weight: .semibold)).monospacedDigit()
                Text(String(localized: "Ends \(SampleTimer.end)"))
                    .font(.system(size: 7)).opacity(0.9).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(width: 132, height: 74, alignment: .leading)
            .background(SampleTimer.sky, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
            .scaleEffect(0.7 + 0.3 * lift, anchor: .bottomLeading)
            .opacity(lift)
            .offset(x: 52 - 20 * (1 - lift), y: -66 + 20 * (1 - lift))
        }
        .frame(width: 260, height: 210)
    }

    private func bar(_ width: Double, _ opacity: Double = 0.16) -> some View {
        Capsule().fill(.white.opacity(opacity)).frame(width: 122 * width, height: 6)
    }
}

/// Mine's title, the status line lighting up under it, then the timers it counts.
private struct StatusLineScene: View {
    let t: Double

    var body: some View {
        let glow = ramp(t, 0.12, 0.3)
        // Built as Mine builds it (GlassRoom.statusText), with the same catalog keys.
        let lead = String(localized: "\(2) running", comment: "Mine's status line: how many timers are running")
        let next = String(localized: "\(SampleTimer.label) ends \(SampleTimer.end)", comment: "Mine's status line: the soonest timer's name and end time")
        VStack(alignment: .leading, spacing: 8) {
            Text("Mine").font(.system(size: 26, weight: .bold))
            Text("\(Text(lead).foregroundStyle(GlassRoom.sectionInk)) · \(Text(next).foregroundStyle(GlassRoom.ember).fontWeight(.semibold))")
                .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 8).frame(height: 24)
                .background(Capsule().stroke(GlassRoom.ember.opacity(glow), lineWidth: 1.5))
                .shadow(color: GlassRoom.ember.opacity(0.4 * glow), radius: 8)
                .padding(.leading, -8)
            row(SampleTimer.label, SampleTimer.digits(t), fraction: 0.72, color: GlassRoom.ember)
            row(String(localized: "Focus"), SampleTimer.digits(t, from: 2412), fraction: 0.4, color: Color(red: 0.48, green: 0.65, blue: 1))
        }
        .frame(width: 236, alignment: .leading)
        .frame(width: 260, height: 210)
    }

    private func row(_ name: String, _ time: String, fraction: Double, color: Color) -> some View {
        HStack(spacing: 9) {
            GlassRing(color: color, fraction: fraction, symbol: "timer", size: 30)
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: time).font(.system(size: 20, weight: .light)).monospacedDigit()
        }
        .padding(.horizontal, 10).frame(height: 46)
        .glassPane(radius: 14)
    }
}

/// An iPhone Duo opening: the closed phone's list, then the timer it picked beside it.
private struct DuoScene: View {
    let t: Double

    var body: some View {
        let open = ramp(t, 0.1, 0.3)
        let half: CGFloat = 122
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Mine").font(.system(size: 14, weight: .bold))
                card(SampleTimer.label, SampleTimer.digits(t), lit: open > 0.5)
                card(String(localized: "Focus"), SampleTimer.digits(t, from: 2412), lit: false)
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(width: half, height: 150, alignment: .topLeading)
            .background(Sky.room)
            VStack(spacing: 3) {
                Text(SampleTimer.label).skyLabel(7).lineLimit(1)
                Text(verbatim: SampleTimer.digits(t)).font(.system(size: 30, weight: .light)).monospacedDigit()
                HStack(spacing: 4) {
                    Text("Pause").foregroundStyle(GlassRoom.ink)
                        .padding(.horizontal, 9).frame(height: 18).background(Capsule().fill(.white.opacity(0.92)))
                    Text(verbatim: "+1:00")
                        .padding(.horizontal, 8).frame(height: 18).background(Capsule().fill(.white.opacity(0.2)))
                }
                .font(.system(size: 8, weight: .semibold))
                .padding(.top, 4)
            }
            .frame(width: half, height: 150)
            .background(SampleTimer.sky)
            .opacity(open)
            .frame(width: half * open, alignment: .leading)
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
        .frame(width: 260, height: 210)
    }

    private func card(_ name: String, _ time: String, lit: Bool) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.system(size: 8, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 2)
            Text(verbatim: time).font(.system(size: 11, weight: .light)).monospacedDigit()
        }
        .padding(.horizontal, 7).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(lit ? 0.18 : 0.07)))
    }
}
