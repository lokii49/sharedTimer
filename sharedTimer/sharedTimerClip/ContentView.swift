//
//  ContentView.swift
//  sharedTimerClip
//

import SwiftUI
import StoreKit

struct ContentView: View {
    @State private var payload: TimerPayload?
    /// The link carried timer data this Clip can't read: say so, rather than showing
    /// nothing or an older timer (audit ext F8; owner, 2026-12-17).
    @State private var badLink = false
    /// The "get the full app" banner, until dismissed; held back while a timer rings
    /// (it sits over the Stop button).
    @State private var wantsAppOverlay = true
    /// Ticks once a second so the banner also steps aside while Done shows.
    @State private var now = Date()
    @ObservedObject private var alarm = AlarmPlayer.shared
    @ObservedObject private var vibration = VibrationPlayer.shared

    var body: some View {
        Group {
            if let payload {
                TimerClipView(payload: payload).id(payload.url().absoluteString)
            } else if badLink {
                ZStack {
                    Sky.room.ignoresSafeArea()
                    ContentUnavailableView("This link can't be opened.", systemImage: "exclamationmark.triangle")
                }
            } else {
                emptyState
            }
        }
        .onOpenURL { url in
            handle(url: url)
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            handle(url: activity.webpageURL)
        }
        .onChange(of: payload?.id, initial: true) { _, id in ClipNotificationDelegate.shownTimerID = id }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ClipNotificationDelegate.opened)) { note in
            if let id = note.object as? String { show(storedID: id) }
        }
        .onAppear {
            // Launched without a link (a tapped notification, the App Library): show a
            // timer this Clip already holds rather than the empty state. A link arriving
            // just after still wins — `handle` replaces it.
            if payload == nil, !badLink {
                if let id = ClipNotificationDelegate.pendingTimerID { show(storedID: id) }
                else { payload = Self.mostRelevant(TimerStore.loadAll()) }
            }
            #if DEBUG && targetEnvironment(simulator)
            // Screen checks: `-ClipLink <url>` delivers a link after the stored timer
            // shows (`_XCAppClipURL` reaches the Clip only when Xcode runs it).
            let arguments = ProcessInfo.processInfo.arguments
            if let i = arguments.firstIndex(of: "-ClipLink"), i + 1 < arguments.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { handle(url: URL(string: arguments[i + 1])) }
            }
            #endif
        }
        // The system's own overlay: it waits for the scene itself (the old manual
        // `SKOverlay.present`, run from `.task`, found no active scene on a cold launch
        // and never retried).
        .appStoreOverlay(isPresented: Binding(
            get: { wantsAppOverlay && !(alarm.isPlaying || vibration.isVibrating) && !showsDone(at: now) },
            set: { if !$0 && !(alarm.isPlaying || vibration.isVibrating) && !showsDone(at: now) { wantsAppOverlay = false } }
        )) {
            SKOverlay.AppClipConfiguration(position: .bottom)
        }
    }

    /// The orange overtime count (and so the Done pill, where Stop sits) is showing:
    /// the banner would cover it, as it would Stop.
    private func showsDone(at date: Date) -> Bool {
        guard let payload else { return false }
        let current = (TimerStore.loadAll().first { $0.id == payload.id } ?? payload).advancedSequence(at: date)
        return current.isExpired && current.overtime(at: date) != nil && !TimerStore.isFinishAcknowledged(id: current.id)
    }

    private func show(storedID id: String) {
        ClipNotificationDelegate.pendingTimerID = nil
        badLink = false
        if let stored = TimerStore.loadAll().first(where: { $0.id == id }) { payload = stored.advancedSequence() }
    }

    /// With no link: a timer that finished within the hour (the notification someone
    /// just tapped), else the soonest running one, else the latest stored.
    static func mostRelevant(_ stored: [TimerPayload], at date: Date = Date()) -> TimerPayload? {
        let current = stored.map { $0.advancedSequence(at: date) }
        if let justFinished = current.filter({ $0.isExpired && $0.endDate > date.addingTimeInterval(-3600) }).max(by: { $0.endDate < $1.endDate }) {
            return justFinished
        }
        if let running = current.filter({ !$0.isExpired && !$0.isPaused }).min(by: { $0.endDate < $1.endDate }) { return running }
        return current.max(by: { $0.endDate < $1.endDate })
    }

    static func carriesTimerData(_ url: URL?) -> Bool {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return !items.isEmpty
    }

    private var emptyState: some View {
        ZStack {
            Sky.room.ignoresSafeArea()
            ContentUnavailableView {
                Label("Timer", systemImage: "timer")
            } description: {
                Text("Open a shared timer link to see the live countdown.")
            }
        }
    }

    /// A live link (an invite, `ckshare`) opened here: kept where the full app retries
    /// failed joins (`CloudLinkStore.acceptRetries`, same App Group key and format; the
    /// Clip doesn't compile CloudLink.swift). Installing Timer then joins on its first
    /// launch. The copy otherwise stayed a copy, the owner saw "not opened yet" forever
    /// and nothing said why (deeper audit P1). Never replaces an entry already there.
    static func rememberLiveLink(_ url: URL?, timerID: String, now: Date = Date(),
                                 defaults: UserDefaults? = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")) {
        guard let url, URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "ckshare" }) == true
        else { return }
        var all = (defaults?.dictionary(forKey: "acceptRetries.v1") as? [String: [String: Any]]) ?? [:]
        guard all[timerID] == nil else { return }
        all[timerID] = ["url": url.absoluteString, "at": now.timeIntervalSince1970]
        defaults?.set(all, forKey: "acceptRetries.v1")
    }

    private func handle(url: URL?) {
        guard let parsed = TimerPayload.from(url: url) else {
            // A bare invocation URL (the App Clip card's, no query) still shows the
            // empty state; a link with data that doesn't parse says it can't be opened.
            if Self.carriesTimerData(url) {
                payload = nil
                badLink = true
            }
            return
        }
        badLink = false
        let existing = TimerStore.loadAll().first { $0.id == parsed.id }
        // A newer re-shared link updates the copy we have (see TimerPayload.shouldAdopt).
        let adoptLink = existing?.shouldAdopt(parsed) ?? false
        var stored = (adoptLink ? parsed : (existing ?? parsed)).advancedSequence()
        // Only over the copy just read (deeper audit S2): a newer one stored meanwhile
        // is shown instead of being put back to the older copy.
        if !TimerStore.save(stored, ifStillMatching: existing?.advancedSequence()),
           let newer = TimerStore.loadAll().first(where: { $0.id == parsed.id }) {
            stored = newer.advancedSequence()
        }
        Self.rememberLiveLink(url, timerID: stored.id)
        // The full app may already own this id through AlarmKit (see
        // TimerStore.isAlarmKitArmed) — don't stack a second alert on top, unless the
        // link just changed the timing.
        if adoptLink || !TimerStore.isAlarmKitArmed(id: stored.id) {
            NotificationScheduler.cancel(id: stored.id)
            NotificationScheduler.scheduleAlert(for: stored)
        }
        payload = stored
    }

}

#Preview {
    ContentView()
}
