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
    static let contentVersion = "1.0.18"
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
        case typing, readyAt

        /// A celebration page would sit on the moment's own sky (1.0.15's did); these
        /// sit on the room.
        var isCelebration: Bool {
            switch self {
            case .typing, .readyAt: false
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

    /// 1.0.18 (owner's pick A, 2026-12-26, canvas
    /// https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb): the features as they look.
    /// The typing bar, then Ready at. 1.0.17's float-over, status line and Duo pages
    /// are in git history.
    static func features() -> [Feature] {
        [
            Feature(id: 0, title: String(localized: "Type it, start it"),
                    body: String(localized: "Tap +, type “\(TourSample.typed)” or “\(TourSample.birthday)”, and Start. Nothing starts until you tap it.",
                                 comment: "What's New: the typing bar. Both examples are typed text the bar reads in this language."),
                    art: .typing),
            Feature(id: 1, title: String(localized: "Everything ready at once"),
                    body: String(localized: "Pick when dinner should be ready and add what needs cooking. Timer tells you when to start each one, with a full alarm."),
                    art: .readyAt)
        ]
    }
}

/// The examples the tour types, each one the typing bar reads in this language
/// (`WhatsNewTests.everyTypedExampleReads`). Translations must stay readable by
/// `QuickEntry.parse` in their own language.
enum TourSample {
    static var typed: String { String(localized: "tea 4 min", comment: "What's New: typed into the typing bar; must read as a 4-minute timer in this language") }
    static var birthday: String { String(localized: "Mom’s birthday 3 May", comment: "What's New: typed into the typing bar; must read as a yearly countdown to 3 May in this language") }
    static var pasta: String { String(localized: "pasta 8 min", comment: "What's New: a typing-bar example; must read as an 8-minute timer in this language") }
    static var run: String { String(localized: "run 30 min", comment: "What's New: a typing-bar example; must read as a 30-minute timer in this language") }
    static var all: [String] { [typed, birthday, pasta, run] }
}

struct WhatsNewView: View {
    let onDone: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var features: [WhatsNew.Feature] { WhatsNew.features() }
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
                case .typing:
                    TypingScene(t: t)
                case .readyAt:
                    ReadyAtScene(t: t)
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

/// The typing bar as it looks: the example typed a letter at a time, the preview
/// the bar shows for it (read by the bar's own parser, in the bar's words), then Start
/// pressed and the timer running. Other examples wait under it as chips.
private struct TypingScene: View {
    let t: Double

    /// Read once: the scene redraws up to 30 times a second.
    private static let typed = Array(TourSample.typed)
    private static let preview: (label: String, detail: String)? = QuickEntry.parse(TourSample.typed)
        .map { ($0.payload().label, QuickEntryPreview.detail($0)) }

    var body: some View {
        let typed = Self.typed
        let shown = Int((ramp(t, 0.06, 0.34) * Double(typed.count)).rounded(.down))
        let reveal = ramp(t, 0.38, 0.46)
        let press = t > 0.58 && t < 0.64
        let started = ramp(t, 0.64, 1)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(GlassRoom.peach)
                Text(verbatim: String(typed.prefix(shown)))
                    .font(.system(size: 13))
                    .lineLimit(1)
                Capsule().fill(GlassRoom.peach).frame(width: 1.5, height: 15)
                    .opacity(started > 0 ? 0 : (Int(t * 16) % 2 == 0 ? 1 : 0.2))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(GlassRoom.peach.opacity(started > 0 ? 0.3 : 1), lineWidth: 1.2))

            if let preview = Self.preview {
                HStack(spacing: 8) {
                    GlassRing(color: GlassRoom.ember, fraction: 1 - 0.25 * started, symbol: "timer", size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: preview.label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(verbatim: preview.detail).font(.system(size: 9)).foregroundStyle(GlassRoom.sub).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("Start")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(GlassRoom.ink)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(.white.opacity(press ? 0.7 : 1), in: Capsule())
                        .scaleEffect(press ? 0.92 : 1)
                }
                .padding(.horizontal, 10).frame(height: 48)
                .background(GlassRoom.ember.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(GlassRoom.ember.opacity(0.45), lineWidth: 1))
                .opacity(reveal)
                .offset(y: 6 * (1 - reveal))
            }

            // The short ones share a row; the birthday (long in some languages) has its own.
            HStack(spacing: 5) {
                chip(TourSample.pasta)
                chip(TourSample.run)
            }
            chip(TourSample.birthday)
        }
        .frame(width: 236, alignment: .leading)
        .frame(width: 260, height: 210)
    }

    private func chip(_ words: String) -> some View {
        Text(verbatim: words)
            .font(.system(size: 9, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill(.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
    }
}

/// Ready at as the plan looks: each thing's bar ends at the ready line (its start is
/// its left edge), in the plan's own colours and words, then the start alert for the
/// first one. Mirrors in right-to-left languages like the plan.
private struct ReadyAtScene: View {
    let t: Double

    private static let items: [(String, TimeInterval)] = [
        (String(localized: "Roast"), 5400), (String(localized: "Potatoes"), 2700), (String(localized: "Greens"), 600)
    ]

    /// 7:30 PM today, in this phone's own clock format.
    private static var readyAt: Date { Calendar.current.date(bySettingHour: 19, minute: 30, second: 0, of: Date()) ?? Date() }

    var body: some View {
        let longest = Self.items.map(\.1).max() ?? 1
        let alert = ramp(t, 0.5, 0.6)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "alarm.fill").font(.system(size: 10)).foregroundStyle(GlassRoom.ember)
                Text("Start \(Self.items[0].0) now").font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(.white.opacity(0.14)))
            .opacity(alert)
            .scaleEffect(0.9 + 0.1 * alert)
            .frame(maxWidth: .infinity)

            Text("Ready at \(Self.readyAt.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 13, weight: .bold))
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(Self.items.enumerated()), id: \.offset) { index, item in
                let grow = ramp(t, 0.06 + 0.07 * Double(index), 0.3 + 0.07 * Double(index))
                let start = Self.readyAt.addingTimeInterval(-item.1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(ReadyPlanColors.color(index))
                            .frame(width: max(8, 214 * item.1 / longest * grow), height: 14)
                    }
                    Text("\(item.0) · \(RecentTimer.lengthText(item.1)) · \(start.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 8))
                        .foregroundStyle(GlassRoom.sub)
                        .lineLimit(1)
                }
            }
            }
            // The ready line: every bar ends on it.
            .overlay(alignment: .trailing) {
                Rectangle().fill(.white).frame(width: 2).padding(.vertical, -4)
            }
        }
        .frame(width: 236)
        .frame(width: 260, height: 210)
    }
}
