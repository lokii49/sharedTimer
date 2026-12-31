//
//  ShowOnScreenSheet.swift
//  sharedTimer
//
//  Show on Screen, "where should it show?" (owner's picks 2026-12-12, canvas
//  https://claude.ai/artifact/6ppFDLXjmTGQcpTzdcDJHK): a TV through AirPlay (live, the
//  phone stays free), this screen (full screen, kept on), or a browser or billboard
//  (a fixed link). While a TV shows the timer, the sheet becomes its status card; when
//  the TV drops, the disconnected card offers to pick it again. Read-only, like the
//  screen itself. App only.
//

import SwiftUI

struct ShowOnScreenSheet: View {
    let payload: TimerPayload
    @AppStorage(DisplayLayout.showsQRKey) private var showsQR = true
    @AppStorage(RoomWarning.enabledKey) private var warnsRoom = false
    @AppStorage(RoomWarning.amberKey) private var amberAt = RoomWarning.standard.amberAt
    @AppStorage(RoomWarning.redKey) private var redAt = RoomWarning.standard.redAt
    @ObservedObject private var stream = TVStream.shared
    @ObservedObject private var pip = TimerPiP.shared
    @State private var current: TimerPayload
    @State private var presenting = false
    @State private var browserOpen = false
    @Environment(\.dismiss) private var dismiss

    init(payload: TimerPayload) {
        self.payload = payload
        _current = State(initialValue: TimerStore.loadAll().first { $0.id == payload.id } ?? payload)
    }

    private var isThisTimer: Bool { stream.timerID == payload.id }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch (isThisTimer, stream.state) {
                    case (true, .showing(let device)): showingCard(device)
                    case (true, .disconnected): disconnectedCard
                    default: choices
                    }
                }
                .padding(20)
            }
            .background(Sky.room.ignoresSafeArea())
            .navigationTitle("Show on Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("ShowOnScreenClose")
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $presenting) {
            DisplayModeView(payload: payload)
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in reload() }
        .onAppear { if TimerPiP.isSupported { pip.host(timerID: payload.id) } }
        .onDisappear {
            if TimerPiP.isSupported { pip.unhost() }
            // A dropped TV isn't news the next time the sheet opens.
            if isThisTimer && stream.state == .disconnected { stream.stop() }
        }
    }

    /// PiP's pause does nothing on a shared or view-only timer (P1): the row says so.
    private var isShared: Bool {
        CloudLinkStore.get(timerID: payload.id)?.isShared == true || TimerStore.isReadOnly(id: payload.id)
    }

    private var roomWarning: RoomWarning? {
        warnsRoom ? (RoomWarning.valid(amberAt: amberAt, redAt: redAt) ?? .standard) : nil
    }

    private func reload() {
        if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }) { current = stored }
    }

    /// What the screen will show, drawn by the same stage.
    private var preview: some View {
        DisplayStage(payload: current, showsQR: showsQR, acknowledgedEnd: nil, warning: roomWarning)
            .foregroundStyle(.white)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    // MARK: Choices

    private var choices: some View {
        VStack(alignment: .leading, spacing: 16) {
            preview
            Text("Where should it show?")
                .font(.headline)
            VStack(spacing: 10) {
                if TVStream.isEnabled { tvChoice }
                Button { presenting = true } label: {
                    ChoiceRow(icon: "iphone", title: "This screen",
                              detail: Text("An iPad on a stand, or this phone. Keeps it on."))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("StartDisplay")
                if TimerPiP.isSupported { PiPChoice(timerID: payload.id, isShared: isShared, tvBusy: stream.isActive) }
                if let tvURL = DisplayQR.tvURL(for: current, showsQR: showsQR, warning: roomWarning) {
                    Button { withAnimation { browserOpen.toggle() } } label: {
                        ChoiceRow(icon: "globe", title: "A browser or billboard",
                                  detail: Text("A link for any screen with a browser. Fixed: later changes don't reach it."),
                                  open: browserOpen)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("BrowserChoice")
                    if browserOpen {
                        DisplayTVLink(url: tvURL)
                            .padding(.horizontal, 4)
                            .transition(.opacity)
                    }
                }
            }
            if DisplayQR.url(for: current) != nil {
                Toggle("Show QR code", isOn: $showsQR)
                    .font(.subheadline)
                    .tint(.green)
            }
            roomWarningSettings
            NavigationLink {
                BigScreenGuide()
            } label: {
                Text("Which screen should I use?")
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.62, green: 0.77, blue: 1))
            }
            .accessibilityIdentifier("BigScreenGuideLink")
            if TVStream.isEnabled {
                Text("TV and phone on the same Wi-Fi. If you're mirroring, stop mirroring first.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
            }
        }
    }

    // MARK: Warn the room

    /// Owner's pick A (2026-12-26, canvas https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb):
    /// the switch, the two thresholds and a preview of each colour. Kept on this phone;
    /// the TV link carries it too.
    private var roomWarningSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $warnsRoom.animation()) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Warn the room")
                    Text("Colors as time runs out")
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                }
            }
            .font(.subheadline)
            .tint(.green)
            .accessibilityIdentifier("RoomWarningToggle")
            if warnsRoom {
                thresholdRow("Amber at", selection: $amberAt, choices: RoomWarning.amberChoices, id: "RoomWarningAmber")
                thresholdRow("Red at", selection: $redAt, choices: RoomWarning.redChoices(below: amberAt), id: "RoomWarningRed")
                HStack(spacing: 10) {
                    warningPreview(.amber)
                    warningPreview(.red)
                }
                .accessibilityHidden(true)
                Text("The screen turns amber, then red, with the time left in words, so color isn't the only sign. The browser link carries it too.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: amberAt) { _, amber in
            if redAt >= amber { redAt = RoomWarning.redChoices(below: amber).last ?? RoomWarning.redChoices[0] }
        }
    }

    private func thresholdRow(_ title: LocalizedStringKey, selection: Binding<Double>, choices: [Double], id: String) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(choices, id: \.self) { Text(Self.choiceText($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(Color(red: 1, green: 0.78, blue: 0.62))
            .accessibilityIdentifier(id)
        }
    }

    static func choiceText(_ seconds: Double) -> String {
        let whole = Int(seconds)
        if whole < 60 { return String(localized: "\(whole) sec", comment: "Warn the room threshold") }
        return String(localized: "\(whole / 60) min", comment: "Warn the room threshold")
    }

    /// A small frame just past the threshold, drawn by the same stage.
    private func warningPreview(_ stage: RoomWarning.Stage) -> some View {
        let warning = roomWarning ?? .standard
        let left = (stage == .red ? warning.redAt : warning.amberAt) - 2
        let now = Date()
        // A fresh plain timer with this one's name: no sequence, recurrence or photo.
        let sample = TimerPayload(id: "room-warning-preview", label: current.label, endDate: now.addingTimeInterval(left),
                                  duration: max(warning.amberAt * 2, 600), kind: current.kind)
        return GeometryReader { proxy in
            DisplayFrame(payload: sample, showsQR: false, acknowledgedEnd: nil, date: now, size: proxy.size, warning: warning)
        }
        .foregroundStyle(.white)
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// The AirPlay row: the system picker lies over it, since only a tap on it can
    /// open the list of TVs.
    private var tvChoice: some View {
        ChoiceRow(icon: "tv", title: "TV with AirPlay", detail: tvDetail, accent: true)
            .overlay { TVRoutePicker(timerID: payload.id, hidden: true) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("TVChoice")
    }

    private var tvDetail: Text {
        if !isThisTimer && stream.isActive {
            return Text("Another timer is on the TV. Picking a TV here shows this one instead.")
        }
        switch stream.state {
        case .choosing: return Text("Pick the TV.")
        case .connecting: return Text("Connecting…")
        case .failed(let message): return Text(message).foregroundColor(.orange)
        default: return Text("Live: pause and +1:00 reach the TV. Phone stays free.")
        }
    }

    // MARK: On the TV

    private func showingCard(_ device: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                StatusDot(color: .green, text: Text("Showing on \(device)"))
                preview
                Text("What the TV shows. You can switch apps or lock this phone. Changes reach the TV in about 6 seconds.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                if current.alarmEnabled && current.sequence == nil && current.recurrence == nil
                    && AlarmController.alarmKitOwnsAlert(for: current) {
                    // Option B (owner's picks 1A/2A, 2026-12-12).
                    Text("**When it ends, the TV sounds the alarm.** This phone rings instead if the TV isn't showing it then, or if nobody stops it within a minute.")
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                if AlarmController.alarmKitOwnsAlert(for: current),
                   current.sequence != nil || current.recurrence != nil || !current.alarmEnabled {
                    // Their alarm rings on this phone, which takes the TV (owner, 2026-12-12).
                    Text("When it ends, this phone rings and the TV stops showing it.")
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("TVPhoneRingsNote")
                }
                if stream.finishSounding {
                    Button { stream.stopFinish() } label: {
                        Label("Stop the Alarm", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassPill)
                    .accessibilityIdentifier("TVStopAlarm")
                }
                Button(role: .destructive) { stream.stop() } label: {
                    Text("Stop Showing on TV").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("TVStreamStop")
            }
            .modifier(StatusCard(border: Color.green.opacity(0.35)))
            Note(Text("To pause or add time, use the timer's own screen, Lock Screen card or widget. The TV follows, including changes made on another phone the timer is shared with."))
            Note(Text("Sound from this phone goes to the TV too: music or a video started here takes the TV over. Play music from another device."))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("TVShowingCard")
    }

    private var disconnectedCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                StatusDot(color: .orange, text: Text("TV disconnected"))
                Text("The TV stopped showing the timer. It was turned off, another phone started AirPlay to it, or another app on this phone played sound. Nothing is being sent now.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                Label("Show on the TV Again", systemImage: "tv")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .overlay { TVRoutePicker(timerID: payload.id, hidden: true) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("TVShowAgain")
                Text("Opens the AirPlay list. Pick the TV; the timer is back on it about 10 seconds later. Just turned the TV on? It can take a minute to appear in the list.")
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
            }
            .modifier(StatusCard(border: Color.orange.opacity(0.4)))
            Note(Text("The timer itself is fine: it keeps running on this phone, and its alarm rings here at the end."))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("TVDisconnectedCard")
    }
}

// MARK: - Pieces

/// "Float over other apps": Picture in Picture (owner's way in 2, 2026-12-18). The live
/// preview on the right is PiP's own layer, which has to be on screen for PiP to start.
private struct PiPChoice: View {
    let timerID: String
    let isShared: Bool
    let tvBusy: Bool
    @ObservedObject private var pip = TimerPiP.shared

    private var floatingThis: Bool { pip.isFloating && pip.timerID == timerID }

    var body: some View {
        Button { pip.toggle(timerID: timerID) } label: {
            ChoiceRow(icon: floatingThis ? "pip.exit" : "pip.enter",
                      title: floatingThis ? "Stop Floating" : "Float over other apps",
                      detail: detail, reserve: 64)
                .overlay(alignment: .trailing) {
                    PiPLayerView(layer: pip.layer)
                        .frame(width: 64, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(.trailing, 14)
                        .accessibilityHidden(true)
                }
        }
        .buttonStyle(.plain)
        .disabled(tvBusy)
        .opacity(tvBusy ? 0.5 : 1)
        .accessibilityIdentifier("PiPChoice")
    }

    private var detail: Text {
        if tvBusy { return Text("A TV is showing a timer. Stop it first to float one.") }
        if isShared { return Text("A small window on top of other apps. Its pause button does nothing on a shared timer.") }
        return Text("A small window that stays on top while you use other apps.")
    }
}

private struct ChoiceRow: View {
    let icon: String
    let title: LocalizedStringKey
    let detail: Text
    var accent = false
    var open: Bool?
    /// Room kept clear on the right, for something laid over the row (PiP's preview).
    var reserve: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(accent ? Color(red: 0.62, green: 0.77, blue: 1) : .white.opacity(0.8))
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                detail
                    .font(.footnote)
                    .foregroundStyle(Sky.roomInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if reserve > 0 { Color.clear.frame(width: reserve, height: 1) }
            if let open {
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .foregroundStyle(Sky.roomInk)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(accent ? 0.09 : 0.06), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct StatusDot: View {
    let color: Color
    let text: Text

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
            text.font(.headline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("TVStreamStatus")
    }
}

private struct StatusCard: ViewModifier {
    let border: Color

    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(border, lineWidth: 1))
    }
}

private struct Note: View {
    let text: Text
    init(_ text: Text) { self.text = text }

    var body: some View {
        text
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Guide

/// "Which screen should I use?" (owner's pick of the four-row split, 2026-12-12): by
/// what the person needs, not by the screen.
struct BigScreenGuide: View {
    private struct Row: Identifiable {
        let id: Int
        let want: LocalizedStringKey
        let use: LocalizedStringKey
        let how: LocalizedStringKey
        var offered = true
    }

    private var rows: [Row] {
        var rows = [Row(id: 0, want: "A countdown to a date, set once (most billboards, lobby screens)",
                        use: "A browser or billboard link",
                        how: "Show on Screen › A browser or billboard › Copy Link. Open it on the screen, or give it to whoever runs the screen. It counts down by the screen's own clock; a later pause or +1:00 doesn't reach it.")]
        if TVStream.isEnabled {
            rows.append(Row(id: 1, want: "Live, with your phone in the room", use: "TV with AirPlay",
                            how: "Same Wi-Fi as the TV. Show on Screen › TV with AirPlay › pick the TV. Switch apps or lock the phone; pause and +1:00 reach the TV in about 6 seconds."))
            rows.append(Row(id: 2, want: "Live, with nobody near the screen", use: "A spare iPhone or iPad at the screen",
                            how: "Invite the spare device's Apple Account (View only). On it: open the timer › Show on Screen › TV with AirPlay, or plug it in. Change the timer from your own phone anywhere."))
        }
        rows.append(Row(id: 3, want: "Live, on a screen that only takes a web address", use: "Not offered",
                        how: "It would need a server holding your timers. Timer keeps none, so use one of the ways above.",
                        offered: false))
        return rows
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Pick by what you need, not by the screen.")
                    .font(.subheadline)
                    .foregroundStyle(Sky.roomInk)
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.want).font(.headline)
                        Text(row.use).font(.subheadline.weight(.semibold))
                            .foregroundStyle(row.offered ? Color(red: 0.62, green: 0.77, blue: 1) : Sky.roomInk)
                        Text(row.how).font(.footnote).foregroundStyle(.white.opacity(0.8))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityElement(children: .combine)
                }
                if TVStream.isEnabled {
                    card("TV with AirPlay: steps", [
                        "TV on, same Wi-Fi as the phone.",
                        "Stop screen mirroring if it's on.",
                        "Open the timer › Share › Show on Screen.",
                        "Tap TV with AirPlay and pick the TV.",
                        "Done. Lock the phone if you like."
                    ], numbered: true)
                }
                card("Billboards and signage players", [
                    "Ask the operator whether the screen can show a web page. Many only play uploaded videos or images.",
                    "Paste the link as the page to show. It fills the screen and turns sideways or upright to fit.",
                    "Check the screen's clock is right: the countdown trusts it."
                ])
                card("Other ways that also work", [
                    "Screen mirroring, then This screen: the TV shows your phone as it is.",
                    "A cable (HDMI adapter) from an iPad or iPhone, then This screen.",
                    "An Apple TV with AirPlay."
                ])
            }
            .padding(20)
        }
        .background(Sky.room.ignoresSafeArea())
        .navigationTitle("Which Screen?")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("BigScreenGuide")
    }

    private func card(_ title: LocalizedStringKey, _ items: [LocalizedStringKey], numbered: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(numbered ? "\(index + 1)." : "•")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Sky.roomInk)
                    Text(items[index]).font(.footnote).foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }
}
