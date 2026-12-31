//
//  TVStream.swift
//  sharedTimer
//
//  Show on Screen on a TV through AirPlay, as video (the route Music and TV apps use),
//  not mirroring. Mirroring gives apps no second screen on the owner's Sony (2026-12-11),
//  so the phone draws the Show on Screen stage itself, encodes it live as HLS and serves
//  it on the Wi-Fi from an in-app server; the TV plays it like a film. App only.
//
//  What the Sony tests (camera on the TV, 2026-12-11/12) settled, each one a rule here:
//  - A live stream, never a restart: seeking stutters for ~8 s and replacing the player
//    item turns the TV black. Every change (pause, extend, a phase) goes into frames
//    the TV hasn't played yet.
//  - The TV plays ~6 s behind the newest segment (5.3–6.5 s measured), so each frame
//    shows the timer as it will be when the TV shows it (`lead`, owner's pick "on time").
//  - A silent audio track: video alone, iOS paused the player 10 s into the background.
//    With it the stream ran 15 min with the phone locked.
//  - No player view: with one, the player paused on returning to the front.
//  - The audio session carries the stream: changing it or deactivating it drops the TV
//    (`AudioSessionLease`).
//  - Turning the TV off ends AirPlay for good; iOS lets no app pick the TV again, so the
//    stream stops and the person picks the TV again.
//
//  Read-only like Show on Screen: it shows the stored copy, re-read each second, and
//  never saves, arms or pushes.
//

import AVFoundation
import AVKit
import Combine
import Network
import os
import SwiftUI
import UIKit

// MARK: - Pure pieces (unit-tested)

nonisolated enum TVStreamPlaylist {
    struct Segment: Equatable {
        let index: Int
        let duration: Double
    }

    /// Segments listed in the playlist: wide enough that the TV's own ~6 s buffer and a
    /// fetch pause of up to 6 s (seen in every run) never fall outside it.
    static let listed = 10
    /// Segments kept for the TV to fetch, a margin beyond the listed ones.
    static let kept = 40

    /// The live playlist (no end tag) for the newest segments, or nil until there are
    /// three to start from.
    static func text(segments: [Segment], targetDuration: Double) -> String? {
        guard segments.count >= 3 else { return nil }
        let shown = segments.suffix(listed)
        var text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(targetDuration.rounded(.up)))\n"
        text += "#EXT-X-MEDIA-SEQUENCE:\(shown.first!.index)\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        for segment in shown {
            text += String(format: "#EXTINF:%.3f,\n", segment.duration) + "s\(segment.index).m4s\n"
        }
        return text
    }

    /// "s12.m4s" → 12.
    static func segmentIndex(_ name: String) -> Int? {
        guard name.hasPrefix("s"), name.hasSuffix(".m4s") else { return nil }
        return Int(name.dropFirst().dropLast(4))
    }

    /// The file a request line asks for, only under this session's token: "GET /<token>/<file> HTTP/1.1".
    static func requestedFile(_ requestLine: String, token: String) -> String? {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { return nil }
        let path = parts[1].split(separator: "?").first.map(String.init) ?? ""
        let pieces = path.split(separator: "/").map(String.init)
        guard pieces.count == 2, pieces[0] == token else { return nil }
        return pieces[1]
    }
}

// MARK: - Encoder

/// Encodes frames in real time into fMP4 HLS segments (1 s, 10 fps) with a silent AAC
/// track. Asks `frame(at:)` on the main thread for the image of each frame; the caller
/// caches, so that is a render about once a second.
nonisolated final class TVStreamEncoder: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    static let size = CGSize(width: 1280, height: 720)
    static let fps: Int32 = 10
    static let segmentSeconds = 1.0

    /// What one frame shows, and whether the finish sounds through the TV under it.
    struct Frame { var image: CGImage?; var sounding: Bool }
    private let frame: @MainActor (Date) -> Frame
    /// The selected alarm tone as 16-bit mono 44.1 kHz samples, looped while a finish
    /// sounds; nil when it can't be read (the stream then stays silent).
    private var tone: [Int16]?
    /// Where in the tone the next sounding sample comes from; reset when it stops.
    private var tonePosition = 0
    private var sounding = false
    private let queue = DispatchQueue(label: "com.lokesh.sharedTimer.tvstream")
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audio: AVAssetWriterInput?
    private var audioFormat: CMAudioFormatDescription?
    private var audioFrames: Int64 = 0
    private var timer: DispatchSourceTimer?
    private var startedAt = Date()
    private var frameCount = 0
    private var initData: Data?
    private var segments: [(index: Int, duration: Double, data: Data)] = []
    private var nextIndex = 0
    private var stopped = false

    init(frame: @escaping @MainActor (Date) -> Frame) {
        self.frame = frame
    }

    /// Decodes a tone file (IMA4 .caf) to the stream's sample format.
    static func samples(of url: URL?) -> [Int16]? {
        guard let url, let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.processingFormat.sampleRate == 44100, file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.int16ChannelData, buffer.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }

    func start(tone: URL?) throws {
        self.tone = Self.samples(of: tone)
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: Self.segmentSeconds, preferredTimescale: 600)
        writer.initialSegmentStartTime = .zero
        writer.delegate = self
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Self.size.width, AVVideoHeightKey: Self.size.height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: Int(Self.fps), AVVideoAverageBitRateKey: 1_500_000]
        ])
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.size.width, kCVPixelBufferHeightKey as String: Self.size.height
        ])
        writer.add(video)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000
        ])
        audio.expectsMediaDataInRealTime = true
        writer.add(audio)
        var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.featureUnsupported) }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.video = video
        self.adaptor = adaptor
        self.audio = audio
        startedAt = Date()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / Double(Self.fps), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// Never waits on the queue: a tick may be waiting on the main thread.
    func stop() {
        queue.async { [self] in
            stopped = true
            timer?.cancel()
            timer = nil
            writer?.cancelWriting()
            writer = nil
        }
    }

    func file(_ name: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if name == "index.m3u8" {
            let listed = segments.map { TVStreamPlaylist.Segment(index: $0.index, duration: $0.duration) }
            return TVStreamPlaylist.text(segments: listed, targetDuration: Self.segmentSeconds).map { Data($0.utf8) }
        }
        if name == "init.mp4" { return initData }
        if let index = TVStreamPlaylist.segmentIndex(name) { return segments.first { $0.index == index }?.data }
        return nil
    }

    var segmentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return segments.count
    }

    private func tick() {
        guard !stopped, let video, let adaptor, let pool = adaptor.pixelBufferPool else { return }
        // Catch up to the clock, a few frames per tick at most (one per tick let any late
        // or skipped tick become lag that never went away); never run ahead of it.
        for _ in 0..<5 {
            let at = startedAt.addingTimeInterval(Double(frameCount) / Double(Self.fps))
            guard at <= Date().addingTimeInterval(0.05), video.isReadyForMoreMediaData else { return }
            var shown = Frame(image: nil, sounding: false)
            DispatchQueue.main.sync { shown = MainActor.assumeIsolated { frame(at) } }
            guard let image = shown.image, let buffer = Self.buffer(pool: pool, image: image) else { return }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frameCount), timescale: Self.fps)) else { return }
            frameCount += 1
            if shown.sounding != sounding { sounding = shown.sounding; tonePosition = 0 }
            appendAudio(upTo: Double(frameCount) / Double(Self.fps))
            #if DEBUG
            if frameCount % (Int(Self.fps) * 60) == 0 {
                TVStream.log(String(format: "encoder lag %.2f s", Date().timeIntervalSince(at)))
            }
            #endif
        }
    }

    /// Silence, or the looped tone while the finish sounds. iOS needs the audio track
    /// either way: video alone was paused 10 s into the background.
    private func appendAudio(upTo seconds: Double) {
        guard let audio, let audioFormat, audio.isReadyForMoreMediaData else { return }
        let target = Int64(seconds * 44100)
        let count = Int(target - audioFrames)
        guard count > 0 else { return }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: count * 2,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return }
        if sounding, let tone, !tone.isEmpty {
            var chunk = [Int16](repeating: 0, count: count)
            for i in 0..<count {
                chunk[i] = tone[tonePosition]
                tonePosition = (tonePosition + 1) % tone.count
            }
            chunk.withUnsafeBytes { bytes in
                _ = CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2)
            }
        } else {
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2)
        }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: audioFormat,
                                                                   sampleCount: count,
                                                                   presentationTimeStamp: CMTime(value: audioFrames, timescale: 44100),
                                                                   packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if audio.append(sample) { audioFrames = target }
    }

    private static func buffer(pool: CVPixelBufferPool, image: CGImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return buffer
    }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType,
                     segmentReport: AVAssetSegmentReport?) {
        lock.lock(); defer { lock.unlock() }
        if segmentType == .initialization { initData = segmentData; return }
        let duration = segmentReport?.trackReports.first?.duration.seconds ?? Self.segmentSeconds
        segments.append((nextIndex, duration, segmentData))
        nextIndex += 1
        if segments.count > TVStreamPlaylist.kept { segments.removeFirst(segments.count - TVStreamPlaylist.kept) }
    }
}

// MARK: - Server

/// Serves the stream on the Wi-Fi only, under a random path for this session, and only
/// while streaming.
nonisolated final class TVStreamServer: @unchecked Sendable {
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private var listener: NWListener?
    private let files: (String) -> Data?

    init(files: @escaping (String) -> Data?) {
        self.files = files
    }

    /// The stream's address, once listening.
    func start() async throws -> URL {
        guard let host = Self.wifiAddress() else { throw TVStreamError.noWiFi }
        ownAddress = host
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        self.listener = listener
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            // Resumed once, whatever comes first. A listener cancelled before it was
            // ready (a teardown), or left waiting, never resumed it, and the start, the
            // server and the encoder stayed held for good (audit, TV #7).
            let resumed = OSAllocatedUnfairLock(initialState: false)
            func finish(_ result: Result<UInt16, Error>) {
                guard resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(listener.port?.rawValue ?? 0))
                case .failed(let error): finish(.failure(error))
                case .cancelled: finish(.failure(CancellationError()))
                default: break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                // Decided first, then cancelled: a `.ready` landing between a check and
                // the cancel returned a URL for a listener just cancelled (re-audit #4).
                guard resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                listener.cancel()
                continuation.resume(throwing: TVStreamError.noWiFi)
            }
        }
        guard let url = URL(string: "http://\(host):\(port)/\(token)/index.m3u8") else { throw TVStreamError.noWiFi }
        return url
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private let fetchLock = NSLock()
    private var lastRemote: Date?
    /// When something other than this phone last fetched from the stream (the TV).
    var lastRemoteFetch: Date? {
        fetchLock.lock(); defer { fetchLock.unlock() }
        return lastRemote
    }
    private var ownAddress: String?

    private func handle(_ connection: NWConnection) {
        var remote = false
        if case .hostPort(let host, _) = connection.endpoint {
            let peer = "\(host)".split(separator: "%").first.map(String.init) ?? ""
            remote = peer != ownAddress && peer != "127.0.0.1" && peer != "::1"
        }
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else { connection.cancel(); return }
            let line = request.components(separatedBy: "\r\n").first ?? ""
            guard let name = TVStreamPlaylist.requestedFile(line, token: token), let body = files(name) else {
                connection.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                                completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            // Only a request for this stream counts as the TV fetching: anything else on
            // the Wi-Fi reaching the port must not pass for it (the hand-off checks it).
            if remote { fetchLock.lock(); lastRemote = Date(); fetchLock.unlock() }
            let type = name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            var header = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
            header += "Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
            let payload = line.hasPrefix("HEAD") ? Data(header.utf8) : Data(header.utf8) + body
            connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    static func wifiAddress() -> String? {
        var address: String?
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            address = String(cString: host)
        }
        return address
    }
}

nonisolated enum TVStreamError: Error {
    case noWiFi
}

// MARK: - Controller

/// One stream at a time: the timer on a TV, while the person keeps using the phone.
@MainActor
final class TVStream: ObservableObject {
    static let shared = TVStream()

    /// On in every build (owner, 2026-12-12): the background audio mode it needs ships
    /// either way, and App Review rejects one an app doesn't use.
    static let isEnabled = true

    enum State: Equatable {
        case idle
        /// The route picker is up; the stream is getting ready behind it.
        case choosing
        /// A route was picked; waiting for the TV to start playing.
        case connecting
        case showing(device: String)
        /// The TV stopped playing (turned off, picked something else): pick it again.
        case disconnected
        case failed(String)
    }

    /// How far ahead of now each frame is drawn: the TV plays ~6 s behind the newest
    /// segment (owner's pick A, "on time", 2026-12-12).
    static let lead: TimeInterval = 6

    @Published private(set) var state: State = .idle
    @Published private(set) var timerID: String?
    /// The TV is sounding this timer's finish now (phone time): the Showing card offers
    /// Stop. The TV itself goes quiet about `lead` seconds after a Stop.
    @Published private(set) var finishSounding = false
    /// The end this stream took the finish over for (`AlarmController.holdForTV`).
    private var handedOff: (id: String, end: Date)?
    private var stopHandled = false
    private var handOffRefused: Date?

    private var player: AVPlayer?
    private var encoder: TVStreamEncoder?
    private var server: TVStreamServer?
    private var externalObservation: NSKeyValueObservation?
    private var wasExternal = false
    private var connectTimeout: Task<Void, Never>?
    private var finishedSince: Date?
    private var cache: (second: Int, frame: TVStreamEncoder.Frame)?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var watchdog: Task<Void, Never>?
    private var showingSince = Date()
    private var interruptedAt: Date?

    private init() {
        AudioSessionLease.heldByStream = { TVStream.isStreaming }
    }

    /// Read off the main thread (the audio-session queue): set only on the main actor.
    nonisolated(unsafe) private static var isStreaming = false
    /// For Picture in Picture, which never runs beside the stream (they'd share the session).
    nonisolated static var streamingNow: Bool { isStreaming }

    var isActive: Bool { state != .idle && state != .disconnected && !isFailed }
    private var isFailed: Bool { if case .failed = state { return true } else { return false } }

    /// The route picker is about to show: get the stream ready behind it, so the TV can
    /// play as soon as it's picked.
    func prepare(timerID: String) {
        if self.timerID != timerID || player == nil {
            teardown()
            self.timerID = timerID
            Task { await start() }
        }
        state = .choosing
        beginIfPicked()
    }

    private static var isAirPlayRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    /// The route picker went away: play if a TV (or another AirPlay device) was picked,
    /// otherwise put everything away again.
    func pickerDismissed() {
        // The iPhone (or nothing) was picked: nothing is on a TV.
        guard Self.isAirPlayRoute else {
            if state != .idle { stop() }
            return
        }
        if state == .choosing { startPlaying() }
    }

    /// Starts without waiting for the list to close (it can stay open): when a device
    /// is picked (the route changes), or at once when the phone is already set to a TV
    /// from earlier, since picking the same TV again changes nothing iOS reports. If
    /// the person picks the iPhone instead, closing the list stops it.
    private func beginIfPicked() {
        guard state == .choosing, player != nil, Self.isAirPlayRoute else { return }
        startPlaying()
    }

    private func startPlaying() {
        state = .connecting
        player?.play()
        // The route can go live while the picker is still up.
        if player?.isExternalPlaybackActive == true { externalChanged(true); return }
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self] in
            // The Sony took 6–9 s from the pick to its first frame.
            try? await Task.sleep(for: .seconds(25))
            guard let self, !Task.isCancelled, state == .connecting else { return }
            if player?.isExternalPlaybackActive == true { externalChanged(true); return }
            // An AirPlay speaker plays sound only: nothing reached a screen.
            teardown()
            state = .failed(String(localized: "Pick a TV. That device can't show video."))
        }
    }

    func stop() {
        teardown()
        state = .idle
        timerID = nil
    }

    private func start() async {
        do {
            let session = AVAudioSession.sharedInstance()
            // Long-form video: with it, an AlarmKit alarm ringing on the phone left the
            // TV showing (Sony, 2026-12-12); without it, the alarm took the route to the
            // phone's speaker and the TV dropped. Mixing too, where iOS allows it.
            do {
                try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [.mixWithOthers])
            } catch {
                Self.log("long-form + mix refused: \(error)")
                try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            }
            Self.log("session policy=\(session.routeSharingPolicy.rawValue) mix=\(session.categoryOptions.contains(.mixWithOthers))")
            try session.setActive(true)
            Self.isStreaming = true
            let encoder = TVStreamEncoder { [weak self] date in self?.frame(at: date) ?? .init(image: nil, sounding: false) }
            try encoder.start(tone: AlarmTone.selected.url)
            let server = TVStreamServer { [weak encoder] name in encoder?.file(name) }
            self.encoder = encoder
            self.server = server
            let url = try await server.start()
            guard self.server === server else { server.stop(); return }
            // The TV starts three segments back: wait until there are three.
            for _ in 0..<40 where encoder.segmentCount < 3 { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.encoder === encoder else { return }
            let player = makePlayer(url)
            observeInterruptions()
            beginIfPicked()
            // The picker may have closed while this was getting ready.
            if state != .choosing { player.play() }
        } catch TVStreamError.noWiFi {
            teardown()
            state = .failed(String(localized: "Connect this phone to the TV's Wi-Fi."))
        } catch {
            teardown()
            state = .failed(String(localized: "Couldn't start. Try again."))
        }
    }

    /// DEBUG: a short log in this app's defaults, read off the device in tests.
    nonisolated static func log(_ line: String) {
        #if DEBUG
        let stamp = String(format: "%.1f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 10000))
        var lines = UserDefaults.standard.stringArray(forKey: "tvStreamLog") ?? []
        lines.append(stamp + " " + line)
        UserDefaults.standard.set(Array(lines.suffix(300)), forKey: "tvStreamLog")
        #endif
    }

    private func externalChanged(_ active: Bool) {
        Self.log("external \(active) state=\(state)")
        // The phone may still be set to the TV from last time: that reads as active
        // before anything plays. Only a closed picker means the person chose.
        if active && state == .choosing { return }
        if active {
            if player?.rate == 0 { player?.play() }
            wasExternal = true
            connectTimeout?.cancel()
            state = .showing(device: Self.airPlayName() ?? String(localized: "the TV"))
            AlarmController.setShownOnTV(timerID)
            showingSince = Date()
            startWatchdog()
        } else if wasExternal {
            // The TV went off, another device or app took it, or an alarm on this phone
            // moved the sound to its speaker. None of these comes back: after an alarm
            // the route returns to the TV, but neither play() nor a new player reached it
            // again (Sony, 2026-12-12). Turning the TV off also reads as an interruption
            // first; waiting for it to end left a finish the TV was sounding with nothing
            // to ring until the +60 s backup.
            teardown()
            state = .disconnected
        }
    }

    /// The AirPlay device's name. iOS first reports the route as plain "AirPlay" and
    /// fills in the TV's name a moment later (seen on the Sony).
    private static func airPlayName() -> String? {
        let name = AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }?.portName
        return name == nil || name == "AirPlay" ? nil : name
    }

    private func routeChanged() {
        beginIfPicked()
        Self.log("route \(AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }) rate=\(player?.rate ?? -1) ext=\(player?.isExternalPlaybackActive ?? false)")
        guard case .showing = state, let name = Self.airPlayName() else { return }
        state = .showing(device: name)
    }

    /// "Showing" was wrong twice in tests, each time for a different reason. Whatever
    /// the cause, a TV that shows the stream keeps fetching it: if the phone thinks it's
    /// playing and nothing but the phone fetched for 30 s, the TV isn't showing it. (A
    /// pause on the TV's remote pauses the player here too, and is left alone.)
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, case .showing = state, let server, let player else { return }
                let last = server.lastRemoteFetch ?? showingSince
                guard player.rate > 0, Date().timeIntervalSince(last) > 30 else { continue }
                Self.log("watchdog: no fetch from the TV for \(Int(Date().timeIntervalSince(last))) s")
                teardown()
                state = .disconnected
                return
            }
        }
    }

    /// Another sound took the audio: an alarm on this phone, music in another app, or
    /// the TV turning off. Usually external playback ends too and `externalChanged` ends
    /// the stream at once; this catches one that stays interrupted for a minute.
    private func interruptionBegan() {
        let began = Date()
        interruptedAt = began
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.interruptedAt == began, case .showing = self.state else { return }
            // Still interrupted a minute on and not playing on the TV: another app has
            // it, or an alarm still rings with the sound on this phone's speaker (the
            // route isn't AirPlay then, which kept "Showing" up for as long as it rang).
            if self.player?.isExternalPlaybackActive != true {
                Self.log("interrupted: the TV is gone (route \(Self.isAirPlayRoute ? "AirPlay" : "elsewhere"))")
                self.teardown()
                self.state = .disconnected
            }
        }
    }

    /// After an interruption: the TV shows the stream if it plays externally or keeps
    /// fetching it.
    private func verifyStillShowing(after seconds: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, case .showing = self.state, self.interruptedAt == nil, let player = self.player else { return }
            let fetched = self.server?.lastRemoteFetch.map { Date().timeIntervalSince($0) < seconds } ?? false
            if player.isExternalPlaybackActive || fetched { return }
            Self.log("after interruption: the TV didn't come back")
            self.teardown()
            self.state = .disconnected
        }
    }


    private func makePlayer(_ url: URL) -> AVPlayer {
        let player = AVPlayer(playerItem: AVPlayerItem(url: url))
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.isMuted = false
        self.player = player
        externalObservation?.invalidate()
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] player, _ in
            let active = player.isExternalPlaybackActive
            Task { @MainActor in self?.externalChanged(active) }
        }
        return player
    }

    private func observeInterruptions() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.routeChanged() }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                guard let self, self.player != nil else { return }
                Self.log("interruption \(type == .began ? "began" : "ended") rate=\(self.player?.rate ?? -1) ext=\(self.player?.isExternalPlaybackActive ?? false)")
                if type == .began {
                    self.interruptionBegan()
                    return
                }
                self.interruptedAt = nil
                try? AVAudioSession.sharedInstance().setActive(true)
                if self.player?.isExternalPlaybackActive == true { self.player?.play() }
                self.verifyStillShowing(after: 15)
            }
        }
    }

    private func teardown() {
        connectTimeout?.cancel()
        watchdog?.cancel()
        watchdog = nil
        externalObservation?.invalidate()
        externalObservation = nil
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        encoder?.stop()
        encoder = nil
        server?.stop()
        server = nil
        cache = nil
        wasExternal = false
        AlarmController.setShownOnTV(nil)
        interruptedAt = nil
        finishedSince = nil
        finishSounding = false
        if let handedOff {
            // The TV is no longer there to sound it: give the finish back to the phone,
            // ringing now if it already ended (TV off, Stop Showing, Timer switching).
            self.handedOff = nil
            if let stored = TimerStore.loadAll().first(where: { $0.id == handedOff.id }) {
                Self.log("release hand-off remaining=\(stored.remaining)")
                // The session goes inactive below, and with it what kept a locked app
                // running: hold the app up until the phone's alarm is armed.
                let work = UIApplication.shared.beginBackgroundTask(withName: "tv-release")
                Task {
                    await AlarmController.releaseTV(stored)
                    if work != .invalid { UIApplication.shared.endBackgroundTask(work) }
                }
            } else {
                AlarmController.dropTVHold(id: handedOff.id)
            }
        }
        if Self.isStreaming {
            Self.isStreaming = false
            AlarmPlayer.sessionQueue.async {
                // A new stream may have started meanwhile (switching timers).
                guard !AlarmPlayer.shared.isPlaying, !Self.isStreaming else { return }
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    /// The frame the TV will show at `date + lead`, drawn once per second and reused.
    private func frame(at date: Date) -> TVStreamEncoder.Frame {
        let shown = date.addingTimeInterval(Self.lead)
        let second = Int(shown.timeIntervalSince1970.rounded(.down))
        if let cache, cache.second == second { return cache.frame }
        let previous = TVStreamEncoder.Frame(image: cache?.frame.image, sounding: false)
        guard let timerID else { return previous }
        guard let stored = TimerStore.loadAll().first(where: { $0.id == timerID }) else {
            // Deleted: nothing left to show.
            Task { @MainActor in self.stop() }
            return previous
        }
        let showsQR = UserDefaults.standard.object(forKey: DisplayLayout.showsQRKey) as? Bool ?? true
        let content = DisplayContent.make(stored, at: shown)
        // The phone's own clock, not the frame's: the hand-off and Stop must not slip if
        // the encoder runs late.
        trackFinish(content, at: Date())
        manageFinish(stored, at: Date())
        var sounding = Self.soundsFinish(stored, at: shown, acknowledged: TimerStore.isFinishAcknowledged(id: stored.id))
        #if DEBUG
        // Device probe: sound a quiet timer's finish too, with no AlarmKit alarm involved.
        if ProcessInfo.processInfo.arguments.contains("-TVToneAlways") {
            var loud = stored
            loud.alarmEnabled = true
            sounding = Self.soundsFinish(loud, at: shown, acknowledged: TimerStore.isFinishAcknowledged(id: stored.id))
        }
        #endif
        let view = DisplayFrame(payload: stored, showsQR: showsQR, acknowledgedEnd: nil,
                                date: Date(timeIntervalSince1970: Double(second)), size: TVStreamEncoder.size,
                                sounding: sounding, warning: RoomWarning.stored())
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else { return previous }
        if sounding != (cache?.frame.sounding ?? false) { Self.log("sounding \(sounding) shown=\(shown.timeIntervalSince1970)") }
        let frame = TVStreamEncoder.Frame(image: image, sounding: sounding)
        cache = (second, frame)
        return frame
    }

    /// How long the TV sounds a finish nobody stopped (owner's pick 1A, 2026-12-12).
    static let finishSoundLimit: TimeInterval = AlarmController.tvFinishWindow

    /// Seconds before the end the finish is handed to the TV: enough for the AlarmKit
    /// calls, short enough that a TV turned off just before still rings the phone on
    /// time (the hand-off needs a fetch in the last `fetchFreshness` seconds).
    static let handOffLead: TimeInterval = 5
    static let fetchFreshness: TimeInterval = 4

    /// Once a second, on the phone's clock: hands the finish to the TV just before the
    /// end, follows a Stop, and at the end of the minute lets the phone's backup ring.
    private func manageFinish(_ stored: TimerPayload, at now: Date) {
        if let handed = handedOff {
            if handed.id != stored.id || abs(handed.end.timeIntervalSince(stored.endDate)) >= 1 || stored.isPaused {
                // Extended, paused or repeated. A change made in this app re-armed the
                // phone already; one saved by Messages or the notification service didn't,
                // and the old backup would ring at the old end + 60 s. Re-arm from the
                // stored copy either way (the hold no longer matches, so it's dropped).
                Self.log("hand-off over: timer changed")
                handedOff = nil
                finishSounding = false
                Task { await AlarmController.rescheduleAwaiting(for: stored) }
                return
            }
            let stopped = TimerStore.isFinishAcknowledged(id: stored.id)
            finishSounding = !stopped && now >= stored.endDate && now < stored.endDate.addingTimeInterval(Self.finishSoundLimit)
            if stopped, !stopHandled {
                // Stop, Done or the card's ✕: drop the backup alarm (+60 s).
                stopHandled = true
                Self.log("finish stopped: dropping the backup")
                Task { await AlarmController.rescheduleAwaiting(for: stored) }
            } else if !stopped, now >= stored.endDate.addingTimeInterval(Self.finishSoundLimit - 2) {
                // Nobody stopped it (2A): the TV has gone quiet and the phone's backup
                // rings in a moment, which takes the TV anyway. End the stream first.
                handedOff = nil
                finishSounding = false
                if AlarmController.tvBackupPending(id: stored.id) {
                    Self.log("finish unanswered: the phone rings")
                    AlarmController.dropTVHold(id: stored.id)
                } else {
                    // The backup is gone (cancelled elsewhere): ring the phone now instead.
                    Self.log("finish unanswered, no backup: ringing now")
                    Task { await AlarmController.releaseTV(stored) }
                }
                Task { @MainActor in self.stop() }
            }
            return
        }
        // Not handed off (AlarmKit off or refused, or the TV wasn't fetching): the TV
        // still sounds an alarm-on finish, so the card still offers Stop.
        finishSounding = Self.soundsFinish(stored, at: now, acknowledged: TimerStore.isFinishAcknowledged(id: stored.id))
        guard case .showing = state, player?.isExternalPlaybackActive == true,
              let fetched = server?.lastRemoteFetch, now.timeIntervalSince(fetched) < Self.fetchFreshness,
              // AlarmKit allowed, not just wanted: denied, there's no alarm to hand off
              // (seen on the 14 Pro: the attempt only came back refused).
              AlarmController.alarmKitOwnsAlert(for: stored), AlarmController.tvFinishWindowOpen(stored, at: now) else { return }
        let left = stored.endDate.timeIntervalSince(now)
        guard left > 0, left <= Self.handOffLead else { return }
        guard handOffRefused != stored.endDate else { return }
        handedOff = (stored.id, stored.endDate)
        stopHandled = false
        Self.log("hand-off: the TV sounds the finish at \(stored.endDate.timeIntervalSince1970)")
        Task { @MainActor in
            guard await AlarmController.holdForTV(stored) else {
                // No backup could be armed: the phone keeps its on-time alarm, so no Stop
                // here and no self-ending stream at +60 s for a ring that won't come.
                Self.log("hand-off refused: the phone rings at the end")
                if self.handedOff?.id == stored.id { self.handedOff = nil; self.finishSounding = false }
                self.handOffRefused = stored.endDate
                return
            }
        }
    }

    /// The Showing card's Stop: same as the in-app Stop, then the backup goes.
    func stopFinish() {
        guard let timerID else { return }
        TimerStore.acknowledgeFinish(id: timerID)
        finishSounding = false
        NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
    }

    /// Whether the TV sounds the finish in the frame shown at `shown`: a plain timer or
    /// countdown with the alarm on, from its end until Stop or for `finishSoundLimit`.
    /// Decided on the frame's time, not the clock, so the tone starts with "Time's up".
    nonisolated static func soundsFinish(_ payload: TimerPayload, at shown: Date, acknowledged: Bool) -> Bool {
        guard payload.sequence == nil, payload.recurrence == nil, payload.alarmEnabled,
              !payload.isPaused, !acknowledged else { return false }
        let over = shown.timeIntervalSince(payload.endDate)
        return over >= 0 && over < finishSoundLimit
    }

    /// Five minutes after a finish stops counting overtime (Stop, Done, or the hour
    /// passed), the stream ends: nothing on the TV changes after that.
    private func trackFinish(_ content: DisplayContent, at date: Date) {
        guard content.status == .finished, !content.isOvertime else { finishedSince = nil; return }
        let since = finishedSince ?? date
        finishedSince = since
        if date.timeIntervalSince(since) > 300 { Task { @MainActor in self.stop() } }
    }
}

// MARK: - Route picker

/// The system AirPlay picker, laid over a row for the person to tap (an app can't open
/// it, or pick a route, itself).
struct TVRoutePicker: UIViewRepresentable {
    let timerID: String
    /// Laid over a row that draws its own label: the picker takes the tap, unseen.
    var hidden = false

    func makeCoordinator() -> Coordinator { Coordinator(timerID: timerID) }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = hidden ? .clear : .white
        view.activeTintColor = hidden ? .clear : .systemGreen
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        context.coordinator.timerID = timerID
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var timerID: String
        init(timerID: String) { self.timerID = timerID }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated { TVStream.shared.prepare(timerID: timerID) }
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            MainActor.assumeIsolated { TVStream.shared.pickerDismissed() }
        }
    }
}

