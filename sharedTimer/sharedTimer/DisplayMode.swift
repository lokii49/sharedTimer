//
//  DisplayMode.swift
//  sharedTimer
//
//  "Show on Screen" (owner's picks 2026-12-11, canvas
//  https://claude.ai/artifact/6i8ZehN4ngZkVfUoPdciS6): one timer full screen for a room —
//  a TV through AirPlay, an iPad on a stand — with its QR code. The screen's shape picks
//  the layout (owner, 2026-12-11): wider than tall is Corner (QR card in the corner),
//  taller than wide is Portrait (a vertical sign). It changes as the screen turns. App only.
//
//  Read-only: it never saves, arms or pushes, except the open iPhone Duo's controls half
//  (DisplayStandPane, 1.0.17), which changes the timer through the Lock Screen card's
//  path. It shows the stored copy, re-derived each second, and reloads when the store
//  changes elsewhere. The QR is always the snapshot
//  link (the 2026-10-18 rule): people who scan get their own copy and can't pause yours.
//

import SwiftUI
import UIKit

enum DisplayLayout: String {
    case corner, portrait

    /// Wider than tall: Corner. Otherwise (a phone held upright, a vertical screen): Portrait.
    static func fitting(_ size: CGSize) -> DisplayLayout {
        size.width > size.height ? .corner : .portrait
    }

    /// The size the layout is drawn at; everything scales from it to the screen. The short
    /// side is fixed and the long side grows to the screen's shape, so a phone held sideways
    /// (19.5:9) fills edge to edge. A squarer screen (an iPad) keeps the 16:9 or 9:16
    /// layout, centered.
    func canvas(for screen: CGSize) -> CGSize {
        let aspect = screen.height > 0 && screen.width > 0 ? screen.width / screen.height : 16 / 9
        switch self {
        case .corner: return CGSize(width: max(1280, 720 * aspect), height: 720)
        case .portrait: return CGSize(width: 720, height: max(1280, 720 / aspect))
        }
    }

    /// Whether the QR code shows, on this phone only.
    static let showsQRKey = "displayModeShowsQR"
}

/// Warn the room (1.0.18 A3, owner's pick A, 2026-12-26): as a running timer nears
/// its end, the whole sky behind the time turns amber, then red, with the time left
/// in words under the digits so colour is never the only sign. A setting on this
/// phone (never in the payload or CloudKit); the TV link carries it as `warn`.
/// Paused, scheduled and finished screens stay as they were. A run shorter than a
/// threshold wears that colour from its start.
struct RoomWarning: Equatable {
    enum Stage: Equatable { case none, amber, red }

    /// Seconds left when the sky turns amber, and red. `amberAt` > `redAt`.
    var amberAt: TimeInterval
    var redAt: TimeInterval

    static let enabledKey = "displayRoomWarning"
    static let amberKey = "displayRoomWarningAmber"
    static let redKey = "displayRoomWarningRed"
    static let amberChoices: [TimeInterval] = [120, 300, 600, 900]
    static let redChoices: [TimeInterval] = [30, 60, 120, 300]
    static let standard = RoomWarning(amberAt: 300, redAt: 60)

    /// The red choices that stay below an amber threshold.
    static func redChoices(below amberAt: TimeInterval) -> [TimeInterval] {
        redChoices.filter { $0 < amberAt }
    }

    /// A pair from stored or linked values, or nil when it isn't a valid pair.
    static func valid(amberAt: TimeInterval, redAt: TimeInterval) -> RoomWarning? {
        guard amberAt.isFinite, redAt.isFinite, redAt >= 1, amberAt > redAt, amberAt <= 86_400 else { return nil }
        return RoomWarning(amberAt: amberAt, redAt: redAt)
    }

    /// The setting on this phone: nil while it's off.
    static func stored(_ defaults: UserDefaults = .standard) -> RoomWarning? {
        guard defaults.bool(forKey: enabledKey) else { return nil }
        let amber = defaults.object(forKey: amberKey) as? Double ?? standard.amberAt
        let red = defaults.object(forKey: redKey) as? Double ?? standard.redAt
        return valid(amberAt: amber, redAt: red) ?? standard
    }

    func stage(remaining: TimeInterval) -> Stage {
        if remaining <= redAt { return .red }
        if remaining <= amberAt { return .amber }
        return .none
    }

    /// "5 min left", "30 sec left": the threshold just crossed, in words.
    static func words(_ threshold: TimeInterval) -> String {
        let seconds = Int(threshold.rounded())
        if seconds < 60 { return String(localized: "\(seconds) sec left", comment: "Show on Screen warning, under the time") }
        return String(localized: "\(seconds / 60) min left", comment: "Show on Screen warning, under the time")
    }

    /// The TV link's suffix: `&warn=<amber>,<red>` in whole seconds.
    var linkSuffix: String { "&warn=\(Int(amberAt)),\(Int(redAt))" }

    /// The sky for a stage, top to bottom (the board's colours).
    static func colors(_ stage: Stage) -> [Color]? {
        switch stage {
        case .none: nil
        case .amber: [Color(red: 0x3a / 255, green: 0x22 / 255, blue: 0x08 / 255),
                      Color(red: 0x8a / 255, green: 0x4b / 255, blue: 0x0c / 255),
                      Color(red: 0xf2 / 255, green: 0xa3 / 255, blue: 0x3a / 255)]
        case .red: [Color(red: 0x3a / 255, green: 0x08 / 255, blue: 0x10 / 255),
                    Color(red: 0x8a / 255, green: 0x14 / 255, blue: 0x24 / 255),
                    Color(red: 1, green: 0x4a / 255, blue: 0x4a / 255)]
        }
    }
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
    /// Portrait: the day count on its own line ("99d"), nil under a day.
    var days: String?
    /// Portrait's second line: the rest of `digits` when `days` is set.
    var clock: String
    /// When it ends or starts, or the sequence's phase.
    var detail: String?
    /// 0…1, how much of the run has passed; nil when there's no bar to draw.
    var elapsed: Double?
    var isOvertime: Bool
    /// The room warning's stage: only ever set on a running timer.
    var warning: RoomWarning.Stage = .none

    static func make(_ stored: TimerPayload, at now: Date, acknowledgedEnd: Date? = nil,
                     warning: RoomWarning? = nil) -> DisplayContent {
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
        let stage = warning?.stage(remaining: remaining) ?? .none
        var detail = phase ?? Self.endText(payload, finished: false)
        if let warning, stage != .none {
            let words = RoomWarning.words(stage == .red ? warning.redAt : warning.amberAt)
            detail = phase.map { "\(words) · \($0)" } ?? words
        }
        return DisplayContent(status: .running, caption: kindWord, title: payload.label,
                              digits: TimeFormat.remaining(remaining), days: split.days, clock: split.clock,
                              detail: detail, elapsed: 1 - payload.progress(at: now), isOvertime: false,
                              warning: stage)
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

/// "Show on Screen" in the share sheet: opens the sheet that asks where it should show.
struct DisplayModeSetup: View {
    let payload: TimerPayload
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Label("Show on Screen", systemImage: "tv")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .accessibilityIdentifier("ShowOnScreen")
        .padding(.horizontal, 20)
        .sheet(isPresented: $showing) {
            ShowOnScreenSheet(payload: payload).inAppAlarmStop()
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

    /// The link for a TV's or computer's browser (owner's pick A, 2026-12-11): the
    /// snapshot link plus `display=1`, never `ckshare`, so it can't change the timer.
    /// None for a timer shared with this phone view-only: the link is the same
    /// changeable copy the QR rule holds back. `qr=0` when this phone wouldn't show a
    /// code (too long, or the switch off), so the page draws none either. Appended to
    /// the encoded link rather than rebuilt from query items, which would re-encode
    /// the label.
    static func tvURL(for payload: TimerPayload, showsQR: Bool, warning: RoomWarning? = nil) -> URL? {
        guard !TimerStore.isReadOnly(id: payload.id),
              payload.sequence.map(TimerSequenceWire.isValid) ?? true else { return nil }
        let qr = showsQR && url(for: payload) != nil
        return URL(string: payload.url().absoluteString + "&display=1" + (qr ? "" : "&qr=0") + (warning?.linkSuffix ?? ""))
    }
}

/// "A browser or billboard": copy or share the web display link. The
/// page shows the timer as it was when the link was made (a snapshot), so the text
/// says to open it again after a change and points at AirPlay for a screen that
/// keeps up.
struct DisplayTVLink: View {
    let url: URL
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Opens this timer full screen in a browser on a computer, TV or signage player. It shows the timer as it is now: after a pause or extend, open the link again.")
                .font(.footnote)
                .foregroundStyle(Sky.roomInk)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { copyButton; shareButton }
                VStack(spacing: 10) { copyButton; shareButton }
            }
        }
        .padding(.top, 6)
        .accessibilityIdentifier("DisplayTVLink")
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.url = url
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .accessibilityIdentifier("CopyTVLink")
    }

    private var shareButton: some View {
        ShareLink(item: url) {
            Label("Share…", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassPill)
        .accessibilityIdentifier("ShareTVLink")
    }
}

// MARK: - The screen

/// The timer drawn full screen: its sky, then Corner or Portrait by the screen's
/// shape. Never changes the timer.
struct DisplayStage: View {
    let payload: TimerPayload
    let showsQR: Bool
    let acknowledgedEnd: Date?
    var warning: RoomWarning? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { proxy in
                DisplayFrame(payload: payload, showsQR: showsQR, acknowledgedEnd: acknowledgedEnd,
                             date: context.date, size: proxy.size, warning: warning)
            }
        }
    }
}

/// One frame of the stage, for a moment and a screen size: what `DisplayStage` draws
/// each second, and what `TVStream` renders into the video it sends to a TV.
struct DisplayFrame: View {
    let payload: TimerPayload
    let showsQR: Bool
    let acknowledgedEnd: Date?
    let date: Date
    let size: CGSize
    /// The TV is sounding this finish (TVStream): "Alarm sounding" under the time, as on
    /// the approved board (2026-12-12). Never on this phone's own screen.
    var sounding = false
    /// Warn the room: passed in (never read here), since TVStream renders this frame
    /// with ImageRenderer.
    var warning: RoomWarning? = nil

    var body: some View {
        let content = DisplayContent.make(payload, at: date, acknowledgedEnd: acknowledgedEnd, warning: warning)
        let current = payload.advancedSequence(at: date)
        let layout = DisplayLayout.fitting(size)
        let canvas = layout.canvas(for: size)
        let scale = min(size.width / canvas.width, size.height / canvas.height)
        ZStack {
            LinearGradient(colors: RoomWarning.colors(content.warning) ?? Sky.colors(for: current, at: date),
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            DisplayCanvas(layout: layout, size: canvas, content: content,
                          qr: showsQR ? DisplayQR.url(for: current).flatMap(QRCode.matrix(for:)) : nil,
                          u: scale, sounding: sounding)
                .frame(width: canvas.width * scale, height: canvas.height * scale)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("DisplayLayout-\(layout.rawValue)")
        }
        .frame(width: size.width, height: size.height)
    }
}

struct DisplayModeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var payload: TimerPayload
    @AppStorage(DisplayLayout.showsQRKey) private var showsQR = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared
    @State private var showingControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var idleTimerWasDisabled = false
    @State private var acknowledgedEnd: Date?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Read once: the setting can't change while the screen is up.
    private let roomWarning = RoomWarning.stored()

    init(payload: TimerPayload) {
        _payload = State(initialValue: payload)
    }

    /// The open iPhone Duo (regular both ways, an iPhone): the time beside its
    /// controls, flat or bent (owner's picks A + 2C, 2026-12-21; DisplayStandPane).
    private var spreads: Bool {
        DuoPosture.spreads(horizontal: horizontalSizeClass, vertical: verticalSizeClass,
                           iPadLayout: UIDevice.current.userInterfaceIdiom == .pad)
    }

    var body: some View {
        Group {
            if spreads {
                DuoSplit {
                    DisplayStage(payload: payload, showsQR: showsQR, acknowledgedEnd: acknowledgedEnd, warning: roomWarning)
                } secondary: {
                    DisplayStandPane(payload: payload, showsQR: $showsQR, acknowledgedEnd: $acknowledgedEnd,
                                     onDone: { dismiss() })
                }
            } else {
                DisplayStage(payload: payload, showsQR: showsQR, acknowledgedEnd: acknowledgedEnd, warning: roomWarning)
                .contentShape(Rectangle())
                .onTapGesture { revealControls() }
                .overlay(alignment: .top) { if showingControls { controls } }
                .overlay(alignment: .bottom) { if alarm.isPlaying || vibration.isVibrating { stopBar } }
            }
        }
        .foregroundStyle(.white)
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
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    /// The finish loop (no AlarmKit) sounds from the list behind this screen, whose
    /// banner this cover hides: Stop has to be here too.
    private var stopBar: some View {
        HStack {
            Label("Time's up", systemImage: "alarm.fill")
                .font(.headline)
            Spacer()
            Button("Stop") {
                // Stops whichever timer rings (the bar shows for any): the one on screen
                // is acknowledged only if it's one of them, never a running one.
                if InAppRinging.shared.isRinging(payload.id) {
                    acknowledgedEnd = payload.advancedSequence().endDate
                }
                InAppRinging.shared.stopAll(acknowledging: true)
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
        } else {
            // Deleted meanwhile: its time and QR code would stay on a room's screen.
            dismiss()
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
        // Switch Control too: scanning to Done takes longer than the fade (UI audit B20).
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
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

/// The two layouts, drawn in canvas points times `u` (the screen's scale), so text
/// stays sharp at any size.
private struct DisplayCanvas: View {
    let layout: DisplayLayout
    /// The canvas in points: 720 on the short side, the long side following the screen.
    let size: CGSize
    let content: DisplayContent
    let qr: QRMatrix?
    let u: CGFloat
    var sounding = false

    var body: some View {
        switch layout {
        case .corner: corner
        case .portrait: portrait
        }
    }

    // MARK: Corner

    /// Corner's code: 200 as before, bigger for a long link (QRCode.displaySide).
    private var cornerSide: CGFloat { qr.map { QRCode.displaySide(base: 200, modules: $0.size) } ?? 0 }
    /// Portrait's code: 176 as before, bigger for a long link. The words stay beside it
    /// while the row still fits (up to 240) and go under it beyond.
    private var portraitSide: CGFloat { qr.map { QRCode.displaySide(base: 176, modules: $0.size) } ?? 0 }
    private var portraitStacks: Bool { portraitSide > Self.portraitRowLimit }
    static let portraitRowLimit: CGFloat = 240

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
            // A grown code reaches up beside the time: the text keeps clear of its card.
            .padding(.trailing, (cornerSide > 200 ? cornerSide + 36 + 56 + 24 : 64) * u)

            if sounding {
                soundingLabel
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 64 * u)
                    .padding(.bottom, 64 * u)
            }

            if let elapsed = content.elapsed {
                // Runs from the left margin to the QR card (or the right margin).
                progressBar(elapsed, width: size.width - 128 - (qr == nil ? 0 : cornerSide + 36 + 156))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 64 * u)
                    .padding(.bottom, 64 * u)
            }

            if let qr {
                qrCard(qr, side: cornerSide)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(56 * u)
            }
        }
    }

    /// Speaker and "Alarm sounding", in the warm tint of the board.
    private var soundingLabel: some View {
        Label("Alarm sounding", systemImage: "speaker.wave.2.fill")
            .font(.system(size: 26 * u, weight: .medium))
            .foregroundStyle(Color(red: 1, green: 0.89, blue: 0.76))
            .accessibilityIdentifier("DisplaySounding")
    }

    // MARK: Portrait

    private var portrait: some View {
        VStack(spacing: 0) {
            caption(16)
            title(56, lines: 3)
                .multilineTextAlignment(.center)
                .padding(.top, 18 * u)
            // A big code steps the time down a size (the board, 2026-12-26).
            bigNumbers(days: portraitStacks ? 224 : 280, clock: portraitStacks ? 52 : 64, alignment: .center)
                .padding(.top, (portraitStacks ? 36 : 64) * u)
            detailText(20)
                .multilineTextAlignment(.center)
                .padding(.top, 14 * u)
            if sounding { soundingLabel.padding(.top, 28 * u) }
            Spacer(minLength: 0)
            if let qr {
                if portraitStacks {
                    VStack(spacing: 12 * u) {
                        qrImage(qr, side: portraitSide)
                        Text("Scan to follow along")
                            .font(.system(size: 24 * u, weight: .semibold))
                        Text("Opens on your phone. No app needed.")
                            .font(.system(size: 15 * u))
                            .opacity(0.7)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Sky.room)
                    .padding(16 * u)
                    .background(.white, in: RoundedRectangle(cornerRadius: 24 * u))
                } else {
                    HStack(spacing: 22 * u) {
                        qrImage(qr, side: portraitSide)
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

    private func qrImage(_ matrix: QRMatrix, side: CGFloat) -> some View {
        StyledQRCode(matrix: matrix)
            .frame(width: side * u, height: side * u)
            .accessibilityLabel("QR code for \(content.title)")
    }

    private func qrCard(_ matrix: QRMatrix, side: CGFloat) -> some View {
        VStack(spacing: 12 * u) {
            qrImage(matrix, side: side)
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
        .frame(width: (side + 36) * u)
        .background(.white, in: RoundedRectangle(cornerRadius: 22 * u))
    }
}
