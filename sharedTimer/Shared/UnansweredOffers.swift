//
//  UnansweredOffers.swift
//  sharedTimer
//
//  An invite whose link joined a share while the Add sheet was up, and that nobody
//  answered: Timer went away (closed, killed, crashed) with the sheet still showing.
//  Owner's pick 1 (2026-12-20): the sheet is shown again at the next open, so the person
//  still chooses Add or Not Now — before, they stayed on the share with no timer, the
//  owner's People said they'd joined, and the owner's next change brought it into Mine
//  unasked. Only the app's Add sheet writes it; Messages clears it when it joins or
//  removes the timer, and every process on an iCloud account change.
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
        /// Whether this Apple ID was already on the share when the offer's first accept
        /// asked iCloud (nil: not known yet). Recorded once, before that accept runs, so
        /// an accept that lands after Timer went away is still told apart from a share
        /// joined on another device, which Not Now must never leave (audit 2026-12-20).
        var wasMember: Bool?
        /// Not Now was tapped before the offer was linked (offline): left quietly once
        /// iCloud answers, never shown again.
        var declined: Bool = false
        /// A joined offer a second link replaced: hidden (left mark set) but still owed
        /// an answer at the next open.
        var hidden: Bool = false

        init(url: String, at: Date, joined: Bool = false, wasMember: Bool? = nil, declined: Bool = false, hidden: Bool = false) {
            self.url = url
            self.at = at
            self.joined = joined
            self.wasMember = wasMember
            self.declined = declined
            self.hidden = hidden
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(String.self, forKey: .url)
            at = try c.decode(Date.self, forKey: .at)
            joined = try c.decodeIfPresent(Bool.self, forKey: .joined) ?? false
            wasMember = try c.decodeIfPresent(Bool.self, forKey: .wasMember)
            declined = try c.decodeIfPresent(Bool.self, forKey: .declined) ?? false
            hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        }
    }

    /// Swapped by tests.
    nonisolated(unsafe) static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    static let key = "unansweredOffers.v1"
    /// As long as a join request waits (ShareInvites.PendingRequests): past it, the
    /// person has plainly moved on.
    static let lifetime: TimeInterval = 14 * 24 * 3600
    /// The app, Messages and the notification service all write it.
    private static let lock = AppGroupLock("UnansweredOffers")

    static func all() -> [String: Entry] {
        lock.withLock { read() }
    }

    static func get(_ timerID: String) -> Entry? {
        lock.withLock { read()[timerID] }
    }

    static func joined(_ timerID: String) -> Bool { get(timerID)?.joined == true }

    /// Remembers an offer as it's shown. Returns whether this call created the entry: an
    /// entry already there (a re-tap of the same link, a re-offer) keeps its date and
    /// marks.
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

    static func markJoined(_ timerID: String) { change(timerID) { $0.joined = true } }
    static func markDeclined(_ timerID: String) { change(timerID) { $0.declined = true } }
    static func markHidden(_ timerID: String) { change(timerID) { $0.hidden = true } }

    /// The first answer iCloud gave about membership is kept.
    static func recordMembership(_ timerID: String, wasMember: Bool) {
        change(timerID) { if $0.wasMember == nil { $0.wasMember = wasMember } }
    }

    private static func change(_ timerID: String, _ edit: (inout Entry) -> Void) {
        lock.withLock {
            var entries = read()
            guard var entry = entries[timerID] else { return }
            let before = entry
            edit(&entry)
            guard entry != before else { return }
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

    static func removeAll() {
        lock.withLock { defaults?.removeObject(forKey: key) }
    }

    /// What an accept's result does to the offer's entry. Pure.
    enum AcceptOutcome: Equatable { case markJoined, keep, remove }

    /// - `createdHere`: this open made the entry (no earlier unanswered offer of it).
    /// - `joinedNow`: this accept joined (the account wasn't on the share).
    /// - `settled`: the share is gone, followed elsewhere, or answered with Ask to Join.
    /// An accept may make an offer "joined", never take it back (audit 2026-12-20: a
    /// re-tap of the same link found the account on the share and dropped the entry).
    static func outcome(entry: Entry?, createdHere: Bool, accepted: Bool, joinedNow: Bool, settled: Bool) -> AcceptOutcome {
        guard let entry else { return .keep }
        if accepted {
            // The account wasn't on the share when this offer first asked: whichever
            // accept landed (one Timer went away during, or this one), the join is this
            // offer's.
            if joinedNow || entry.wasMember == false { return .markJoined }
            if entry.joined { return .keep }
            // Already on the share before this offer: Not Now only hides, nothing to ask again.
            return createdHere ? .remove : .keep
        }
        if settled { return .remove }
        // Offline, busy, or a refusal that may pass: a joined offer still waits.
        if entry.joined { return .keep }
        return createdHere ? .remove : .keep
    }

    /// What a Not Now or swipe does when the offer has no link and no accept in flight
    /// (iCloud didn't answer). Pure.
    enum UnlinkedDecline: Equatable {
        /// Not one of these offers (a plain link, or the person's own): nothing to settle.
        case none
        /// Not Now on an offer whose first accept found the account off the share: that
        /// accept may have landed unseen, so it's left quietly once iCloud answers.
        case leaveLater
        /// Anything else is hidden: forgotten, and marked left so a pull doesn't bring it in.
        case hide
    }

    static func unlinkedDecline(entry: Entry?, notNowTapped: Bool) -> UnlinkedDecline {
        guard let entry else { return .none }
        return notNowTapped && entry.wasMember == false ? .leaveLater : .hide
    }

    /// Pure: what to do with a remembered offer at launch or foreground.
    enum Reoffer: Equatable {
        /// Forget it: answered elsewhere, removed, the person's own timer, or stale.
        case drop
        /// Not Now was tapped offline: leave the share quietly once iCloud answers.
        case leaveQuietly
        /// Not linked (Timer went away before the accept landed): offer it as the link
        /// would, with its accept.
        case offerLink
        /// Linked (and maybe stored by a pull meanwhile; stored isn't answered): show the
        /// sheet for it as it is.
        case offerJoined
    }

    /// - `left`: this phone marked the timer left (Remove from My Timers, Remove Me,
    ///   Messages' removal); only an offer hidden by a second link comes back then.
    static func reoffer(_ entry: Entry, link: CloudLink?, left: Bool, now: Date = Date()) -> Reoffer {
        let age = now.timeIntervalSince(entry.at)
        guard age >= 0, age < lifetime, URL(string: entry.url) != nil else { return .drop }
        if entry.declined { return .leaveQuietly }
        guard let link else { return left && !entry.hidden ? .drop : .offerLink }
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
