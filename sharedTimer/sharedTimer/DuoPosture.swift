//
//  DuoPosture.swift
//  sharedTimer
//
//  iPhone Duo (1.0.17, owner's picks "Open · Mine" and "Standing · a timer on the
//  counter", 2026-12-21, canvas https://claude.ai/artifact/SwVUpv4SC6nPaqma1UDiy3).
//  Open flat, the tabs become two pages: the list on the left, the picked timer on the
//  right, split at the fold. Standing half open, the picked timer's time fills one
//  page and its controls the other.
//
//  Where the pages split comes from the fold itself: UIKit's `.division` reserved
//  regions (iOS 27.1+), which Apple's header names as the way to lay out around the
//  fold; the hinge (UIHingeInteraction) is read only to tell standing from flat, as
//  the header asks ("don't use hinge updates for layout"). No SwiftUI API exists for
//  either. Earlier iOS and phones without a fold get the phone layout. Only the closed
//  cover (466×678 pt, hinge closed, no division) has been seen in the simulator.
//  DEBUG `-ForceDuoPosture open|stand|closed` fakes a fold down the middle (a Pro Max
//  in landscape then shows the pages); `-DuoReadout` prints what the app sees.
//

import Combine
import SwiftUI
import UIKit

enum HingePosture: Equatable {
    /// No hinge (not a Duo, or iOS before 27.1), or the hinge hasn't said yet.
    case none
    case closed
    case halfOpen
    case open
}

enum DuoLayout: Equatable {
    /// One screen as on every iPhone.
    case phone
    /// Two pages, split at the fold: list | picked timer.
    case spread
    /// Half open with a running or paused timer picked: time | controls.
    case stand
}

enum DuoPosture {
    /// The fake fold's width for DEBUG `-ForceDuoPosture`.
    static let forcedFoldWidth: CGFloat = 24

    /// The fold that splits the pages: a division region running top to bottom, in
    /// window space. Active or not: on the Duo simulator (iOS 27.2) the division reads
    /// inactive whenever the hinge is fully open and active only when bent, but the
    /// owner's pick splits open flat too. A fold across keeps one page.
    static func verticalFold(in regions: [CGRect], screen: CGSize) -> CGRect? {
        regions.first { $0.height > $0.width && $0.minX > 0 && $0.maxX < screen.width }
    }

    /// What to draw. Pure: the fold (in the root view's space), the hinge and whether
    /// the picked timer can stand. iPad keeps its own split; it never comes here.
    static func layout(idiom: UIUserInterfaceIdiom, fold: CGRect?, posture: HingePosture,
                       standable: Bool) -> DuoLayout {
        guard idiom == .phone, fold != nil, posture != .closed else { return .phone }
        return posture == .halfOpen && standable ? .stand : .spread
    }

    /// The left page, the fold and the right page across `width`.
    static func pages(width: CGFloat, fold: CGRect) -> (left: CGFloat, gutter: CGFloat, right: CGFloat) {
        pages(in: CGRect(x: 0, y: 0, width: width, height: 1), fold: fold)
    }

    /// The pages across a container at `frame` (window space; the fold too). A
    /// container narrower than the window (a tab beside the system rail) still
    /// splits at the real fold.
    static func pages(in frame: CGRect, fold: CGRect) -> (left: CGFloat, gutter: CGFloat, right: CGFloat) {
        let width = max(0, frame.width)
        let left = max(0, min(fold.minX - frame.minX, width))
        let gutter = max(0, min(fold.width, width - left, fold.maxX - frame.minX - left))
        return (left, gutter, max(0, width - left - gutter))
    }

    /// How long the hinge must stay half open before Stand: opening or closing passes
    /// through half open, and Stand flashing by would rebuild the timer's screen.
    static let standDwell: TimeInterval = 0.6

    /// Half open long enough to stand. Pure: when it went half open (nil = it isn't).
    static func standSettled(halfOpenSince: Date?, now: Date) -> Bool {
        guard let halfOpenSince else { return false }
        return now.timeIntervalSince(halfOpenSince) >= standDwell
    }

    /// A timer the Stand page can run: counting or paused, started, not finished, and
    /// this phone may change it. Anything else stays on the two pages.
    static func standable(_ payload: TimerPayload?, readOnly: Bool, at date: Date = Date()) -> Bool {
        guard let payload, !readOnly else { return false }
        return !payload.isFinished && !payload.isExpired && !payload.isPending(at: date)
    }

    #if DEBUG
    /// `-ForceDuoPosture open|stand|closed`.
    static var forcedPosture: HingePosture? {
        switch UserDefaults.standard.string(forKey: "ForceDuoPosture") {
        case "open": return .open
        case "stand": return .halfOpen
        case "closed": return .closed
        default: return nil
        }
    }
    static var showsReadout: Bool { UserDefaults.standard.bool(forKey: "DuoReadout") }
    #else
    static var forcedPosture: HingePosture? { nil }
    static var showsReadout: Bool { false }
    #endif
}

/// The fold and hinge as the app sees them, kept by a `HingeReader` behind the root.
/// Publishes only what changes the layout: hinge angles stream while it moves.
@MainActor
final class HingeMonitor: ObservableObject {
    static let shared = HingeMonitor()
    /// Closed, open, or half open long enough to stand (`DuoPosture.standDwell`).
    @Published private(set) var posture: HingePosture = DuoPosture.forcedPosture ?? .none
    /// Division regions, active or not, in window space, margins included.
    @Published private(set) var divisions: [CGRect] = []
    private var halfOpenSince: Date?
    private var settleTask: Task<Void, Never>?

    func update(divisions: [CGRect]) {
        if self.divisions != divisions { self.divisions = divisions }
    }

    /// The fold to split at: the real one, or DEBUG's fake one down the middle.
    func fold(screen: CGSize) -> CGRect? {
        if let forced = DuoPosture.forcedPosture {
            guard forced != .closed, screen.width > 0 else { return nil }
            let w = DuoPosture.forcedFoldWidth
            return CGRect(x: (screen.width - w) / 2, y: 0, width: w, height: screen.height)
        }
        return DuoPosture.verticalFold(in: divisions, screen: screen)
    }

    func update(hinge reported: HingePosture) {
        if let forced = DuoPosture.forcedPosture {
            if posture != forced { posture = forced }
            return
        }
        guard reported == .halfOpen else {
            halfOpenSince = nil
            settleTask?.cancel()
            if posture != reported { posture = reported }
            return
        }
        // Half open: read as open until it has stayed there for the dwell.
        if halfOpenSince == nil { halfOpenSince = Date() }
        if DuoPosture.standSettled(halfOpenSince: halfOpenSince, now: Date()) {
            if posture != .halfOpen { posture = .halfOpen }
            return
        }
        if posture == .closed || posture == .none { posture = .open }
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(DuoPosture.standDwell))
            guard !Task.isCancelled, let self, self.halfOpenSince != nil else { return }
            self.posture = .halfOpen
        }
    }
}

/// DEBUG `-DuoReadout`: the raw hinge and every division region, inactive ones too, so
/// one screenshot from the real open screen says what the layout gate sees.
@MainActor
final class HingeReadings: ObservableObject {
    static let shared = HingeReadings()
    @Published var hinge = "none"
    @Published var regions = "none"
}

/// Reads the fold's division regions on every layout pass (UIKit lays it out again
/// when they change) and carries the UIHingeInteraction.
private final class FoldReaderView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let all = reservedRegions(kind: .division, options: .includeInactive)
            let frames = all.map { convert($0.frame, to: nil) }
            let described = all.isEmpty ? "none" : all.map { "\(Int($0.frame.minX))+\(Int($0.frame.width))×\(Int($0.frame.height))\($0.isActive ? "" : " inactive")" }.joined(separator: ", ")
            Task { @MainActor in
                HingeMonitor.shared.update(divisions: frames)
                if DuoPosture.showsReadout { HingeReadings.shared.regions = described }
            }
        }
        #endif
    }
}

/// A clear view behind the root, filling the screen (`ignoresSafeArea`), so its space
/// is the root's: it reports the fold and the hinge for the screen it's on.
struct HingeReader: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = FoldReaderView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { _, update in
                let hinge = update.hinge
                let posture: HingePosture
                let raw: String
                switch hinge?.status {
                case .closed?: posture = .closed; raw = "closed"
                case .partiallyOpen?: posture = .halfOpen; raw = "partiallyOpen"
                case .fullyOpen?: posture = .open; raw = "fullyOpen"
                default: posture = .none; raw = hinge == nil ? "no hinge" : "unknown"
                }
                let degrees = hinge.map { Int((Double($0.angle) * 180 / .pi).rounded()) }
                Task { @MainActor in
                    HingeMonitor.shared.update(hinge: posture)
                    if DuoPosture.showsReadout { HingeReadings.shared.hinge = raw + (degrees.map { " \($0)°" } ?? "") }
                }
            }
            view.addInteraction(interaction)
        }
        #endif
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// DEBUG `-DuoReadout`: the size, size classes, idiom and hinge the app sees, for a
/// screenshot from the real device (the simulator only shows the closed cover).
struct DuoReadout: View {
    let screen: CGSize
    let layout: DuoLayout
    let fold: CGRect?
    @ObservedObject var readings = HingeReadings.shared
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        let idiom = UIDevice.current.userInterfaceIdiom == .phone ? "phone" : "\(UIDevice.current.userInterfaceIdiom.rawValue)"
        Text(verbatim: "\(Int(screen.width))×\(Int(screen.height)) · h \(horizontal == .regular ? "R" : "C") v \(vertical == .regular ? "R" : "C") · \(idiom) · hinge \(readings.hinge) · divisions \(readings.regions) · fold \(fold.map { "\(Int($0.minX))+\(Int($0.width))" } ?? "none") · \(layout)")
            .font(.caption2.monospaced())
            .foregroundStyle(.white)
            .padding(6)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false)
            .accessibilityIdentifier("duoReadout")
    }
}

/// Standing: where the fold is (window space).
struct DuoStand {
    let fold: CGRect
}

private struct DuoStandKey: EnvironmentKey {
    static let defaultValue: DuoStand? = nil
}

extension EnvironmentValues {
    /// Set while standing: the detail screen draws its Stand page (time on one page,
    /// controls on the other), split at the fold. Nil everywhere else.
    var duoStand: DuoStand? {
        get { self[DuoStandKey.self] }
        set { self[DuoStandKey.self] = newValue }
    }
}
