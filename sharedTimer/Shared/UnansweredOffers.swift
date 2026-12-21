//
//  UnansweredOffers.swift
//  sharedTimer
//
//  An invite whose link joined a share while the Add sheet was up, and that nobody
//  answered: Timer went away (closed, killed, crashed) with the sheet still showing.
//  Owner's pick 1 (2026-12-20): the sheet is shown again at the next open, so the person
//  still chooses Add or Not Now — before, they stayed on the share with no timer, the
//  owner's People said they'd joined, and the owner's next change brought it into Mine
//  unasked. Only the app's Add sheet writes it. Messages clears it when a bubble of the
//  timer opens (an explicit open) and when it removes the timer; the app's pull clears
//  it for a gone share; every process clears it on an iCloud account change.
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
        /// Not Now was tapped before the offer was linked (offline): iCloud is asked once
        /// it answers whether the account is on the share (`afterCheck`); not shown again unless the link is opened again (`add` clears it).
        var declined: Bool = false
        /// An offer that may have joined, closed by a swipe or a second link: hidden (left
        /// mark set) but still owed an answer at the next open.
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
        lock.withLock { read().entries }
    }

    static func get(_ timerID: String) -> Entry? {
        lock.withLock { read().entries[timerID] }
    }

    static func joined(_ timerID: String) -> Bool { get(timerID)?.joined == true }

    /// Remembers an offer as it's shown. Returns whether this call created the entry: an
    /// entry already there (a re-tap of the same link, a re-offer) keeps its date, join
    /// mark and membership answer, but it's on screen again, so an earlier Not Now or
    /// hiding no longer stands (audit 2026-12-20 #2: a re-tapped link was left at the
    /// next launch without asking).
    @discardableResult
    static func add(_ timerID: String, url: URL, at date: Date = Date()) -> Bool {
        lock.withLock {
            var store = read()
            if var entry = store.entries[timerID] {
                guard entry.declined || entry.hidden else { return false }
                entry.declined = false
                entry.hidden = false
                store.entries[timerID] = entry
                write(store)
                return false
            }
            store.entries[timerID] = Entry(url: url.absoluteString, at: date)
            write(store)
            return true
        }
    }

    static func markJoined(_ timerID: String) { change(timerID) { $0.joined = true } }
    static func markDeclined(_ timerID: String) { change(timerID) { $0.declined = true; $0.hidden = false } }
    static func markHidden(_ timerID: String) { change(timerID) { $0.hidden = true; $0.declined = false } }

    /// The first answer iCloud gave about membership is kept.
    static func recordMembership(_ timerID: String, wasMember: Bool) {
        change(timerID) { if $0.wasMember == nil { $0.wasMember = wasMember } }
    }

    private static func change(_ timerID: String, _ edit: (inout Entry) -> Void) {
        lock.withLock {
            var store = read()
            guard var entry = store.entries[timerID] else { return }
            let before = entry
            edit(&entry)
            guard entry != before else { return }
            store.entries[timerID] = entry
            write(store)
        }
    }

    static func remove(_ timerID: String) {
        lock.withLock {
            var store = read()
            let removed = store.entries.removeValue(forKey: timerID) != nil
            let removedOpaque = store.opaque.removeValue(forKey: timerID) != nil
            guard removed || removedOpaque else { return }
            write(store)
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
    /// - `withheld`: declined (Not Now, a second link) before the accept joined, so it
    ///   didn't (`CloudSyncController.acceptShare(stillWanted:)`): nothing landed.
    /// An accept may make an offer "joined", never take it back (audit 2026-12-20: a
    /// re-tap of the same link found the account on the share and dropped the entry).
    static func outcome(entry: Entry?, createdHere: Bool, accepted: Bool, joinedNow: Bool, settled: Bool,
                        withheld: Bool = false) -> AcceptOutcome {
        guard let entry else { return .keep }
        if withheld { return .remove }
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
        // Offline, busy, or a refusal that may pass: a joined offer still waits, and so
        // does one iCloud found the account off: its accept may have landed (audit #3).
        if entry.joined || entry.wasMember == false { return .keep }
        return createdHere ? .remove : .keep
    }

    /// What a Not Now or swipe does when the offer has no link and no accept in flight
    /// (iCloud didn't answer). Pure.
    enum UnlinkedDecline: Equatable {
        /// Not one of these offers (a plain link, or the person's own): nothing to settle.
        case none
        /// iCloud was never asked: no accept can have landed. Forgotten, no left mark (a
        /// left mark here hid a share joined later on another device, audit #7).
        case drop
        /// Already on the share before this offer (another device): forgotten and marked
        /// left, so a pull doesn't bring it in. Never left: that's account-wide.
        case hide
        /// Not Now on an offer that joined or may have: iCloud is asked once it answers
        /// (`afterCheck`).
        case checkLater
        /// A swipe or a second link on an offer that joined or may have: hidden, owed an
        /// answer at the next open.
        case hideAskAgain
    }

    static func unlinkedDecline(entry: Entry?, notNowTapped: Bool) -> UnlinkedDecline {
        guard let entry else { return .none }
        if entry.joined || entry.wasMember == false { return notNowTapped ? .checkLater : .hideAskAgain }
        return entry.wasMember == true ? .hide : .drop
    }

    /// What iCloud's answer about membership does to an offer declined offline. Pure.
    enum AfterCheck: Equatable {
        /// Not on the share (nothing landed), or the share is gone: forgotten.
        case drop
        /// Not answered yet: asked again at the next foreground.
        case wait
        /// On the share, and this offer is known to have joined it: left (owner's pick 1A).
        case leave
        /// On the share, not known to be this offer's join (it may have been made on
        /// another device): hidden on this phone only (owner's pick 2026-12-20).
        case hide
    }

    /// Pure: an accept that ran with no offer on screen (a stored copy: the link tapped
    /// again, or the retry of a copy Messages stored from a bubble) was an explicit open,
    /// so it answers the remembered offer. Kept, a declined entry later left the share
    /// and removed the timer the person had just opened (fresh audit 2026-12-20, #1).
    static func acceptAnswersOffer(accepted: Bool, offerShown: Bool) -> Bool {
        accepted && !offerShown
    }

    /// Pure: a declined offer found off the share takes back the left mark it may have
    /// set (a swipe or a second link hides with one), unless a leave is still queued or
    /// a link exists. Kept, a later join on another device was dropped by this phone's
    /// pulls (fresh audit 2026-12-20, #2).
    static func dropClearsLeft(hasLink: Bool, leaveQueued: Bool) -> Bool {
        !hasLink && !leaveQueued
    }

    /// Pure: settling an offer never removes or leaves this account's own record (an
    /// owner link: `pushDelete` would delete it for everyone).
    static func mayLeaveOrRemove(link: CloudLink?) -> Bool {
        link?.isOwner != true
    }

    static func afterCheck(_ entry: Entry, membership: CloudSyncController.ShareMembership) -> AfterCheck {
        switch membership {
        case .notMember, .gone: return .drop
        case .unknown: return .wait
        case .member: return entry.joined ? .leave : .hide
        }
    }

    /// Pure: what to do with a remembered offer at launch or foreground.
    enum Reoffer: Equatable {
        /// Forget it: answered elsewhere, removed, the person's own timer, or stale.
        case drop
        /// Not Now was tapped offline: ask iCloud whether the account is on the share
        /// (never by accepting, which would join it), then `afterCheck`.
        case checkDeclined
        /// Not linked (Timer went away before the accept landed): offer it as the link
        /// would, with its accept.
        case offerLink
        /// Linked (and maybe stored by a pull meanwhile; stored isn't answered): show the
        /// sheet for it as it is.
        case offerJoined
    }

    /// Every answer given outside the sheet (Remove from My Timers, Remove Me, Messages'
    /// removal) removes the entry itself, so a left mark isn't read here: one from long
    /// before the offer dropped an offer that joined (audit 2026-12-20 #6).
    static func reoffer(_ entry: Entry, link: CloudLink?, now: Date = Date()) -> Reoffer {
        let age = now.timeIntervalSince(entry.at)
        guard age >= 0, age < lifetime, URL(string: entry.url) != nil else { return .drop }
        if entry.declined { return .checkDeclined }
        guard let link else { return .offerLink }
        return link.isOwner ? .drop : .offerJoined
    }

    /// The entries this build reads, and the ones it can't (a newer build's), kept as
    /// they are on every write (audit nit: a write dropped them).
    private struct Store {
        var entries: [String: Entry] = [:]
        var opaque: [String: Any] = [:]
    }

    /// Lenient: an unreadable entry is skipped, never lost.
    private static func read() -> Store {
        guard let data = defaults?.data(forKey: key),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Store() }
        var store = Store()
        for (id, value) in raw {
            if let object = try? JSONSerialization.data(withJSONObject: value),
               let entry = try? JSONDecoder().decode(Entry.self, from: object) {
                store.entries[id] = entry
            } else {
                store.opaque[id] = value
            }
        }
        return store
    }

    private static func write(_ store: Store) {
        guard let encoded = try? JSONEncoder().encode(store.entries),
              var raw = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] else { return }
        for (id, value) in store.opaque where raw[id] == nil { raw[id] = value }
        guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return }
        defaults?.set(data, forKey: key)
    }
}
