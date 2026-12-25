//
//  TimerPiP.swift
//  sharedTimer
//
//  Picture in Picture: one timer floats over other apps (1.0.17; owner's picks
//  2026-12-18, https://claude.ai/artifact/F2RhoLPAae8RtUnPCPfyFb: look A, the big time
//  on the timer's sky; reached from a "Float over other apps" row in Show on Screen;
//  P1, PiP's pause/play pauses or resumes the person's own timer and does nothing on a
//  shared or view-only one). App only.
//
//  Frames are drawn on the phone once a second and fed to an AVSampleBufferDisplayLayer
//  (the spike on branch pip-spike, checked on the iPhone 14 Pro 2026-12-18). The feed is
//  read-only like Show on Screen: it shows the stored copy through advancedSequence and
//  never saves, arms or pushes. The one change PiP makes, P1's pause, goes through
//  LiveActivityActions.setPaused, the Lock Screen card's own path.
//
//  Audio: PiP sets the .playback category (iOS needs it) and never activates the session,
//  so music keeps playing and nothing else is held back; every other player in the app
//  also uses .playback. The TV stream does own the session, so the two never run
//  together: the row is disabled while a TV shows, and PiP closes when one starts.
//

import AVFoundation
import AVKit
import Combine
import os
import SwiftUI

/// Every decision PiP makes, pure so it's tested without PiP (the simulator has none).
enum PiPRules {
    /// The paused state a tap on PiP's pause/play asks for, or nil when it does nothing:
    /// not the person's own timer (shared or view-only, P1), scheduled, finished, gone,
    /// or already that way.
    static func pauseTap(playing: Bool, stored: TimerPayload?, isShared: Bool, isReadOnly: Bool, at now: Date) -> Bool? {
        guard let stored, !isShared, !isReadOnly else { return nil }
        let current = stored.advancedSequence(at: now)
        guard !current.isPending(at: now), !finished(current, at: now) else { return nil }
        let wantsPaused = !playing
        return current.isPaused == wantsPaused ? nil : wantsPaused
    }

    /// PiP shows pause while the timer counts and play when it doesn't.
    static func reportsPaused(_ stored: TimerPayload?, at now: Date) -> Bool {
        guard let stored else { return true }
        let current = stored.advancedSequence(at: now)
        return current.isPaused || finished(current, at: now) || current.isPending(at: now)
    }

    /// Where the window's progress stands: the run's length and how much of it has gone,
    /// in seconds. Telling PiP a real length (not an endless range) keeps it from treating
    /// the timer as live video: an endless range showed LIVE, a full progress bar, a
    /// "Stop" square for pause and ±10 s skip buttons that did nothing (14 Pro, iOS 27.2).
    /// Scheduled is at the start, finished at the end.
    static func playback(_ stored: TimerPayload?, at now: Date) -> (elapsed: Double, length: Double) {
        guard let stored else { return (0, 1) }
        let current = stored.advancedSequence(at: now)
        if current.isPending(at: now) {
            return (0, max(1, current.duration + current.extraTime))
        }
        let remaining = max(0, current.pausedRemaining ?? current.endDate.timeIntervalSince(now))
        let length = max(1, current.duration + current.extraTime, remaining)
        return (length - remaining, length)
    }

    /// `isFinished` on the clock it's given (the model's reads the wall clock).
    private static func finished(_ payload: TimerPayload, at now: Date) -> Bool {
        (payload.pausedRemaining ?? payload.endDate.timeIntervalSince(now)) <= 0
    }

    /// PiP closes when its timer left this phone (judged only on a fully read store, so
    /// a newer build's entry isn't "gone") or when the TV stream starts.
    static func shouldClose(timerID: String, complete: [TimerPayload]?, tvStreaming: Bool) -> Bool {
        if tvStreaming { return true }
        guard let complete else { return false }
        return !complete.contains { $0.id == timerID }
    }
}

/// Look A's words: the name, the time, and one line under it.
struct PiPContent: Equatable {
    var title: String
    var digits: String
    var line: String?

    static func make(_ stored: TimerPayload, at now: Date) -> PiPContent {
        let content = DisplayContent.make(stored, at: now)
        let line: String? = switch content.status {
        case .running: content.detail ?? content.caption
        case .paused, .finished, .pending: content.caption
        }
        return PiPContent(title: content.title, digits: content.digits, line: line)
    }
}

/// One PiP frame, look A: the timer's sky with the time as large as it fits. Drawn at
/// 16:9, the shape PiP opens at.
struct PiPFrame: View {
    let payload: TimerPayload
    let date: Date

    static let size = CGSize(width: 480, height: 270)
    static let scale: CGFloat = 2

    var body: some View {
        let content = PiPContent.make(payload, at: date)
        ZStack(alignment: .leading) {
            LinearGradient(colors: Sky.colors(for: payload.advancedSequence(at: date), at: date),
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(.system(size: 26, weight: .semibold))
                Text(content.digits)
                    .font(.system(size: 104, weight: .semibold).monospacedDigit())
                    .minimumScaleFactor(0.35)
                if let line = content.line {
                    Text(line)
                        .font(.system(size: 21))
                        .opacity(0.85)
                }
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 30)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
final class TimerPiP: NSObject, ObservableObject {
    static let shared = TimerPiP()

    /// The timer whose frames are fed (shown in the sheet's preview, and floating).
    @Published private(set) var timerID: String?
    @Published private(set) var isFloating = false

    let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var startWhenPossible = false
    private var ticker: Timer?
    private var hosts = 0
    private var storeObserver: NSObjectProtocol?
    /// Read by AVKit, which may ask from any thread.
    private nonisolated let pausedMirror = OSAllocatedUnfairLock(initialState: true)
    /// The run's length in seconds, read by AVKit from any thread (`timeRangeForPlayback`).
    private nonisolated let lengthMirror = OSAllocatedUnfairLock(initialState: 1.0)
    /// The layer's clock: it stands at the time gone in the run and moves only while the
    /// timer counts, so PiP's progress bar follows the timer.
    private var timebase: CMTimebase?

    /// PiP exists on this device. DEBUG `-ForcePiPRow` shows the row in the simulator
    /// (which has no PiP), for the UI test.
    static var isSupported: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ForcePiPRow") { return true }
        #endif
        return AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// The Show on Screen sheet opened for this timer: get PiP ready behind the row, so
    /// one tap starts it (a controller made at the tap wasn't possible yet on the 14 Pro).
    func host(timerID: String) {
        hosts += 1
        if !isFloating { self.timerID = timerID }
        guard Self.isSupported, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if !TVStream.streamingNow {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        }
        if controller == nil {
            layer.videoGravity = .resizeAspect
            var clock: CMTimebase?
            CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &clock)
            if let clock {
                timebase = clock
                layer.controlTimebase = clock
            }
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
            let made = AVPictureInPictureController(contentSource: source)
            made.delegate = self
            // No seeking (and with a real length, no skip buttons); pause/play can't be
            // hidden (no public API).
            made.requiresLinearPlayback = true
            possibleObservation = made.observe(\.isPictureInPicturePossible, options: [.new]) { controller, _ in
                Task { @MainActor in TimerPiP.shared.startIfWaiting(controller) }
            }
            controller = made
        }
        if storeObserver == nil {
            storeObserver = NotificationCenter.default.addObserver(forName: .externalTimerStoreChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TimerPiP.shared.feed() }
            }
        }
        startFeeding()
    }

    /// The sheet closed: stop drawing unless PiP is floating.
    func unhost() {
        hosts = max(0, hosts - 1)
        if hosts == 0 && !isFloating { stopFeeding() }
    }

    /// The row: float this timer, switch the floating window to it, or stop floating it.
    func toggle(timerID: String) {
        if isFloating && self.timerID == timerID { return stop() }
        self.timerID = timerID
        feed()
        guard !isFloating, let controller else { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            startWhenPossible = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startWhenPossible = false }
        }
    }

    func stop() {
        startWhenPossible = false
        controller?.stopPictureInPicture()
    }

    private func startIfWaiting(_ controller: AVPictureInPictureController) {
        guard startWhenPossible, controller.isPictureInPicturePossible, !isFloating else { return }
        startWhenPossible = false
        controller.startPictureInPicture()
    }

    private func startFeeding() {
        feed()
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { TimerPiP.shared.feed() }
        }
    }

    private func stopFeeding() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Draws the current frame and hands it to the layer. Read-only.
    func feed() {
        guard let timerID else { return }
        if isFloating, PiPRules.shouldClose(timerID: timerID, complete: TimerStore.loadAllIfComplete(), tvStreaming: TVStream.streamingNow) {
            return stop()
        }
        guard let stored = TimerStore.loadAll().first(where: { $0.id == timerID }) else { return }
        let now = Date()
        let paused = PiPRules.reportsPaused(stored, at: now)
        let playback = PiPRules.playback(stored, at: now)
        let position = CMTime(seconds: playback.elapsed, preferredTimescale: 600)
        if let timebase {
            CMTimebaseSetRate(timebase, rate: 0)
            CMTimebaseSetTime(timebase, time: position)
            CMTimebaseSetRate(timebase, rate: paused ? 0 : 1)
        }
        var changed = false
        if pausedMirror.withLock({ $0 }) != paused {
            pausedMirror.withLock { $0 = paused }
            changed = true
        }
        if abs(lengthMirror.withLock({ $0 }) - playback.length) >= 0.5 {
            lengthMirror.withLock { $0 = playback.length }
            changed = true
        }
        if changed { controller?.invalidatePlaybackState() }
        let renderer = ImageRenderer(content: PiPFrame(payload: stored, date: now))
        renderer.scale = PiPFrame.scale
        guard let image = renderer.cgImage, let sample = Self.sample(from: image, at: position) else { return }
        // Locked, iOS all but freezes the app and the layer fails ("Operation
        // Interrupted"); it shows frames again only after a flush (spike, 14 Pro).
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sample)
    }

    /// P1: pause/play on PiP pauses or resumes the person's own timer, through the Lock
    /// Screen card's path (save, arm, push, Watch, the open app). Otherwise nothing, and
    /// the button goes back to what the timer is doing.
    private func setPlaying(_ playing: Bool) async {
        guard let timerID else { return }
        let stored = TimerStore.loadAll().first { $0.id == timerID }
        let wanted = PiPRules.pauseTap(playing: playing, stored: stored,
                                       isShared: CloudLinkStore.get(timerID: timerID)?.isShared ?? false,
                                       isReadOnly: TimerStore.isReadOnly(id: timerID), at: Date())
        if let wanted { await LiveActivityActions.setPaused(timerID: timerID, paused: wanted) }
        feed()
        controller?.invalidatePlaybackState()
    }

    private static func sample(from image: CGImage, at position: CMTime) -> CMSampleBuffer? {
        let width = image.width, height = image.height
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
                                        presentationTimeStamp: position,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension TimerPiP: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in await TimerPiP.shared.setPlaying(playing) }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: lengthMirror.withLock { $0 }, preferredTimescale: 600))
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        pausedMirror.withLock { $0 }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}
}

extension TimerPiP: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in TimerPiP.shared.isFloating = true }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            let pip = TimerPiP.shared
            pip.isFloating = false
            if pip.hosts == 0 { pip.stopFeeding() }
        }
    }
    /// The window's "back to the app" button: open that timer, through the same route a
    /// widget tap takes (it waits for an open sheet, and a deleted timer shows as gone).
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            if let id = TimerPiP.shared.timerID {
                UIApplication.shared.open(TimerAppLink.url(for: id))
            }
            completionHandler(true)
        }
    }
}

/// Hosts the PiP layer in the row (PiP starts from a layer that's on screen), as a small
/// live preview of what will float.
struct PiPLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> UIView {
        let view = Host()
        view.hosted = layer
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    final class Host: UIView {
        var hosted: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }
}
