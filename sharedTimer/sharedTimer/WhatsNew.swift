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
    static let contentVersion = "1.0.15"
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
        case newYear, christmas, holidays, newLook, sharedTab

        /// The celebration pages sit on the moment's own sky; the rest on the room.
        var isCelebration: Bool {
            switch self {
            case .newYear, .christmas, .holidays: true
            case .newLook, .sharedTab: false
            }
        }
    }

    struct Feature: Identifiable {
        let id: Int
        let title: String
        let body: String
        let art: Art
    }

    /// 1.0.15: a page per occasion (owner's pick B, 2026-12-18, canvas
    /// https://claude.ai/artifact/4FYzDifvBtn2YMEQ9bBefe): New Year, Christmas and
    /// Holidays (their own presets since 2026-12-18; the scenes read them), every other occasion, then the Glass
    /// Room's tabs and Shared. Write the 1.0.15 release notes to match these pages.
    /// 1.0.14's scheduled-sequence and tall-widget scenes are in git history.
    static let features: [Feature] = [
        Feature(id: 0, title: String(localized: "Count down to New Year together"),
                body: String(localized: "A celebration ends in fireworks, your message and emoji, for everyone you share it with, at each person's own midnight."),
                art: .newYear),
        Feature(id: 1, title: String(localized: "Christmas, your way"),
                body: String(localized: "Make a celebration with your own message and emoji. It rains 🎄🎁⭐ when the moment comes."),
                art: .christmas),
        Feature(id: 2, title: String(localized: "Every holiday, birthday and launch"),
                body: String(localized: "Pick confetti, fireworks, emoji rain or a calm glow. Birthdays come back every year."),
                art: .holidays),
        Feature(id: 3, title: String(localized: "A new look"),
                body: String(localized: "Mine, Shared and History each have a tab. Tap + for a timer, countdown, sequence or celebration."),
                art: .newLook),
        Feature(id: 4, title: String(localized: "See who's on each timer"),
                body: String(localized: "The Shared tab shows who you share with, who changed what, and who asks to join."),
                art: .sharedTab)
    ]
}

struct WhatsNewView: View {
    let onDone: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var features: [WhatsNew.Feature] { WhatsNew.features }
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
            Spacer(minLength: 12)
            ScaledIllustration(art: feature.art, isActive: isActive)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 26)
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
            // The effect plays from zero of this loop. Floored to the period so it's the
            // same date on every frame of a loop (the effect restarts when it changes).
            let burst = anchor.addingTimeInterval((seconds / period).rounded(.down) * period + 3)
            Group {
                switch art {
                case .newYear:
                    let values = NewCelebrationSheet.values(for: .newYear)
                    CelebrationScene(t: t, period: period, name: values.name, message: values.message,
                                     emoji: values.emoji, effect: values.effect, burst: burst, playing: isActive)
                case .christmas:
                    let values = NewCelebrationSheet.values(for: .christmas)
                    CelebrationScene(t: t, period: period, name: values.name, message: values.message,
                                     emoji: values.emoji, effect: values.effect, burst: burst, playing: isActive)
                case .holidays:
                    let values = NewCelebrationSheet.values(for: .holidays)
                    CelebrationScene(t: t, period: period, name: values.name, message: values.message,
                                     emoji: values.emoji, effect: values.effect, burst: burst, playing: isActive)
                case .newLook:
                    NewLookScene(t: t)
                case .sharedTab:
                    SharedTabScene(t: t)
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

/// A celebration's card counting down its last three seconds with the people on it,
/// then the moment: the app's own effect (behind the glass, so it never covers the
/// words), the emoji and the message.
private struct CelebrationScene: View {
    let t: Double
    let period: Double
    let name: String
    let message: String
    let emoji: String
    let effect: Celebration.Effect
    let burst: Date
    /// Off the page, the effect isn't mounted (it runs its own timeline).
    let playing: Bool

    var body: some View {
        let seconds = t * period
        let reached = seconds >= 3
        ZStack {
            if reached && playing {
                CelebrationEffect(effect: effect, emoji: Celebration.emoji(from: emoji), start: burst)
                    .frame(width: 300, height: 260)
                    // Fireworks burst in the frame's upper half, where the card sits: lift
                    // them above it. Rain and confetti fall past the card as they are.
                    .offset(y: effect == .fireworks ? -70 : 0)
            }
            VStack(spacing: 7) {
                Text(name).skyLabel(9).opacity(0.8).lineLimit(1)
                if reached {
                    Text(verbatim: emoji).font(.system(size: 28))
                    Text(message)
                        .font(.system(size: 19, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                } else {
                    Text(verbatim: String(format: "0:%02d", max(1, 3 - Int(seconds))))
                        .skyDigits(40, weight: .light)
                        .monospacedDigit()
                    GlassAvatars(initials: ["Y", "M", "S"], size: 20)
                }
            }
            .padding(.horizontal, 14)
            .frame(width: 212, height: 132)
            .glassPane(radius: 24, light: true)
            // A small bump at zero, drawn from `t` (an implicit animation cross-faded the
            // digits into the message, both half-visible at once).
            .scaleEffect(1 + 0.05 * sin(.pi * ramp(seconds, 3, 3.5)))
        }
        .frame(width: 260, height: 210)
    }
}

/// Mine in the new look: three timer cards with their rings draining, and the tab bar
/// underneath with "+" in its own circle.
private struct NewLookScene: View {
    let t: Double

    var body: some View {
        let rows: [(name: String, time: String, color: Color, symbol: String, fraction: Double)] = [
            (String(localized: "Pasta"), String(format: "%d:%02d", (492 - Int(t * 8)) / 60, (492 - Int(t * 8)) % 60), GlassRoom.ember, "timer", 0.62 - 0.08 * t),
            (String(localized: "Focus"), "21:40", GlassRoom.dusk, "arrow.triangle.2.circlepath", 0.85),
            (NewCelebrationSheet.values(for: .newYear).name, String(localized: "\(13)d \(4)h"), GlassRoom.night, "sparkles", 0.22)
        ]
        VStack(spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let shown = ramp(t, 0.02 + Double(index) * 0.06, 0.1 + Double(index) * 0.06)
                HStack(spacing: 9) {
                    GlassRing(color: row.color, fraction: row.fraction, symbol: row.symbol, size: 28)
                    Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: row.time).font(.system(size: 17, weight: .light)).monospacedDigit()
                }
                .padding(.horizontal, 10)
                .frame(height: 42)
                .glassPane(radius: 16)
                .opacity(shown)
                .offset(y: 6 * (1 - shown))
            }
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    ForEach(Array(["Mine", "Shared", "History"].enumerated()), id: \.offset) { index, title in
                        Text(LocalizedStringKey(title))
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(Capsule().fill(.white.opacity(index == 0 ? 0.18 : 0)))
                    }
                }
                .padding(3)
                .glassPane(radius: 16, light: true)
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .glassPane(radius: 16, light: true)
            }
            .padding(.top, 3)
            .opacity(ramp(t, 0.2, 0.3))
        }
        .frame(width: 236)
        .frame(width: 260, height: 210)
    }
}

/// The Shared tab: a New Year countdown you share, who's on it and who last changed it,
/// then someone asking to join.
private struct SharedTabScene: View {
    let t: Double

    var body: some View {
        let request = ramp(t, 0.35, 0.45)
        VStack(alignment: .leading, spacing: 7) {
            Text("You share")
                .font(.system(size: 9, weight: .semibold)).tracking(1.2).textCase(.uppercase)
                .foregroundStyle(GlassRoom.sectionInk)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(NewCelebrationSheet.values(for: .newYear).name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(String(localized: "\(13)d \(4)h")).font(.system(size: 15, weight: .light)).monospacedDigit()
                }
                HStack(spacing: 6) {
                    GlassAvatars(initials: ["Y", "M", "S"], size: 18)
                    Text(String(localized: "\(String(localized: "Mom")) extended"))
                        .font(.system(size: 10)).foregroundStyle(GlassRoom.sub).lineLimit(1)
                        .opacity(ramp(t, 0.15, 0.25))
                }
            }
            .padding(11)
            .glassPane(radius: 16)
            HStack {
                Text(String(localized: "\(String(localized: "Grandpa")) asks to join"))
                    .font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text("Review").font(.system(size: 11, weight: .semibold)).foregroundStyle(GlassRoom.peach)
            }
            .padding(11)
            .glassPane(radius: 16)
            .opacity(request)
            .offset(y: 6 * (1 - request))
        }
        .frame(width: 236)
        .frame(width: 260, height: 210)
    }
}
