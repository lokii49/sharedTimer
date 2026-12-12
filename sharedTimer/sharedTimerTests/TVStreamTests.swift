//
//  TVStreamTests.swift
//  sharedTimerTests
//
//  The pure parts of the AirPlay video stream: the live playlist and the server's
//  request check. The stream itself is checked on a TV (camera runs), not here.
//

import Foundation
import SwiftUI
import Testing
@testable import sharedTimer

struct TVStreamPlaylistTests {
    private func segments(_ range: ClosedRange<Int>) -> [TVStreamPlaylist.Segment] {
        range.map { TVStreamPlaylist.Segment(index: $0, duration: 1.0) }
    }

    @Test func noPlaylistUntilThreeSegments() {
        #expect(TVStreamPlaylist.text(segments: segments(0...1), targetDuration: 1) == nil)
        #expect(TVStreamPlaylist.text(segments: segments(0...2), targetDuration: 1) != nil)
    }

    @Test func listsOnlyTheNewestSegmentsAsALiveStream() throws {
        let text = try #require(TVStreamPlaylist.text(segments: segments(0...29), targetDuration: 1))
        #expect(text.contains("#EXT-X-MEDIA-SEQUENCE:20\n"))
        #expect(text.contains("s20.m4s\n"))
        #expect(text.contains("s29.m4s\n"))
        #expect(!text.contains("s19.m4s"))
        #expect(text.components(separatedBy: "#EXTINF:").count - 1 == TVStreamPlaylist.listed)
        #expect(text.contains("#EXT-X-MAP:URI=\"init.mp4\""))
        // Live: the TV keeps asking for more.
        #expect(!text.contains("#EXT-X-ENDLIST"))
        #expect(text.contains("#EXT-X-TARGETDURATION:1\n"))
    }

    @Test func segmentNames() {
        #expect(TVStreamPlaylist.segmentIndex("s12.m4s") == 12)
        #expect(TVStreamPlaylist.segmentIndex("s.m4s") == nil)
        #expect(TVStreamPlaylist.segmentIndex("x12.m4s") == nil)
        #expect(TVStreamPlaylist.segmentIndex("s12.mp4") == nil)
    }

    @Test func serverAnswersOnlyUnderTheSessionToken() {
        let token = "abc123"
        #expect(TVStreamPlaylist.requestedFile("GET /abc123/index.m3u8 HTTP/1.1", token: token) == "index.m3u8")
        #expect(TVStreamPlaylist.requestedFile("GET /abc123/s4.m4s?x=1 HTTP/1.1", token: token) == "s4.m4s")
        #expect(TVStreamPlaylist.requestedFile("HEAD /abc123/init.mp4 HTTP/1.1", token: token) == "init.mp4")
        #expect(TVStreamPlaylist.requestedFile("GET /other/index.m3u8 HTTP/1.1", token: token) == nil)
        #expect(TVStreamPlaylist.requestedFile("GET /index.m3u8 HTTP/1.1", token: token) == nil)
        #expect(TVStreamPlaylist.requestedFile("GET /abc123/../etc HTTP/1.1", token: token) == nil)
        #expect(TVStreamPlaylist.requestedFile("POST /abc123/index.m3u8 HTTP/1.1", token: token) == nil)
        #expect(TVStreamPlaylist.requestedFile("", token: token) == nil)
    }
}

@Suite struct TVFinishSoundTests {
    let end = Date(timeIntervalSince1970: 2_000_000_000)

    func timer(alarm: Bool = true) -> TimerPayload {
        TimerPayload(id: "tv-finish", label: "Pasta", endDate: end, duration: 480, alarmEnabled: alarm)
    }

    @Test func soundsFromTheEndForAMinute() {
        #expect(!TVStream.soundsFinish(timer(), at: end.addingTimeInterval(-1), acknowledged: false))
        #expect(TVStream.soundsFinish(timer(), at: end, acknowledged: false))
        #expect(TVStream.soundsFinish(timer(), at: end.addingTimeInterval(59), acknowledged: false))
        #expect(!TVStream.soundsFinish(timer(), at: end.addingTimeInterval(60), acknowledged: false))
    }

    @Test func stopAlarmOffAndPausedAreQuiet() {
        #expect(!TVStream.soundsFinish(timer(), at: end.addingTimeInterval(5), acknowledged: true))
        #expect(!TVStream.soundsFinish(timer(alarm: false), at: end.addingTimeInterval(5), acknowledged: false))
        #expect(!TVStream.soundsFinish(timer().paused(at: end.addingTimeInterval(-30)), at: end.addingTimeInterval(5), acknowledged: false))
    }

    @Test func everyBundledToneDecodesForTheStream() {
        for tone in AlarmTone.allCases {
            let samples = TVStreamEncoder.samples(of: tone.url)
            #expect((samples?.count ?? 0) > 44100, "\(tone)")
        }
    }
}

@Suite struct TVFinishWindowTests {
    @Test func openFromHandOffUntilAMinuteAfterTheEnd() {
        let end = Date().addingTimeInterval(3)
        let timer = TimerPayload(id: "tv-window-\(UUID().uuidString)", label: "Pasta", endDate: end, duration: 60)
        #expect(AlarmController.tvFinishWindowOpen(timer, at: Date()))
        #expect(AlarmController.tvFinishWindowOpen(timer, at: end.addingTimeInterval(59)))
        #expect(!AlarmController.tvFinishWindowOpen(timer, at: end.addingTimeInterval(60)))
        var quiet = timer
        quiet.alarmEnabled = false
        #expect(!AlarmController.tvFinishWindowOpen(quiet, at: end.addingTimeInterval(5)))
        #expect(!AlarmController.tvFinishWindowOpen(timer.paused(at: Date()), at: Date()))
    }

    @Test func backupHasItsOwnStableID() {
        #expect(AlarmController.tvBackupID(for: "a") == AlarmController.tvBackupID(for: "a"))
        #expect(AlarmController.tvBackupID(for: "a") != AlarmController.tvBackupID(for: "b"))
    }
}

/// The TV frame while the finish sounds carries "Alarm sounding" (the approved board);
/// the same frame not sounding, and the phone's own screen, never do.
@Suite @MainActor struct TVSoundingFrameTests {
    private func render(sounding: Bool) throws -> Data {
        let timer = TimerPayload(id: UUID().uuidString, label: "Pasta", endDate: Date().addingTimeInterval(-8), duration: 480)
        let view = DisplayFrame(payload: timer, showsQR: true, acknowledgedEnd: nil, date: Date(),
                                size: TVStreamEncoder.size, sounding: sounding)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.uiImage)
        #expect(image.size == TVStreamEncoder.size)
        return try #require(image.pngData())
    }

    @Test func soundingFrameDiffersAndIsAttached() throws {
        let sounding = try render(sounding: true)
        let quiet = try render(sounding: false)
        #expect(sounding != quiet)
        Attachment.record(sounding, named: "tv-sounding.png")
        Attachment.record(quiet, named: "tv-quiet.png")
    }
}
