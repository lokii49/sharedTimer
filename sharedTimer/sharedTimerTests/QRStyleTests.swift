//
//  QRStyleTests.swift
//  sharedTimerTests
//
//  Timer's QR style (dots + the hourglass, owner's pick 2026-12-26): the app's own
//  drawing decodes back to the exact link, at the size each surface draws it.
//

import CoreImage
import Foundation
import SwiftUI
import Testing
@testable import sharedTimer

@Suite @MainActor struct QRStyleTests {
    private func url(label: String, padTo bytes: Int? = nil) throws -> URL {
        let timer = TimerPayload(id: "8F3C2A61-7D4B-4E0A-9C55-1B2E3F4A5D6C", label: label,
                                 endDate: Date(timeIntervalSince1970: 1_798_300_000), duration: 600)
        var text = timer.url().absoluteString
        if let bytes, text.utf8.count < bytes { text += "&note=" + String(repeating: "x", count: bytes - text.utf8.count - 6) }
        return try #require(URL(string: text))
    }

    private func decode(_ matrix: QRMatrix, side: CGFloat) throws -> String? {
        let view = StyledQRCode(matrix: matrix)
            .frame(width: side, height: side)
            .padding(18)
            .background(.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(),
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        return detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }

    @Test func styledCodeDecodesToTheLink() throws {
        let links = [try url(label: "Pasta"), try url(label: "मैगी और चाय"), try url(label: "Пельмени", padTo: 600),
                     try url(label: "Work", padTo: 1_200)]
        for link in links {
            let matrix = try #require(QRCode.matrix(for: link), "\(link.absoluteString.utf8.count) bytes")
            // As the TV frame draws it (one point a pixel), and as the sheets do (220).
            for side in [QRCode.displaySide(base: 200, modules: matrix.size), 220] {
                #expect(try decode(matrix, side: side) == link.absoluteString,
                        "\(link.absoluteString.utf8.count) bytes, \(matrix.size) modules, side \(side)")
            }
        }
    }

    @Test func matrixMatchesTheGeneratorsSize() throws {
        let short = try #require(QRCode.matrix(for: try url(label: "Pasta")))
        #expect((short.size - 17) % 4 == 0)
        #expect(short.isFinder(0, 0) && short.isDark(0, 0) && short.isDark(6, 6) && !short.isDark(7, 7))
        #expect(short.logoRange.count % 2 == 1)
        #expect(Double(short.logoRange.count) / Double(short.size) < 0.25)
        let long = try #require(QRCode.matrix(for: try url(label: "Work", padTo: 1_200)))
        #expect(long.size > short.size)
        #expect(QRCode.matrix(for: try url(label: "Work", padTo: 1_201)) == nil, "past 1,200 bytes there is no code")
    }

    /// Ordinary links keep each layout's size; long ones get 3 points a module, at most 420.
    @Test func bigScreensGrowTheCodeForLongLinks() {
        #expect(QRCode.displaySide(base: 200, modules: 49) == 200)
        #expect(QRCode.displaySide(base: 176, modules: 49) == 176)
        #expect(QRCode.displaySide(base: 200, modules: 113) == 345)
        #expect(QRCode.displaySide(base: 200, modules: 177) == 420)
    }

    /// The TV frame with a long sequence link and an ordinary one, both layouts (attached).
    @Test func framesWithAGrownCode() throws {
        let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Short break", duration: 300),
                      SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Long break", duration: 900)]
        let now = Date()
        let pomodoro = TimerPayload(id: UUID().uuidString, label: "Work", endDate: now.addingTimeInterval(1122), duration: 1500,
                                    sequence: SequenceInfo(phases: phases, loopCount: 4, phaseIndex: 0, loopIndex: 1))
        let pasta = TimerPayload(id: UUID().uuidString, label: "Pasta", endDate: now.addingTimeInterval(522), duration: 600)
        let long = try #require(QRCode.matrix(for: pomodoro.url()))
        #expect(long.size > 61, "a sequence link is long: \(pomodoro.url().absoluteString.utf8.count) bytes")
        for (name, payload) in [("pomodoro", pomodoro), ("pasta", pasta)] {
            for (layout, size) in [("corner", CGSize(width: 1280, height: 720)), ("portrait", CGSize(width: 720, height: 1280))] {
                let view = DisplayFrame(payload: payload, showsQR: true, acknowledgedEnd: nil, date: now, size: size)
                    .foregroundStyle(.white)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try #require(renderer.uiImage)
                Attachment.record(try #require(image.pngData()), named: "qr-\(name)-\(layout).png")
            }
        }
    }

    /// The tallest Portrait: days line, a long title, the largest code, "Alarm sounding";
    /// and how long the TV stream takes to draw a frame with that code (attached, logged).
    @Test func worstCasePortraitAndFrameTime() throws {
        let labels = ["Riverside night market opening and fair", "उद्घाटन समारोह", "Long break and a walk", "Work"]
        let phases = (0..<4).map { SequencePhase(label: labels[$0], duration: 86_400 * 2) }
        let now = Date()
        var payload = TimerPayload(id: UUID().uuidString, label: phases[0].label, endDate: now.addingTimeInterval(86_400 * 2 - 60),
                                   duration: 86_400 * 2, sequence: SequenceInfo(phases: phases, loopCount: 9, phaseIndex: 0, loopIndex: 0))
        payload.label = phases[0].label
        let bytes = payload.url().absoluteString.utf8.count
        let matrix = try #require(QRCode.matrix(for: payload.url()), "\(bytes) bytes")
        #expect(matrix.size >= 101, "a long code: \(matrix.size) modules, \(bytes) bytes")
        let portrait = DisplayFrame(payload: payload, showsQR: true, acknowledgedEnd: nil, date: now,
                                    size: CGSize(width: 720, height: 1280), sounding: true)
            .foregroundStyle(.white).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: portrait)
        renderer.scale = 1
        Attachment.record(try #require(renderer.uiImage?.pngData()), named: "qr-worst-portrait.png")

        let frame = DisplayFrame(payload: payload, showsQR: true, acknowledgedEnd: nil, date: now, size: TVStreamEncoder.size)
            .foregroundStyle(.white).environment(\.colorScheme, .dark)
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            for _ in 0..<10 {
                let tv = ImageRenderer(content: frame)
                tv.scale = 1
                _ = try #require(tv.cgImage)
            }
        }
        let perFrame = elapsed / 10
        print("QR frame time: \(perFrame) per 1280x720 frame, \(matrix.size) modules")
        #expect(perFrame < .milliseconds(200), "a TV frame with the largest code: \(perFrame)")
    }
}
