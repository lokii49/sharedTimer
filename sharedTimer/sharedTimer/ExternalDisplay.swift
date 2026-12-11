//
//  ExternalDisplay.swift
//  sharedTimer
//
//  Show on Screen on a TV through AirPlay (owner, 2026-12-11: AirPlay in 1.0.13, Cast
//  decided later). While the phone mirrors to a TV, iOS hands the app a second scene with
//  the non-interactive external display role. Left alone, the TV keeps mirroring the
//  phone; only when someone taps Start does this put its own window there — the timer
//  in the wide Corner layout, live (a pause or +1:00 reaches it at once) — and Stop
//  Showing takes the window away, which hands the TV back to plain mirroring.
//
//  Read-only like the phone's Show on Screen: it never saves, arms or pushes. App only.
//  Phone-side look: mockup A (status in the setup), the default while the owner hasn't
//  picked (https://claude.ai/artifact/2bUJ2Ch5yfs3JAh2qC6bAJ).
//

import AVFoundation
import Combine
import SwiftUI
import UIKit

@MainActor
final class ExternalDisplay: ObservableObject {
    static let shared = ExternalDisplay()

    /// A TV (or any external screen) is connected and can be given its own screen.
    @Published private(set) var isConnected = false
    /// The timer the TV is showing, if any.
    @Published private(set) var shownTimerID: String?

    private var scene: UIWindowScene?
    private var window: UIWindow?
    private var idleTimerWasDisabled = false

    /// SceneDelegate, for a scene with the external display role. Creates nothing:
    /// without a window of ours the TV keeps mirroring the phone.
    func connect(_ scene: UIWindowScene) {
        self.scene = scene
        isConnected = true
    }

    func disconnect(_ scene: UIWindowScene) {
        guard scene === self.scene else { return }
        stop()
        self.scene = nil
        isConnected = false
    }

    func show(timerID: String) {
        guard let scene else { return }
        let stage = UIHostingController(rootView: ExternalDisplayStage(timerID: timerID))
        stage.view.backgroundColor = .black
        if let window {
            window.rootViewController = stage
        } else {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = stage
            window.isHidden = false
            self.window = window
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        shownTimerID = timerID
        // Locking the phone ends mirroring, and the TV with it.
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        guard let window else { return }
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
        shownTimerID = nil
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
    }

    /// The AirPlay receiver's name ("SONY KD-55X80AJ"), when the audio route names one.
    var receiverName: String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }?.portName
    }
}

/// What the TV shows: the stored timer through `DisplayStage`, reloaded when the
/// store changes, with the phone's QR switch. A timer deleted meanwhile ends it.
private struct ExternalDisplayStage: View {
    let timerID: String
    @State private var payload: TimerPayload?
    @AppStorage(DisplayLayout.showsQRKey) private var showsQR = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let payload {
                DisplayStage(payload: payload, showsQR: showsQR,
                             acknowledgedEnd: TimerStore.isFinishAcknowledged(id: payload.id) ? payload.advancedSequence().endDate : nil)
                    .foregroundStyle(.white)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: CloudSyncController.permissionsChanged)) { _ in reload() }
        // The list saves its own changes without posting; a 1 s look keeps the TV current.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in reload() }
    }

    private func reload() {
        guard let stored = TimerStore.loadAll().first(where: { $0.id == timerID }) else {
            ExternalDisplay.shared.stop()
            return
        }
        payload = stored
    }
}

/// Mockup A: in the setup, which TV is showing it and Stop Showing.
struct DisplayOnTVCard: View {
    let receiverName: String?
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let receiverName { Text("Showing on \(receiverName)") } else { Text("Showing on the TV") }
                    }
                    .font(.subheadline.weight(.semibold))
                    Text("Changes in Timer show there at once. Switching to another app or locking this phone may end it.")
                        .font(.footnote)
                        .foregroundStyle(Sky.roomInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "airplayvideo")
            }
            Button(role: .destructive, action: onStop) {
                Text("Stop Showing on TV").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassPill)
            .accessibilityIdentifier("StopShowingOnTV")
        }
        .accessibilityIdentifier("DisplayOnTV")
    }
}
