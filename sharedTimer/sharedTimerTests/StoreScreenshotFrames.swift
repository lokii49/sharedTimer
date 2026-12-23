import Testing
import Foundation
import SwiftUI
@testable import sharedTimer

/// App Store screenshots, style C (1.0.17): the two pictures the simulator can't
/// capture, drawn by the app's own views. Run by `fastlane/screenshot_source/store_c/shoot.sh`
/// after the UI captures; skipped otherwise. It reads `seed.json` (Pasta's end, from
/// `seed.py`) and `show-sheet.time` (when the phone's Show on Screen sheet was
/// captured) from `TEST_RUNNER_STORE_SHOTS_DIR`, so the TV shows the phone's time.
@Suite @MainActor struct StoreScreenshotFrames {
    nonisolated private static var dir: String? {
        guard let dir = ProcessInfo.processInfo.environment["STORE_SHOTS_DIR"], !dir.isEmpty else { return nil }
        return dir.hasSuffix("/") ? dir : dir + "/"
    }

    private struct Seed: Decodable { let pastaEnd: Double; let pastaDuration: Double; let pastaLabel: String }

    @Test(.enabled(if: dir != nil)) func tvAndPiPFrames() throws {
        let dir = try #require(Self.dir)
        let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: URL(fileURLWithPath: dir + "seed.json")))
        // The phone's sheet moment, a second back: its preview ticks once a second, so the
        // digits on screen were drawn up to a second before the capture's stamp.
        let stamp = (try? String(contentsOfFile: dir + "show-sheet.time", encoding: .utf8)).flatMap { Double($0) }
        let end = Date(timeIntervalSince1970: seed.pastaEnd)
        let moment = stamp.map { Date(timeIntervalSince1970: $0 - 1) } ?? end.addingTimeInterval(-600)
        // The sky and the "Ends" line ask the real clock (finished? today?), so this must
        // run while the seeded Pasta still counts: shoot.sh runs it straight after the
        // iPhone captures.
        try #require(end > Date(), "Pasta already ended: run right after the iPhone captures")
        let pasta = TimerPayload(id: UUID().uuidString, label: seed.pastaLabel, endDate: end, duration: seed.pastaDuration)

        let tv = ImageRenderer(content: DisplayFrame(payload: pasta, showsQR: true, acknowledgedEnd: nil, date: moment,
                                                     size: TVStreamEncoder.size, sounding: false)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark))
        tv.scale = 1
        try #require(tv.uiImage?.pngData()).write(to: URL(fileURLWithPath: dir + "tv.png"))

        let pip = ImageRenderer(content: PiPFrame(payload: pasta, date: moment))
        pip.scale = PiPFrame.scale * 2
        try #require(pip.uiImage?.pngData()).write(to: URL(fileURLWithPath: dir + "pip.png"))
    }
}
