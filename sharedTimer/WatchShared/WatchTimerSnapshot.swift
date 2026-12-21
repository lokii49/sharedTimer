import Foundation
import WidgetKit

/// Local to the Watch. The phone supplies snapshots through WatchConnectivity;
/// this App Group only connects the Watch app and its WidgetKit extension.
enum WatchTimerCache {
    static let key = "watchTimerSnapshot.v1"
    static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.lokesh.sharedTimer") }

    static func load(from defaults: UserDefaults? = defaults) -> [TimerPayload] {
        guard let data = defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([TimerPayload].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ timers: [TimerPayload], to defaults: UserDefaults? = defaults) -> Bool {
        guard let defaults, let data = try? JSONEncoder().encode(timers) else { return false }
        defaults.set(data, forKey: key)
        return true
    }
}

struct WatchTimerSnapshot {
    let date: Date
    let timer: TimerPayload?
    var remaining: TimeInterval {
        guard let timer else { return 0 }
        return max(0, timer.pausedRemaining ?? timer.endDate.timeIntervalSince(date))
    }
    var isRunning: Bool { timer != nil && timer?.pausedRemaining == nil && remaining > 0 }
    var status: String {
        guard let timer else { return String(localized: "No Timers") }
        if remaining <= 0 { return String(localized: "Done") }
        return timer.isPaused ? String(localized: "Paused") : String(localized: "Remaining")
    }
    /// VoiceOver: the timer's name is the label, this is the value — like the phone's
    /// Lock Screen widget. A running timer says when it ends (fixed and true for the
    /// whole entry), never a "time left" that was right only when the entry was made.
    var accessibilityName: String { timer?.label ?? String(localized: "Timer") }
    var accessibilityValue: String {
        guard let timer else { return String(localized: "Sync timers from iPhone") }
        if remaining <= 0 { return String(localized: "Done") }
        if timer.isPaused { return String(localized: "Paused, \(TimeFormat.display(remaining, at: date)) remaining") }
        return String(localized: "Running, ends \(timer.endDate.formatted(date: .abbreviated, time: .shortened))")
    }

    /// Smart Stack order, the phone home widgets' rule (`TimerEntry.relevance`): a timer
    /// in its last hour first, then other running ones, paused low, done/empty none.
    /// Only ranks this widget's entries against others; it never adds the widget.
    var relevance: TimelineEntryRelevance {
        guard timer != nil, remaining > 0 else { return TimelineEntryRelevance(score: 0) }
        if !isRunning { return TimelineEntryRelevance(score: 10) }
        return TimelineEntryRelevance(score: remaining <= 3600 ? 100 : 50, duration: remaining)
    }

    /// Against the whole run, extends included (the phone's `span`).
    var progress: Double { min(1, remaining / max(1, timer.map { $0.duration + $0.extraTime } ?? 1)) }

    static func select(_ stored: [TimerPayload], id: String? = nil, at date: Date) -> WatchTimerSnapshot {
        let timers = stored.map { $0.current(at: date) }
        // A removed configured timer stays empty; never silently switch to another.
        if let id { return Self(date: date, timer: timers.first { $0.id == id }) }
        let running = timers.filter { $0.pausedRemaining == nil && $0.endDate > date }
            .sorted { $0.endDate == $1.endDate ? $0.id < $1.id : $0.endDate < $1.endDate }
        let paused = timers.filter { ($0.pausedRemaining ?? 0) > 0 }
            .sorted { $0.id < $1.id }
        return Self(date: date, timer: running.first ?? paused.first)
    }

    /// The completion entry shows Done even if the extension never runs again.
    static func timeline(_ timers: [TimerPayload], id: String?, at date: Date) -> [WatchTimerSnapshot] {
        let first = select(timers, id: id, at: date)
        guard first.isRunning, let timer = first.timer else { return [first] }
        // The last hour gets its own entry so its higher relevance applies (no reload).
        let lastHour = timer.endDate.addingTimeInterval(-3600)
        let middle = lastHour > date ? [Self(date: lastHour, timer: timer)] : []
        let hours = hourlyRollovers(until: timer.endDate, from: date).map { Self(date: $0, timer: timer) }
        // Each later phase or occurrence the phone sent starts at an end: the face moves
        // on to it instead of sitting on Done; after the last, Done as before.
        let later = timer.next.map(\.endDate).filter { $0 > timer.endDate }
        let boundaries = ([timer.endDate] + later).map { Self(date: $0, timer: timer.current(at: $0)) }
        return [first] + hours + middle + boundaries
    }

    /// A coarse "3d 4h" changes each time the remaining time crosses a whole hour, and
    /// reads live once under a day. Entries cost no reload budget: up to `limit` of
    /// those moments, plus the one-day mark when it falls within them, instead of a
    /// reload every hour (ext F7).
    /// When a running timer's complication timeline reloads. Pure.
    /// Just after this run's end, not after the last later run the phone sent: those
    /// entries only bridge the gap, and a day-long next run drawn as a static "1d"
    /// stayed frozen for days, an unconfigured face stayed on this timer when another
    /// ended sooner (re-audit, Watch #1). Over a day: after the last hourly change.
    static func reloadDate(for timer: TimerPayload, from now: Date) -> Date {
        hourlyRollovers(until: timer.endDate, from: now).last.map { $0.addingTimeInterval(1) }
            ?? timer.endDate.addingTimeInterval(60)
    }

    static func hourlyRollovers(until end: Date, from date: Date, limit: Int = 24) -> [Date] {
        let left = end.timeIntervalSince(date)
        guard left >= 86400 else { return [] }
        let dayMark = end.addingTimeInterval(-86400)
        var dates: [Date] = []
        var next = date.addingTimeInterval(left.truncatingRemainder(dividingBy: 3600) + 1)
        while dates.count < limit && next < dayMark {
            dates.append(next)
            next = next.addingTimeInterval(3600)
        }
        if dates.count < limit { dates.append(dayMark) }
        return dates
    }
}

enum WatchTimerLink {
    static func url(id: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "sharedtimer-watch"
        parts.host = "timer"
        parts.path = "/" + id
        return parts.url
    }
    static func id(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "sharedtimer-watch", parts.host == "timer",
              parts.query == nil, parts.fragment == nil,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.path.hasPrefix("/"), parts.path.count > 1 else { return nil }
        return String(parts.path.dropFirst())
    }
}
