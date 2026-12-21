import Foundation

/// A countdown that ends in a celebration (Glass Room stage 9, G10; owner's picks
/// P1–P5, 2026-12-17): a message, up to three emoji and an effect that travel with
/// the timer (link `cel`, CloudKit `celebrationData`), so everyone it's shared with
/// sees the same moment.
///
/// **Each person's own clock** (`floating`, P2): `zone` names the time zone the
/// payload's `endDate` was last read in. On a device in another zone,
/// `projectedCelebration(in:)` keeps the end's wall-clock time and moves the instant
/// (00:00 in London becomes 00:00 in Pune), and moves a repeating rule into that zone.
/// Mapping the end itself, not a stored target, keeps any extend, resume or repeat
/// made since. `advancedSequence` runs it on every live read, so every surface and
/// every comparison sees this device's reading. Older apps ignore `cel` and keep the
/// sender's instant.
struct Celebration: Codable, Equatable {
    enum Effect: String, Codable, CaseIterable, Identifiable {
        case confetti, fireworks, emojiRain = "emoji", calm
        var id: String { rawValue }
    }

    var message: String
    var emoji: [String]
    var effect: Effect
    /// Each person's own clock.
    var floating: Bool
    /// The time zone `endDate` was read in; required when floating.
    var zone: String?
    /// Who made it (their display name when they made it), shown as "From Sam".
    var from: String?
    /// The day it was set for (Gregorian month and day, on its own clock). A one-off on
    /// 29 Feb shown on 28 Feb in a common year went on to 28 Feb for good with Next year;
    /// this keeps the 29th for the next leap year (1.0.16). Older copies have none and
    /// keep moving from the shown day.
    var anchorMonth: Int?
    var anchorDay: Int?

    static let maxMessageBytes = 280
    static let maxEmoji = 3
    static let maxFromBytes = 120

    init(message: String, emoji: [String], effect: Effect, floating: Bool, zone: String? = nil, from: String? = nil) {
        self.message = TimerPayload.clampedLabel(message, maxBytes: Self.maxMessageBytes)
        self.emoji = Array(emoji.filter { $0.count == 1 && $0.utf8.count <= 32 }.prefix(Self.maxEmoji))
        self.effect = effect
        self.floating = floating
        self.zone = zone
        self.from = from.map { TimerPayload.clampedLabel($0, maxBytes: Self.maxFromBytes) }
    }

    // Hand-written so a field added later can default instead of failing the decode
    // (a nested failure drops the whole TimerPayload). New fields: `decodeIfPresent` +
    // default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        emoji = try container.decodeIfPresent([String].self, forKey: .emoji) ?? []
        effect = (try? container.decodeIfPresent(Effect.self, forKey: .effect)) ?? .confetti
        floating = try container.decodeIfPresent(Bool.self, forKey: .floating) ?? false
        zone = try container.decodeIfPresent(String.self, forKey: .zone)
        from = try container.decodeIfPresent(String.self, forKey: .from)
        // An anchor out of range (a hand-made link) is dropped, never the celebration:
        // the web page ignores it, and the app refusing the whole timer differed
        // (cross-check). Both or neither.
        let month = try? container.decodeIfPresent(Int.self, forKey: .anchorMonth)
        let day = try? container.decodeIfPresent(Int.self, forKey: .anchorDay)
        if let month, let day, (1...12).contains(month), (1...31).contains(day) {
            anchorMonth = month
            anchorDay = day
        }
    }

    /// Sets the anchor to `date` read on `timeZone`'s Gregorian clock.
    mutating func anchor(on date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        anchorMonth = parts.month
        anchorDay = parts.day
    }

    var isValid: Bool {
        guard message.utf8.count <= Self.maxMessageBytes, emoji.count <= Self.maxEmoji,
              emoji.allSatisfy({ $0.count == 1 && $0.utf8.count <= 32 }),
              (from?.utf8.count ?? 0) <= Self.maxFromBytes else { return false }
        if let zone { guard zone.utf8.count <= 128, TimeZone(identifier: zone) != nil else { return false } }
        return !floating || zone != nil
    }

    /// The emoji, at most three single characters, from whatever was typed.
    static func emoji(from text: String) -> [String] {
        // Only what a celebration keeps (a family emoji with skin tones is 41 bytes: it
        // showed in the field, then vanished on Start).
        Array(text.filter { !$0.isWhitespace }.map(String.init).filter { $0.utf8.count <= 32 }.prefix(maxEmoji))
    }

    private struct Envelope: Codable { let version: Int; let celebration: Celebration }
    static func encode(_ celebration: Celebration) -> Data? {
        guard celebration.isValid else { return nil }
        return try? JSONEncoder().encode(Envelope(version: 1, celebration: celebration))
    }
    static func decode(_ data: Data) -> Celebration? {
        guard data.count <= 2048, let value = try? JSONDecoder().decode(Envelope.self, from: data),
              value.version == 1, value.celebration.isValid else { return nil }
        return value.celebration
    }
}

extension TimerPayload {
    /// A floating celebration read on a clock in `timeZone`: the end keeps its
    /// wall-clock time, a repeating rule moves into that zone, the countdown keeps its
    /// start. Paused (nothing to move), fixed, same-zone and non-celebration payloads
    /// come back unchanged. Pure and idempotent.
    func projectedCelebration(in timeZone: TimeZone = .current) -> TimerPayload {
        guard var celebration, celebration.floating, !isPaused, let zoneID = celebration.zone,
              zoneID != timeZone.identifier, let from = TimeZone(identifier: zoneID) else { return self }
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        let wall = source.dateComponents([.year, .month, .day, .nanosecond], from: endDate)
        // The same wall time on this clock, by AnnualRecurrence's rule (the web page's
        // too): a time a spring change skips moves to the first minute that exists.
        // `Calendar.date(from:)` moved it by the gap instead (03:30 for 02:30 in New
        // York, where the page said 03:00).
        var rule = AnnualRecurrence(date: endDate, timeZone: from)
        rule.timeZoneID = timeZone.identifier
        guard let year = wall.year, let month = wall.month, let day = wall.day,
              let whole = rule.wallTime(year: year, month: month, day: day) else { return self }
        let end = whole.addingTimeInterval(Double(wall.nanosecond ?? 0) / 1_000_000_000)
        var copy = self
        // The run keeps its start and its extends (assigning `duration` zeroes
        // `extraTime`; the ring of an extended celebration jumped when read elsewhere).
        let extra = extraTime
        let start = endDate.addingTimeInterval(-(duration + extra))
        copy.endDate = min(end, Self.latestEnd)
        copy.duration = max(1, copy.endDate.timeIntervalSince(start) - extra)
        copy.extraTime = extra
        if var rule = recurrence {
            rule.timeZoneID = timeZone.identifier
            copy.recurrence = rule
        }
        celebration.zone = timeZone.identifier
        copy.celebration = celebration
        return copy
    }

    /// A floating celebration whose end is about to be set as an instant on the clock in
    /// `timeZone` (resume, repeat, a revived alarm): its zone, and a repeating rule's,
    /// become that clock's. Anything else comes back unchanged.
    func stampingCelebrationZone(_ timeZone: TimeZone) -> TimerPayload {
        guard var celebration, celebration.floating else { return self }
        var copy = self
        celebration.zone = timeZone.identifier
        copy.celebration = celebration
        if var rule = recurrence {
            rule.timeZoneID = timeZone.identifier
            copy.recurrence = rule
        }
        return copy
    }

    /// The moment that ended within the last hour at `date`, read on this clock: a
    /// one-off's own finish, or a repeating one's occurrence that just passed (its stored
    /// copy may already count to the next). Only an occurrence after the last change to
    /// the timer (`updatedAt`): a daily one made at 10:10 never had a 10:00 moment. The
    /// result is this copy with its `endDate` at that moment. Pure.
    /// `runEnd`: the real end of the run the store moved on from (`TimerStore.celebrationRunEnd`),
    /// later than the rule's time when it was extended or resumed.
    func recentCelebrationMoment(at date: Date = Date(), timeZone: TimeZone = .current, runEnd: Date? = nil) -> TimerPayload? {
        guard celebration != nil, sequence == nil, !isPaused else { return nil }
        let shown = projectedCelebration(in: timeZone)
        guard let rule = shown.recurrence else {
            return shown.endDate <= date && shown.overtime(at: date) != nil ? shown : nil
        }
        let since = date.addingTimeInterval(-Self.overtimeLimit)
        var candidates = [shown.endDate]
        // The rule's occurrence counts only once the stored copy has moved on to the one
        // after it. A copy still on that occurrence (extended, or shifted by a pause)
        // ends at its own end: the rule's time showed the moment minutes early, then
        // again at the real end (cross-check).
        // The run's real end when known (extended or resumed past its rule time), once
        // the stored copy has moved on from it. Taken on its own: the rule's time can be
        // over an hour before it, outside the window (re-audit).
        if let runEnd, runEnd > since, runEnd <= date, shown.endDate > runEnd.addingTimeInterval(1) {
            candidates.append(runEnd)
        }
        if let ruleEnd = rule.nextDate(after: since.addingTimeInterval(-1)),
           let following = rule.nextDate(after: ruleEnd), shown.endDate >= following.addingTimeInterval(-1) {
            // Not when that occurrence ran on to `runEnd`: its moment is at its real end.
            // A recorded end still ahead (read on another clock) never hides it.
            let extendedRun = runEnd.map { $0 >= ruleEnd.addingTimeInterval(-1) && $0 < following && $0 <= date } ?? false
            if !extendedRun { candidates.append(ruleEnd) }
        }
        guard let end = candidates.filter({ $0 > since && $0 <= date }).max(),
              end > (updatedAt ?? .distantPast) else { return nil }
        var moment = shown
        moment.endDate = end
        return moment
    }

    func withCelebration(_ celebration: Celebration?) -> TimerPayload {
        var copy = self
        copy.celebration = kind == .countdown && sequence == nil ? celebration : nil
        return copy
    }

    /// A new celebration countdown to `target`.
    static func composeCelebration(label: String, target: Date, message: String, emoji: [String], effect: Celebration.Effect,
                                   floating: Bool, yearly: Bool, alarmEnabled: Bool, from: String?,
                                   timeZone: TimeZone = .current, at date: Date = Date()) -> TimerPayload {
        var payload: TimerPayload
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if yearly {
            payload = composeAnnual(label: label, targetDate: target, timeZone: timeZone, alarmEnabled: alarmEnabled, vibrationEnabled: false, at: date)
        } else {
            payload = TimerPayload(id: UUID().uuidString, label: label, endDate: min(target, latestEnd), duration: max(1, target.timeIntervalSince(date)),
                                   kind: .countdown, alarmEnabled: alarmEnabled, vibrationEnabled: false, updatedAt: date)
        }
        var celebration = Celebration(message: message, emoji: emoji, effect: effect, floating: floating,
                                      zone: timeZone.identifier, from: from)
        celebration.anchor(on: target, in: timeZone)
        payload.celebration = celebration
        return payload
    }
}
