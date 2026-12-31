//
//  ReadyPlan.swift
//  sharedTimer
//
//  1.0.18 "Ready at" (owner's picks 2026-12-26: A to make the plan, B while it runs,
//  way in 1, a full alarm at each start; canvas
//  https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb). A plan is a finish time and the
//  things that must be ready by it. Each item's time begins when Start is tapped, so a
//  waiting item is not a timer: Start (in the app or on its start alarm) makes an
//  ordinary timer, which then rings, shares and syncs like any other.
//
//  Plans stay on this phone (App Group, app only). Sharing a plan is a later release
//  (owner asked, 2026-12-26): ids are stable, the store is versioned and lenient, and
//  each item knows the timer id it makes, so a shared plan can find its timers.
//

import Foundation
import UserNotifications

struct ReadyPlan: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var readyAt: Date
    var items: [Item]
    var createdAt: Date

    struct Item: Codable, Identifiable, Equatable {
        var id: String
        var label: String
        var duration: TimeInterval
        var alarmEnabled: Bool
        var vibrationEnabled: Bool
        /// The timer Start makes takes this id: the alarm's Start and the app's make one.
        var timerID: String
        /// When Start was tapped (nil: still waiting).
        var startedAt: Date?

        init(id: String = UUID().uuidString, label: String, duration: TimeInterval,
             alarmEnabled: Bool = true, vibrationEnabled: Bool = true,
             timerID: String = UUID().uuidString, startedAt: Date? = nil) {
            self.id = id
            self.label = label
            self.duration = duration
            self.alarmEnabled = alarmEnabled
            self.vibrationEnabled = vibrationEnabled
            self.timerID = timerID
            self.startedAt = startedAt
        }

        // Every field added later goes in as decodeIfPresent + a default.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
            duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 60
            alarmEnabled = try c.decodeIfPresent(Bool.self, forKey: .alarmEnabled) ?? true
            vibrationEnabled = try c.decodeIfPresent(Bool.self, forKey: .vibrationEnabled) ?? true
            timerID = try c.decodeIfPresent(String.self, forKey: .timerID) ?? UUID().uuidString
            startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        }

        /// When its timer ends, read from the stored timer when there is one: a pause,
        /// +1:00 or Stop on it moves the plan too. A paused timer ends its time left
        /// after `date`. Gone (deleted, pruned): its planned length from Start. Nil
        /// while waiting.
        func end(at date: Date, timers: [String: TimerPayload] = [:]) -> Date? {
            guard let startedAt else { return nil }
            if let timer = timers[timerID] {
                if let left = timer.pausedRemaining { return date.addingTimeInterval(max(0, left)) }
                return timer.endDate
            }
            return startedAt.addingTimeInterval(duration)
        }

        /// Whether its timer has run out (a paused one hasn't).
        func isDone(at date: Date, timers: [String: TimerPayload] = [:]) -> Bool {
            guard let end = end(at: date, timers: timers) else { return false }
            if timers[timerID]?.pausedRemaining.map({ $0 > 0 }) == true { return false }
            return end <= date
        }

        /// Whether its timer is paused now.
        func isPaused(timers: [String: TimerPayload]) -> Bool {
            startedAt != nil && timers[timerID]?.pausedRemaining.map { $0 > 0 } == true
        }
    }

    init(id: String = UUID().uuidString, name: String, readyAt: Date, items: [Item], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.readyAt = readyAt
        self.items = items
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        readyAt = try c.decode(Date.self, forKey: .readyAt)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? readyAt
    }

    // MARK: Rules (pure)

    /// When an item should start for the plan to be ready on time.
    func plannedStart(of item: Item) -> Date { readyAt.addingTimeInterval(-item.duration) }

    /// Waiting items, soonest planned start first (the longest first on a tie).
    var waiting: [Item] {
        items.filter { $0.startedAt == nil }
            .sorted { plannedStart(of: $0) == plannedStart(of: $1) ? $0.duration > $1.duration : plannedStart(of: $0) < plannedStart(of: $1) }
    }

    /// The next thing to start, if any.
    var next: Item? { waiting.first }

    /// When everything will really be ready: the latest item's end. A late Start runs
    /// its full length from the tap, so the plan slips; an early one ends early; a
    /// pause or +1:00 on an item's timer moves it; a waiting item counts as starting
    /// at its planned start, or now if that has passed.
    func expectedReady(at date: Date, timers: [String: TimerPayload] = [:]) -> Date {
        guard !items.isEmpty else { return readyAt }
        return items.reduce(Date.distantPast) { latest, item in
            let end = item.end(at: date, timers: timers)
                ?? max(plannedStart(of: item), date).addingTimeInterval(item.duration)
            return max(latest, end)
        }
    }

    /// How late the plan now runs (0 when on time), to the second.
    func slip(at date: Date, timers: [String: TimerPayload] = [:]) -> TimeInterval {
        max(0, (expectedReady(at: date, timers: timers).timeIntervalSince(readyAt)).rounded())
    }

    /// Everything started and every timer has run out.
    func isFinished(at date: Date, timers: [String: TimerPayload] = [:]) -> Bool {
        !items.isEmpty && items.allSatisfy { $0.isDone(at: date, timers: timers) }
    }

    /// How long a plan stays on Mine past its end: finished, an hour; never finished
    /// (items left waiting or a timer left paused), 12 hours past the later of its ready
    /// time and its last timer's end, so an abandoned plan doesn't stay for good.
    static let keptAfterFinish: TimeInterval = 3600
    static let keptWhenAbandoned: TimeInterval = 12 * 3600

    /// A plan worth keeping on Mine.
    func isCurrent(at date: Date, timers: [String: TimerPayload] = [:]) -> Bool {
        if isFinished(at: date.addingTimeInterval(-Self.keptAfterFinish), timers: timers) { return false }
        let lastEnd = items.compactMap { item in item.startedAt.map { $0.addingTimeInterval(item.duration) } }.max() ?? readyAt
        return date < max(readyAt, lastEnd).addingTimeInterval(Self.keptWhenAbandoned)
    }

    /// Items one plan may hold: each start is an alarm from the pool sequences and
    /// finish alarms share.
    static let maxItems = 12

    /// Why a plan can't be made yet (nil: it can). Every start must still lie ahead, or
    /// the plan is too short for its longest item.
    enum Problem: Equatable { case noItems, readyInPast, tooSoon(longest: TimeInterval) }

    static func problem(readyAt: Date, durations: [TimeInterval], at date: Date) -> Problem? {
        guard !durations.isEmpty else { return .noItems }
        guard readyAt > date else { return .readyInPast }
        if let longest = durations.max(), readyAt.addingTimeInterval(-longest) < date.addingTimeInterval(-1) {
            return .tooSoon(longest: longest)
        }
        return nil
    }

    /// Start one item now: the plan with it marked, and the timer it makes (nil when it
    /// already started or isn't in the plan, so a second Start makes nothing).
    func starting(itemID: String, at date: Date) -> (plan: ReadyPlan, timer: TimerPayload)? {
        guard let index = items.firstIndex(where: { $0.id == itemID }), items[index].startedAt == nil else { return nil }
        var plan = self
        plan.items[index].startedAt = date
        let item = plan.items[index]
        let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
        var timer = TimerPayload(id: item.timerID, label: label.isEmpty ? String(localized: "Timer") : label,
                                 duration: max(1, item.duration), kind: .timer,
                                 alarmEnabled: item.alarmEnabled, vibrationEnabled: item.vibrationEnabled)
        timer.endDate = min(date.addingTimeInterval(timer.duration), TimerPayload.latestEnd)
        timer.updatedAt = date
        return (plan, timer)
    }
}

// MARK: - Store

/// Plans on this phone, in the App Group (the app writes them; the widget may read
/// them later). Each plan is its own blob, so one this build can't read is kept as it
/// is on every write rather than dropped.
enum ReadyPlanStore {
    private static let key = "readyPlans.v1"
    private static let lock = AppGroupLock("readyPlans")
    private static var defaults: UserDefaults { UserDefaults(suiteName: "group.com.lokesh.sharedTimer") ?? .standard }

    private static func blobs() -> [Data] { defaults.array(forKey: key) as? [Data] ?? [] }

    static func all() -> [ReadyPlan] {
        lock.lock(); defer { lock.unlock() }
        return blobs().compactMap { try? JSONDecoder().decode(ReadyPlan.self, from: $0) }
    }

    static func plan(id: String) -> ReadyPlan? { all().first { $0.id == id } }

    /// Whether every stored plan was read (the stray sweep keeps alarms otherwise).
    static func readsWhole() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return blobs().allSatisfy { (try? JSONDecoder().decode(ReadyPlan.self, from: $0)) != nil }
    }

    /// Applies `change` to the stored plans under the lock; unreadable blobs are kept.
    @discardableResult
    static func update<T>(_ change: (inout [ReadyPlan]) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        var unreadable: [Data] = []
        var plans: [ReadyPlan] = []
        for blob in blobs() {
            if let plan = try? JSONDecoder().decode(ReadyPlan.self, from: blob) { plans.append(plan) } else { unreadable.append(blob) }
        }
        let result = change(&plans)
        let written = plans.compactMap { try? JSONEncoder().encode($0) }
        defaults.set(unreadable + written, forKey: key)
        return result
    }

    static func save(_ plan: ReadyPlan) {
        update { plans in
            if let index = plans.firstIndex(where: { $0.id == plan.id }) { plans[index] = plan } else { plans.append(plan) }
        }
    }

    static func delete(id: String) {
        update { plans in plans.removeAll { $0.id == id } }
    }

    /// Marks one item started and returns the timer it makes (nil: already started,
    /// or gone). Under the lock, so the alarm's Start and the app's make one timer.
    static func start(planID: String, itemID: String, at date: Date = Date()) -> TimerPayload? {
        update { plans in
            guard let index = plans.firstIndex(where: { $0.id == planID }),
                  let started = plans[index].starting(itemID: itemID, at: date) else { return nil }
            plans[index] = started.plan
            return started.timer
        }
    }

    /// Drops plans that left Mine more than a day ago.
    static func prune(at date: Date = Date()) {
        update { plans in plans.removeAll { !$0.isCurrent(at: date.addingTimeInterval(-86_400)) } }
    }

    /// A start notification tapped before the list was there (a cold launch): opened
    /// when it appears.
    nonisolated(unsafe) static var pendingOpenID: String?
}

// MARK: - Fallback: a notification with Start (AlarmKit not allowed)


/// When alarms aren't allowed, each waiting item's start is a notification whose
/// Start action makes its timer (AppDelegate answers it). Ids are fixed per item, so
/// scheduling again replaces rather than stacks.
enum ReadyPlanNotifications {
    static let categoryID = "readyPlanStart"
    static let startAction = "PLAN_START"

    static func id(planID: String, itemID: String) -> String { "plan.\(planID).\(itemID)" }

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: categoryID,
                               actions: [UNNotificationAction(identifier: startAction, title: String(localized: "Start"), options: [])],
                               intentIdentifiers: [], options: [])
    }

    /// The waiting items whose start is still ahead and has no alarm (pure).
    static func uncovered(_ plan: ReadyPlan, skipping covered: Set<String>, now: Date) -> [ReadyPlan.Item] {
        plan.waiting.filter { !covered.contains($0.id) && plan.plannedStart(of: $0) > now.addingTimeInterval(1) }
    }

    /// Replaces the plan's notifications with one per item `covered` leaves out (all of
    /// them when alarms aren't allowed; none when every start has its alarm). Asks for
    /// permission like a timer's alerts, and adds through their budget turn (iOS keeps
    /// 64 pending and drops the oldest added). Not time-sensitive: the app has no such
    /// entitlement (owner's choice, Show on Screen notes).
    static func schedule(_ plan: ReadyPlan, skipping covered: Set<String> = [], now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        cancel(plan)
        guard !uncovered(plan, skipping: covered, now: now).isEmpty else { return }
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied { return }
        if settings.authorizationStatus == .notDetermined {
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        }
        let built = Date()
        let requests = uncovered(plan, skipping: covered, now: built).map { request(plan, $0, now: built) }
        guard !requests.isEmpty else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            NotificationScheduler.addReminders(requests, timerID: "plan.\(plan.id)", add: { picked, added in
                let group = DispatchGroup()
                for request in picked {
                    group.enter()
                    center.add(request) { _ in group.leave() }
                }
                group.notify(queue: .global(), execute: added)
            }, completion: { done.resume() })
        }
    }

    private static func request(_ plan: ReadyPlan, _ item: ReadyPlan.Item, now: Date) -> UNNotificationRequest {
            let start = plan.plannedStart(of: item)
            let content = UNMutableNotificationContent()
            let name = item.label.isEmpty ? String(localized: "Timer") : item.label
            content.title = String(localized: "Start \(name)")
            content.body = plan.name.isEmpty
                ? String(localized: "Start it now to be ready at \(plan.readyAt.formatted(date: .omitted, time: .shortened)).")
                : String(localized: "Start it now for \(plan.name) at \(plan.readyAt.formatted(date: .omitted, time: .shortened)).")
            content.sound = UNNotificationSound(named: UNNotificationSoundName(AlarmTone.selected.fileName))
            content.categoryIdentifier = categoryID
            content.userInfo = ["planID": plan.id, "itemID": item.id]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, start.timeIntervalSince(now)), repeats: false)
            return UNNotificationRequest(identifier: id(planID: plan.id, itemID: item.id), content: content, trigger: trigger)
    }

    static func cancel(_ plan: ReadyPlan) {
        let ids = plan.items.map { id(planID: plan.id, itemID: $0.id) }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func cancel(planID: String, itemID: String) {
        let one = [id(planID: planID, itemID: itemID)]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: one)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: one)
    }
}
