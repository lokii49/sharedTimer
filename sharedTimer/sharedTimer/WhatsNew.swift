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
    static let contentVersion = "1.0.13"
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

    /// 1.0.13: Show on Screen (owner's pick A, 2026-12-11,
    /// https://claude.ai/artifact/2bUJ2Ch5yfs3JAh2qC6bAJ), then TV with AirPlay (owner's
    /// pick B, 2026-12-12, https://claude.ai/artifact/GdBo9LH7SN62rmdDsFyW97). A scan
    /// gives people their own copy, so the text says "their own countdown", never
    /// "follow it". The AirPlay page says what the release notes say.
    static let features: [Feature] = [
        Feature(id: 0, title: String(localized: "Show on Screen"),
                body: String(localized: "Put one timer on an iPad, a TV or any browser, big enough for the room. People scan its code for their own countdown on their phones, no app needed. Find it under Share.")),
        Feature(id: 1, title: String(localized: "TV with AirPlay"),
                body: String(localized: "Send a timer to an AirPlay TV without mirroring, then lock your phone or put it down. When it ends, the TV plays the alarm. If nobody stops it within a minute, your phone rings."))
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

    private var period: Double { [8, 8][index] }
    private var restingT: Double { [0.9, 0.9][index] }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !isActive)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let t = reduceMotion ? restingT : (seconds.truncatingRemainder(dividingBy: period)) / period
            Group {
                if index == 1 {
                    TVAirPlayScene(t: t)
                } else {
                    ShowOnScreenScene(t: t, seconds: reduceMotion ? 0 : seconds)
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

/// A TV showing one timer in Corner, its QR card bottom-right; a phone rises in front,
/// "scans" it, and shows its own copy counting down.
private struct ShowOnScreenScene: View {
    let t: Double
    let seconds: Double

    var body: some View {
        let left = 10_919 - Int(seconds.truncatingRemainder(dividingBy: 3600))
        let clock = String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
        let phone = ramp(t, 0.35, 0.5)
        let scanned = ramp(t, 0.6, 0.7)
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    LinearGradient(colors: Sky.dusk.stops(drain: 0.3), startPoint: .top, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "TIMER").skyLabel(6).opacity(0.75)
                        Text(verbatim: "Bake sale ends").font(.system(size: 9, weight: .semibold))
                        Text(verbatim: clock).skyDigits(34, weight: .thin).monospacedDigit()
                        Capsule().fill(.white.opacity(0.25)).frame(width: 120, height: 2)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 54, height: 2) }
                            .padding(.top, 8)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    FauxQR()
                        .frame(width: 34, height: 34)
                        .padding(5)
                        .background(.white, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .scaleEffect(1 + 0.08 * pulse(t, 0.5, 0.56, 0.62, 0.68))
                        .padding(10)
                }
                .frame(width: 236, height: 134)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.85), lineWidth: 3))
                Capsule().fill(.white.opacity(0.85)).frame(width: 60, height: 4).padding(.top, 8)
            }
            .offset(y: -18)

            VStack(spacing: 3) {
                Text(verbatim: "Bake sale ends").font(.system(size: 6, weight: .semibold)).opacity(scanned)
                Text(verbatim: clock).skyDigits(13, weight: .light).monospacedDigit().opacity(scanned)
            }
            .frame(width: 58, height: 104)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: Sky.ember.stops(drain: 0.1), startPoint: .top, endPoint: .bottom).opacity(0.25 + 0.75 * scanned))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.55 * (1 - scanned))))
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.9), lineWidth: 2))
            .offset(x: -70, y: 140 - 90 * phone)
            .opacity(phone)
        }
        .frame(width: 260, height: 210)
        .clipped()
    }
}

/// A TV playing a timer over AirPlay counts its last seconds, then shows "Time's up",
/// the overtime and "Alarm sounding" while sound waves pulse beside it; the phone in
/// front stays locked, the timer on the TV.
private struct TVAirPlayScene: View {
    let t: Double

    var body: some View {
        let finished = t >= 0.25
        let left = max(1, 3 - Int(t * 12))
        let over = Int((t - 0.25) * 8)
        let wave = finished ? (t * 4).truncatingRemainder(dividingBy: 1) : 0
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    if finished {
                        LinearGradient(colors: [Color(red: 0.14, green: 0.15, blue: 0.19), Color(red: 0.36, green: 0.37, blue: 0.43)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        LinearGradient(colors: Sky.dusk.stops(drain: 0.97), startPoint: .top, endPoint: .bottom)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: finished ? "TIME'S UP" : "TIMER").skyLabel(6)
                            .foregroundStyle(finished ? Sky.overtimeInk : .white.opacity(0.75))
                        Text(verbatim: "Bake sale ends").font(.system(size: 9, weight: .semibold))
                        Text(verbatim: finished ? String(format: "+00:%02d", over) : String(format: "0:%02d", left))
                            .skyDigits(34, weight: .thin).monospacedDigit()
                            .foregroundStyle(finished ? Sky.overtimeInk : .white)
                        // Under the time here (the TV draws it bottom-left), so the phone
                        // in front never covers it.
                        Label { Text(verbatim: "Alarm sounding") } icon: { Image(systemName: "speaker.wave.2.fill") }
                            .font(.system(size: 7, weight: .medium))
                            .foregroundStyle(Color(red: 1, green: 0.89, blue: 0.76))
                            .opacity(finished ? 1 : 0)
                            .padding(.top, 2)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    FauxQR()
                        .frame(width: 34, height: 34)
                        .padding(5)
                        .background(.white, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(10)
                }
                .frame(width: 216, height: 134)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.85), lineWidth: 3))
                Capsule().fill(.white.opacity(0.85)).frame(width: 60, height: 4).padding(.top, 8)
            }
            .offset(x: -14, y: -18)

            // Sound waves beside the TV, rippling outward while the alarm plays.
            ForEach(0..<3) { ring in
                let phase = (wave + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
                Circle()
                    .trim(from: 0.38, to: 0.62)
                    .stroke(Color(red: 1, green: 0.89, blue: 0.76), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(180))
                    .frame(width: 10 + 24 * phase, height: 10 + 24 * phase)
                    .opacity(finished ? (1 - phase) : 0)
            }
            .offset(x: 104, y: -24)

            VStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 11))
                Image(systemName: "airplayvideo").font(.system(size: 8)).opacity(0.8)
            }
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 46, height: 82)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.08, green: 0.09, blue: 0.16), Color(red: 0.13, green: 0.15, blue: 0.25)],
                                     startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.9), lineWidth: 2))
            .offset(x: -88, y: 62)
        }
        .frame(width: 260, height: 210)
        .clipped()
    }
}

/// A fixed, QR-looking pattern: three finder squares and a scatter of modules.
private struct FauxQR: View {
    var body: some View {
        Canvas { context, size in
            let n = 13
            let m = size.width / CGFloat(n)
            func cell(_ x: Int, _ y: Int) {
                context.fill(Path(CGRect(x: CGFloat(x) * m, y: CGFloat(y) * m, width: m, height: m)), with: .color(Color(red: 0.07, green: 0.1, blue: 0.23)))
            }
            for (ox, oy) in [(0, 0), (n - 5, 0), (0, n - 5)] {
                for i in 0..<5 { cell(ox + i, oy); cell(ox + i, oy + 4); cell(ox, oy + i); cell(ox + 4, oy + i) }
                cell(ox + 2, oy + 2)
            }
            var bits: UInt64 = 0x9E37_79B9_7F4A_7C15
            for y in 0..<n {
                for x in 0..<n where !(x < 6 && y < 6) && !(x > n - 7 && y < 6) && !(x < 6 && y > n - 7) {
                    bits = bits &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    if bits >> 61 & 1 == 1 { cell(x, y) }
                }
            }
        }
    }
}
