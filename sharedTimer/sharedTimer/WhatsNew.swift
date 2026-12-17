//
//  WhatsNew.swift
//  sharedTimer
//

import SwiftUI

/// Once-per-update "What's New" tour. 1.0.5 is "Afternoon Walk" (direction A of three
/// mockups, chosen 2026-10-18, https://claude.ai/artifact/N3mZkpafHZnp2gt9rADTnz): the
/// 1.0.4 "Sunrise Walk" ended at sunrise, so this one carries on through the day — the
/// sky runs from dusk's pale day end into the ember evening, a little more per page.
/// Main app only; also reachable any time from Settings → What's New → Replay.
enum WhatsNew {
    /// The version whose features the pages below describe. Bump it (and the pages)
    /// when a later release gets its own tour; a release without one shows nothing.
    static let contentVersion = "1.0.14"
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
        let show = shouldShow(seenVersion: defaults.string(forKey: seenVersionKey),
                              currentVersion: current,
                              // Data the Clip or Messages wrote before the app was ever
                              // installed isn't an update.
                              isExistingInstall: TimerStore.hasStoredData && !TimerStore.wasCreatedOutsideApp)
        defaults.set(current, forKey: seenVersionKey)
        return show
    }

    struct Feature: Identifiable {
        let id: Int
        let title: String
        let body: String
    }

    /// 1.0.14: the scheduled-sequence look (owner's pick D4 B, 2026-12-15), then the
    /// All Timers widget's extra-large portrait size (D2 B, iOS 27). Not mocked up for
    /// the owner (asked for with the release, 2026-12-15): the screenshots go to them
    /// with the TestFlight build. Each page says what the release notes say.
    /// 1.0.13's Show on Screen and TV with AirPlay scenes are in git history.
    static let features: [Feature] = [
        Feature(id: 0, title: String(localized: "See a sequence before it starts"),
                body: String(localized: "A sequence set to start later now shows each phase of a loop, when the whole run ends, and, when its alarms are already set, that they ring even if you don't open Timer again.")),
        Feature(id: 1, title: String(localized: "A tall All Timers widget"),
                body: String(localized: "On iOS 27, the All Timers widget also comes in an extra-large tall size that lists more of your timers at once."))
    ]
}

struct WhatsNewView: View {
    let onDone: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var features: [WhatsNew.Feature] { WhatsNew.features }
    private var isLast: Bool { page == features.count - 1 }

    /// Afternoon into evening: dusk's drained (day) end blending into a fresh ember sky,
    /// eased like a timer's own drain — the tour ends at sunset.
    private func skyColors(_ index: Int) -> [Color] {
        // A short tour (one or two pages) starts at the evening end, where the white text
        // reads best: page 1 keeps the look it shipped with as a one-page tour.
        let start = features.count <= 2 ? 0.7 : 0
        let t = features.count == 1 ? start : start + (1 - start) * Double(index) / Double(features.count - 1)
        return zip(Sky.dusk.drained, Sky.ember.fresh).map { $0.mixed(toward: $1, by: t * t).color }
    }

    var body: some View {
        ZStack {
            ForEach(features) { feature in
                LinearGradient(colors: skyColors(feature.id), startPoint: .top, endPoint: .bottom)
                    .opacity(feature.id == page ? 1 : 0)
            }
            .ignoresSafeArea()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: page)

            // The early pages are bright daytime sky (pale peach at the bottom); soft top and
            // bottom scrims keep the white text and the Continue pill readable.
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
            ScaledIllustration(index: feature.id, isActive: isActive)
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
    let index: Int
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Every page loops alike. Indexing a per-page array crashed as soon as a page was
    // added without growing it (UI audit B20).
    private var period: Double { 8 }
    private var restingT: Double { 0.9 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !isActive)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let t = reduceMotion ? restingT : (seconds.truncatingRemainder(dividingBy: period)) / period
            Group {
                if index == 1 {
                    TallWidgetScene(t: t, seconds: reduceMotion ? 0 : seconds)
                } else {
                    ScheduledPlanScene(t: t)
                }
            }
            .frame(width: 260, height: 210)
            // A picture of a TV with English words on it: drawn left to right in every
            // language, as the TV shows it (right-to-left flipped the waves into the TV).
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}

/// Illustrations are drawn at a fixed 260×210 design size, then enlarged up to 1.3× —
/// less on narrow phones (an SE has ~323pt of content width), never overflowing.
private struct ScaledIllustration: View {
    let index: Int
    let isActive: Bool

    var body: some View {
        GeometryReader { geo in
            let scale = min(1.3, geo.size.width / 260)
            WhatsNewIllustration(index: index, isActive: isActive)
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

/// Fades in over [inStart, inEnd] and out over [outStart, outEnd].
private func pulse(_ t: Double, _ inStart: Double, _ inEnd: Double, _ outStart: Double, _ outEnd: Double) -> Double {
    min(ramp(t, inStart, inEnd), 1 - ramp(t, outStart, outEnd))
}

/// A scheduled sequence's screen: "Scheduled" and the start time, the loop's phases
/// drawn in one by one as a strip, the run's end time, then the "alarms are set" line.
private struct ScheduledPlanScene: View {
    let t: Double

    private let phases: [(name: String, minutes: Double)] = [("Warm up", 5), ("Run", 20), ("Walk", 5), ("Run", 20), ("Cool down", 10)]

    var body: some View {
        let total = phases.reduce(0) { $0 + $1.minutes }
        let ends = ramp(t, 0.45, 0.55)
        let alarms = ramp(t, 0.6, 0.7)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "SCHEDULED").skyLabel(7).opacity(0.75)
            Text(verbatim: "Morning run").font(.system(size: 11, weight: .semibold))
            Text(verbatim: "7:00").skyDigits(40, weight: .thin).monospacedDigit()
            Text(verbatim: "EACH LOOP").skyLabel(6).opacity(0.7).padding(.top, 2)
            HStack(spacing: 3) {
                ForEach(Array(phases.enumerated()), id: \.offset) { index, phase in
                    let shown = ramp(t, 0.08 + Double(index) * 0.06, 0.14 + Double(index) * 0.06)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(red: 1, green: 0.72, blue: 0.45).opacity(index % 2 == 0 ? 0.6 : 0.95))
                        .overlay(alignment: .leading) {
                            Text(verbatim: phase.name).font(.system(size: 6, weight: .semibold))
                                .lineLimit(1).padding(.leading, 3).opacity(phase.minutes >= 10 ? 1 : 0)
                        }
                        .frame(width: max(10, 204 * phase.minutes / total), height: 18)
                        .opacity(shown)
                        .scaleEffect(x: 0.6 + 0.4 * shown, anchor: .leading)
                }
            }
            Text(verbatim: "Ends 8:00").font(.system(size: 8, weight: .medium)).opacity(0.9 * ends)
            Label { Text(verbatim: "Its alarms are set") } icon: { Image(systemName: "bell.fill") }
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color(red: 1, green: 0.89, blue: 0.76))
                .opacity(alarms)
        }
        .padding(14)
        .frame(width: 236, height: 196, alignment: .topLeading)
        .background(LinearGradient(colors: Sky.dusk.stops(drain: 0.05), startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.85), lineWidth: 2))
        .frame(width: 260, height: 210)
    }
}

/// A phone standing upright, filled by the tall All Timers widget: its rows (eight, as the
/// simulator showed; the real count depends on the screen) come
/// in one by one in the first third of the loop, then count down.
private struct TallWidgetScene: View {
    let t: Double
    let seconds: Double

    private let rows: [(name: String, left: Int)] = [
        ("Pasta", 412), ("Laundry", 2_710), ("Parking", 5_380), ("Bread proof", 3_605), ("Tea", 175),
        ("Meeting", 1_520), ("Pomodoro", 1_190), ("Oven", 950)
    ]

    var body: some View {
        let tick = Int(seconds) % 60
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "TIMERS").skyLabel(6).opacity(0.75).padding(.bottom, 3)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let shown = ramp(t, 0.02 + Double(index) * 0.03, 0.06 + Double(index) * 0.03)
                let left = max(0, row.left - tick)
                HStack(spacing: 2) {
                    Text(verbatim: row.name).font(.system(size: 7, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(verbatim: left >= 3600 ? String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
                                                : String(format: "%d:%02d", left / 60, left % 60))
                        .font(.system(size: 7.5, weight: .light)).monospacedDigit()
                }
                .frame(height: 18)
                .opacity(shown)
                .offset(y: 5 * (1 - shown))
                if index < rows.count - 1 {
                    Rectangle().fill(.white.opacity(0.18 * shown)).frame(height: 0.5)
                }
            }
        }
        .padding(8)
        .frame(width: 104, height: 180, alignment: .topLeading)
        .background(LinearGradient(colors: Sky.dusk.stops(drain: 0.2), startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        // The phone around it: tall, so the widget reads as tall.
        .frame(width: 116, height: 204)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.9), lineWidth: 2))
        .frame(width: 260, height: 210)
    }
}

