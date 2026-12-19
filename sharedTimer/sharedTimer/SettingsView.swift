//
//  SettingsView.swift
//  sharedTimer
//
//  Settings: the system's grouped Form over the Glass Room sky, laid out like iOS
//  Settings (owner's pick A, 2026-12-18, https://claude.ai/artifact/SZUmGBEES4ZXVPJjKftkGP):
//  tinted icon tiles, the name edited in place, Alarm Sound on its own screen like
//  Clock's, so the root fits one screen (iPad's sheet included). Native controls only.
//  Main app only.
//

import AlarmKit
import AVFoundation
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var nameInput = DisplayNameStore.name ?? ""
    @FocusState private var nameFocused: Bool
    @State private var tone = AlarmTone.selected
    @State private var showingWhatsNew = false
    @State private var preview: AVAudioPlayer?
    @State private var alarmsAllowed = AlarmManager.shared.authorizationState != .denied
    @State private var notificationsAllowed = true
    /// iOS hasn't asked yet: "On" was shown then (UI audit B13; owner, 2026-12-17).
    @State private var alarmsNotAsked = AlarmManager.shared.authorizationState == .notDetermined
    @State private var notificationsNotAsked = false
    @State private var syncOwnTimers = CloudSyncController.syncOwnTimers
    /// N2 "Test my alarm" (owner's pick B): count down, ring, then ask.
    private enum AlarmTest: Equatable { case idle, counting(until: Date), asking, passed, help, refused, failed }
    @State private var alarmTest = AlarmTest.idle
    @Environment(\.scenePhase) private var scenePhase

    private static let privacyURL = URL(string: "https://mirrornotes.org/timer/privacy")!
    private static let supportURL = URL(string: "mailto:hello@mirrornotes.org?subject=Timer%20support")!

    var body: some View {
        NavigationStack {
            // The system's grouped form over the room's sky (owner, 2026-12-18: native
            // controls everywhere, not painted copies of them).
            Form {
                nameCard
                alertsCard
                soundAndSyncCard
                aboutCard
            }
            // On the Form, not a Section: a Section's modifiers can apply per row.
            .task(id: scenePhase) { await refreshAlertStatus() }
            .onChange(of: syncOwnTimers) { _, on in
                CloudSyncController.syncOwnTimers = on
                // Off only stops syncing new timers (see CloudSyncController).
                if on {
                    CloudSyncController.refetchOwnRecords()
                    CloudSyncController.adoptAllOwnTimers()
                }
            }
            .sensoryFeedback(.selection, trigger: tone)
            .scrollContentBackground(.hidden)
            .background(GlassRoomBackground())
            // The room's accent on the form's controls (links, checkmark, "Not set up yet").
            .tint(GlassRoom.peach)
            .navigationTitle("Settings")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { saveName(); dismiss() }
                }
            }
            .navigationDestination(for: SettingsPage.self) { _ in
                AlarmSoundView(tone: $tone, play: play, stop: stopPreview)
            }
        }
        .fullScreenCover(isPresented: $showingWhatsNew) {
            WhatsNewView { showingWhatsNew = false }
        }
        .onChange(of: tone) { _, newTone in
            AlarmTone.selected = newTone
            play(newTone)
            // Armed AlarmKit alarms and notifications carry the old tone; re-arm them —
            // at their current phase, and never one that's ringing right now (re-arming
            // cancels its alert first).
            // Only timers that can ring with a tone (alarm on now, or on a later
            // sequence phase), and only the alarm/notification — not TimerArming's
            // Live Activity step, which re-requested quiet cards the person had
            // swiped away although the tone never applies to them.
            for payload in TimerStore.loadAll().map({ $0.advancedSequence() }) where Self.rearmsForTone(payload) {
                AlarmController.reschedule(for: payload)
            }
        }
        .onDisappear { saveName(); stopPreview() }
        .preferredColorScheme(.dark)
    }

    /// A tone change re-arms this timer: not ringing or over, and it can sound a tone
    /// (alarm on now or on a later phase, or a celebration, whose quiet notification uses
    /// the tone too — audit AL6). Pure.
    static func rearmsForTone(_ payload: TimerPayload) -> Bool {
        !payload.isExpired && (payload.alarmEnabled || payload.celebration != nil
                               || payload.sequence?.phases.contains(where: \.alarmEnabled) == true)
    }

    // MARK: Cards

    /// The name, edited in place beside its initial (iOS Settings' Apple Account row).
    private var nameCard: some View {
        Section {
            HStack(spacing: 14) {
                NameInitial(name: nameInput)
                TextField("Your name", text: $nameInput)
                    .font(.title3.weight(.semibold))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .onSubmit(saveName)
                    .onChange(of: nameInput) { _, typed in
                        // The share-name limit, as everywhere a name is typed.
                        if typed.count > ComposeRules.maxLabelLength { nameInput = String(typed.prefix(ComposeRules.maxLabelLength)) }
                    }
                    .onChange(of: nameFocused) { _, focused in if !focused { saveName() } }
                    .accessibilityIdentifier("nameRow")
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Shown to people you share timers with. Leave it empty to show “Someone”.")
        }
    }

    /// Empty shows "Someone" and stops the app asking again (as Clear did).
    private func saveName() {
        let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (DisplayNameStore.name ?? "") else { return }
        if trimmed.isEmpty {
            DisplayNameStore.name = nil
            DisplayNameStore.declined = true
        } else {
            DisplayNameStore.name = trimmed
        }
        nameInput = trimmed
    }

    /// Whether alerts can actually reach the person, and the test that proves it.
    /// Without it, a denied permission only showed up as a timer that finished quietly.
    private var alertsCard: some View {
        Section {
            permissionRow(title: "Full-screen alarms", symbol: "alarm.fill", color: .red,
                          notAsked: alarmsNotAsked, allowed: alarmsAllowed,
                          settingsURL: UIApplication.openSettingsURLString) {
                _ = try? await AlarmManager.shared.requestAuthorization()
            }
            permissionRow(title: "Notifications", symbol: "bell.badge.fill", color: Color(red: 1, green: 0.27, blue: 0.23),
                          notAsked: notificationsNotAsked, allowed: notificationsAllowed,
                          settingsURL: UIApplication.openNotificationSettingsURLString) {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            alarmTestControls
        } header: {
            Text("Alerts")
        } footer: {
            if !alarmsAllowed {
                Text("Timers can't ring through silent mode or Focus while full-screen alarms are off.")
            } else if !notificationsAllowed {
                Text("Quiet timers and timers shared with you can't alert you while notifications are off.")
            } else {
                alarmTestFooter
            }
        }
    }

    /// A permission's row: "Not set up yet" asks iOS; Off (with a warning) opens Settings.
    @ViewBuilder
    private func permissionRow(title: LocalizedStringKey, symbol: String, color: Color, notAsked: Bool, allowed: Bool,
                               settingsURL: String, ask: @escaping () async -> Void) -> some View {
        if notAsked {
            Button {
                Task { await ask(); await refreshAlertStatus() }
            } label: {
                SettingsRow(title, symbol: symbol, color: color) { Text("Not set up yet").foregroundStyle(.tint) }
            }
        } else if !allowed, let url = URL(string: settingsURL) {
            Link(destination: url) {
                SettingsRow(title, symbol: symbol, color: color, chevron: true) {
                    Label { Text("Off") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.orange)
                }
            }
            .accessibilityHint("Open Settings")
        } else {
            SettingsRow(title, symbol: symbol, color: color) { Text("On") }
        }
    }

    @ViewBuilder
    private var alarmTestControls: some View {
        let tile = SettingsTile(symbol: "waveform", color: GlassRoom.ember)
        switch alarmTest {
        case .idle, .refused, .failed, .passed:
            Button { startAlarmTest() } label: {
                Label { Text("Test my alarm").foregroundStyle(.tint) } icon: { tile }
            }
        case .counting(let until):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(max(0, until.timeIntervalSince(context.date)).rounded(.up))
                Label {
                    Text(left > 0 ? String(localized: "Ringing in \(left)…") : String(localized: "Ringing…"))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                } icon: { tile }
                .accessibilityAddTraits(.updatesFrequently)
            }
        case .asking:
            Label { Text("Did it ring and show full-screen?").font(.body.weight(.semibold)) } icon: { tile }
            Button(String(localized: "Yes")) { alarmTest = .passed }
            Button(String(localized: "No, help me")) {
                alarmTest = .help
                Task { await refreshAlertStatus() }
            }
        case .help:
            Button { startAlarmTest() } label: {
                Label { Text("Try again").foregroundStyle(.tint) } icon: { tile }
            }
            if alarmsAllowed && notificationsAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
                Link(destination: settings) { Text("Open Settings") }
            }
        }
    }

    @ViewBuilder
    private var alarmTestFooter: some View {
        switch alarmTest {
        case .idle: Text("Rings full-screen in 5 seconds, even when locked.")
        case .failed: Text("The test alarm couldn't be set. Try again.")
        // Refused: the permission row above says full-screen alarms are off.
        case .refused, .counting, .asking: EmptyView()
        case .passed: Text("Your alarms ring. You're set.")
        case .help:
            // Nothing here can tell why a permitted alarm stayed quiet, so it says what is
            // known and offers what can be checked (the sound is below).
            Text(alarmsAllowed && notificationsAllowed
                 ? String(localized: "Both are on, so Timer is allowed to ring. Check the alarm sound below, then try again.")
                 : String(localized: "Turn on what's off above, then try again."))
        }
    }

    private func startAlarmTest() {
        let seconds: TimeInterval = 5
        Task {
            switch await AlarmController.ringTestAlarm(in: seconds) {
            case .scheduled: break
            case .notAllowed:
                await refreshAlertStatus()
                alarmTest = .refused
                return
            case .failed:
                await refreshAlertStatus()
                alarmTest = .failed
                return
            }
            await refreshAlertStatus()
            alarmTest = .counting(until: Date().addingTimeInterval(seconds))
            // Ask once the alarm has had its moment (the person may still be looking at
            // the full-screen alert; the question waits for them here).
            try? await Task.sleep(for: .seconds(seconds + 3))
            if case .counting = alarmTest { alarmTest = .asking }
        }
    }

    /// The sound (its own screen, like Clock's) and D12 · A "Sync with iCloud": every
    /// timer, not only shared ones, follows the person to their other devices on the
    /// same iCloud account. Off by default: each device arms its own alarm, so each rings.
    private var soundAndSyncCard: some View {
        Section {
            NavigationLink(value: SettingsPage.alarmSound) {
                SettingsRow("Alarm Sound", symbol: "speaker.wave.2.fill", color: .pink) { Text(tone.title) }
            }
            .accessibilityIdentifier("alarmSoundRow")
            Toggle(isOn: $syncOwnTimers) {
                Label { Text("Sync with iCloud") } icon: { SettingsTile(symbol: "icloud.fill", color: .blue) }
            }
            .tint(.green)  // like Settings
        } footer: {
            Text("Your timers follow you to your other devices signed in to the same iCloud account. Each device rings.")
        }
    }

    private func refreshAlertStatus() async {
        alarmsAllowed = AlarmManager.shared.authorizationState != .denied
        alarmsNotAsked = AlarmManager.shared.authorizationState == .notDetermined
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsAllowed = status != .denied
        notificationsNotAsked = status == .notDetermined
    }

    private var aboutCard: some View {
        Section {
            Button { showingWhatsNew = true } label: {
                SettingsRow("What's New", symbol: "sparkles", color: .purple) { Text("Replay") }
            }
            .accessibilityHint("Takes the tour of this version again")
            Link(destination: Self.privacyURL) {
                SettingsRow("Privacy Policy", symbol: "hand.raised.fill", color: .blue, chevron: true) { EmptyView() }
            }
            Link(destination: Self.supportURL) {
                SettingsRow("Support", symbol: "envelope.fill", color: .teal, chevron: true) { EmptyView() }
            }
            .accessibilityHint("Writes an email to hello@mirrornotes.org")
        } header: {
            Text("About")
        } footer: {
            // The app's name and version under the list, as iOS apps sign theirs.
            Text(verbatim: "Timer \(Self.versionText)")
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .accessibilityLabel(Text("Version \(Self.versionText)"))
        }
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    // MARK: Tone preview

    private func play(_ tone: AlarmTone) {
        preview?.stop()
        guard let url = tone.url, let player = try? AVAudioPlayer(contentsOf: url) else { return }
        // .playback so the preview is heard with the silent switch on, like the real alarm.
        // The session comes up off the main thread (it can block — see AlarmPlayer).
        preview = player
        AlarmPlayer.sessionQueue.async {
            if !AudioSessionLease.heldByStream() {
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            DispatchQueue.main.async {
                if preview === player { player.play() }
            }
        }
        // Hand the audio back (music resumes) once this preview has finished, unless a
        // newer preview took over meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 0.2) {
            if preview === player { stopPreview() }
        }
    }

    private func stopPreview() {
        preview?.stop()
        preview = nil
        // Leave the session alone while the in-app alarm loop owns it.
        guard !AlarmPlayer.shared.isPlaying else { return }
        AlarmPlayer.sessionQueue.async {
            guard !AudioSessionLease.heldByStream() else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

private enum SettingsPage: Hashable { case alarmSound }

/// iOS Settings' tinted rounded square behind a white symbol.
struct SettingsTile: View {
    let symbol: String
    let color: Color
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

    var body: some View {
        let edge = min(side, 44)
        Image(systemName: symbol)
            .font(.system(size: edge * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: edge, height: edge)
            .background(color.gradient, in: .rect(cornerRadius: edge * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A Settings row: tile, title, and its value at the trailing edge (a chevron where it
/// leaves the app). At accessibility sizes the value moves under the title, as in iOS
/// Settings, so neither breaks mid-word.
struct SettingsRow<Value: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let color: Color
    var chevron = false
    @ViewBuilder let value: Value
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: LocalizedStringKey, symbol: String, color: Color, chevron: Bool = false, @ViewBuilder value: () -> Value) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.chevron = chevron
        self.value = value()
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingsTile(symbol: symbol, color: color)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.white)
                    value.foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else {
                Text(title).foregroundStyle(Color.white)
                Spacer(minLength: 8)
                value.foregroundStyle(.secondary).lineLimit(1)
            }
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The name's initial in an ember circle, or a person when there's none yet.
private struct NameInitial: View {
    let name: String
    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 52

    var body: some View {
        let edge = min(side, 76)
        Group {
            if let first = name.trimmingCharacters(in: .whitespaces).first {
                Text(String(first).uppercased()).font(.system(size: edge * 0.42, weight: .semibold))
            } else {
                Image(systemName: "person.fill").font(.system(size: edge * 0.4))
            }
        }
        .foregroundStyle(.white)
        .frame(width: edge, height: edge)
        .background(GlassRoom.ember.gradient, in: .circle)
        .accessibilityHidden(true)
    }
}

/// Alarm Sound, like Clock's sound list: a row per tone, a checkmark on the chosen one,
/// and a tap plays it (again, on the chosen one).
private struct AlarmSoundView: View {
    @Binding var tone: AlarmTone
    let play: (AlarmTone) -> Void
    let stop: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(AlarmTone.allCases) { option in
                    let isSelected = option == tone
                    Button {
                        if isSelected { play(option) } else { tone = option }
                    } label: {
                        HStack {
                            Text(option.title).foregroundStyle(Color.white)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityHint(isSelected ? "Plays it again" : "Selects and plays this tone")
                }
            } footer: {
                Text("People you share with hear their own choice.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(GlassRoomBackground())
        .tint(GlassRoom.peach)
        .navigationTitle("Alarm Sound")
        .onDisappear(perform: stop)
    }
}
