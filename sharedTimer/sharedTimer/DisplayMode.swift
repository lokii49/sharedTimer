//
//  DisplayMode.swift
//  sharedTimer
//
//  "Show on Screen" (owner's picks 2026-12-11, canvas
//  https://claude.ai/artifact/6i8ZehN4ngZkVfUoPdciS6): one timer full screen for a room —
//  a TV through AirPlay, an iPad on a stand — with its QR code, in one of three layouts
//  the person picks: Corner (landscape, QR card in the corner), Split (landscape, QR on
//  its own panel) and Portrait (vertical screens). App only.
//
//  Read-only: it never saves, arms or pushes. It shows the stored copy, re-derived each
//  second, and reloads when the store changes elsewhere. The QR is always the snapshot
//  link (the 2026-10-18 rule): people who scan get their own copy and can't pause yours.
//

import SwiftUI
import UIKit

enum DisplayLayout: String, CaseIterable, Identifiable {
    case corner, split, portrait

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .corner: "Corner"
        case .split: "Split"
        case .portrait: "Portrait"
        }
    }

    var systemImage: String {
        switch self {
        case .corner: "rectangle.inset.bottomtrailing.filled"
        case .split: "rectangle.split.2x1"
        case .portrait: "rectangle.portrait"
        }
    }

    /// The size the layout is drawn at; everything scales from it to the screen.
    var canvas: CGSize {
        self == .portrait ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720)
    }

    /// Last picked, on this phone only.
    static let storageKey = "displayModeLayout"
    static let showsQRKey = "displayModeShowsQR"
}

/// What the screen says at a moment: pure, so the states are unit-tested.
struct DisplayContent: Equatable {
    enum Status: Equatable { case running, paused, pending, finished }

    var status: Status
    /// The small-caps word above the title ("Countdown", "Paused", "Time's up"…).
    var caption: String
    var title: String
    /// Corner's single line ("99d 07:38:12", "+02:13", a start time).
    var digits: String
    /// Split and Portrait: the day count on its own line ("99d"), nil under a day.
    var days: String?
    /// Split and Portrait's second line: the rest of `digits` when `days` is set.
    var clock: String
    /// When it ends or starts, or the sequence's phase.
    var detail: String?
    /// 0…1, how much of the run has passed; nil when there's no bar to draw.
    var elapsed: Double?
    var isOvertime: Bool

    static func make(_ stored: TimerPayload, at now: Date, acknowledgedEnd: Date? = nil) -> DisplayContent {
        let payload = stored.advancedSequence(at: now)
        let kindWord = payload.kind == .countdown ? String(localized: "Countdown") : String(localized: "Timer")

        if payload.isPending(at: now), let start = payload.scheduledStartDate {
            let when = Sky.pendingStartText(for: start, at: now)
            return DisplayContent(status: .pending, caption: String(localized: "Scheduled"), title: payload.label,
                                  digits: when, days: nil, clock: when,
                                  detail: payload.sequence.map(Sky.pendingSequenceCaption), elapsed: nil, isOvertime: false)
        }

        let remaining = payload.pausedRemaining.map { max(0, $0) } ?? max(0, payload.endDate.timeIntervalSince(now))
        let phase = payload.sequence != nil ? payload.sequenceCaption : nil

        if payload.isPaused {
            let split = Self.split(remaining)
            return DisplayContent(status: .paused, caption: String(localized: "Paused"), title: payload.label,
                                  digits: TimeFormat.remaining(remaining), days: split.days, clock: split.clock,
                                  detail: phase, elapsed: 1 - payload.progress(at: now), isOvertime: false)
        }

        if remaining <= 0 {
            // Overtime stops once someone tapped Stop or Done for this finish.
            let acknowledged = acknowledgedEnd.map { abs($0.timeIntervalSince(payload.endDate)) < 1 } ?? false
                || TimerStore.isFinishAcknowledged(id: payload.id)
            let over = acknowledged ? nil : payload.overtime(at: now)
            let text = over.map { "+" + TimeFormat.remaining($0) } ?? TimeFormat.remaining(0)
            return DisplayContent(status: .finished, caption: String(localized: "Time's up"), title: payload.label,
                                  digits: text, days: nil, clock: text,
                                  detail: Self.endText(payload, finished: true), elapsed: nil, isOvertime: over != nil)
        }

        let split = Self.split(remaining)
        return DisplayContent(status: .running, caption: kindWord, title: payload.label,
                              digits: TimeFormat.remaining(remaining), days: split.days, clock: split.clock,
                              detail: phase ?? Self.endText(payload, finished: false),
                              elapsed: 1 - payload.progress(at: now), isOvertime: false)
    }

    /// "99d" + "07:38:12" beyond a day, else no day line.
    static func split(_ remaining: TimeInterval) -> (days: String?, clock: String) {
        let total = max(0, Int(remaining))
        let days = total / 86400
        guard days > 0 else { return (nil, TimeFormat.remaining(remaining)) }
        let rest = total % 86400
        let clock = String(format: "%02d:%02d:%02d", rest / 3600, (rest % 3600) / 60, rest % 60)
        return (String(localized: "\(days)d", comment: "Compact days"), clock)
    }

    private static func endText(_ payload: TimerPayload, finished: Bool) -> String {
        let end = payload.endDate
        let sameDay = Calendar.current.isDateInToday(end)
        let when = sameDay ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        if finished { return String(localized: "Ended \(when)") }
        return payload.kind == .countdown ? when : String(localized: "Ends \(when)")
    }
}

// MARK: - Setup, in the share sheet

/// "Show on Screen" in the share sheet: pick a layout and whether to show the QR code,
/// then Start.
struct DisplayModeSetup: View {
    static let startID = "DisplayModeSetup.start"
    let payload: TimerPayload
    /// Called once the panel has opened, so the sheet can bring Start into view.
    var onExpand: () -> Void = {}
    @AppStorage(DisplayLayout.storageKey) private var layout: DisplayLayout = .corner
    @AppStorage(DisplayLayout.showsQRKey) private var showsQR = true
    @State private var expanded = false
    @State private var presenting = false

    var body: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation { expanded.toggle() }
                if expanded {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        onExpand()
                    }
                }
            } label: {
                Label("Show on Screen", systemImage: "tv")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)
            .accessibilityIdentifier("ShowOnScreen")

            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Fills this screen with the timer and its QR code, and keeps it on. Mirror it to a TV with AirPlay.")
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                        .fixedSize(horizontal: false, vertical: true)
                    DisplayLayoutPicker(layout: $layout, identifierPrefix: "SetupLayout-")
                    if DisplayQR.url(for: payload) != nil {
                        Toggle("Show QR code", isOn: $showsQR)
                            .font(.subheadline)
                            .tint(.green)
                    }
                    Button {
                        presenting = true
                    } label: {
                        Text("Start").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                    .accessibilityIdentifier("StartDisplay")
                    .id(Self.startID)
                }
                .padding(16)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
        .fullScreenCover(isPresented: $presenting) {
            DisplayModeView(payload: payload)
        }
    }
}

struct DisplayLayoutPicker: View {
    @Binding var layout: DisplayLayout
    /// UI tests tell the share sheet's picker from the screen's.
    var identifierPrefix = "Layout-"

    var body: some View {
        HStack(spacing: 8) {
            ForEach(DisplayLayout.allCases) { option in
                Button {
                    layout = option
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: option.systemImage)
                        Text(option.title).font(.caption)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(layout == option ? Sky.room : .white)
                    .background(layout == option ? Color.white : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(layout == option ? .isSelected : [])
                .accessibilityIdentifier("\(identifierPrefix)\(option.rawValue)")
            }
        }
    }
}

enum DisplayQR {
    /// The snapshot link, when one may be shown: never for a timer shared with this
    /// phone view-only (the share sheet's rule), never past the QR size limit.
    static func url(for payload: TimerPayload) -> URL? {
        guard !TimerStore.isReadOnly(id: payload.id),
              payload.sequence.map(TimerSequenceWire.isValid) ?? true else { return nil }
        let url = payload.url()
        return QRCode.fits(url) ? url : nil
    }
}

// MARK: - The screen

struct DisplayModeView: View {
    @State private var payload: TimerPayload
    @AppStorage(DisplayLayout.storageKey) private var layout: DisplayLayout = .corner
    @AppStorage(DisplayLayout.showsQRKey) private var showsQR = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared
    @State private var showingControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var idleTimerWasDisabled = false
    @State private var acknowledgedEnd: Date?

    init(payload: TimerPayload) {
        _payload = State(initialValue: payload)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let content = DisplayContent.make(payload, at: context.date, acknowledgedEnd: acknowledgedEnd)
            let current = payload.advancedSequence(at: context.date)
            GeometryReader { proxy in
                let canvas = layout.canvas
                let scale = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
                ZStack {
                    LinearGradient(colors: Sky.colors(for: current, at: context.date), startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                    // Split's dark QR panel runs to the screen's edge on a screen wider
                    // than the layout, instead of the sky showing again beyond it.
                    if layout == .split && showsQR && DisplayQR.url(for: current) != nil {
                        Sky.room
                            .frame(width: (proxy.size.width - canvas.width * scale) / 2 + DisplayCanvas.splitPanelWidth * scale)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .ignoresSafeArea()
                    }
                    DisplayCanvas(layout: layout, content: content,
                                  qr: showsQR ? DisplayQR.url(for: current).flatMap(QRCode.image(for:)) : nil,
                                  u: scale)
                        .frame(width: canvas.width * scale, height: canvas.height * scale)
                    if (canvas.width > canvas.height) != (proxy.size.width > proxy.size.height) && showingControls {
                        Label(layout == .portrait ? LocalizedStringKey("Turn the screen upright for this layout") : LocalizedStringKey("Turn the screen sideways for this layout"),
                              systemImage: "rotate.right")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassEffect(.regular, in: Capsule())
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 24)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture { revealControls() }
        .overlay(alignment: .top) { if showingControls { controls } }
        .overlay(alignment: .bottom) { if alarm.isPlaying || vibration.isVibrating { stopBar } }
        .animation(.easeOut(duration: 0.25), value: showingControls)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            reload()
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        }
        // iOS clears nothing on its own here, but another screen's keep-awake switch
        // turns the idle timer back on when it goes away: re-assert on every return.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                UIApplication.shared.isIdleTimerDisabled = true
                reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in reload() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Done") { dismiss() }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("DisplayDone")
            Spacer(minLength: 8)
            DisplayLayoutPicker(layout: $layout)
                .frame(maxWidth: 300)
                .onChange(of: layout) { _, _ in scheduleHide() }
            if DisplayQR.url(for: payload) != nil {
                Button {
                    showsQR.toggle()
                    scheduleHide()
                } label: {
                    Image(systemName: showsQR ? "qrcode" : "qrcode.viewfinder")
                        .frame(width: 44, height: 44)
                        .background(showsQR ? Color.white.opacity(0.25) : Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show QR code")
                .accessibilityValue(showsQR ? Text("On") : Text("Off"))
            }
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// The finish loop (no AlarmKit) sounds from the list behind this screen, whose
    /// banner this cover hides: Stop has to be here too.
    private var stopBar: some View {
        HStack {
            Label("Time's up", systemImage: "alarm.fill")
                .font(.headline)
            Spacer()
            Button("Stop") {
                alarm.stop()
                vibration.stop()
                TimerStore.acknowledgeFinish(id: payload.id)
                acknowledgedEnd = payload.advancedSequence().endDate
            }
            .buttonStyle(.glassPill)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .frame(maxWidth: 420)
        .padding(.bottom, 24)
    }

    private func reload() {
        if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }) {
            payload = stored
        }
    }

    private func revealControls() {
        showingControls.toggle()
        if showingControls { scheduleHide() }
    }

    /// Controls fade after a few seconds, so the screen is just the timer — but stay
    /// for VoiceOver, which has to reach Done.
    private func scheduleHide() {
        hideTask?.cancel()
        guard !UIAccessibility.isVoiceOverRunning else { return }
        #if DEBUG
        // UI tests hide them with a tap instead, so a fade can't race a tap.
        if ProcessInfo.processInfo.arguments.contains("-DisplayControlsStay") { return }
        #endif
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            showingControls = false
        }
    }
}

/// The three layouts, drawn in canvas points times `u` (the screen's scale), so text
/// stays sharp at any size.
private struct DisplayCanvas: View {
    static let splitPanelWidth: CGFloat = 460
    let layout: DisplayLayout
    let content: DisplayContent
    let qr: UIImage?
    let u: CGFloat

    var body: some View {
        switch layout {
        case .corner: corner
        case .split: split
        case .portrait: portrait
        }
    }

    // MARK: Corner

    private var corner: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 6 * u) {
                caption(15)
                Spacer().frame(height: 44 * u)
                title(46, lines: 2)
                digits(content.digits, size: 140)
                if let detail = content.detail {
                    Text(detail)
                        .font(.system(size: 22 * u, weight: .light))
                        .opacity(0.8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.top, 14 * u)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 64 * u)
            .padding(.top, 52 * u)
            .padding(.trailing, 64 * u)

            if let elapsed = content.elapsed {
                progressBar(elapsed, width: qr == nil ? 1152 : 760)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 64 * u)
                    .padding(.bottom, 64 * u)
            }

            if let qr {
                qrCard(qr, side: 200)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(56 * u)
            }
        }
    }

    // MARK: Split

    private var split: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10 * u) {
                caption(15)
                bigNumbers(days: 220, clock: 72, alignment: .leading)
                title(40, lines: 2)
                    .padding(.top, 28 * u)
                detailText(20)
            }
            .padding(64 * u)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            if let qr {
                VStack(spacing: 26 * u) {
                    qrImage(qr, side: 296)
                        .padding(16 * u)
                        .background(.white, in: RoundedRectangle(cornerRadius: 24 * u))
                    VStack(spacing: 8 * u) {
                        Text("Take it with you")
                            .font(.system(size: 28 * u, weight: .semibold))
                        Text("Scan with your camera. It opens on your phone, no app needed.")
                            .font(.system(size: 18 * u, weight: .light))
                            .opacity(0.72)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 48 * u)
                .frame(width: Self.splitPanelWidth * u)
                .frame(maxHeight: .infinity)
                .background(Sky.room)
            }
        }
    }

    // MARK: Portrait

    private var portrait: some View {
        VStack(spacing: 0) {
            caption(16)
            title(56, lines: 3)
                .multilineTextAlignment(.center)
                .padding(.top, 18 * u)
            bigNumbers(days: 280, clock: 64, alignment: .center)
                .padding(.top, 64 * u)
            detailText(20)
                .multilineTextAlignment(.center)
                .padding(.top, 14 * u)
            Spacer(minLength: 0)
            if let qr {
                HStack(spacing: 22 * u) {
                    qrImage(qr, side: 176)
                    VStack(alignment: .leading, spacing: 6 * u) {
                        Text("Scan to follow along")
                            .font(.system(size: 24 * u, weight: .semibold))
                        Text("Opens on your phone. No app needed.")
                            .font(.system(size: 15 * u))
                            .opacity(0.7)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Sky.room)
                .padding(.leading, 16 * u)
                .padding(.trailing, 28 * u)
                .padding(.vertical, 16 * u)
                .background(.white, in: RoundedRectangle(cornerRadius: 24 * u))
            }
        }
        .padding(.horizontal, 64 * u)
        .padding(.top, 88 * u)
        .padding(.bottom, 72 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Pieces

    private func caption(_ size: CGFloat) -> some View {
        Text(content.caption)
            .font(.system(size: size * u, weight: .semibold))
            .tracking(0.14 * size * u)
            .textCase(.uppercase)
            .foregroundStyle(content.isOvertime ? Sky.overtimeInk : .white.opacity(0.75))
    }

    private func title(_ size: CGFloat, lines: Int) -> some View {
        Text(content.title)
            .font(.system(size: size * u))
            .lineLimit(lines)
            .minimumScaleFactor(0.5)
    }

    private func digits(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size * u, weight: .thin))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.3)
            .foregroundStyle(content.isOvertime ? Sky.overtimeInk : .white)
            .accessibilityLabel("\(content.caption), \(content.digits)")
    }

    @ViewBuilder
    private func bigNumbers(days: CGFloat, clock: CGFloat, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4 * u) {
            if let dayText = content.days {
                digits(dayText, size: days)
                digits(content.clock, size: clock)
            } else {
                // Under a day the time itself takes the big line.
                digits(content.clock, size: content.status == .pending ? clock * 1.2 : days * 0.62)
            }
        }
    }

    @ViewBuilder
    private func detailText(_ size: CGFloat) -> some View {
        if let detail = content.detail {
            Text(detail)
                .font(.system(size: size * u, weight: .light))
                .opacity(0.8)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
        }
    }

    private func progressBar(_ elapsed: Double, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.18))
            Capsule().fill(.white.opacity(0.85))
                .frame(width: width * u * min(1, max(0, elapsed)))
        }
        .frame(width: width * u, height: 4 * u)
        .accessibilityHidden(true)
    }

    private func qrImage(_ image: UIImage, side: CGFloat) -> some View {
        Image(uiImage: image)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: side * u, height: side * u)
            .accessibilityLabel("QR code for \(content.title)")
    }

    private func qrCard(_ image: UIImage, side: CGFloat) -> some View {
        VStack(spacing: 12 * u) {
            qrImage(image, side: side)
            Text("Scan to count down on your phone")
                .font(.system(size: 16 * u, weight: .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("No app needed")
                .font(.system(size: 12 * u))
                .opacity(0.65)
        }
        .foregroundStyle(Sky.room)
        .padding(18 * u)
        .frame(width: 236 * u)
        .background(.white, in: RoundedRectangle(cornerRadius: 22 * u))
    }
}
