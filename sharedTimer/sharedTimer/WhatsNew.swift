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
    static let contentVersion = "1.0.16"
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
        case invites, whoIsOn

        /// A celebration page would sit on the moment's own sky (1.0.15's did); these
        /// sit on the room.
        var isCelebration: Bool {
            switch self {
            case .invites, .whoIsOn: false
            }
        }
    }

    struct Feature: Identifiable {
        let id: Int
        let title: String
        let body: String
        let art: Art
    }

    /// 1.0.16: sharing made easier, two pages (owner's pick B, 2026-12-20, canvas
    /// https://claude.ai/artifact/BgijkLwtw18moBqCX23hmf): joining, then who's on a timer.
    /// Write the 1.0.16 release notes to match. 1.0.15's celebration, new-look and Shared
    /// tab scenes are in git history.
    static let features: [Feature] = [
        Feature(id: 0, title: String(localized: "Invites say who and what"),
                body: String(localized: "See who invited you and whether you can change the timer. Not Now takes it off your phone, so its changes stop coming."),
                art: .invites),
        Feature(id: 1, title: String(localized: "Tap to see who's on it"),
                body: String(localized: "On a shared timer, tap the line under the time: who joined, who asks to join, and what each person can do."),
                art: .whoIsOn)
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
            Group {
                switch art {
                case .invites:
                    InvitesScene(t: t)
                case .whoIsOn:
                    WhoIsOnScene(t: t)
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

/// An invite: who sent it, the rights, Add or Not Now; then a timer still joining,
/// waiting in Shared for iCloud.
private struct InvitesScene: View {
    let t: Double

    var body: some View {
        let card = ramp(t, 0.02, 0.12)
        let joining = ramp(t, 0.4, 0.5)
        let mom = String(localized: "Mom")
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    GlassAvatars(initials: SharedRoom.initials([mom]), size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(localized: "\(mom) invited you"))
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        Text(String(localized: "Pasta")).font(.system(size: 10)).foregroundStyle(GlassRoom.sub).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("View only")
                        .font(.system(size: 9, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(.white.opacity(0.16)))
                }
                HStack(spacing: 6) {
                    Text("Add to My Timers")
                        .font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(GlassRoom.ink)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(Capsule().fill(.white))
                    Text("Not Now")
                        .font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 72, height: 28)
                        .background(Capsule().fill(.white.opacity(0.14)))
                }
            }
            .padding(11)
            .glassPane(radius: 18)
            .opacity(card)
            .offset(y: 6 * (1 - card))
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath.icloud")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(GlassRoom.peach)
                Text(String(localized: "Joining “\(String(localized: "Focus"))”…"))
                    .font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text("Shared").font(.system(size: 9, weight: .semibold)).foregroundStyle(GlassRoom.peach)
            }
            .padding(.horizontal, 11).frame(height: 40)
            .glassPane(radius: 16)
            .opacity(joining)
            .offset(y: 6 * (1 - joining))
        }
        .frame(width: 236)
        .frame(width: 260, height: 210)
    }
}

/// A shared timer's screen: the people line under the time is tapped, and People opens
/// with who's on it and someone asking to join.
private struct WhoIsOnScene: View {
    let t: Double

    var body: some View {
        let tap = ramp(t, 0.28, 0.34) * (1 - ramp(t, 0.36, 0.42))
        let people = ramp(t, 0.36, 0.48)
        let mom = String(localized: "Mom"), grandpa = String(localized: "Grandpa")
        let left = 462 - Int(t * 8)
        VStack(spacing: 7) {
            VStack(spacing: 4) {
                Text(String(localized: "Pasta")).skyLabel(8).opacity(0.85).lineLimit(1)
                Text(verbatim: String(format: "%02d:%02d", left / 60, left % 60))
                    .font(.system(size: 30, weight: .light)).monospacedDigit()
                HStack(spacing: 6) {
                    GlassAvatars(initials: SharedRoom.initials([String(localized: "You"), mom]), size: 18)
                    // Built as the detail screen builds it (SharedRoom.detailLine).
                    Text([String(localized: "\(grandpa) asks to join"),
                          [String(localized: "You"), mom].formatted(.list(type: .and, width: .narrow))].joined(separator: " · "))
                        .font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).opacity(0.75)
                }
                .padding(.leading, 4).padding(.trailing, 10).frame(height: 28)
                .glassPane(radius: 14, light: true)
                .scaleEffect(1 - 0.05 * tap)
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.14, green: 0.19, blue: 0.37), Color(red: 0.35, green: 0.15, blue: 0.28)],
                                     startPoint: .top, endPoint: .bottom)))
            VStack(alignment: .leading, spacing: 5) {
                Text(String(localized: "People · \(String(localized: "Pasta"))"))
                    .font(.system(size: 9, weight: .semibold)).frame(maxWidth: .infinity)
                let rows: [(String, String?, String?)] = [(String(localized: "You"), String(localized: "Owner"), nil),
                                                          (mom, nil, String(localized: "Can change"))]
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 7) {
                        GlassAvatars(initials: SharedRoom.initials([row.0]), size: 18)
                        Text(row.0).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        if let role = row.1 { Text(role).font(.system(size: 9)).foregroundStyle(GlassRoom.sub).lineLimit(1) }
                        Spacer(minLength: 4)
                        if let rights = row.2 {
                            Text(rights).font(.system(size: 8, weight: .semibold)).lineLimit(1)
                                .padding(.horizontal, 6).frame(height: 16)
                                .background(Capsule().fill(.white.opacity(0.16)))
                        }
                    }
                }
                HStack {
                    Text(String(localized: "\(grandpa) asks to join"))
                        .font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    Text("Let Them View").font(.system(size: 8, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 18)
                        .background(Capsule().fill(Color(red: 0.23, green: 0.11, blue: 0.06)))
                }
                .foregroundStyle(Color(red: 0.23, green: 0.11, blue: 0.06))
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.99, green: 0.89, blue: 0.81)))
            }
            .padding(9)
            .glassPane(radius: 16)
            .opacity(people)
            .offset(y: 10 * (1 - people))
        }
        .frame(width: 236)
        .frame(width: 260, height: 210)
    }
}
