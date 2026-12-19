import CloudKit
import Foundation
import Testing
import SwiftUI
import UserNotifications
@testable import sharedTimer

@MainActor
struct SharedSequenceTests {
    private func payload(end: Date = Date().addingTimeInterval(60), loops: Int = 3) -> TimerPayload {
        let phases = [SequencePhase(label: "Work & focus 💫", duration: 60, alarmEnabled: true, vibrationEnabled: false),
                      SequencePhase(label: "Rest / tea", duration: 30, alarmEnabled: false, vibrationEnabled: true)]
        return TimerPayload(id: UUID().uuidString, label: phases[0].label, endDate: end, duration: 60,
                            alarmEnabled: true, vibrationEnabled: false,
                            sequence: SequenceInfo(phases: phases, loopCount: loops, phaseIndex: 0, loopIndex: 0), updatedAt: Date())
    }

    @Test func linkPreservesDefinitionsTogglesLoopsAndPosition() throws {
        let source = payload().materializingPhase(globalIndex: 3, startingAt: Date())
        let decoded = try #require(TimerPayload.from(url: source.url()))
        #expect(decoded.sequence == source.sequence)
        #expect(decoded.label == source.label)
        #expect(decoded.alarmEnabled == false)
        #expect(decoded.vibrationEnabled == true)
        #expect(abs(decoded.endDate.timeIntervalSince(source.endDate)) < 0.001)
        #expect(abs(decoded.updatedAt!.timeIntervalSince(source.updatedAt!)) < 0.001)
    }
    @Test func scheduledLinkKeepsFutureStart() throws {
        var source = payload(end: Date().addingTimeInterval(180))
        source.scheduledStartDate = Date().addingTimeInterval(120)
        let decoded = try #require(TimerPayload.from(url: source.url()))
        #expect(decoded.isPending())
        #expect(decoded.sequence == source.sequence)
        #expect(abs(decoded.scheduledStartDate!.timeIntervalSince(source.scheduledStartDate!)) < 0.001)
    }
    @Test func pausedLinkNeverAdvancesEvenWithExpiredBoundary() throws {
        let source = payload(end: Date().addingTimeInterval(-150)).paused(at: Date().addingTimeInterval(-180))
        let decoded = try #require(TimerPayload.from(url: source.url()))
        #expect(decoded.sequence == source.sequence)
        #expect(decoded.pausedRemaining == source.pausedRemaining)
        #expect(decoded.resumed().sequence == source.sequence)
    }
    @Test func lateLinkCatchesUpAcrossLoopsWithoutChangingMutationStamp() throws {
        let source = payload(end: Date().addingTimeInterval(-150))
        let decoded = try #require(TimerPayload.from(url: source.url()))
        #expect(decoded.sequenceGlobalIndex == 4)
        #expect(decoded.label == "Work & focus 💫")
        #expect(abs(decoded.updatedAt!.timeIntervalSince(source.updatedAt!)) < 0.001)
        #expect(decoded.endDate > Date())
    }
    @Test func repeatedAndFinishedSequencesSurviveLinks() throws {
        let source = payload(end: Date().addingTimeInterval(-1000)).advancedSequence()
        let done = try #require(TimerPayload.from(url: source.url()))
        #expect(done.sequence?.loopIndex == done.sequence?.loopCount)
        let again = try #require(TimerPayload.from(url: done.repeated().url()))
        #expect(again.sequenceGlobalIndex == 0)
        #expect(again.sequence?.phases == source.sequence?.phases)
    }
    @Test func malformedAndFutureSequenceVersionsRejectTheLink() throws {
        let source = payload()
        var components = try #require(URLComponents(url: source.url(), resolvingAgainstBaseURL: false))
        for json in ["{}", "{\"version\":2,\"sequence\":{}}", String(repeating: "x", count: TimerSequenceWire.maximumBytes + 1)] {
            components.queryItems = (components.queryItems ?? []).filter { $0.name != "seq" } + [URLQueryItem(name: "seq", value: json)]
            #expect(TimerPayload.from(url: components.url) == nil)
        }
    }
    @Test func invalidBoundsAreRejectedBeforePhaseTraversal() throws {
        var sequence = try #require(payload().sequence)
        sequence.loopCount = Int.max
        #expect(!TimerSequenceWire.isValid(sequence))
        sequence.loopCount = 3
        sequence.phaseIndex = -1
        #expect(!TimerSequenceWire.isValid(sequence))
        sequence.phaseIndex = 0
        sequence.phases[0].duration = .infinity
        #expect(TimerSequenceWire.encode(sequence) == nil)
        sequence.phases = []
        #expect(!TimerSequenceWire.isValid(sequence))
    }
    @Test func cloudRoundTripPreservesSequencePauseAndStart() throws {
        var source = payload(end: Date().addingTimeInterval(180))
        source.scheduledStartDate = Date().addingTimeInterval(120)
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: source.id))
        CloudSyncController.applyFields(from: source, to: record)
        let decoded = try #require(CloudSyncController.makePayload(from: record))
        #expect(decoded.sequence == source.sequence)
        #expect(decoded.scheduledStartDate == source.scheduledStartDate)
        #expect(abs(decoded.updatedAt!.timeIntervalSince(source.updatedAt!)) < 0.001)
        source.scheduledStartDate = nil
        source = source.paused()
        CloudSyncController.applyFields(from: source, to: record)
        #expect(CloudSyncController.makePayload(from: record)?.pausedRemaining == source.pausedRemaining)
        #expect(record["scheduledStartDate"] == nil)
    }
    @Test func cloudLegacyRecordStaysPlainAndRejectsMalformedSequence() throws {
        let source = TimerPayload(label: "Legacy", duration: 100)
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: source.id))
        CloudSyncController.applyFields(from: source, to: record)
        record["alarmEnabled"] = nil
        record["vibrationEnabled"] = nil
        record["updatedAt"] = nil
        let old = try #require(CloudSyncController.makePayload(from: record))
        #expect(old.sequence == nil && old.updatedAt == nil)
        #expect(old.alarmEnabled && !old.vibrationEnabled)
        record["sequenceData"] = Data("bad".utf8) as CKRecordValue
        #expect(CloudSyncController.makePayload(from: record) == nil)
    }
    @Test func notificationWindowMatchesPhaseScheduleAndToggles() throws {
        let now = Date()
        let source = payload(end: now.addingTimeInterval(60), loops: 6)
        let requests = NotificationScheduler.requests(for: source, at: now)
        #expect(requests.count == 8)
        let phases = source.upcomingSequencePhases(limit: 8)
        for (request, phase) in zip(requests, phases) {
            #expect(request.content.title == phase.phase.label)
            #expect(request.content.userInfo["timerID"] as? String == source.id)
            #expect(request.content.userInfo["sequenceGlobalIndex"] as? Int == phase.globalIndex)
            let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
            #expect(abs(trigger.timeInterval - phase.endDate.timeIntervalSince(now)) < 0.001)
        }
        #expect(requests[0].content.sound != nil)
        // Vibrate-only: a digitally silent named tone, since iOS only buzzes alongside a sound.
        // (UNNotificationSound exposes no name, so only presence and "not the default" are checkable.)
        #expect(requests[1].content.sound != nil && requests[1].content.sound != .default)
        // A phase before the run's last: Stop only (Repeat restarts only a finished run, F11).
        #expect(requests[1].content.categoryIdentifier == NotificationScheduler.vibrationFinishStopOnlyCategoryID)
        #expect(Set(requests.map(\.identifier)).isSubset(of: Set(NotificationScheduler.requestIDs(id: source.id))))
    }
    @Test func notificationsExcludePhasesAlreadyCoveredByAlarmKit() {
        let now = Date()
        let source = payload(end: now.addingTimeInterval(60), loops: 6)
        let requests = NotificationScheduler.requests(for: source, at: now, excludingSequenceIndices: [0, 2, 4, 6])
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { ($0.content.userInfo["sequenceGlobalIndex"] as? Int ?? 0) % 2 == 1 })
        #expect(NotificationScheduler.requests(for: source, at: now, excludingSequenceIndices: Set(0..<8)).isEmpty)
    }

    @Test func notificationPauseClearsWindowAndLateReadUsesCurrentPhase() {
        let now = Date()
        let source = payload(end: now.addingTimeInterval(-150))
        #expect(NotificationScheduler.requests(for: source.paused(at: now.addingTimeInterval(-180)), at: now).isEmpty)
        let requests = NotificationScheduler.requests(for: source, at: now)
        #expect(requests.count == 2)
        #expect(requests.first?.content.userInfo["sequenceGlobalIndex"] as? Int == 4)
        #expect(NotificationScheduler.requests(for: source, at: now.addingTimeInterval(1000)).isEmpty)
    }

    /// Messages' poll must not mistake its own copy's phase boundary for an outside
    /// change (a reload then swallowed that phase's alert).
    @Test func aPhaseBoundaryIsNotAnOutsideChange() {
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let onScreen = TimerPayload(id: "s", label: "Work", endDate: start.addingTimeInterval(60), duration: 60,
                                    sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0), updatedAt: start)
        let stored = onScreen  // nobody changed it
        // One second past the boundary, before the view's own tick advanced.
        #expect(!onScreen.hasOutsideChange(stored, at: start.addingTimeInterval(61)))
        // A real change still counts: someone paused it.
        #expect(onScreen.hasOutsideChange(stored.paused(at: start.addingTimeInterval(10)), at: start.addingTimeInterval(11)))
        // …or extended it.
        #expect(onScreen.hasOutsideChange(stored.extended(by: 60), at: start.addingTimeInterval(11)))
    }
}

/// 1.0.14 D4 B: the scheduled-sequence look's end time and plan strip.
struct ScheduledLookTests {
    @Test func aScheduledRunEndsAfterEveryPhaseOfEveryLoop() throws {
        let now = Date()
        let start = now.addingTimeInterval(3600)
        let phases = [SequencePhase(label: "Warm-up", duration: 600), SequencePhase(label: "Run", duration: 1200), SequencePhase(label: "Cool", duration: 300)]
        let one = TimerPayload.composeSequence(phases: phases, loopCount: 1, startDate: start)
        #expect(TimerSubtitle.pendingRunEnd(of: one, at: now) == start.addingTimeInterval(2100))
        let two = TimerPayload.composeSequence(phases: phases, loopCount: 2, startDate: start)
        #expect(TimerSubtitle.pendingRunEnd(of: two, at: now) == start.addingTimeInterval(4200))
        // A fast across days: the end is days after the start, so its text carries a day.
        let fast = TimerPayload.composeSequence(phases: [SequencePhase(label: "Fast", duration: 16 * 3600), SequencePhase(label: "Eat", duration: 8 * 3600)], loopCount: 3, startDate: start)
        let end = try #require(TimerSubtitle.pendingRunEnd(of: fast, at: now))
        #expect(end == start.addingTimeInterval(3 * 86400))
        #expect(TimerSubtitle.pendingRunEndText(of: fast, at: now) == String(localized: "Ends \(Sky.pendingStartText(for: end, at: now))"))
        #expect(Sky.pendingStartText(for: end, at: now) != end.formatted(date: .omitted, time: .shortened))
        // Started (or never scheduled): nothing to say.
        #expect(TimerSubtitle.pendingRunEnd(of: two, at: start.addingTimeInterval(1)) == nil)
        #expect(TimerSubtitle.pendingRunEnd(of: TimerPayload.composeSequence(phases: phases, loopCount: 2), at: now) == nil)
    }

    @Test func planStripWidthsFollowDurationsWithAFloor() throws {
        let even = SequencePlanBar.widths(for: [600, 1200, 600], total: 308, spacing: 4, minimum: 10)
        #expect(even == [75, 150, 75])
        // 5 s beside 16 h still gets the minimum, and the strip still fills the width.
        let tiny = SequencePlanBar.widths(for: [5, 57600], total: 304, spacing: 4, minimum: 10)
        #expect(tiny[0] == 10)
        #expect(abs(tiny.reduce(0, +) - 300) < 0.001)
        #expect(SequencePlanBar.widths(for: [], total: 300, spacing: 4, minimum: 10).isEmpty)
        // A phase under a day no longer reads "0d"; a day or more keeps days and hours.
        let short = try #require(Sky.pendingFirstPhaseText(SequenceInfo(phases: [SequencePhase(label: "Warm-up", duration: 600)], loopCount: 1, phaseIndex: 0, loopIndex: 0)))
        #expect(!short.contains("0d") && short.hasPrefix("Warm-up · ") && short.contains("10"))
        let fast = try #require(Sky.pendingFirstPhaseText(SequenceInfo(phases: [SequencePhase(label: "Fast", duration: 16 * 3600)], loopCount: 1, phaseIndex: 0, loopIndex: 0)))
        #expect(!fast.contains("0d") && fast.contains("16"))
        let mixed = try #require(Sky.pendingFirstPhaseText(SequenceInfo(phases: [SequencePhase(label: "Walk", duration: 5400)], loopCount: 1, phaseIndex: 0, loopIndex: 0)))
        #expect(mixed.contains("1") && mixed.contains("30"))
        #expect(Sky.pendingFirstPhaseText(SequenceInfo(phases: [SequencePhase(label: "Trek", duration: 28 * 3600)], loopCount: 1, phaseIndex: 0, loopIndex: 0)) == "Trek · \(TimeFormat.daysHours(28 * 3600))")
        // Too narrow for every floor: equal shares rather than overflow.
        #expect(SequencePlanBar.widths(for: [1, 1, 1], total: 20, spacing: 4, minimum: 10).allSatisfy { abs($0 - 4) < 0.001 })
    }
}

/// 1.0.14 D4 B: the plan strip drawn for review (3 phases, 10 phases, 5 s beside 16 h).
@MainActor
struct SequencePlanBarRenderTests {
    @Test func renderPlanStripsForVisualReview() throws {
        let cases: [(String, [SequencePhase])] = [
            ("three", [SequencePhase(label: "Warm-up", duration: 600), SequencePhase(label: "Run", duration: 1200), SequencePhase(label: "Walk", duration: 300)]),
            ("ten", (1...10).map { SequencePhase(label: $0.isMultiple(of: 2) ? "Rest" : "Work", duration: $0.isMultiple(of: 2) ? 300 : 1500) }),
            ("tiny-beside-fast", [SequencePhase(label: "Sip", duration: 5), SequencePhase(label: "Fast", duration: 16 * 3600), SequencePhase(label: "Eat", duration: 8 * 3600)])
        ]
        for (name, phases) in cases {
            let view = SequencePlanBar(phases: phases)
                .frame(width: 345)
                .padding(12)
                .background(Color(red: 0.2, green: 0.1, blue: 0.2))
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let data = try #require(renderer.uiImage?.pngData())
            Attachment.record(data, named: "plan-strip-\(name).png")
        }
    }
}
