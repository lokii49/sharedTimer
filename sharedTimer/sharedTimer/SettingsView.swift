//
//  SettingsView.swift
//  sharedTimer
//
//  "Sky Stack" Settings (direction B of three pitched mockups, chosen 2026-10-18,
//  https://claude.ai/artifact/Bne46iEsrKYGREVFPaqoR1): each section is a sky card like
//  the timer rows. Card skies are fixed per section, never timed, so nothing drains.
//  Main app only.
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
            ScrollView {
                VStack(spacing: 14) {
                    nameCard
                    alertsCard
                    iCloudCard
                    toneCard
                    whatsNewCard
                    aboutCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Sky.room)
            .navigationTitle("Settings")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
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
    }

    // MARK: Cards

    private var nameCard: some View {
        SettingsCard(colors: Sky.dusk.stops(drain: 0)) {
            Text("Your name").skyLabel(11).opacity(0.8)
            HStack(alignment: .center) {
                Text(name ?? String(localized: "Not set"))
                    .font(.system(size: 34, weight: .thin))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer()
                Button(name == nil ? "Set" : "Change") {
                    nameInput = name ?? ""
                    editingName = true
                }
                .buttonStyle(.glassPill)
            }
            // The exact sentence people receive explains the setting better than a footnote.
            Text("\(name ?? String(localized: "Someone")) paused Pasta · 4:12 left")
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.16), in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 4, bottomTrailingRadius: 16, topTrailingRadius: 16))
                .accessibilityLabel("Preview: \(name ?? String(localized: "Someone")) paused Pasta")
        }
    }

    /// Whether alerts can actually reach the person. Without it, a denied permission
    /// only showed up as a timer that finished quietly.
    private var alertsCard: some View {
        SettingsCard(colors: Sky.night.stops(drain: 0)) {
            Text("Alerts").skyLabel(11).opacity(0.8)
            VStack(spacing: 0) {
                aboutRow { Text("Full-screen alarms") } trailing: {
                    if alarmsNotAsked {
                        Button("Not set up yet") {
                            Task {
                                _ = try? await AlarmManager.shared.requestAuthorization()
                                await refreshAlertStatus()
                            }
                        }
                    } else {
                        Text(alarmsAllowed ? "On" : "Off")
                    }
                }
                Divider().overlay(.white.opacity(0.15))
                aboutRow { Text("Notifications") } trailing: {
                    if notificationsNotAsked {
                        Button("Not set up yet") {
                            Task {
                                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                                await refreshAlertStatus()
                            }
                        }
                    } else {
                        Text(notificationsAllowed ? "On" : "Off")
                    }
                }
            }
            alarmTestControls
            if !alarmsAllowed || !notificationsAllowed {
                Text(alarmsAllowed
                     ? "Quiet timers and timers shared with you can't alert you while notifications are off."
                     : "Timers can't ring through silent mode or Focus while full-screen alarms are off.")
                    .font(.footnote)
                    .opacity(0.8)
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: settings) {
                        Text("Open Settings")
                    }
                    .buttonStyle(.glassPill)
                }
            }
        }
        .task(id: scenePhase) { await refreshAlertStatus() }
    }

    @ViewBuilder
    private var alarmTestControls: some View {
        switch alarmTest {
        case .idle, .refused, .failed:
            Button(String(localized: "Test my alarm")) { startAlarmTest() }
                .buttonStyle(.glassPill)
            // Refused: the card's own "full-screen alarms are off" note below says why.
            if alarmTest != .refused {
                Text(alarmTest == .failed
                     ? String(localized: "The test alarm couldn't be set. Try again.")
                     : String(localized: "Rings full-screen in 5 seconds, even with the phone locked."))
                    .font(.footnote)
                    .opacity(0.8)
            }
        case .counting(let until):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(max(0, until.timeIntervalSince(context.date)).rounded(.up))
                Text(left > 0 ? String(localized: "Ringing in \(left)…") : String(localized: "Ringing…"))
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .accessibilityAddTraits(.updatesFrequently)
            }
        case .asking:
            Text("Did it ring and show full-screen?")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                Button(String(localized: "Yes")) { alarmTest = .passed }
                    .buttonStyle(.glassPill)
                Button(String(localized: "No, help me")) {
                    alarmTest = .help
                    Task { await refreshAlertStatus() }
                }
                .buttonStyle(.glassPill)
            }
        case .passed:
            Text("Your alarms ring. You're set.")
                .font(.footnote)
                .opacity(0.8)
        case .help:
            // Nothing here can tell why a permitted alarm stayed quiet, so it says what is
            // known and offers what can be checked (the sound is the card below).
            Text(alarmsAllowed && notificationsAllowed
                 ? String(localized: "Both are on, so Timer is allowed to ring. Check the alarm sound below, then try again.")
                 : String(localized: "Turn on what's off below, then try again."))
                .font(.footnote)
                .opacity(0.8)
            HStack(spacing: 10) {
                Button(String(localized: "Try again")) { startAlarmTest() }
                    .buttonStyle(.glassPill)
                if alarmsAllowed && notificationsAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: settings) { Text("Open Settings") }
                        .buttonStyle(.glassPill)
                }
            }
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
        SettingsCard(colors: Sky.dusk.stops(drain: 0.3)) {
            Text("iCloud").skyLabel(11).opacity(0.8)
            Toggle(isOn: $syncOwnTimers) {
                Text("Sync with iCloud").font(.subheadline.weight(.semibold))
            }
            // System green when on, like Settings: a white tint vanished against the sky.
            .tint(.green)
            Text("Your timers follow you to your iPad and other iPhones signed in to the same iCloud account. Each device rings.")
                .font(.footnote)
                .opacity(0.8)
        }
        .onChange(of: syncOwnTimers) { _, on in
            CloudSyncController.syncOwnTimers = on
            // Off only stops syncing new timers (see CloudSyncController).
            if on {
                CloudSyncController.refetchOwnRecords()
                CloudSyncController.adoptAllOwnTimers()
            }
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
        SettingsCard(colors: Sky.ember.stops(drain: 0)) {
            Text("Alarm sound · this iPhone").skyLabel(11).opacity(0.8)
            FlowChips(tones: AlarmTone.allCases, selected: $tone) { play($0) }
            Text("People you share with hear their own choice.")
                .font(.footnote)
                .opacity(0.75)
        }
    }

    private var whatsNewCard: some View {
        SettingsCard(colors: Sky.night.stops(drain: 0.6)) {
            Text("What's New").skyLabel(11).opacity(0.8)
            HStack(spacing: 12) {
                Text("Take the tour of this version again.")
                    .font(.subheadline)
                Spacer()
                Button("Replay") { showingWhatsNew = true }
                    .buttonStyle(.glassPill)
            }
        }
    }

    private var aboutCard: some View {
        SettingsCard(colors: Sky.overcast) {
            Text("About").skyLabel(11).opacity(0.8)
            VStack(spacing: 0) {
                aboutRow { Text("Version") } trailing: { Text(Self.versionText).monospacedDigit() }
                Divider().overlay(.white.opacity(0.15))
                Link(destination: Self.privacyURL) {
                    aboutRow { Text("Privacy Policy") } trailing: { Image(systemName: "arrow.up.right") }
                }
                Divider().overlay(.white.opacity(0.15))
                Link(destination: Self.supportURL) {
                    aboutRow { Text("Support") } trailing: { Text(verbatim: "hello@mirrornotes.org") }
                }
                .accessibilityHint("Writes an email to hello@mirrornotes.org")
            }
        }
    }

    private func aboutRow<L: View, T: View>(@ViewBuilder _ leading: () -> L, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            leading()
            Spacer()
            trailing().opacity(0.8)
        }
        .font(.subheadline)
        .foregroundStyle(.white)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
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

/// A fixed sky behind one Settings section — SkyCard's shape without the timer.
private struct SettingsCard<Content: View>: View {
    let colors: [Color]
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }
}

/// Tone chips: one row when they fit, otherwise a 2×2 grid (one column at the
/// largest text sizes).
private struct FlowChips: View {
    let tones: [AlarmTone]
    @Binding var selected: AlarmTone
    let onReplay: (AlarmTone) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { chips }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading),
                                     count: typeSize.isAccessibilitySize ? 1 : 2),
                      alignment: .leading, spacing: 8) { chips }
        }
    }

    @ViewBuilder private var chips: some View {
        ForEach(tones) { tone in
            let isSelected = tone == selected
            Button {
                if isSelected { onReplay(tone) } else { selected = tone }
            } label: {
                Label {
                    Text(tone.title)
                } icon: {
                    Image(systemName: isSelected ? "checkmark" : "waveform")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(isSelected ? Color(red: 0.23, green: 0.08, blue: 0.19) : .white)
                .background(isSelected ? AnyShapeStyle(.white.opacity(0.92)) : AnyShapeStyle(.white.opacity(0.12)), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(isSelected ? 0 : 0.18)))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(isSelected ? "Plays it again" : "Selects and plays this tone")
        }
    }
}
