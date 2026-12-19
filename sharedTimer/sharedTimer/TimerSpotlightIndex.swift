import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Stable metadata: no ticking "N seconds left" text that would become stale in search.
struct TimerSpotlightEntry: Equatable {
    let timerID: String
    let title: String
    let description: String
    let keywords: [String]
    let expirationDate: Date
    let modifiedAt: Date?

    func searchableItem(domain: String) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.contentDescription = description
        attributes.keywords = keywords
        attributes.contentModificationDate = modifiedAt
        let item = CSSearchableItem(uniqueIdentifier: TimerSpotlightIndex.identifier(for: timerID, domain: domain), domainIdentifier: domain, attributeSet: attributes)
        item.expirationDate = expirationDate
        return item
    }
}

/// App-only indexing. A write observer has no work in the widget/Messages/Clip;
/// their changes are reconciled from the shared store when the app next runs.
@MainActor
final class TimerSpotlightIndex: NSObject, CSSearchableIndexDelegate {
    nonisolated static let domain = "com.lokesh.sharedTimer.timers"
    static let shared = TimerSpotlightIndex()

    private let index: CSSearchableIndex
    private let itemDomain: String
    private let loadPayloads: @MainActor () -> [TimerPayload]
    private var indexed: [String: TimerSpotlightEntry]?
    private var pending = false
    private var rebuild = false
    private var work: Task<Void, Never>?
    /// The indexing run a wait already gave up on: later waits don't sit through
    /// the same timeout again while it's still out.
    private var abandoned: Task<Void, Never>?
    private var started = false
    private(set) var lastError: Error?

    init(domain: String = TimerSpotlightIndex.domain, loadPayloads: @escaping @MainActor () -> [TimerPayload] = TimerStore.loadAll) {
        itemDomain = domain
        index = CSSearchableIndex(name: domain)
        self.loadPayloads = loadPayloads
        super.init()
        index.indexDelegate = self
    }

    func start() {
        guard !started else { return }
        started = true
        // The callback runs under TimerStore's write lock: only enqueue a task here.
        // Read the newest snapshot later, after the lock is released.
        TimerStore.didPersist = {
            Task { @MainActor in TimerSpotlightIndex.shared.requestRefresh() }
        }
        requestRefresh()
    }

    func requestRefresh() {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        pending = true
        guard work == nil else { return }
        work = Task { await drain() }
    }

    /// Background intents await indexing before returning and losing their process —
    /// but at most `timeout` (Claude's pick, delegated by the owner 2026-12-11):
    /// Spotlight that never answers (seen in the simulator, where it hung whole test
    /// runs) must not hold an intent until the system kills it. The indexing itself
    /// carries on past the limit; a later wait on that same run returns at once.
    @discardableResult
    func refreshAwaiting(timeout: Duration = .seconds(8)) async -> Bool {
        requestRefresh()
        if let work {
            if work == abandoned { return false }
            guard await Self.finishes(within: timeout, { await work.value }) else {
                abandoned = work
                return false
            }
        }
        return CSSearchableIndex.isIndexingAvailable() && lastError == nil
    }

    /// Whether `operation` finished within `limit`. It keeps running either way: the
    /// wait gives up, the work doesn't.
    nonisolated static func finishes(within limit: Duration, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
        let gate = FirstAnswer()
        return await withCheckedContinuation { continuation in
            Task {
                await operation()
                if gate.claim() { continuation.resume(returning: true) }
            }
            Task {
                try? await Task.sleep(for: limit)
                if gate.claim() { continuation.resume(returning: false) }
            }
        }
    }

    private func drain() async {
        while pending {
            pending = false
            let entries = Self.entries(from: loadPayloads())
            let current = Dictionary(entries.map { ($0.timerID, $0) }, uniquingKeysWith: { _, latest in latest })
            let previous = indexed ?? [:]
            let reset = rebuild || indexed == nil
            rebuild = false
            do {
                // Reconcile persisted old results once on launch/reindex, including
                // deletes made in an extension while this process was absent.
                if reset {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [itemDomain])
                } else {
                    let removed = previous.keys.filter { current[$0] == nil }
                    if !removed.isEmpty {
                        try await index.deleteSearchableItems(withIdentifiers: removed.map { Self.identifier(for: $0, domain: itemDomain) })
                    }
                }
                let changed = entries.filter { reset || previous[$0.timerID] != $0 }
                if !changed.isEmpty {
                    try await index.indexSearchableItems(changed.map { $0.searchableItem(domain: itemDomain) })
                }
                indexed = current
                lastError = nil
            } catch {
                // Keep local timer operations successful; retry a full reconciliation
                // on the next store change or foreground, rather than looping offline.
                indexed = nil
                lastError = error
                print("[TimerSpotlightIndex] \(error)")
            }
        }
        work = nil
    }

    nonisolated static func identifier(for timerID: String, domain: String = domain) -> String {
        "\(domain):\(timerID)"
    }

    nonisolated static func timerID(from identifier: String, domain: String = domain) -> String? {
        let prefix = domain + ":"
        guard identifier.hasPrefix(prefix) else { return nil }
        let id = String(identifier.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    static func entries(from payloads: [TimerPayload], at date: Date = Date()) -> [TimerSpotlightEntry] {
        payloads.compactMap { stored in
            let payload = stored.advancedSequence(at: date)
            let exhausted = payload.sequence.map { $0.loopIndex >= $0.loopCount } ?? false
            let remaining = payload.pausedRemaining ?? payload.endDate.timeIntervalSince(date)
            let finished = exhausted || remaining <= 0
            let type = payload.sequence != nil ? String(localized: "Sequence") : payload.kind == .countdown ? String(localized: "Countdown") : String(localized: "Timer")
            let description: String
            if finished {
                description = String(localized: "\(type) · Finished")
            } else if payload.isPending(at: date), let start = payload.scheduledStartDate {
                description = String(localized: "\(type) · Starts \(start.formatted(date: .abbreviated, time: .shortened))")
            } else if payload.isPaused {
                description = String(localized: "\(type) · Paused")
            } else {
                description = String(localized: "\(type) · Ends \(payload.endDate.formatted(date: .abbreviated, time: .shortened))")
            }
            let expiry: Date
            // A repeating countdown never finishes: it left search 24 h after the
            // occurrence it was indexed at, though it goes on (audit C5). The index is
            // refreshed on every change and foreground, which moves this along.
            if (payload.isPaused && !finished) || payload.recurrence != nil {
                expiry = .distantFuture
            } else {
                let phases = payload.sequence.map { $0.phases.count * $0.loopCount } ?? 1
                let finalEnd = !finished ? payload.upcomingSequencePhases(limit: phases).last?.endDate ?? payload.endDate : payload.endDate
                expiry = finalEnd.addingTimeInterval(86400)
            }
            guard expiry > date else { return nil }
            let keywords = ["timer", type.lowercased()] + (payload.sequence?.phases.map(\.label) ?? [])
            return TimerSpotlightEntry(timerID: payload.id, title: payload.label, description: description, keywords: keywords, expirationDate: expiry, modifiedAt: payload.updatedAt)
        }
    }

    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
        Task { @MainActor in
            rebuild = true
            await refreshAwaiting()
            acknowledgementHandler()
        }
    }

    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String], acknowledgementHandler: @escaping () -> Void) {
        // A full current snapshot also removes stale requested IDs.
        Task { @MainActor in
            rebuild = true
            await refreshAwaiting()
            acknowledgementHandler()
        }
    }
}

/// Lets exactly one of two racing tasks resume a continuation.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answered = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if answered { return false }
        answered = true
        return true
    }
}
