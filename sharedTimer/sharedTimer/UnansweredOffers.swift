//
//  UnansweredOffers.swift
//  sharedTimer
//
//  An invite whose link joined a share while the Add sheet was up, and that nobody
//  answered: Timer went away (closed, killed, crashed) with the sheet still showing.
//  Owner's pick 1 (2026-12-20): the sheet is shown again at the next open, so the person
//  still chooses Add or Not Now — before, they stayed on the share with no timer, the
//  owner's People said they'd joined, and the owner's next change brought it into Mine
//  unasked. App only: only the app's Add sheet writes it.
//

import Foundation

enum UnansweredOffers {
    struct Entry: Codable, Equatable {
        var url: String
        /// When the offer was first shown. Never renewed: a re-offer keeps the first
        /// date, so the lifetime counts from the invite, not from the last launch.
        var at: Date
        /// The offer's accept joined the share (the account wasn't on it before). Only
        /// such an offer leaves the share on Not Now and can't be swiped away. Once true,
        /// only an answer clears it: a later accept's result never takes it back.
        var joined: Bool = false

        init(url: String, at: Date, joined: Bool = false) {
            self.url = url
            self.at = at
            self.joined = joined
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(String.self, forKey: .url)
            at = try c.decode(Date.self, forKey: .at)
            joined = try c.decodeIfPresent(Bool.self, forKey: .joined) ?? false
        }
    }

    /// Swapped by tests.
    nonisolated(unsafe) static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    static let key = "unansweredOffers.v1"
    /// As long as a join request waits (ShareInvites.PendingRequests): past it, the
    /// person has plainly moved on.
    static let lifetime: TimeInterval = 14 * 24 * 3600
    private static let lock = NSLock()
    /// Entries older than this were left by an earlier run of Timer.
    static let launchedAt = Date()

    static func all() -> [String: Entry] {
        lock.withLock { read() }
    }

    static func get(_ timerID: String) -> Entry? {
        lock.withLock { read()[timerID] }
    }

    static func joined(_ timerID: String) -> Bool { get(timerID)?.joined == true }

    /// Remembers an offer as it's shown. Returns whether this call created the entry: an
    /// entry already there (a re-tap of the same link, a re-offer) keeps its date and
    /// its joined mark.
    @discardableResult
    static func add(_ timerID: String, url: URL, at date: Date = Date()) -> Bool {
        lock.withLock {
            var entries = read()
            guard entries[timerID] == nil else { return false }
            entries[timerID] = Entry(url: url.absoluteString, at: date)
            write(entries)
            return true
        }
    }

    static func markJoined(_ timerID: String) {
        lock.withLock {
            var entries = read()
            guard var entry = entries[timerID], !entry.joined else { return }
            entry.joined = true
            entries[timerID] = entry
            write(entries)
        }
    }

    static func remove(_ timerID: String) {
        lock.withLock {
            var entries = read()
            guard entries.removeValue(forKey: timerID) != nil else { return }
            write(entries)
        }
    }

    /// What an accept's result does to the offer's entry. Pure.
    enum AcceptOutcome: Equatable { case markJoined, keep, remove }

    /// - `joinedNow`: this accept joined (the account wasn't on the share).
    /// - `createdHere`: this open made the entry (no earlier unanswered offer of it).
    /// - `fromEarlierRun`: the entry was left by an earlier run of Timer, unanswered.
    /// An accept may make an offer "joined", never take it back (audit 2026-12-20: a
    /// re-tap of the same link found the account on the share and dropped the entry).
    static func outcome(entry: Entry?, createdHere: Bool, fromEarlierRun: Bool, accepted: Bool,
                        joinedNow: Bool, retryable: Bool) -> AcceptOutcome {
        guard let entry else { return .keep }
        if accepted {
            // An offer Timer went away from mid-accept: its accept may have landed then,
            // so this one finds the account already on the share. It was still that
            // offer's join.
            if joinedNow || (fromEarlierRun && !createdHere) { return .markJoined }
            if entry.joined { return .keep }
            // Already on the share before this offer: Not Now only hides, nothing to ask again.
            return createdHere ? .remove : .keep
        }
        // Gone, followed elsewhere, or Ask to Join: nothing left to answer here.
        if !retryable { return .remove }
        if entry.joined { return .keep }
        return createdHere ? .remove : .keep
    }

    /// Pure: what to do with a remembered offer at launch.
    enum Reoffer: Equatable {
        /// Forget it: answered elsewhere, the person's own timer, or stale.
        case drop
        /// Not linked yet (Timer went away before the accept landed): offer it as the
        /// link would, with its accept.
        case offerLink
        /// Linked (and maybe stored by a pull meanwhile; stored isn't answered): show the
        /// sheet for it as it is.
        case offerJoined
    }

    static func reoffer(_ entry: Entry, link: CloudLink?, now: Date = Date()) -> Reoffer {
        let age = now.timeIntervalSince(entry.at)
        guard age >= 0, age < lifetime, URL(string: entry.url) != nil else { return .drop }
        guard let link else { return .offerLink }
        return link.isOwner ? .drop : .offerJoined
    }

    /// Lenient: an unreadable entry drops only itself.
    private static func read() -> [String: Entry] {
        guard let data = defaults?.data(forKey: key),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var entries: [String: Entry] = [:]
        for (id, value) in raw {
            guard let object = try? JSONSerialization.data(withJSONObject: value),
                  let entry = try? JSONDecoder().decode(Entry.self, from: object) else { continue }
            entries[id] = entry
        }
        return entries
    }

    private static func write(_ entries: [String: Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults?.set(data, forKey: key)
    }
}
