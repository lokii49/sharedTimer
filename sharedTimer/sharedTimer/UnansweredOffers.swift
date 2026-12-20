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
        var at: Date
    }

    /// Swapped by tests.
    nonisolated(unsafe) static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    static let key = "unansweredOffers.v1"
    /// As long as a join request waits (ShareInvites.PendingRequests): past it, the
    /// person has plainly moved on.
    static let lifetime: TimeInterval = 14 * 24 * 3600
    private static let lock = NSLock()

    static func all() -> [String: Entry] {
        lock.withLock { read() }
    }

    static func set(_ timerID: String, url: URL, at date: Date = Date()) {
        lock.withLock {
            var entries = read()
            entries[timerID] = Entry(url: url.absoluteString, at: date)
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

    /// Pure: a remembered offer is shown again only while this phone is on the share
    /// (a participant link), the timer isn't in its list, and the offer isn't stale.
    static func reoffers(_ entry: Entry, link: CloudLink?, stored: Bool, now: Date = Date()) -> Bool {
        guard let link, !link.isOwner, !stored else { return false }
        let age = now.timeIntervalSince(entry.at)
        return age >= 0 && age < lifetime && URL(string: entry.url) != nil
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
