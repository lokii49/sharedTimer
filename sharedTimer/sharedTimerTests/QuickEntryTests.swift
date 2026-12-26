//
//  QuickEntryTests.swift
//  sharedTimerTests
//
//  1.0.18 typing bar: what each phrase reads as, in every language, on a fixed clock
//  (Saturday 26 December 2026, 10:00, US/Pacific).
//

import Foundation
import Testing
@testable import sharedTimer

@Suite
struct QuickEntryTests {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        c.locale = Locale(identifier: "en_US")
        return c
    }
    static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!

    static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    static func read(_ text: String, _ language: String = "en") -> QuickEntry? {
        QuickEntry.parse(text, now: now, calendar: calendar, languages: [language])
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let text: String
        let language: String
        let label: String
        let kind: QuickEntry.Kind
        var testDescription: String { "\(language): \(text)" }
    }

    static func timer(_ text: String, _ language: String, _ label: String, _ seconds: TimeInterval) -> Case {
        Case(text: text, language: language, label: label, kind: .timer(seconds))
    }
    static func countdown(_ text: String, _ language: String, _ label: String, _ date: Date, yearly: Bool = false) -> Case {
        Case(text: text, language: language, label: label, kind: .countdown(date, yearly: yearly))
    }

    static let cases: [Case] = [
        // English timers.
        timer("tea 4 min", "en", "Tea", 240),
        timer("Pasta 8m", "en", "Pasta", 480),
        timer("laundry 1h 30m", "en", "Laundry", 5400),
        timer("bread 1h30", "en", "Bread", 5400),
        timer("call mom in 20 minutes", "en", "Call mom", 1200),
        timer("nap for an hour", "en", "Nap", 3600),
        timer("half an hour of reading", "en", "Reading", 1800),
        timer("plank 45 sec", "en", "Plank", 45),
        timer("roast 1.5 hours", "en", "Roast", 5400),
        timer("10 min", "en", "", 600),
        timer("steep five minutes", "en", "Steep", 300),
        timer("dentist tomorrow 30 min", "en", "Dentist tomorrow", 1800),
        // English countdowns.
        countdown("Mom's birthday 3 May", "en", "Mom's birthday", date(2027, 5, 3), yearly: true),
        countdown("dentist tomorrow at 3pm", "en", "Dentist", date(2026, 12, 27, 15)),
        countdown("trip on Jan 20", "en", "Trip", date(2027, 1, 20)),
        countdown("launch May 3rd, 2027", "en", "Launch", date(2027, 5, 3)),
        countdown("party 3rd of May", "en", "Party", date(2027, 5, 3)),
        countdown("standup at 9:30", "en", "Standup", date(2026, 12, 27, 9, 30)),
        countdown("dinner 7:30 pm", "en", "Dinner", date(2026, 12, 26, 19, 30)),
        countdown("game friday 8pm", "en", "Game", date(2027, 1, 1, 20)),
        countdown("wedding anniversary 14 February every year", "en", "Wedding anniversary", date(2027, 2, 14), yearly: true),
        countdown("christmas Dec 25", "en", "Christmas", date(2027, 12, 25)),
        // Spanish.
        timer("té 4 min", "es", "Té", 240),
        timer("siesta media hora", "es", "Siesta", 1800),
        timer("pan 1,5 horas", "es", "Pan", 5400),
        countdown("cumpleaños de mamá 3 de mayo", "es", "Cumpleaños de mamá", date(2027, 5, 3), yearly: true),
        countdown("dentista mañana a las 15:00", "es", "Dentista", date(2026, 12, 27, 15)),
        // French.
        timer("pâtes 8 minutes", "fr", "Pâtes", 480),
        timer("pain 1h30", "fr", "Pain", 5400),
        countdown("anniversaire de maman 3 mai", "fr", "Anniversaire de maman", date(2027, 5, 3), yearly: true),
        countdown("rendez-vous demain à 15h", "fr", "Rendez-vous", date(2026, 12, 27, 15)),
        countdown("rendez-vous demain a 15h", "fr", "Rendez-vous", date(2026, 12, 27, 15)),
        countdown("dîner à 19h30", "fr", "Dîner", date(2026, 12, 26, 19, 30)),
        // Portuguese.
        timer("chá 4 minutos", "pt-BR", "Chá", 240),
        countdown("aniversário da mãe 3 de maio", "pt-BR", "Aniversário da mãe", date(2027, 5, 3), yearly: true),
        countdown("médico amanhã às 9", "pt-BR", "Médico", date(2026, 12, 27, 9)),
        // Russian.
        timer("чай 4 мин", "ru", "Чай", 240),
        timer("сон полчаса", "ru", "Сон", 1800),
        countdown("день рождения мамы 3 мая", "ru", "День рождения мамы", date(2027, 5, 3), yearly: true),
        countdown("врач завтра в 15:00", "ru", "Врач", date(2026, 12, 27, 15)),
        // Indonesian.
        timer("teh 4 menit", "id", "Teh", 240),
        timer("rapat 2 jam", "id", "Rapat", 7200),
        countdown("ulang tahun ibu 3 Mei", "id", "Ulang tahun ibu", date(2027, 5, 3), yearly: true),
        countdown("dokter besok pukul 15.00", "id", "Dokter", date(2026, 12, 27, 15)),
        // Chinese.
        timer("煮面8分钟", "zh-Hans", "煮面", 480),
        timer("午睡半小时", "zh-Hans", "午睡", 1800),
        timer("开会 1小时30分钟", "zh-Hans", "开会", 5400),
        countdown("妈妈生日 5月3日", "zh-Hans", "妈妈生日", date(2027, 5, 3), yearly: true),
        countdown("明天下午3点 牙医", "zh-Hans", "牙医", date(2026, 12, 27, 15)),
        // Hindi (Devanagari digits too).
        timer("चाय 4 मिनट", "hi", "चाय", 240),
        timer("चाय ४ मिनट", "hi", "चाय", 240),
        countdown("माँ का जन्मदिन 3 मई", "hi", "माँ का जन्मदिन", date(2027, 5, 3), yearly: true),
        countdown("कल शाम 5 बजे डॉक्टर", "hi", "डॉक्टर", date(2026, 12, 27, 17)),
        // Bengali (Bengali digits).
        timer("চা ৪ মিনিট", "bn", "চা", 240),
        countdown("আগামীকাল বিকেল ৩টা ডাক্তার", "bn", "ডাক্তার", date(2026, 12, 27, 15)),
        // Arabic (Arabic-Indic digits, duals).
        timer("شاي 4 دقائق", "ar", "شاي", 240),
        timer("شاي ٤ دقائق", "ar", "شاي", 240),
        timer("قيلولة نصف ساعة", "ar", "قيلولة", 1800),
        timer("خبز ساعتين", "ar", "خبز", 7200),
        countdown("عيد ميلاد أمي 3 مايو", "ar", "عيد ميلاد أمي", date(2027, 5, 3), yearly: true),
        countdown("طبيب غدا الساعة 3 مساء", "ar", "طبيب", date(2026, 12, 27, 15)),
        // English still reads on a phone in another language.
        timer("tea 4 min", "fr", "Tea", 240),
        // An accent typed is kept: "thé" (tea) isn't English "the" (the bar's own hint).
        timer("thé 4 min", "fr", "Thé", 240),
        timer("pâtes 8 min", "fr", "Pâtes", 480),
    ]

    @Test(arguments: cases)
    func reads(_ c: Case) {
        let entry = Self.read(c.text, c.language)
        #expect(entry == QuickEntry(label: c.label, kind: c.kind), "\(c.text) → \(String(describing: entry))")
    }

    @Test(arguments: ["", "   ", "tea", "hello world", "mp3 player", "3,000 steps", "0 min", "may I", "sat down"])
    func readsNothing(_ text: String) {
        #expect(Self.read(text) == nil, "\(text) → \(String(describing: Self.read(text)))")
    }

    @Test func aDateAlreadyPastThisYearIsNextYears() {
        #expect(Self.read("party March 1")?.kind == .countdown(Self.date(2027, 3, 1), yearly: false))
        #expect(Self.read("party Dec 30")?.kind == .countdown(Self.date(2026, 12, 30), yearly: false))
    }

    @Test func aTimeAlreadyPastTodayIsTomorrows() {
        #expect(Self.read("pills 8am")?.kind == .countdown(Self.date(2026, 12, 27, 8), yearly: false))
        #expect(Self.read("pills 11am")?.kind == .countdown(Self.date(2026, 12, 26, 11), yearly: false))
    }

    @Test func aTimerLongerThanAYearIsNotRead() {
        #expect(Self.read("trip 400 days") == nil)
        #expect(Self.read("trip 300 days")?.kind == .timer(300 * 86_400))
    }

    @Test func theNameIsCappedLikeTheSheets() {
        let entry = Self.read(String(repeating: "a", count: 90) + " 5 min")
        #expect(entry?.label.count == ComposeRules.maxLabelLength)
    }

    @Test func payloadMatchesTheSheet() {
        let tea = QuickEntry(label: "Tea", kind: .timer(240)).payload()
        #expect(tea.kind == .timer && tea.label == "Tea" && tea.duration == 240)
        let unnamed = QuickEntry(label: "", kind: .timer(60)).payload()
        #expect(unnamed.label == String(localized: "Timer"))
        let birthday = QuickEntry(label: "Mom", kind: .countdown(Self.date(2027, 5, 3), yearly: true)).payload()
        #expect(birthday.kind == .countdown && birthday.recurrence != nil)
    }
}
