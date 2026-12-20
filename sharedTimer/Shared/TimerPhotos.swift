//
//  TimerPhotos.swift
//  Shared (app + Messages; excluded from the Clip, widget and notification service)
//
//  N13 photo backgrounds (owner's pick A, 2026-11-28, https://claude.ai/artifact/Ah5VuSJMj9Akm63cBUKe38):
//  a timer's own photo in place of its sky, on its list card and its screen. Picked with
//  the system PhotosPicker (runs outside the app — no photo-library permission, no usage
//  string). Downscaled to a JPEG file in the App Group, one per timer id; never uploaded,
//  never in a link, share preview, iCloud, home-screen widget or the Watch — the privacy
//  label stays "Data Not Collected". Since 1.0.11 small card copies (TimerCardPhoto) are
//  drawn behind the timer's Live Activity card, blurred while locked. Messages compiles this only because the shared Edit sheet does;
//  it never shows the picker (`EditTimerSheet.showsTagsAndNote`).
//

import CryptoKit
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum TimerPhotos {
    static let changed = Notification.Name("SharedTimerPhotosChanged")
    static let maxPixel: CGFloat = 1600
    nonisolated(unsafe) static var directory: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer")?
        .appendingPathComponent("TimerPhotos", isDirectory: true)
    private static let cache = NSCache<NSString, UIImage>()
    /// Timers known to have no photo — so a card without one doesn't read the disk on
    /// every tick. Cleared for an id on save/remove.
    private static let missingLock = NSLock()
    nonisolated(unsafe) private static var missing = Set<String>()

    static func url(for timerID: String) -> URL? {
        // Timer ids are UUID strings; anything else (path characters) never names a file.
        guard timerID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), !timerID.isEmpty else { return nil }
        return directory?.appendingPathComponent("\(timerID).jpg")
    }

    static func has(_ timerID: String) -> Bool {
        url(for: timerID).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Decoded once and cached: list cards redraw every second.
    static func image(for timerID: String) -> UIImage? {
        if let hit = cache.object(forKey: timerID as NSString) { return hit }
        missingLock.lock(); let known = missing.contains(timerID); missingLock.unlock()
        guard !known else { return nil }
        guard let url = url(for: timerID), let image = UIImage(contentsOfFile: url.path) else {
            missingLock.lock(); missing.insert(timerID); missingLock.unlock()
            return nil
        }
        cache.setObject(image, forKey: timerID as NSString)
        return image
    }

    /// Stores a picked photo (any format ImageIO reads), downscaled. False when it can't
    /// be read or written.
    @discardableResult
    static func save(_ data: Data, for timerID: String) -> Bool {
        guard let url = url(for: timerID), let jpeg = downscaledJPEG(data) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: .atomic)
        } catch { return false }
        TimerCardPhoto.write(fromPhotoAt: url, for: timerID)
        cache.removeObject(forKey: timerID as NSString)
        missingLock.lock(); missing.remove(timerID); missingLock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: timerID) }
        return true
    }

    static func remove(_ timerID: String) {
        guard let url = url(for: timerID) else { return }
        try? FileManager.default.removeItem(at: url)
        TimerCardPhoto.remove(timerID)
        cache.removeObject(forKey: timerID as NSString)
        missingLock.lock(); missing.insert(timerID); missingLock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: timerID) }
    }

    /// Photos of timers no longer stored, and remembered name + length photos past the
    /// newest `maxRemembered`. App only, complete store only (see the caller).
    static func prune(keeping timerIDs: Set<String>, backfillInBackground: Bool = false) {
        guard let dir = directory, let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        var remembered: [(URL, Date)] = []
        for file in files where file.hasSuffix(".jpg") {
            if file.hasPrefix(rememberedPrefix) {
                let url = dir.appendingPathComponent(file)
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                remembered.append((url, date))
                continue
            }
            let id = String(file.dropLast(4))
            if !timerIDs.contains(id) { remove(id) }
        }
        for (url, _) in remembered.sorted(by: { $0.1 > $1.1 }).dropFirst(maxRemembered) {
            try? FileManager.default.removeItem(at: url)
        }
        TimerCardPhoto.prune(keeping: timerIDs, photoURL: { url(for: $0) }, backfillInBackground: backfillInBackground)
    }

    // MARK: Remembered by name + length (owner's call, as for tags and notes)

    static let maxRemembered = 500
    private static let rememberedPrefix = "remembered-"

    /// The photo a name + length (RecentTimer.id) last had. Hashed: the key is free text.
    static func rememberedURL(_ key: String) -> URL? {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent("\(rememberedPrefix)\(hash).jpg")
    }

    /// A timer just started or filed under `key`: its own photo becomes the remembered
    /// one; without one, it gets the remembered photo (started again from Recents).
    static func adopt(timerID: String, recentKey key: String) {
        guard let timerURL = url(for: timerID), let keyURL = rememberedURL(key) else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: timerURL.path) {
            try? fm.removeItem(at: keyURL)
            try? fm.copyItem(at: timerURL, to: keyURL)
        } else if fm.fileExists(atPath: keyURL.path) {
            try? fm.createDirectory(at: timerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: keyURL, to: timerURL)
            // A decode + crop + blur: off the main thread (starting from Recents, Siri).
            DispatchQueue.global(qos: .userInitiated).async {
                TimerCardPhoto.write(fromPhotoAt: timerURL, for: timerID)
                if !FileManager.default.fileExists(atPath: timerURL.path) { TimerCardPhoto.remove(timerID) }
            }
            // Touch it: least recently used goes first.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: keyURL.path)
            cache.removeObject(forKey: timerID as NSString)
            missingLock.lock(); missing.remove(timerID); missingLock.unlock()
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: timerID) }
        }
    }

    /// After a photo change on a timer filed under `key`: the remembered photo follows
    /// (a removed photo removes it too).
    static func remember(timerID: String, recentKey key: String?) {
        guard let key, let timerURL = url(for: timerID), let keyURL = rememberedURL(key) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: keyURL)
        if fm.fileExists(atPath: timerURL.path) { try? fm.copyItem(at: timerURL, to: keyURL) }
    }

    /// The longest side at most `maxPixel`, as JPEG — without decoding the full image.
    static func downscaledJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.82)
    }
}

#if DEBUG && targetEnvironment(simulator)
extension TimerPhotos {
    /// A bright sky-sand-sea picture, for screenshots of text over a light photo.
    static func seedForScreenshots(timerID: String) {
        let size = CGSize(width: 1200, height: 900)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor(red: 0.6, green: 0.83, blue: 0.96, alpha: 1), UIColor(red: 0.97, green: 0.89, blue: 0.71, alpha: 1),
                          UIColor(red: 0.91, green: 0.76, blue: 0.49, alpha: 1)].map(\.cgColor) as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.6, 0.72])!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height * 0.72), options: [.drawsAfterEndLocation])
            UIColor(red: 0.18, green: 0.44, blue: 0.56, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: size.height * 0.72, width: size.width, height: size.height * 0.28))
            UIColor.white.withAlphaComponent(0.95).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 820, y: 90, width: 160, height: 160))
        }
        if let data = image.pngData() { save(data, for: timerID) }
    }
}
#endif

/// A photo filling its frame, darkened top and bottom so white text stays readable on a
/// bright picture.
struct PhotoBackdrop: View {
    let image: UIImage

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
        }
        .overlay {
            LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0),
                                   .init(color: .black.opacity(0.15), location: 0.4),
                                   .init(color: .black.opacity(0.2), location: 0.6),
                                   .init(color: .black.opacity(0.6), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}


/// "Background: Sky / Photo" for New Timer and Edit. `preview` is what's chosen now
/// (nil = the sky); picking loads the photo's data, Remove goes back to the sky.
struct PhotoBackgroundRow: View {
    let preview: UIImage?
    let onPick: (Data) -> Void
    let onRemove: () -> Void
    @State private var item: PhotosPickerItem?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: Sky.ember.stops(drain: 0.2), startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Background")
                Text(preview == nil ? String(localized: "Sky") : String(localized: "Photo"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if preview != nil {
                Button("Remove", role: .destructive) { onRemove() }
                    .buttonStyle(.borderless)
            }
            PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
                Text(preview == nil ? String(localized: "Choose Photo…") : String(localized: "Change…"))
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("photoPicker")
        }
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self) {
                    // Decoded and downscaled off the main thread, like `adopt`: a big
                    // HEIC hitched the sheet, and again at Start/Save, which downscaled
                    // it once more (UI audit B8). Both now work on the small JPEG.
                    let small = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: TimerPhotos.downscaledJPEG(data))
                        }
                    }
                    onPick(small ?? data)
                }
                item = nil
            }
        }
    }
}
