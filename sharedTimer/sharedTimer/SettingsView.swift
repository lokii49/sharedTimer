//
//  SettingsView.swift
//  sharedTimer
//
//  Settings: the system's grouped Form over the Glass Room sky (G12; owner, 2026-12-18:
//  native controls, no painted copies). Main app only.
//

import AlarmKit
import AVFoundation
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = DisplayNameStore.name
    @State private var editingName = false
    @State private var nameInput = ""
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
                alarmTestCard
                iCloudCard
                toneCard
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
                    Button("Done") { dismiss() }
                }
            }
        }
        .alert("Your name", isPresented: $editingName) {
            TextField("Your name", text: $nameInput)
            Button("Save") {
                let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    // As the message says: empty shows "Someone" (same as Clear).
                    DisplayNameStore.name = nil
                    DisplayNameStore.declined = true
                    name = nil
                } else {
                    DisplayNameStore.name = trimmed
                    name = trimmed
                }
            }
            if name != nil {
                Button("Clear", role: .destructive) {
                    DisplayNameStore.name = nil
                    DisplayNameStore.declined = true
                    name = nil
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shown to people you share timers with. Leave it empty to show “Someone”.")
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
            for payload in TimerStore.loadAll().map({ $0.advancedSequence() })
            where !payload.isExpired && (payload.alarmEnabled || payload.sequence?.phases.contains(where: \.alarmEnabled) == true) {
                AlarmController.reschedule(for: payload)
            }
        }
        .onDisappear { stopPreview() }
        .preferredColorScheme(.dark)
    }

    // MARK: Cards

    /// G12: one row; the name on the right, tap to set or change it.
    private var nameCard: some View {
        Section {
            Button {
                nameInput = name ?? ""
                editingName = true
            } label: {
                LabeledContent {
                    Text(name ?? String(localized: "Not set")).lineLimit(1)
                } label: {
                    Text("Your name").foregroundStyle(Color.white)
                }
            }
            .accessibilityIdentifier("nameRow")
            .accessibilityHint(name == nil ? "Sets your name" : "Changes your name")
        } footer: {
            Text("Shown to people you share timers with. Leave it empty to show “Someone”.")
        }
    }

    /// Whether alerts can actually reach the person. Without it, a denied permission
    /// only showed up as a timer that finished quietly.
    private var alertsCard: some View {
        Section {
            permissionRow(title: "Full-screen alarms", notAsked: alarmsNotAsked, allowed: alarmsAllowed,
                          settingsURL: UIApplication.openSettingsURLString) {
                _ = try? await AlarmManager.shared.requestAuthorization()
            }
            permissionRow(title: "Notifications", notAsked: notificationsNotAsked, allowed: notificationsAllowed,
                          settingsURL: UIApplication.openNotificationSettingsURLString) {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
        } header: {
            Text("Alerts")
        } footer: {
            if !alarmsAllowed {
                Text("Timers can't ring through silent mode or Focus while full-screen alarms are off.")
            } else if !notificationsAllowed {
                Text("Quiet timers and timers shared with you can't alert you while notifications are off.")
            }
        }
    }

    /// A permission's row: "Not set up yet" asks iOS; Off (with a warning) opens Settings.
    @ViewBuilder
    private func permissionRow(title: LocalizedStringKey, notAsked: Bool, allowed: Bool, settingsURL: String,
                               ask: @escaping () async -> Void) -> some View {
        if notAsked {
            Button {
                Task { await ask(); await refreshAlertStatus() }
            } label: {
                LabeledContent { Text("Not set up yet") } label: { Text(title).foregroundStyle(Color.white) }
            }
        } else if !allowed, let url = URL(string: settingsURL) {
            Link(destination: url) {
                LabeledContent {
                    Label { Text("Off") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.orange)
                } label: { Text(title).foregroundStyle(Color.white) }
            }
            .accessibilityHint("Open Settings")
        } else {
            LabeledContent { Text("On") } label: { Text(title) }
        }
    }

    /// "Test my alarm", its own section so its hint and result read as a footer.
    private var alarmTestCard: some View {
        Section {
            alarmTestControls
        } footer: {
            alarmTestFooter
        }
    }

    @ViewBuilder
    private var alarmTestControls: some View {
        switch alarmTest {
        case .idle, .refused, .failed, .passed:
            Button(String(localized: "Test my alarm")) { startAlarmTest() }
        case .counting(let until):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(max(0, until.timeIntervalSince(context.date)).rounded(.up))
                Text(left > 0 ? String(localized: "Ringing in \(left)…") : String(localized: "Ringing…"))
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .accessibilityAddTraits(.updatesFrequently)
            }
        case .asking:
            Text("Did it ring and show full-screen?")
                .font(.body.weight(.semibold))
            Button(String(localized: "Yes")) { alarmTest = .passed }
            Button(String(localized: "No, help me")) {
                alarmTest = .help
                Task { await refreshAlertStatus() }
            }
        case .help:
            Button(String(localized: "Try again")) { startAlarmTest() }
            if alarmsAllowed && notificationsAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
                Link(destination: settings) { Text("Open Settings") }
            }
        }
    }

    @ViewBuilder
    private var alarmTestFooter: some View {
        switch alarmTest {
        case .idle: Text("Rings full-screen in 5 seconds, even with the phone locked.")
        case .failed: Text("The test alarm couldn't be set. Try again.")
        // Refused: the Alerts footer above says full-screen alarms are off.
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

    /// D12 · A: "Sync with iCloud" — every timer, not only shared ones, follows the
    /// person to their other devices on the same iCloud account. Off by default:
    /// each device arms its own alarm, so each one rings.
    private var iCloudCard: some View {
        Section {
            Toggle(isOn: $syncOwnTimers) {
                Text("Sync with iCloud")
            }
            .tint(.green)  // like Settings
        } header: {
            Text("iCloud")
        } footer: {
            Text("Your timers follow you to your iPad and other iPhones signed in to the same iCloud account. Each device rings.")
        }
    }

    private func refreshAlertStatus() async {
        alarmsAllowed = AlarmManager.shared.authorizationState != .denied
        alarmsNotAsked = AlarmManager.shared.authorizationState == .notDetermined
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsAllowed = status != .denied
        notificationsNotAsked = status == .notDetermined
    }

    private var toneCard: some View {
        // Like Clock's sound list: a row per tone, a checkmark on the chosen one, and a
        // tap plays it (again, on the chosen one).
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
        } header: {
            Text("Alarm sound · this iPhone")
        } footer: {
            Text("People you share with hear their own choice.")
        }
    }

    private var aboutCard: some View {
        Section {
            LabeledContent { Text(Self.versionText).monospacedDigit() } label: { Text("Version") }
            Link(destination: Self.privacyURL) {
                LabeledContent { Image(systemName: "arrow.up.right") } label: { Text("Privacy Policy").foregroundStyle(Color.white) }
            }
            Button { showingWhatsNew = true } label: {
                LabeledContent { Text("Replay") } label: { Text("What's New").foregroundStyle(Color.white) }
            }
            .accessibilityHint("Takes the tour of this version again")
            Link(destination: Self.supportURL) {
                LabeledContent { Text(verbatim: "hello@mirrornotes.org").lineLimit(1).minimumScaleFactor(0.5) } label: { Text("Support").foregroundStyle(Color.white) }
            }
            .accessibilityHint("Writes an email to hello@mirrornotes.org")
        } header: {
            Text("About")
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
