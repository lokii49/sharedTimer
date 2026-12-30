import Foundation
import Testing
@testable import sharedTimer

/// The clock line under a far-out countdown's "29d" (owner's pick A, 2026-12-30).
struct DayClockTests {
    @Test func belowAWeekThereIsNoClockLine() {
        #expect(TimeFormat.dayClock(0) == nil)
        #expect(TimeFormat.dayClock(3 * 86400 + 5) == nil)
        #expect(TimeFormat.dayClock(TimeFormat.calendarThreshold - 1) == nil)
    }

    @Test func fromAWeekTheClockShowsTheTimeWithinTheDay() {
        #expect(TimeFormat.dayClock(TimeFormat.calendarThreshold) == "00:00:00")
        #expect(TimeFormat.dayClock(29 * 86400 + 23 * 3600 + 59 * 60 + 38) == "23:59:38")
        #expect(TimeFormat.dayClock(400 * 86400 + 3600 + 2 * 60 + 3.9) == "01:02:03")
    }

    @Test func theClockMovesEverySecond() {
        let start: TimeInterval = 29 * 86400 + 10
        #expect(TimeFormat.dayClock(start) != TimeFormat.dayClock(start - 1))
    }
}
