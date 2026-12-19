import EventKit
import SwiftUI

/// A copied event, deliberately excluding Calendar identifiers, attendees and notes
/// from the timer's stored/shared payload. Importing never modifies Calendar.
struct CalendarCountdownChoice: Identifiable {
    let id: String
    let title: String
    let date: Date
    let timeZone: TimeZone
    let repeatsYearly: Bool
    let allDay: Bool

    init(event: EKEvent) {
        id = (event.eventIdentifier ?? UUID().uuidString) + "#" + String(event.startDate.timeIntervalSince1970)
        // Becomes the timer's label: in the person's language, like compose's default.
        title = (event.title?.isEmpty == false ? event.title : nil) ?? String(localized: "Countdown")
        timeZone = event.timeZone ?? .current
        allDay = event.isAllDay
        if allDay {
            // An all-day event is a floating day. EventKit hands it over as midnight in
            // this device's zone (events from the store) or as UTC midnight (one whose
            // day was set in GMT, `timeZone` then nil) — take the day from whichever
            // midnight it is, then use local midnight. Plain `startOfDay` in the local
            // zone turned a UTC-midnight Jan 5 into Jan 4 anywhere west of UTC (the
            // device test failed in US/Pacific, passed in IST).
            var local = Calendar(identifier: .gregorian)
            local.timeZone = timeZone
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            let start: Date = event.startDate
            let source = local.startOfDay(for: start) == start || utc.startOfDay(for: start) != start ? local : utc
            date = local.date(from: source.dateComponents([.year, .month, .day], from: start)) ?? local.startOfDay(for: start)
        } else { date = event.startDate }
        repeatsYearly = event.calendar?.type == .birthday || (event.recurrenceRules ?? []).contains {
            $0.frequency == .yearly && $0.interval == 1 && $0.recurrenceEnd == nil &&
            ($0.daysOfTheWeek ?? []).isEmpty && ($0.daysOfTheYear ?? []).isEmpty &&
            ($0.weeksOfTheYear ?? []).isEmpty && ($0.setPositions ?? []).isEmpty &&
            ($0.daysOfTheMonth ?? []).count <= 1 && ($0.monthsOfTheYear ?? []).count <= 1
        }
    }
}

@MainActor
protocol CalendarCountdownSource {
    var authorizationStatus: EKAuthorizationStatus { get }
    func requestAccess() async throws -> Bool
    func events(from start: Date, to end: Date) async throws -> [EKEvent]
}

@MainActor
final class EventKitCountdownSource: CalendarCountdownSource {
    private let store = EKEventStore()
    var authorizationStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    func requestAccess() async throws -> Bool { try await store.requestFullAccessToEvents() }
    /// Off the main actor: a year of a busy calendar blocked the UI, and with access
    /// already granted nothing suspended first, so the spinner never drew (UI audit B17).
    /// EKEventStore's queries may run on any thread.
    func events(from start: Date, to end: Date) async throws -> [EKEvent] {
        nonisolated(unsafe) let store = store
        let found = await Task.detached(priority: .userInitiated) {
            store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
        }.value
        return found
    }
}

@MainActor
@Observable
final class CalendarCountdownImporter {
    private let source: any CalendarCountdownSource
    init(source: (any CalendarCountdownSource)? = nil) { self.source = source ?? EventKitCountdownSource() }
    var choices: [CalendarCountdownChoice] = []
    var isLoading = false
    var message: String?
    var needsSettings = false
    var search = ""
    var visibleChoices: [CalendarCountdownChoice] {
        search.isEmpty ? choices : choices.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    func load() async {
        isLoading = true
        message = nil
        choices = []
        defer { isLoading = false }
        do {
            let status = source.authorizationStatus
            let granted: Bool
            if status == .notDetermined || status == .writeOnly {
                granted = try await source.requestAccess()
            } else { granted = status == .fullAccess }
            guard granted else {
                needsSettings = source.authorizationStatus != .restricted
                // Names the switch's place (owner, 2026-12-15): on the iOS 27.2 simulator
                // "Open Settings" lands on Settings' first page, not Timer's (1.0.14 C1).
                message = needsSettings
                    ? String(localized: "Turn on Calendars in Settings › Apps › Timer to choose an event. You can also enter a date yourself.")
                    : String(localized: "Allow Calendar access in Settings to choose an event. You can also enter a date yourself.")
                return
            }
            let now = Date()
            let end = Calendar.current.date(byAdding: .year, value: 1, to: now)!
            choices = try await source.events(from: now, to: end)
                .filter { $0.startDate > now }.sorted { $0.startDate < $1.startDate }
                .map(CalendarCountdownChoice.init)
            message = choices.isEmpty ? String(localized: "No upcoming events in the next year. You can enter a date yourself.") : nil
            needsSettings = false
        } catch {
            message = String(localized: "Calendar events couldn’t be loaded. Try again or enter a date yourself.")
        }
    }
}

struct CalendarImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var importer = CalendarCountdownImporter()
    let onSelect: (CalendarCountdownChoice) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Choose an event in the next year. Its title and start time become your countdown; Calendar stays unchanged.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if importer.isLoading {
                    ProgressView("Loading events…")
                } else if let message = importer.message {
                    Section {
                        Text(message)
                        if importer.needsSettings {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                        }
                        Button("Try Again") { Task { await importer.load() } }
                    }
                } else {
                    ForEach(importer.visibleChoices) { choice in
                        Button {
                            onSelect(choice)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(choice.title).foregroundStyle(.primary)
                                Text(choice.date.formatted(date: .abbreviated, time: choice.allDay ? .omitted : .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                                if choice.repeatsYearly { Text("Repeats yearly").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    if importer.visibleChoices.isEmpty { Text("No matching events.").foregroundStyle(.secondary) }
                }
            }
            .searchable(text: $importer.search, prompt: "Find an event")
            .navigationTitle("Import from Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await importer.load() }
        }
    }
}
