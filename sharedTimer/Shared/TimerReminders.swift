//
//  TimerReminders.swift
//  Shared
//
//  Heads-up reminders before a timer ends (1.0.7, mockup D1 · A): "Halfway",
//  "5 min left", "1 min left" for a timer, "1 day before" / "1 hour before" for a
//  countdown. Plain notifications only — AlarmKit has no mid-run alert.
//
//  A local preference per timer on this iPhone (App Group, never on the wire or in
//  CloudKit), like the alarm tone. Each reminder has its own fixed notification id
//  (`<timer id>.reminder.<kind>`), outside NotificationScheduler's finish slots, so the
//  finish path's cancel (and AlarmController's keep-path) never touches them; they are
//  re-planned by `TimerArming` on every arm, and cancelled on delete.
//
//  App and Messages (1.0.10, owner's pick 5A: the same chips when composing and editing
//  there). Messages plans them when it starts or changes a timer; the app re-plans them
//  on every arm. Excluded from the Clip, widget and notification service (the service
//  only cancels them, by prefix, through NotificationScheduler.cancelReminders).
//

import SwiftUI
import UserNotifications

enum TimerReminder: String, CaseIterable, Codable, Identifiable {
    case halfway, fiveMinutes, oneMinute, oneDay, oneHour

    var id: String { rawValue }

    static func choices(for kind: TimerKind) -> [TimerReminder] {
        kind == .timer ? [.halfway, .fiveMinutes, .oneMinute] : [.oneDay, .oneHour]
    }

    var title: LocalizedStringKey {
        switch self {
        case .halfway: "Halfway"
        case .fiveMinutes: "5 min left"
        case .oneMinute: "1 min left"
        case .oneDay: "1 day before"
        case .oneHour: "1 hour before"
        }
    }

    /// Notification body — the time left, in words people say.
    var body: String {
        switch self {
        case .halfway: String(localized: "Halfway there")
        case .fiveMinutes: String(localized: "5 minutes left")
        case .oneMinute: String(localized: "1 minute left")
        case .oneDay: String(localized: "1 day to go")
        case .oneHour: String(localized: "1 hour to go")
        }
    }

    private var offset: TimeInterval? {
        switch self {
        case .halfway: nil
        case .fiveMinutes: 300
        case .oneMinute: 60
        case .oneDay: 86_400
        case .oneHour: 3_600
        }
    }

    /// Whether this reminder means anything for a run of `span` seconds — "5 min left"
    /// on a 3-minute timer would fire before it starts.
    func fits(span: TimeInterval) -> Bool {
        guard let offset else { return span >= 60 }
        return span > offset
    }

    /// `fits(span:)` for a countdown that may repeat: its later occurrences are a whole
    /// period apart, so a reminder too long for a first occurrence that's coming up soon
    /// still applies to every one after it ("1 day before" a birthday 20 hours away —
    /// it used to be dimmed and dropped, so no later year reminded). Still never
    /// "1 day before" a daily countdown.
    func fits(span: TimeInterval, repeating frequency: AnnualRecurrence.Frequency?) -> Bool {
        fits(span: max(span, frequency?.shortestPeriod ?? 0))
    }

    /// `fits(span:)` for a run ending at `end`. "1 day before" fires at the same clock
    /// time the day before (`fireDate`), so it fits when that moment falls inside the
    /// run, not when the run is over 24 hours: across a clock change those differ by an
    /// hour, and a 23½-hour run could be refused a reminder that would fire while a
    /// 24½-hour one was offered one that can't (1.0.14 C6).
    func fits(span: TimeInterval, endingAt end: Date, calendar: Calendar = .current) -> Bool {
        guard self == .oneDay, let dayBefore = calendar.date(byAdding: .day, value: -1, to: end) else { return fits(span: span) }
        return dayBefore > end.addingTimeInterval(-span)
    }

    /// The repeating variant of `fits(span:endingAt:calendar:)`: it fits when this
    /// occurrence holds it by the clock, or when the period does (later occurrences are
    /// a whole period apart, as in `fits(span:repeating:)`). A yearly countdown keeps
    /// "1 day before" however close this occurrence is; a daily one gets it only for a
    /// first occurrence far enough out.
    func fits(span: TimeInterval, endingAt end: Date, repeating frequency: AnnualRecurrence.Frequency?, calendar: Calendar = .current) -> Bool {
        fits(span: span, endingAt: end, calendar: calendar) || frequency.map { fits(span: $0.shortestPeriod) } == true
    }

    /// The calendar a reminder's clock time is read in: a repeating countdown keeps the
    /// wall clock of its own time zone.
    static func calendar(_ calendar: Calendar, for recurrence: AnnualRecurrence?) -> Calendar {
        var calendar = calendar
        if let zone = recurrence.flatMap({ TimeZone(identifier: $0.timeZoneID) }) { calendar.timeZone = zone }
        return calendar
    }

    /// When it fires for this run, or nil if it doesn't apply (a sequence, paused,
    /// scheduled, or a reminder that doesn't fit).
    func fireDate(for payload: TimerPayload, at date: Date = Date(), calendar: Calendar = .current) -> Date? {
        let calendar = TimerReminder.calendar(calendar, for: payload.recurrence)
        guard payload.sequence == nil, !payload.isPaused, !payload.isPending(at: date),
              TimerReminder.choices(for: payload.kind).contains(self),
              fits(span: payload.span, endingAt: payload.endDate, calendar: calendar) else { return nil }
        let fire: Date
        if self == .oneDay {
            // The same time on the day before, not 24 hours: across a clock change that
            // is 23 or 25 hours (it fired an hour off). A repeating countdown keeps the
            // wall clock of its own time zone.
            fire = calendar.date(byAdding: .day, value: -1, to: payload.endDate) ?? payload.endDate.addingTimeInterval(-86_400)
        } else {
            fire = offset.map { payload.endDate.addingTimeInterval(-$0) } ?? payload.endDate.addingTimeInterval(-payload.span / 2)
        }
        return fire > date ? fire : nil
    }
}

enum TimerReminders {
    private static let key = "timerReminders"
    private static let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    /// The app and Messages both write the choices: a read-modify-write without it lost
    /// one side's change (cross-check C8).
    private static let choicesLock = AppGroupLock("timerReminders")

    static func get(_ timerID: String) -> Set<TimerReminder> {
        let map = defaults?.dictionary(forKey: key) as? [String: [String]] ?? [:]
        return Set((map[timerID] ?? []).compactMap(TimerReminder.init(rawValue:)))
    }

    static func set(_ reminders: Set<TimerReminder>, for timerID: String) {
        choicesLock.lock(); defer { choicesLock.unlock() }
        var map = defaults?.dictionary(forKey: key) as? [String: [String]] ?? [:]
        map[timerID] = reminders.isEmpty ? nil : reminders.map(\.rawValue).sorted()
        defaults?.set(map, forKey: key)
    }

    /// Choices of timers no longer stored. App foreground only, with a complete store —
    /// `set` used to prune against whatever loaded, which dropped a timer's choices
    /// while it sat deleted in the 5 s Undo window (Undo then re-armed no heads-ups)
    /// and those of timers a newer build stored.
    static func prune(keeping timerIDs: Set<String>) {
        choicesLock.lock(); defer { choicesLock.unlock() }
        let map = defaults?.dictionary(forKey: key) as? [String: [String]] ?? [:]
        let kept = map.filter { timerIDs.contains($0.key) }
        if kept.count != map.count { defaults?.set(kept, forKey: key) }
    }

    /// The chosen reminders a new timer keeps — the compose sheets (app and Messages)
    /// drop the ones that don't apply to it.
    static func kept(_ selection: Set<TimerReminder>, for payload: TimerPayload, calendar: Calendar = .current) -> Set<TimerReminder> {
        let calendar = TimerReminder.calendar(calendar, for: payload.recurrence)
        return selection.filter {
            $0.fits(span: payload.span, endingAt: payload.endDate, repeating: payload.recurrence?.frequency, calendar: calendar)
                && TimerReminder.choices(for: payload.kind).contains($0)
        }
    }

    static func identifier(_ timerID: String, _ reminder: TimerReminder, occurrence: Int = 0) -> String {
        occurrence == 0 ? "\(timerID).reminder.\(reminder.rawValue)" : "\(timerID).reminder.\(reminder.rawValue).\(occurrence)"
    }

    /// A repeating countdown's reminders cover its next occurrence too: planned for the
    /// current one only, a closed app gave the next one none (audit 2026-12-19, AL8).
    static let occurrencesAhead = 2

    /// The runs reminders are planned for: this one, and for a repeat the next.
    static func runs(of payload: TimerPayload, at date: Date) -> [TimerPayload] {
        guard payload.recurrence != nil, !payload.isPaused else { return [payload] }
        let ends = payload.upcomingAnnualDates(limit: occurrencesAhead, at: date)
        guard ends.first.map({ abs($0.timeIntervalSince(payload.endDate)) < 1 }) == true else { return [payload] }
        var result = [payload]
        for index in ends.indices.dropFirst() {
            var next = payload
            next.duration = ends[index].timeIntervalSince(ends[index - 1])
            next.endDate = ends[index]
            result.append(next)
        }
        return result
    }

    /// Every reminder to add for `payload`, with its occurrence index.
    static func planned(for payload: TimerPayload, choices: Set<TimerReminder>, at date: Date) -> [(reminder: TimerReminder, occurrence: Int, run: TimerPayload, fire: Date)] {
        runs(of: payload, at: date).enumerated().flatMap { index, run in
            choices.compactMap { reminder in reminder.fireDate(for: run, at: date).map { (reminder, index, run, $0) } }
        }
    }

    private static let lock = NSLock()
    private static var generations: [String: UUID] = [:]

    /// Re-plans this timer's reminders for its current run. The adds wait for
    /// notification permission (asked once, like the finish alert) — the first timer
    /// someone starts, in Messages especially, used to add them before the answer. A
    /// later sync or cancel for the same timer makes a still-waiting one do nothing.
    static func sync(_ payload: TimerPayload, at date: Date = Date()) {
        cancel(id: payload.id)
        let planned = planned(for: payload, choices: get(payload.id), at: date)
        guard !planned.isEmpty else { return }
        let generation = UUID()
        lock.lock(); generations[payload.id] = generation; lock.unlock()
        let id = payload.id, label = payload.label
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted, lock.withLock({ generations[id] == generation }) else { return }
            let requests = planned.sorted { $0.fire < $1.fire }.compactMap { item -> UNNotificationRequest? in
                let wait = item.fire.timeIntervalSinceNow
                guard wait > 0 else { return nil }
                return request(id, item.reminder, label: label, end: item.run.endDate, wait: wait, occurrence: item.occurrence)
            }
            // Within the notification budget (X3). The check and the adds under one
            // lock (as NotificationScheduler does): a `cancel` (delete) between them
            // left the heads-ups pending.
            NotificationScheduler.addReminders(requests, timerID: id) { chosen, done in
                lock.lock(); defer { lock.unlock() }
                guard generations[id] == generation else { return done() }
                let group = DispatchGroup()
                for request in chosen {
                    group.enter()
                    center.add(request) { _ in group.leave() }
                }
                group.notify(queue: .global(), execute: done)
            }
        }
    }

    /// For an intent's `perform()` or background refresh, which may be torn down the
    /// moment they return: the adds are awaited. While permission hasn't been asked yet
    /// it doesn't wait for the person's answer — it falls back to `sync`.
    static func syncAwaiting(_ payload: TimerPayload, at date: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        await syncAwaiting(payload, at: date,
                           status: { await center.notificationSettings().authorizationStatus },
                           add: { request, done in center.add(request) { _ in done() } })
    }

    /// `syncAwaiting` with the permission read and the add passed in (unit tests).
    /// The generation is claimed before the permission read, and checked again with
    /// the adds under the lock (as `sync` does): a delete or a newer sync during either
    /// wait used to be overridden — the older payload's reminders came back.
    static func syncAwaiting(_ payload: TimerPayload, at date: Date,
                             status: () async -> UNAuthorizationStatus,
                             pendingIDs: @escaping (@escaping ([String]) -> Void) -> Void = { done in
                                 UNUserNotificationCenter.current().getPendingNotificationRequests { done($0.map(\.identifier)) } },
                             add: @escaping (UNNotificationRequest, @escaping () -> Void) -> Void) async {
        cancel(id: payload.id)
        let generation = UUID()
        lock.withLock { generations[payload.id] = generation }
        let status = await status()
        guard lock.withLock({ generations[payload.id] == generation }) else { return }
        guard status != .notDetermined else { return sync(payload, at: date) }
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        let requests = planned(for: payload, choices: get(payload.id), at: date).sorted { $0.fire < $1.fire }.compactMap { item -> UNNotificationRequest? in
            let wait = item.fire.timeIntervalSinceNow
            guard wait > 0 else { return nil }
            return request(payload.id, item.reminder, label: payload.label, end: item.run.endDate, wait: wait, occurrence: item.occurrence)
        }
        guard !requests.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Within the notification budget, on its turn (X3).
            NotificationScheduler.addReminders(requests, timerID: payload.id, pendingIDs: pendingIDs, add: { chosen, done in
                lock.lock(); defer { lock.unlock() }
                guard generations[payload.id] == generation else { return done() }
                let group = DispatchGroup()
                for request in chosen {
                    group.enter()
                    add(request) { group.leave() }
                }
                group.notify(queue: .global(), execute: done)
            }, completion: { continuation.resume() })
        }
    }

    private static func request(_ id: String, _ reminder: TimerReminder, label: String, end: Date, wait: TimeInterval, occurrence: Int = 0) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = label
        content.body = String(localized: "\(reminder.body) · ends \(end.formatted(date: .omitted, time: .shortened))")
        content.sound = .default
        content.userInfo["timerID"] = id
        content.filterCriteria = NotificationScheduler.headsUpCriteria
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, wait), repeats: false)
        return UNNotificationRequest(identifier: identifier(id, reminder, occurrence: occurrence), content: content, trigger: trigger)
    }

    static func cancel(id: String) {
        lock.lock(); generations[id] = nil; lock.unlock()
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: TimerReminder.allCases.flatMap { reminder in (0..<occurrencesAhead).map { identifier(id, reminder, occurrence: $0) } })
    }

    /// Drops pending reminders whose timer is no longer stored — deleted somewhere that
    /// never reached this cancel (a remote delete a Messages pull consumed, say). Run by
    /// the launch/foreground stray sweep (AlarmController.sweepStrayAlarms).
    /// Pending requests are read before the store (same rule as the alarm sweep):
    /// every path saves a timer before planning its reminders, so a reminder in this
    /// snapshot whose timer exists has that timer in the store read after it.
    static func cancelOrphaned() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        guard TimerStore.hasStoredData, let stored = TimerStore.loadAllIfComplete() else { return }
        let storedIDs = Set(stored.map(\.id))
        let orphaned = pending.filter { identifier in
            guard let range = identifier.range(of: ".reminder.", options: .backwards) else { return false }
            return !storedIDs.contains(String(identifier[..<range.lowerBound]))
        }
        if !orphaned.isEmpty { center.removePendingNotificationRequests(withIdentifiers: orphaned) }
    }
}

/// The "Heads-up" chip row for the compose and edit sheets' "When it ends" section.
struct ReminderChips: View {
    let kind: TimerKind
    /// The run these reminders are for — dims ones that don't fit.
    let span: TimeInterval
    /// A repeating countdown's rule: its later occurrences decide what fits too.
    var repeating: AnnualRecurrence.Frequency? = nil
    /// A countdown's end: "1 day before" is judged by the clock (`fits(span:endingAt:)`).
    /// Nil judges by `span` alone.
    var end: Date? = nil
    /// A repeating countdown's own time zone (nil: this phone's).
    var timeZoneID: String? = nil
    @Binding var selection: Set<TimerReminder>

    private func fits(_ reminder: TimerReminder, repeating: AnnualRecurrence.Frequency?) -> Bool {
        guard let end else { return reminder.fits(span: span, repeating: repeating) }
        var calendar = Calendar.current
        if let zone = timeZoneID.flatMap(TimeZone.init(identifier:)) { calendar.timeZone = zone }
        return reminder.fits(span: span, endingAt: end, repeating: repeating, calendar: calendar)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Heads-up").font(.subheadline)
            ChipFlowLayout(spacing: 8) {
                ForEach(TimerReminder.choices(for: kind)) { reminder in
                    let on = selection.contains(reminder)
                    let fits = fits(reminder, repeating: kind == .countdown ? repeating : nil)
                    Button {
                        if on { selection.remove(reminder) } else { selection.insert(reminder) }
                    } label: {
                        Text(reminder.title)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(on ? kind.accentColor.opacity(0.85) : .white.opacity(0.14), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!fits)
                    .opacity(fits ? 1 : 0.4)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            // A repeating countdown's chip stays pickable when this occurrence is too
            // close for it (Claude's pick, delegated by the owner 2026-12-11): say so,
            // since a pickable chip otherwise means it will remind.
            if kind == .countdown, repeating != nil,
               selection.contains(where: { !fits($0, repeating: nil) && fits($0, repeating: repeating) }) {
                Text("Too close to remind this time. It will from the next one on.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ReminderNextTime")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Left-aligned wrapping row of chips — fills a line, then wraps to the next.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension AnnualRecurrence.Frequency {
    /// The shortest gap between two occurrences (a day can be 23 hours, a month 28 days).
    var shortestPeriod: TimeInterval {
        switch self {
        case .daily: 23 * 3_600
        case .weekly: 7 * 86_400 - 3_600
        case .monthly: 28 * 86_400 - 3_600
        case .yearly: 365 * 86_400 - 3_600
        }
    }
}
