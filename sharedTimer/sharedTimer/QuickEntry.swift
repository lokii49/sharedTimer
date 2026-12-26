//
//  QuickEntry.swift
//  sharedTimer
//
//  1.0.18 typing bar (owner's pick B, 2026-12-26): the New panel's field reads what was
//  typed ("tea 4 min", "Mom's birthday 3 May", "dentist tomorrow at 3pm") into what New
//  Timer would make. Pure: the text, the clock, a calendar and the languages to read go
//  in; a QuickEntry (or nil) comes out. Nothing starts without the Start tap.
//
//  Read in the phone's first language and in English. Durations are a number and a unit
//  (digits in any script, "1,5" or "1.5"); English also reads "an hour" and "half an
//  hour". Dates take month names from the system's own calendar names for that language
//  (so they aren't hand-translated), plus today/tomorrow, weekdays and clock times; when
//  nothing is found, English falls back to the system's date detector ("next friday",
//  "in 3 days"). A duration wins over a date: "dentist tomorrow 30 min" is a timer.
//

import Foundation

struct QuickEntry: Equatable {
    enum Kind: Equatable {
        case timer(TimeInterval)
        /// `yearly`: a birthday or anniversary, or "every year".
        case countdown(Date, yearly: Bool)
    }

    var label: String
    var kind: Kind

    /// What New Timer's Start would make from it (the same rules as the sheet).
    func payload(timeZone: TimeZone = .current, alarmEnabled: Bool = true, vibrationEnabled: Bool = true) -> TimerPayload {
        switch kind {
        case .timer(let seconds):
            return ComposeRules.payload(label: label, kind: .timer, minutes: seconds / 60, targetDate: Date(),
                                        repeatFrequency: nil, timeZone: timeZone,
                                        alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        case .countdown(let date, let yearly):
            return ComposeRules.payload(label: label, kind: .countdown, minutes: 0, targetDate: date,
                                        repeatFrequency: yearly ? .yearly : nil, timeZone: timeZone,
                                        alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        }
    }

    /// The longest timer the bar makes: a year, the wire's phase limit.
    static let longest: TimeInterval = 365 * 86_400

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current,
                      languages: [String] = Locale.preferredLanguages) -> QuickEntry? {
        let input = Input(text)
        guard !input.chars.isEmpty else { return nil }
        let tables = QuickWords.tables(for: languages)

        let date = DateReader(input: input, tables: tables, now: now, calendar: calendar).read()
        let duration = DurationReader(input: input, tables: tables, skipping: date?.strongTimeSpans ?? []).read()

        if let duration, duration.seconds >= 1, duration.seconds <= longest {
            return QuickEntry(label: input.label(removing: duration.spans, tables: tables), kind: .timer(duration.seconds))
        }
        if let date, date.date > now {
            var spans = date.spans
            spans += tables.flatMap { input.findAll($0.yearlyDrop) }
            let yearly = !tables.flatMap({ input.findAll($0.yearlyDrop + $0.yearlyKeep) }).isEmpty
            return QuickEntry(label: input.label(removing: spans, tables: tables), kind: .countdown(date.date, yearly: yearly))
        }
        if tables.contains(where: { $0.language == "en" }), let detected = detected(in: text, now: now) {
            let span = input.span(of: detected.range, in: text)
            var spans = [span]
            spans += tables.flatMap { input.findAll($0.yearlyDrop) }
            let yearly = !tables.flatMap({ input.findAll($0.yearlyDrop + $0.yearlyKeep) }).isEmpty
            return QuickEntry(label: input.label(removing: spans, tables: tables), kind: .countdown(detected.date, yearly: yearly))
        }
        return nil
    }

    /// The system's date detector: English phrases the tables don't cover.
    private static func detected(in text: String, now: Date) -> (date: Date, range: NSRange)? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let match = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .first { ($0.date ?? .distantPast) > now }
        guard let match, let date = match.date else { return nil }
        return (date, match.range)
    }
}

// MARK: - The text, one Character at a time

/// The typed text as Characters, with every decimal digit (Arabic-Indic, Devanagari,
/// Bengali…) read as its ASCII digit. Spans are Character offsets into both.
struct Input {
    let original: [Character]
    let chars: [Character]

    init(_ text: String) {
        original = Array(text)
        chars = original.map { char in
            guard char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first,
                  scalar.properties.numericType == .decimal, let value = char.wholeNumberValue,
                  (0...9).contains(value) else { return char }
            return Character(String(value))
        }
    }

    var count: Int { chars.count }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xAC00...0xD7AF: return true
            default: return false
            }
        }
    }

    /// A letter of a script that puts spaces between words (or a combining mark): a
    /// word read here must not run on into one.
    static func isWordChar(_ c: Character) -> Bool {
        if isCJK(c) { return false }
        if c.isLetter { return true }
        guard let scalar = c.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    func isDigit(_ i: Int) -> Bool { i >= 0 && i < count && chars[i].isASCII && chars[i].isNumber }

    /// Where `phrase` ends if it starts at `i` (case and accents ignored), with word
    /// edges checked for scripts that space their words.
    func match(_ phrase: String, at i: Int) -> Int? {
        let p = Array(phrase)
        guard !p.isEmpty, i >= 0, i + p.count <= count else { return nil }
        let piece = String(chars[i..<(i + p.count)])
        guard piece.compare(phrase, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return nil }
        let end = i + p.count
        if let first = p.first, !Input.isCJK(first), i > 0, Input.isWordChar(chars[i - 1]), Input.isWordChar(first) { return nil }
        if let last = p.last, !Input.isCJK(last), end < count, Input.isWordChar(chars[end]), Input.isWordChar(last) { return nil }
        return end
    }

    /// The longest of `phrases` starting at `i`.
    func matchLongest(_ phrases: [String], at i: Int) -> (phrase: String, end: Int)? {
        phrases.compactMap { phrase in match(phrase, at: i).map { (phrase, $0) } }.max { $0.end < $1.end }
    }

    func findAll(_ phrases: [String]) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var i = 0
        while i < count {
            if let hit = matchLongest(phrases, at: i) { found.append(i..<hit.end); i = hit.end } else { i += 1 }
        }
        return found
    }

    func skipSpaces(_ i: Int) -> Int {
        var j = i
        while j < count, chars[j].isWhitespace { j += 1 }
        return j
    }

    /// A number at `i`: digits, then one decimal point or comma and more digits.
    /// `afterLetter`: a number glued to a word before it ("1h30", "15h30") still counts.
    func number(at i: Int, afterLetter: Bool = false) -> (value: Double, end: Int)? {
        guard isDigit(i), !isDigit(i - 1) else { return nil }
        if !afterLetter, i > 0, Input.isWordChar(chars[i - 1]) { return nil }
        var j = i
        while isDigit(j) { j += 1 }
        var text = String(chars[i..<j])
        if j < count, [".", ",", "٫"].contains(chars[j]), isDigit(j + 1) {
            var k = j + 1
            while isDigit(k) { k += 1 }
            // "3,000" is not three: a comma before exactly three digits reads as a
            // thousands mark, so it isn't a decimal here either.
            if chars[j] == ",", k - j - 1 == 3 { return nil }
            text += "." + String(chars[(j + 1)..<k])
            j = k
        }
        guard let value = Double(text) else { return nil }
        return (value, j)
    }

    func span(of range: NSRange, in text: String) -> Range<Int> {
        guard let r = Range(range, in: text) else { return 0..<0 }
        let start = text.distance(from: text.startIndex, to: r.lowerBound)
        return start..<(start + text[r].count)
    }

    /// The name: the text without what was read, without a word like "at" or "in" left
    /// beside it, its first letter in capitals.
    /// Whether a typed word is `filler`. An accent left out is forgiven ("a" for "à"),
    /// but an accent typed must be the filler's: French "thé" (tea) is not English "the".
    static func isFiller(_ typed: String, _ filler: String) -> Bool {
        guard typed.compare(filler, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return false }
        let bare = typed.folding(options: .diacriticInsensitive, locale: nil)
        return bare == typed || typed.compare(filler, options: .caseInsensitive) == .orderedSame
    }

    func label(removing spans: [Range<Int>], tables: [QuickWords]) -> String {
        var removed = Array(repeating: false, count: count)
        let fillers = tables.flatMap(\.fillers)
        for span in spans {
            for i in span where i < count { removed[i] = true }
            // One filler right before ("in 20 min", "à 15h", "a las 3").
            var j = span.lowerBound - 1
            while j >= 0, chars[j].isWhitespace { j -= 1 }
            for filler in fillers.sorted(by: { $0.count > $1.count }) {
                let start = j - filler.count + 1
                if start >= 0, match(filler, at: start) == j + 1, Self.isFiller(String(original[start...j]), filler) {
                    for k in start..<span.lowerBound { removed[k] = true }
                    break
                }
            }
        }
        var kept = ""
        for i in 0..<count where !removed[i] { kept.append(original[i]) }
        var words = kept.split(whereSeparator: \.isWhitespace).map(String.init)
        // A filler left at either end ("Call mom in", "at 7:30 standup").
        while let last = words.last, fillers.contains(where: { Self.isFiller(last, $0) }) { words.removeLast() }
        while let first = words.first, fillers.contains(where: { Self.isFiller(first, $0) }) { words.removeFirst() }
        var label = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",.;:-–—·|/ ").union(.whitespaces))
        if let first = label.first, first.isLowercase {
            label = first.uppercased() + label.dropFirst()
        }
        return String(label.prefix(ComposeRules.maxLabelLength))
    }
}

// MARK: - Durations

private struct DurationReader {
    let input: Input
    let tables: [QuickWords]
    let skipping: [Range<Int>]

    func read() -> (seconds: TimeInterval, spans: [Range<Int>])? {
        let units = tables.flatMap(\.units).sorted { $0.word.count > $1.word.count }
        let unitWords = units.map(\.word)
        let halves = tables.flatMap(\.halfHour)
        let duals = tables.flatMap(\.duals)
        let counts = tables.flatMap(\.countWords)
        var total: TimeInterval = 0
        var spans: [Range<Int>] = []
        var i = 0
        func skipped(_ i: Int) -> Bool { skipping.contains { $0.contains(i) } }
        while i < input.count {
            if skipped(i) { i += 1; continue }
            if let hit = input.matchLongest(halves, at: i) {
                total += 1800; spans.append(i..<hit.end); i = hit.end; continue
            }
            if let hit = input.matchLongest(duals.map(\.word), at: i), let dual = duals.first(where: { $0.word == hit.phrase }) {
                total += dual.seconds; spans.append(i..<hit.end); i = hit.end; continue
            }
            var value: Double?
            var afterNumber = i
            if let number = input.number(at: i) {
                value = number.value; afterNumber = number.end
            } else if let hit = input.matchLongest(counts.map(\.word), at: i), let word = counts.first(where: { $0.word == hit.phrase }) {
                value = word.value; afterNumber = hit.end
            }
            guard let amount = value else { i += 1; continue }
            let unitStart = input.skipSpaces(afterNumber)
            guard let hit = input.matchLongest(unitWords, at: unitStart),
                  let unit = units.first(where: { $0.word == hit.phrase }) else { i = max(afterNumber, i + 1); continue }
            total += amount * unit.seconds
            var end = hit.end
            // "1h30": a bare number glued to an hours unit is minutes.
            if unit.seconds == 3600, let minutes = input.number(at: end, afterLetter: true), minutes.value < 60,
               input.matchLongest(unitWords, at: input.skipSpaces(minutes.end)) == nil {
                total += minutes.value * 60
                end = minutes.end
            }
            spans.append(i..<end)
            i = end
        }
        guard !spans.isEmpty else { return nil }
        return (total, spans)
    }
}

// MARK: - Dates and times

private struct DateReader {
    let input: Input
    let tables: [QuickWords]
    let now: Date
    let calendar: Calendar

    struct Found {
        var date: Date
        var spans: [Range<Int>]
        /// Times a duration must not read ("à 15h"): never a length.
        var strongTimeSpans: [Range<Int>]
    }

    private enum Day {
        case monthDay(month: Int, day: Int, year: Int?)
        case offset(Int)
        case weekday(Int)
    }

    func read() -> Found? {
        var spans: [Range<Int>] = []
        var strong: [Range<Int>] = []
        let day = readDay(&spans)
        let time = readTime(&spans, strong: &strong)
        guard day != nil || time != nil else { return nil }
        guard let date = resolve(day: day, time: time) else { return nil }
        return Found(date: date, spans: spans, strongTimeSpans: strong)
    }

    // A month name beside a day number ("3 May", "May 3rd", "3 de mayo", "3 мая"),
    // 5月3日, today/tomorrow, or a weekday.
    private func readDay(_ spans: inout [Range<Int>]) -> Day? {
        // 5月3日 / 5月3号 (and with a year: 2027年5月3日).
        for i in 0..<input.count {
            guard let month = input.number(at: i), input.chars.indices.contains(month.end), input.chars[month.end] == "月",
                  let day = input.number(at: month.end + 1), input.chars.indices.contains(day.end),
                  ["日", "号"].contains(input.chars[day.end]) else { continue }
            var start = i
            var year: Int?
            if i >= 5, input.chars[i - 1] == "年", let y = input.number(at: i - 5), y.end == i - 1 {
                year = Int(y.value); start = i - 5
            }
            spans.append(start..<(day.end + 1))
            return .monthDay(month: Int(month.value), day: Int(day.value), year: year)
        }
        let months = monthNames()
        for i in 0..<input.count {
            guard let hit = input.matchLongest(months.map(\.name), at: i),
                  let month = months.first(where: { $0.name == hit.phrase })?.month else { continue }
            var end = hit.end
            if end < input.count, input.chars[end] == "." { end += 1 }
            // Day after: "May 3", "May 3rd", "May 3, 2027".
            let after = input.skipSpaces(end)
            if let day = input.number(at: after), (1...31).contains(Int(day.value)), day.value == day.value.rounded() {
                var stop = day.end
                if let suffix = input.matchLongest(["st", "nd", "rd", "th"], at: stop) { stop = suffix.end }
                var year: Int?
                var k = stop
                if k < input.count, input.chars[k] == "," { k += 1 }
                if let y = input.number(at: input.skipSpaces(k)), y.value >= 1970, y.value < 10_000 { year = Int(y.value); stop = y.end }
                spans.append(i..<stop)
                return .monthDay(month: month, day: Int(day.value), year: year)
            }
            // Day before: "3 May", "3rd of May", "3 de mayo", "1er mai".
            var b = i - 1
            while b >= 0, input.chars[b].isWhitespace { b -= 1 }
            if b >= 0, let connector = connectorEnding(at: b) {
                b = connector - 1
                while b >= 0, input.chars[b].isWhitespace { b -= 1 }
            }
            if b >= 0, let suffixStart = ordinalEnding(at: b) { b = suffixStart - 1 }
            var a = b
            while input.isDigit(a - 1) { a -= 1 }
            if input.isDigit(b), let day = input.number(at: a), day.end == b + 1, (1...31).contains(Int(day.value)) {
                var stop = end
                var year: Int?
                if let y = input.number(at: input.skipSpaces(end)), y.value >= 1970, y.value < 10_000 { year = Int(y.value); stop = y.end }
                spans.append(a..<stop)
                return .monthDay(month: month, day: Int(day.value), year: year)
            }
        }
        // Relative days: longest first, so "day after tomorrow" isn't read as "tomorrow".
        let relative = tables.flatMap { t in t.dayAfter.map { ($0, 2) } + t.tomorrow.map { ($0, 1) } + t.today.map { ($0, 0) } }
            .sorted { $0.0.count > $1.0.count }
        for i in 0..<input.count {
            if let hit = input.matchLongest(relative.map(\.0), at: i), let offset = relative.first(where: { $0.0 == hit.phrase })?.1 {
                spans.append(i..<hit.end)
                return .offset(offset)
            }
        }
        let weekdays = weekdayNames()
        for i in 0..<input.count {
            if let hit = input.matchLongest(weekdays.map(\.name), at: i), let weekday = weekdays.first(where: { $0.name == hit.phrase })?.weekday {
                spans.append(i..<hit.end)
                return .weekday(weekday)
            }
        }
        return nil
    }

    private func connectorEnding(at b: Int) -> Int? {
        for word in tables.flatMap(\.dayMonthConnectors).sorted(by: { $0.count > $1.count }) {
            let start = b - word.count + 1
            if start >= 0, input.match(word, at: start) == b + 1 { return start }
        }
        return nil
    }

    private func ordinalEnding(at b: Int) -> Int? {
        for word in ["st", "nd", "rd", "th", "er", "º", "°"] {
            let start = b - word.count + 1
            if start > 0, String(input.chars[start...b]).lowercased() == word, input.isDigit(start - 1) { return start }
        }
        return nil
    }

    private func monthNames() -> [(name: String, month: Int)] {
        var names: [(String, Int)] = []
        for table in tables {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: table.localeID)
            formatter.calendar = Calendar(identifier: .gregorian)
            for symbols in [formatter.monthSymbols, formatter.standaloneMonthSymbols, formatter.shortMonthSymbols, formatter.shortStandaloneMonthSymbols] {
                for (index, symbol) in (symbols ?? []).enumerated() {
                    let name = symbol.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    // Chinese "5月" is read by the 月/日 pattern; skip names with digits.
                    // Latin names under three letters are words ("ma"); Hindi's मई is two.
                    if name.count >= 3 || !name.allSatisfy(\.isASCII), !name.contains(where: \.isNumber) { names.append((name, index + 1)) }
                }
            }
            names += table.extraMonths
        }
        return names
    }

    private func weekdayNames() -> [(name: String, weekday: Int)] {
        var names: [(String, Int)] = []
        for table in tables {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: table.localeID)
            formatter.calendar = Calendar(identifier: .gregorian)
            for symbols in [formatter.weekdaySymbols, formatter.standaloneWeekdaySymbols] {
                for (index, symbol) in (symbols ?? []).enumerated() where symbol.count >= 3 {
                    names.append((symbol, index + 1))
                }
            }
            if table.language == "en" {
                                // Not "sun" or "sat": ordinary words.
                for (short, weekday) in [("mon", 2), ("tue", 3), ("tues", 3), ("wed", 4), ("thu", 5), ("thur", 5), ("thurs", 5), ("fri", 6)] { names.append((short, weekday)) }
            }
        }
        return names
    }

    // "7:30", "7:30 pm", "3pm", "à 15h", "15h30" after à, 下午3点(半), "3 बजे", "الساعة 3".
    private func readTime(_ spans: inout [Range<Int>], strong: inout [Range<Int>]) -> (hour: Int, minute: Int)? {
        let pm = tables.flatMap(\.pm), am = tables.flatMap(\.am)
        func meridiem(around start: Int, end: Int) -> (isPM: Bool?, span: Range<Int>) {
            let after = input.skipSpaces(end)
            if let hit = input.matchLongest(pm, at: after) { return (true, start..<hit.end) }
            if let hit = input.matchLongest(am, at: after) { return (false, start..<hit.end) }
            // Before: 下午3点, शाम 5 बजे.
            for (words, isPM) in [(pm, true), (am, false)] {
                for word in words {
                    var b = start - 1
                    while b >= 0, input.chars[b].isWhitespace { b -= 1 }
                    let s = b - word.count + 1
                    if s >= 0, input.match(word, at: s) == b + 1 { return (isPM, s..<end) }
                }
            }
            return (nil, start..<end)
        }
        func adjusted(_ hour: Int, _ isPM: Bool?) -> Int? {
            guard let isPM else { return (0...23).contains(hour) ? hour : nil }
            guard (1...12).contains(hour) else { return (13...23).contains(hour) && isPM ? hour : nil }
            return isPM ? (hour == 12 ? 12 : hour + 12) : (hour == 12 ? 0 : hour)
        }
        // The start of a word before `i` that makes a clock time ("à", "pukul", "الساعة").
        func clockWord(before i: Int) -> Int? {
            var b = i - 1
            while b >= 0, input.chars[b].isWhitespace { b -= 1 }
            for word in tables.flatMap(\.oclockBefore).sorted(by: { $0.count > $1.count }) {
                let s = b - word.count + 1
                if s >= 0, input.match(word, at: s) == b + 1 { return s }
            }
            return nil
        }
        for i in 0..<input.count {
            // 7:30, or 15.00 after a clock word ("pukul 15.00"): read before the number,
            // which would take "15.00" as fifteen.
            if input.isDigit(i), !input.isDigit(i - 1), i == 0 || !Input.isWordChar(input.chars[i - 1]) {
                var j = i
                while input.isDigit(j), j - i < 2 { j += 1 }
                let word = clockWord(before: i)
                if !input.isDigit(j), j < input.count, input.chars[j] == ":" || (input.chars[j] == "." && word != nil),
                   input.isDigit(j + 1), input.isDigit(j + 2), !input.isDigit(j + 3),
                   let hour = Int(String(input.chars[i..<j])), let minute = Int(String(input.chars[(j + 1)...(j + 2)])), minute < 60 {
                    let m = meridiem(around: i, end: j + 3)
                    if let hour = adjusted(hour, m.isPM) {
                        let span = (word ?? m.span.lowerBound)..<m.span.upperBound
                        spans.append(span)
                        if word != nil { strong.append(span) }
                        return (hour, minute)
                    }
                }
            }
            guard let h = input.number(at: i), h.value == h.value.rounded() else { continue }
            let hour = Int(h.value)
            // 3pm, 3 pm
            let after = input.skipSpaces(h.end)
            if let hit = input.matchLongest(pm + am, at: after) {
                let isPM = pm.contains(hit.phrase)
                if let hour = adjusted(hour, isPM) {
                    // With its clock word: "الساعة 3 مساء".
                    let word = clockWord(before: i)
                    let span = (word ?? i)..<hit.end
                    spans.append(span)
                    if word != nil { strong.append(span) }
                    return (hour, 0)
                }
            }
            // 3点 / 3点半 / 15点30分
            if h.end < input.count, input.chars[h.end] == "点" {
                var end = h.end + 1
                var minute = 0
                if end < input.count, input.chars[end] == "半" { minute = 30; end += 1 }
                else if let m = input.number(at: end), m.value < 60 { minute = Int(m.value); end = m.end; if end < input.count, input.chars[end] == "分" { end += 1 } }
                let m = meridiem(around: i, end: end)
                if let hour = adjusted(hour, m.isPM) { spans.append(m.span); strong.append(m.span); return (hour, minute) }
            }
            // 3 बजे, ৩টা: an o'clock word after the number.
            if let hit = input.matchLongest(tables.flatMap(\.oclockAfter), at: after) {
                let m = meridiem(around: i, end: hit.end)
                if let hour = adjusted(hour, m.isPM) { spans.append(m.span); strong.append(m.span); return (hour, 0) }
            }
            // à 15h / à 15h30 (French), الساعة 3, pukul 3: a word before that makes it a time.
            if let s = clockWord(before: i) {
                var end = h.end
                var minute = 0
                if end < input.count, ["h", "H"].contains(input.chars[end]) {
                    end += 1
                    if let m = input.number(at: end, afterLetter: true), m.value < 60, m.end - end == 2 { minute = Int(m.value); end = m.end }
                }
                let m = meridiem(around: i, end: end)
                if let hour = adjusted(hour, m.isPM) {
                    let span = s..<m.span.upperBound
                    spans.append(span); strong.append(span)
                    return (hour, minute)
                }
            }
        }
        return nil
    }

    private func resolve(day: Day?, time: (hour: Int, minute: Int)?) -> Date? {
        let today = calendar.startOfDay(for: now)
        func at(_ base: Date) -> Date? {
            guard let time else { return base }
            return calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: base)
        }
        switch day {
        case .monthDay(let month, let dayNumber, let year)?:
            let thisYear = calendar.component(.year, from: now)
            for y in (year.map { [$0] } ?? [thisYear, thisYear + 1]) {
                var parts = DateComponents()
                parts.year = y; parts.month = month; parts.day = dayNumber
                guard let base = calendar.date(from: parts), calendar.component(.day, from: base) == dayNumber,
                      let date = at(base) else { return nil }
                if date > now || year != nil { return date }
            }
            return nil
        case .offset(let days)?:
            // "today" alone names no moment.
            if days == 0, time == nil { return nil }
            guard let base = calendar.date(byAdding: .day, value: days, to: today) else { return nil }
            return at(base)
        case .weekday(let weekday)?:
            for ahead in 0...7 {
                guard let base = calendar.date(byAdding: .day, value: ahead, to: today) else { continue }
                guard calendar.component(.weekday, from: base) == weekday else { continue }
                if ahead == 0, time == nil { continue }
                if let date = at(base), date > now { return date }
            }
            return nil
        case nil:
            guard let date = at(today) else { return nil }
            return date > now ? date : calendar.date(byAdding: .day, value: 1, to: date)
        }
    }
}

// MARK: - Words, per language

/// The words the bar reads in one language. Machine-written, like the rest of the
/// translations: not reviewed by native speakers.
struct QuickWords {
    let language: String
    let localeID: String
    var units: [(word: String, seconds: TimeInterval)] = []
    /// Phrases that are 30 minutes on their own: "half an hour".
    var halfHour: [String] = []
    /// Words that carry their own count: Arabic duals (ساعتين, two hours).
    var duals: [(word: String, seconds: TimeInterval)] = []
    /// Number words read like digits before a unit: "an hour".
    var countWords: [(word: String, value: Double)] = []
    var today: [String] = []
    var tomorrow: [String] = []
    var dayAfter: [String] = []
    var pm: [String] = []
    var am: [String] = []
    /// A word after the hour that makes it a clock time: बजे, টা.
    var oclockAfter: [String] = []
    /// A word before the hour that makes it a clock time: à (15h), الساعة, pukul.
    var oclockBefore: [String] = []
    /// Between a day and its month: "3 de mayo", "3rd of May".
    var dayMonthConnectors: [String] = []
    /// Month names the system's lists miss (common spellings).
    var extraMonths: [(String, Int)] = []
    /// Words dropped from the name when beside what was read: "in", "at", "on".
    var fillers: [String] = []
    /// Make the countdown yearly and leave the name: "every year".
    var yearlyDrop: [String] = []
    /// Make the countdown yearly and stay in the name: "birthday".
    var yearlyKeep: [String] = []

    /// The phone's first language that has a table, then English.
    static func tables(for languages: [String]) -> [QuickWords] {
        var picked: [QuickWords] = []
        if let first = languages.lazy.compactMap({ all[Locale(identifier: $0).language.languageCode?.identifier ?? ""] }).first {
            picked.append(first)
        }
        if !picked.contains(where: { $0.language == "en" }), let english = all["en"] { picked.append(english) }
        return picked
    }

    static func secondsUnits(h: [String], m: [String], s: [String], d: [String]) -> [(word: String, seconds: TimeInterval)] {
        h.map { ($0, 3600) } + m.map { ($0, 60) } + s.map { ($0, 1) } + d.map { ($0, 86_400) }
    }

    static let all: [String: QuickWords] = {
        var tables: [QuickWords] = []
        var en = QuickWords(language: "en", localeID: "en_US")
        en.units = secondsUnits(h: ["h", "hr", "hrs", "hour", "hours"], m: ["m", "min", "mins", "minute", "minutes"],
                                s: ["s", "sec", "secs", "second", "seconds"], d: ["d", "day", "days"])
        en.halfHour = ["half an hour", "half hour"]
        en.countWords = [("a", 1), ("an", 1), ("one", 1), ("two", 2), ("three", 3), ("four", 4), ("five", 5), ("six", 6),
                         ("seven", 7), ("eight", 8), ("nine", 9), ("ten", 10), ("twelve", 12), ("fifteen", 15), ("twenty", 20),
                         ("thirty", 30), ("forty", 40), ("forty-five", 45), ("ninety", 90)]
        en.today = ["today", "tonight"]; en.tomorrow = ["tomorrow"]; en.dayAfter = ["day after tomorrow"]
        en.pm = ["pm", "p.m."]; en.am = ["am", "a.m."]
        en.dayMonthConnectors = ["of"]
        en.extraMonths = [("sept", 9)]
        en.fillers = ["in", "at", "on", "for", "of", "by", "the", "this", "next", "until", "till"]
        en.yearlyDrop = ["every year", "each year", "yearly", "annually"]
        en.yearlyKeep = ["birthday", "bday", "anniversary"]
        tables.append(en)

        var es = QuickWords(language: "es", localeID: "es_ES")
        es.units = secondsUnits(h: ["h", "hora", "horas"], m: ["m", "min", "minuto", "minutos"], s: ["s", "seg", "segundo", "segundos"], d: ["día", "días"])
        es.halfHour = ["media hora"]
        es.today = ["hoy", "esta noche"]; es.tomorrow = ["mañana"]; es.dayAfter = ["pasado mañana"]
        es.pm = ["pm", "p. m.", "p.m.", "de la tarde", "de la noche"]; es.am = ["am", "a. m.", "a.m.", "de la mañana"]
        es.dayMonthConnectors = ["de"]
        es.fillers = ["en", "a las", "a la", "el", "para", "de", "dentro de"]
        es.yearlyDrop = ["cada año", "todos los años"]; es.yearlyKeep = ["cumpleaños", "aniversario"]
        tables.append(es)

        var fr = QuickWords(language: "fr", localeID: "fr_FR")
        fr.units = secondsUnits(h: ["h", "heure", "heures"], m: ["m", "min", "minute", "minutes"], s: ["s", "sec", "seconde", "secondes"], d: ["jour", "jours", "j"])
        fr.halfHour = ["une demi-heure", "demi-heure"]
        fr.today = ["aujourd’hui", "aujourd'hui", "ce soir"]; fr.tomorrow = ["demain"]; fr.dayAfter = ["après-demain"]
        fr.oclockBefore = ["à"]
        fr.fillers = ["dans", "à", "le", "pour", "jusqu’au", "jusqu'au", "de"]
        fr.yearlyDrop = ["chaque année", "tous les ans"]; fr.yearlyKeep = ["anniversaire"]
        tables.append(fr)

        var pt = QuickWords(language: "pt", localeID: "pt_BR")
        pt.units = secondsUnits(h: ["h", "hora", "horas"], m: ["m", "min", "minuto", "minutos"], s: ["s", "seg", "segundo", "segundos"], d: ["dia", "dias"])
        pt.halfHour = ["meia hora"]
        pt.today = ["hoje", "hoje à noite"]; pt.tomorrow = ["amanhã"]; pt.dayAfter = ["depois de amanhã"]
        pt.pm = ["da tarde", "da noite"]; pt.am = ["da manhã"]
        pt.oclockBefore = ["às"]
        pt.dayMonthConnectors = ["de"]
        pt.fillers = ["em", "às", "no", "na", "para", "de", "daqui a"]
        pt.yearlyDrop = ["todo ano", "todos os anos", "cada ano"]; pt.yearlyKeep = ["aniversário"]
        tables.append(pt)

        var ru = QuickWords(language: "ru", localeID: "ru_RU")
        ru.units = secondsUnits(h: ["ч", "час", "часа", "часов"], m: ["м", "мин", "минута", "минуты", "минут", "минуту"],
                                s: ["с", "сек", "секунда", "секунды", "секунд", "секунду"], d: ["д", "дн", "день", "дня", "дней"])
        ru.halfHour = ["полчаса"]
        ru.today = ["сегодня", "сегодня вечером"]; ru.tomorrow = ["завтра"]; ru.dayAfter = ["послезавтра"]
        ru.pm = ["вечера", "дня"]; ru.am = ["утра", "ночи"]
        ru.fillers = ["через", "в", "на", "до", "к"]
        ru.yearlyDrop = ["каждый год", "ежегодно"]; ru.yearlyKeep = ["день рождения", "годовщина"]
        tables.append(ru)

        var id = QuickWords(language: "id", localeID: "id_ID")
        id.units = secondsUnits(h: ["j", "jam"], m: ["m", "mnt", "menit"], s: ["dtk", "detik"], d: ["hari"])
        id.halfHour = ["setengah jam"]
        id.today = ["hari ini", "malam ini"]; id.tomorrow = ["besok"]; id.dayAfter = ["lusa"]
        id.pm = ["sore", "malam"]; id.am = ["pagi"]
        id.oclockBefore = ["pukul", "jam"]
        id.extraMonths = [("agustus", 8), ("agu", 8)]
        id.fillers = ["dalam", "pada", "pukul", "untuk", "tanggal"]
        id.yearlyDrop = ["setiap tahun", "tiap tahun"]; id.yearlyKeep = ["ulang tahun", "ultah", "hari jadi"]
        tables.append(id)

        var zh = QuickWords(language: "zh", localeID: "zh_Hans_CN")
        zh.units = secondsUnits(h: ["小时", "个小时", "钟头", "个钟头"], m: ["分钟", "分"], s: ["秒钟", "秒"], d: ["天"])
        zh.halfHour = ["半小时", "半个小时", "半个钟头"]
        zh.today = ["今天", "今晚"]; zh.tomorrow = ["明天", "明早", "明晚"]; zh.dayAfter = ["后天"]
        zh.pm = ["下午", "晚上", "傍晚"]; zh.am = ["上午", "早上", "凌晨"]
        zh.fillers = ["在", "后", "之后"]
        zh.yearlyDrop = ["每年"]; zh.yearlyKeep = ["生日", "周年", "纪念日"]
        tables.append(zh)

        var hi = QuickWords(language: "hi", localeID: "hi_IN")
        hi.units = secondsUnits(h: ["घंटा", "घंटे", "घण्टा", "घण्टे"], m: ["मिनट", "मि"], s: ["सेकंड", "सेकेंड"], d: ["दिन"])
        hi.halfHour = ["आधा घंटा", "आधे घंटे"]
        hi.today = ["आज", "आज रात"]; hi.tomorrow = ["कल"]; hi.dayAfter = ["परसों"]
        hi.pm = ["शाम", "रात", "दोपहर"]; hi.am = ["सुबह"]
        hi.oclockAfter = ["बजे"]
        hi.fillers = ["में", "को", "पर", "तक", "बाद"]
        hi.yearlyDrop = ["हर साल", "हर वर्ष"]; hi.yearlyKeep = ["जन्मदिन", "सालगिरह", "वर्षगांठ"]
        tables.append(hi)

        var bn = QuickWords(language: "bn", localeID: "bn_BD")
        bn.units = secondsUnits(h: ["ঘণ্টা", "ঘন্টা"], m: ["মিনিট", "মি"], s: ["সেকেন্ড"], d: ["দিন"])
        bn.halfHour = ["আধা ঘণ্টা", "আধ ঘণ্টা"]
        bn.today = ["আজ", "আজ রাতে"]; bn.tomorrow = ["আগামীকাল", "কাল"]; bn.dayAfter = ["পরশু"]
        bn.pm = ["বিকেল", "সন্ধ্যা", "রাত", "দুপুর"]; bn.am = ["সকাল", "ভোর"]
        bn.oclockAfter = ["টায়", "টা"]
        bn.fillers = ["পরে", "মধ্যে", "এ", "তে"]
        bn.yearlyDrop = ["প্রতি বছর"]; bn.yearlyKeep = ["জন্মদিন", "বার্ষিকী"]
        tables.append(bn)

        var ar = QuickWords(language: "ar", localeID: "ar")
        ar.units = secondsUnits(h: ["ساعة", "ساعات", "س"], m: ["دقيقة", "دقائق", "د"], s: ["ثانية", "ثوان", "ثواني", "ثوانٍ"], d: ["يوم", "أيام"])
        ar.halfHour = ["نصف ساعة", "نص ساعة"]
        ar.duals = [("ساعتين", 7200), ("ساعتان", 7200), ("دقيقتين", 120), ("دقيقتان", 120), ("يومين", 172_800)]
        ar.today = ["اليوم", "الليلة"]; ar.tomorrow = ["غدا", "غداً", "بكرة"]; ar.dayAfter = ["بعد غد"]
        ar.pm = ["مساء", "مساءً", "م"]; ar.am = ["صباحا", "صباحاً", "ص"]
        ar.oclockBefore = ["الساعة"]
        ar.extraMonths = [("كانون الثاني", 1), ("شباط", 2), ("آذار", 3), ("نيسان", 4), ("أيار", 5), ("حزيران", 6), ("تموز", 7),
                          ("آب", 8), ("أيلول", 9), ("تشرين الأول", 10), ("تشرين الثاني", 11), ("كانون الأول", 12)]
        ar.fillers = ["بعد", "في", "يوم", "حتى"]
        ar.yearlyDrop = ["كل سنة", "كل عام", "سنويا"]; ar.yearlyKeep = ["عيد ميلاد", "ذكرى"]
        tables.append(ar)

        return Dictionary(uniqueKeysWithValues: tables.map { ($0.language, $0) })
    }()
}
