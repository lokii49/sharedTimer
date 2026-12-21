//
//  TimerIntents.swift
//  sharedTimer
//
//  Siri / Shortcuts support. Main app target only: start intents create timers;
//  existing-timer intents use TimerIntentActions to reload, validate, mutate, arm
//  and sync. TimerChoice is shared with the widget's configuration picker.
//
//  Deliberately doesn't share the created timer — there's no background-intent API that
//  can address a specific iMessage contact and insert text the way MessagesViewController
//  does; that machinery is extension-only and tied to a live MSConversation. Sharing
//  stays a one-tap follow-up via the existing ShareTimerSheet. A freshly created timer
//  has no CloudLink, so `pushUpAwaiting` only uploads it when "Sync with iCloud" is on
//  (`adoptOwnTimer`) — as a timer started in the app does.
//

import AppIntents
import Foundation

struct StartTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Timer"

    @Parameter(title: "Label", default: "Timer") var label: String
    @Parameter(title: "Minutes", default: 5) var minutes: Double
    @Parameter(title: "Alarm", default: true) var alarm: Bool
    @Parameter(title: "Vibrate", default: true) var vibrate: Bool

    /// TimerPayload.compose computes duration as max(1, minutes * 60) — zero/negative
    /// minutes would silently yield a 1s, instantly-expired timer instead of an error.
    /// Same failure shape StartCountdownIntent guards against below.
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard minutes.isFinite, minutes > 0, (minutes * 60).isFinite else {
            throw TimerIntentError.nonPositiveMinutes
        }
        let payload = TimerPayload.compose(label: label, kind: .timer, minutes: minutes, targetDate: Date(), alarmEnabled: alarm, vibrationEnabled: vibrate)
        TimerStore.save(payload)
        // Either toggle on -> AlarmKit (rings through silent/Focus, Stop/Repeat panel,
        // its own Live Activity). Both off -> a quiet notification + the custom Live
        // Activity.
        // Awaited, not the fire-and-forget `reschedule`: Siri can cold-launch the
        // process just to run this intent and tear it down the instant `perform()`
        // returns, same class of bug `AdvanceSequenceIntent` had — see CLAUDE.md.
        await TimerArming.armAwaiting(payload)
        if let key = RecentTimersStore.record(payload) {
            TimerTagStore.update { $0.adopt(timerID: payload.id, recentKey: key) }
            TimerPhotos.adopt(timerID: payload.id, recentKey: key)
        }
        RecentTimersSync.refresh()
        await announceExternalChange()
        await CloudSyncController.pushUpAwaiting(payload, action: "started")
        return .result(dialog: "Started \(payload.label) for \(RecentTimer.lengthText(payload.duration)).")
    }
}

struct StartCountdownIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Countdown"

    @Parameter(title: "Label", default: "Countdown") var label: String
    @Parameter(title: "Target Date") var targetDate: Date
    @Parameter(title: "Alarm", default: true) var alarm: Bool
    @Parameter(title: "Vibrate", default: true) var vibrate: Bool

    /// TimerPayload.compose computes duration as max(1, targetDate.timeIntervalSinceNow)
    /// for .countdown — a past/near-now date would silently yield a 1s, instantly-expired
    /// countdown. NewTimerSheet/TimerComposeView dodge this with a date picker defaulted
    /// 24h out; a Siri/Shortcuts caller has no such guardrail, so reject it explicitly.
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard targetDate > Date() else {
            throw TimerIntentError.pastTargetDate
        }
        let payload = TimerPayload.compose(label: label, kind: .countdown, minutes: 0, targetDate: targetDate, alarmEnabled: alarm, vibrationEnabled: vibrate)
        TimerStore.save(payload)
        // Either toggle on -> AlarmKit (rings through silent/Focus, its own Live
        // Activity). Both off -> a quiet notification + the custom Live Activity.
        // AlarmController picks; same arming sequence as ContentView.armAlerts.
        // Awaited, not the fire-and-forget `reschedule` -- same Siri-teardown risk as
        // StartTimerIntent above.
        await TimerArming.armAwaiting(payload)
        await announceExternalChange()
        await CloudSyncController.pushUpAwaiting(payload, action: "started")
        return .result(dialog: "Counting down to \(payload.label).")
    }
}

/// A Siri/Shortcuts start writes straight to TimerStore, outside ContentView's own
/// mutation path — push it to the watch, and tell a foregrounded app to reload (from
/// the main actor; see CLAUDE.md's `.externalTimerStoreChange` notes) — before
/// waiting on Spotlight, which can take its time (in the simulator it never answers).
private func announceExternalChange() async {
    WatchSyncController.pushCurrentState()
    await MainActor.run {
        TimerShortcuts.updateAppShortcutParameters()
        NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
    }
    await TimerSpotlightIndex.shared.refreshAwaiting()
}

enum TimerIntentError: LocalizedError, Equatable {
    case pastTargetDate
    case nonPositiveMinutes
    case timerNotFound
    case timerScheduled
    case timerFinished
    case timerReadOnly
    case notEnoughTimeLeft
    case repeatingCountdown

    var errorDescription: String? {
        switch self {
        case .pastTargetDate: return String(localized: "That date has already passed — pick one in the future.")
        case .nonPositiveMinutes: return String(localized: "Enter a finite number of minutes greater than zero.")
        case .timerNotFound: return String(localized: "That timer is no longer available. Choose another timer.")
        case .timerScheduled: return String(localized: "That sequence has not started yet. You can change it after it starts.")
        case .timerFinished: return String(localized: "That timer has finished. Repeat it in the app to start it again.")
        case .timerReadOnly: return String(localized: "That timer was shared with you as view only. Only its owner can change it.")
        case .notEnoughTimeLeft: return String(localized: "That timer doesn't have that much time left. Pick fewer minutes.")
        case .repeatingCountdown: return String(localized: "Time can't be taken off a repeating countdown. Edit its date in the app instead.")
        }
    }
}

struct PauseTimerIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Pause Timer"
    static let description = IntentDescription("Pause a timer, countdown, or the current sequence phase.")
    @Parameter(title: "Timer") var timer: TimerChoice
    static var parameterSummary: some ParameterSummary { Summary("Pause \(\.$timer)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (payload, changed) = try await TimerIntentActions.performChange(timerID: timer.id, mutation: .pause)
        if changed { IntentUndo.register(undoManager, timerID: timer.id, stamp: payload.updatedAt, did: .pause) }
        return .result(dialog: "\(payload.label) is paused with \(TimerIntentActions.spokenTime(payload.remaining)) left.")
    }
}

struct ResumeTimerIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Resume Timer"
    static let description = IntentDescription("Resume a paused timer, countdown, or sequence phase.")
    @Parameter(title: "Timer") var timer: TimerChoice
    static var parameterSummary: some ParameterSummary { Summary("Resume \(\.$timer)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (payload, changed) = try await TimerIntentActions.performChange(timerID: timer.id, mutation: .resume)
        if changed { IntentUndo.register(undoManager, timerID: timer.id, stamp: payload.updatedAt, did: .resume) }
        return .result(dialog: "\(payload.label) is running with \(TimerIntentActions.spokenTime(payload.remaining)) left.")
    }
}

struct ExtendTimerIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Extend Timer"
    static let description = IntentDescription("Add time to a running or paused timer, countdown, or current sequence phase.")
    @Parameter(title: "Timer") var timer: TimerChoice
    @Parameter(title: "Minutes", requestValueDialog: "How many minutes would you like to add?") var minutes: Double
    static var parameterSummary: some ParameterSummary { Summary("Extend \(\.$timer) by \(\.$minutes) minutes") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let payload = try await TimerIntentActions.perform(timerID: timer.id, mutation: .extend(minutes: minutes))
        if TimerIntentActions.canUndo(.extend(minutes: minutes), on: payload) {
            IntentUndo.register(undoManager, timerID: timer.id, stamp: payload.updatedAt, did: .extend(minutes: minutes))
        }
        if payload.isPaused {
            return .result(dialog: "Added \(TimerIntentActions.spokenTime(minutes * 60)) to \(payload.label). It is still paused with \(TimerIntentActions.spokenTime(payload.remaining)) left.")
        }
        return .result(dialog: "Added \(TimerIntentActions.spokenTime(minutes * 60)) to \(payload.label). \(TimerIntentActions.spokenTime(payload.remaining)) left.")
    }
}

/// N3 for Siri and Shortcuts: take minutes off a running or paused timer.
struct RemoveTimeIntent: AppIntent, UndoableIntent {
    static let title: LocalizedStringResource = "Remove Time"
    static let description = IntentDescription("Take time off a running or paused timer, countdown, or current sequence phase. Never all of it, and not a repeating countdown.")
    @Parameter(title: "Timer") var timer: TimerChoice
    @Parameter(title: "Minutes", requestValueDialog: "How many minutes would you like to remove?") var minutes: Double
    static var parameterSummary: some ParameterSummary { Summary("Remove \(\.$minutes) minutes from \(\.$timer)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let payload = try await TimerIntentActions.perform(timerID: timer.id, mutation: .shorten(minutes: minutes))
        IntentUndo.register(undoManager, timerID: timer.id, stamp: payload.updatedAt, did: .shorten(minutes: minutes))
        if payload.isPaused {
            return .result(dialog: "Removed \(TimerIntentActions.spokenTime(minutes * 60)) from \(payload.label). It is still paused with \(TimerIntentActions.spokenTime(payload.remaining)) left.")
        }
        return .result(dialog: "Removed \(TimerIntentActions.spokenTime(minutes * 60)) from \(payload.label). \(TimerIntentActions.spokenTime(payload.remaining)) left.")
    }
}

struct GetTimerRemainingIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Time Remaining"
    static let description = IntentDescription("Read a timer's remaining time. Returns seconds for use in other Shortcut actions; for sequences this is the current phase.")
    @Parameter(title: "Timer") var timer: TimerChoice
    static var parameterSummary: some ParameterSummary { Summary("Get time remaining on \(\.$timer)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Double> & ShowsSnippetIntent {
        let current = try TimerIntentActions.read(timerID: timer.id)
        let time = TimerIntentActions.spokenTime(current.seconds)
        // The interactive card (TimerSnippet.swift): sky, live countdown, Pause/+1:00.
        let card = TimerStatusSnippetIntent(timer: timer)
        switch current.status {
        case .scheduled:
            let start = current.payload.scheduledStartDate!.formatted(date: .abbreviated, time: .shortened)
            return .result(value: current.seconds, dialog: "\(current.payload.label) is scheduled to start \(start).", snippetIntent: card)
        case .finished:
            return .result(value: 0, dialog: "\(current.payload.label) has finished.", snippetIntent: card)
        case .paused:
            return .result(value: current.seconds, dialog: "\(current.payload.label) is paused with \(time) left.", snippetIntent: card)
        case .running:
            return .result(value: current.seconds, dialog: "\(current.payload.label) has \(time) left.", snippetIntent: card)
        }
    }
}

/// Entity parameters can be spoken in the phrase; Siri asks for numeric minutes
/// separately, or they can be configured in the Shortcuts editor.
struct TimerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartTimerIntent(),
            phrases: ["Start a timer in \(.applicationName)"],
            shortTitle: "Start Timer",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: StartCountdownIntent(),
            phrases: ["Start a countdown in \(.applicationName)"],
            shortTitle: "Start Countdown",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: PauseTimerIntent(),
            phrases: ["Pause a timer in \(.applicationName)", "Pause \(\.$timer) in \(.applicationName)"],
            shortTitle: "Pause Timer",
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: ResumeTimerIntent(),
            phrases: ["Resume a timer in \(.applicationName)", "Resume \(\.$timer) in \(.applicationName)"],
            shortTitle: "Resume Timer",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: ExtendTimerIntent(),
            phrases: ["Extend a timer in \(.applicationName)", "Extend \(\.$timer) in \(.applicationName)"],
            shortTitle: "Extend Timer",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: RemoveTimeIntent(),
            phrases: ["Remove time from a timer in \(.applicationName)", "Remove time from \(\.$timer) in \(.applicationName)"],
            shortTitle: "Remove Time",
            systemImageName: "minus.circle"
        )
        AppShortcut(
            intent: GetTimerRemainingIntent(),
            phrases: ["How long is left in \(.applicationName)", "How long is left on \(\.$timer) in \(.applicationName)"],
            shortTitle: "Time Remaining",
            systemImageName: "clock"
        )
    }
}

/// N9: Pause, Resume, Add Time and Remove Time register their opposite with the undo
/// manager the system hands an `UndoableIntent` (nil when there is none — then nothing
/// is registered). The undo runs later, from the app's own undo (shake), through the
/// same checked path, so it's refused if the timer moved on (finished, deleted, view only).
@MainActor
enum IntentUndo {
    private final class Target: NSObject {}
    private static let target = Target()

    /// The change that undoes `mutation`, and the name the undo menu shows for it.
    static func inverse(of mutation: TimerIntentActions.Mutation) -> (TimerIntentActions.Mutation, String) {
        switch mutation {
        case .pause: (.resume, String(localized: "Pause"))
        case .resume: (.pause, String(localized: "Resume"))
        case .extend(let minutes): (.shorten(minutes: minutes), String(localized: "Add Time"))
        case .shorten(let minutes): (.extend(minutes: minutes), String(localized: "Remove time"))
        }
    }

    /// `stamp` is the `updatedAt` the change wrote: the undo runs only while the stored
    /// timer still carries it — once anything else changed the timer (a later pause, a
    /// friend's extend), undoing would act on a state nobody asked to reverse.
    static func register(_ undoManager: UndoManager?, timerID: String, stamp: Date?, did mutation: TimerIntentActions.Mutation,
                         isCurrent: @escaping @MainActor (String, Date?) -> Bool = { id, stamp in
                             stamp != nil && TimerStore.loadAll().first { $0.id == id }?.updatedAt == stamp
                         },
                         perform: @escaping @MainActor (String, TimerIntentActions.Mutation) async -> Void = { id, change in
                             _ = try? await TimerIntentActions.perform(timerID: id, mutation: change)
                         }) {
        guard let undoManager else { return }
        let (inverse, name) = inverse(of: mutation)
        undoManager.registerUndo(withTarget: target) { _ in
            Task { @MainActor in
                guard isCurrent(timerID, stamp) else { return }
                await perform(timerID, inverse)
            }
        }
        undoManager.setActionName(name)
    }
}
