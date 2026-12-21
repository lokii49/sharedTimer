//
//  NotificationBudgetDeviceTests.swift
//  sharedTimerTests
//
//  Real UNUserNotificationCenter: needs notification permission (a device where Allow
//  was tapped). Skipped otherwise.
//

import Foundation
import Testing
import UserNotifications
@testable import sharedTimer

@Suite(.serialized, .enabled("needs notification permission") {
    let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    return status == .authorized || status == .provisional
})
struct NotificationBudgetDeviceTests {
    /// AL2 (audit 2026-12-19): each timer read the pending count, then added its share of
    /// the 48 budget. Timers armed together (launch, foreground) all read the same count
    /// and together went past iOS's 64, which drops the oldest added: a timer lost its
    /// next alert.
    @Test func timersArmedTogetherStayInsideTheBudget() async throws {
        let center = UNUserNotificationCenter.current()
        let timers: [TimerPayload] = (0..<10).map { index in
            var payload = TimerPayload.composeAnnual(label: "Budget device test \(index)", targetDate: Date().addingTimeInterval(3600 + Double(index) * 60),
                                                     timeZone: .gmt, frequency: .daily)
            payload.alarmEnabled = false
            payload.vibrationEnabled = false
            return payload
        }
        defer { for timer in timers { NotificationScheduler.cancel(id: timer.id) } }
        let before = await center.pendingNotificationRequests().count
        await withTaskGroup(of: Void.self) { group in
            for timer in timers {
                group.addTask { await NotificationScheduler.scheduleAlertAwaiting(for: timer) }
            }
        }
        // Each `add` reports back before the center lists it.
        try await Task.sleep(for: .seconds(1))
        let pending = await center.pendingNotificationRequests()
        let ids = Set(pending.map(\.identifier))
        print("budget device test: \(before) pending before, \(pending.count) after")
        #expect(pending.count <= 64)
        for timer in timers {
            #expect(ids.contains("\(timer.id).phase.0"), "\(timer.label) lost its next alert")
        }
        let ours = pending.filter { ($0.content.userInfo["timerID"] as? String).map { id in timers.contains { $0.id == id } } ?? false }
        #expect(ours.count <= max(NotificationScheduler.pendingBudget - before, 0) + 2 * timers.count)
    }
}
