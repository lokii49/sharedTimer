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

    /// The fold that splits the pages: an active division region running top to
    /// bottom. A fold across (the open screen held the other way) keeps one page.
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
        let left = max(0, min(fold.minX, width))
        let gutter = max(0, min(fold.width, width - left))
        return (left, gutter, max(0, width - left - gutter))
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
@MainActor
final class HingeMonitor: ObservableObject {
    static let shared = HingeMonitor()
    @Published private(set) var posture: HingePosture = DuoPosture.forcedPosture ?? .none
    /// Active division regions, in the reader's (the root view's) space, margins included.
    @Published private(set) var divisions: [CGRect] = []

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
    /// Radians, for the DEBUG readout only.
    @Published private(set) var angle: Double?
    @Published private(set) var rawStatus = "none"

    func update(posture: HingePosture, angle: Double?, raw: String) {
        rawStatus = raw
        self.angle = angle
        if let forced = DuoPosture.forcedPosture {
            if self.posture != forced { self.posture = forced }
            return
        }
        if self.posture != posture { self.posture = posture }
    }
}

/// Reads the fold's division regions on every layout pass (UIKit lays it out again
/// when they change) and carries the UIHingeInteraction.
private final class FoldReaderView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let frames = reservedRegions(kind: .division).filter(\.isActive).map(\.frame)
            Task { @MainActor in HingeMonitor.shared.update(divisions: frames) }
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
                let angle = hinge.map { Double($0.angle) }
                Task { @MainActor in HingeMonitor.shared.update(posture: posture, angle: angle, raw: raw) }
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
    @ObservedObject var hinge = HingeMonitor.shared
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        let idiom = UIDevice.current.userInterfaceIdiom == .phone ? "phone" : "\(UIDevice.current.userInterfaceIdiom.rawValue)"
        Text(verbatim: "\(Int(screen.width))×\(Int(screen.height)) · h \(horizontal == .regular ? "R" : "C") v \(vertical == .regular ? "R" : "C") · \(idiom) · hinge \(hinge.rawStatus)\(hinge.angle.map { String(format: " %.0f°", $0 * 180 / .pi) } ?? "") · fold \(fold.map { "\(Int($0.minX))+\(Int($0.width))" } ?? "none") · \(layout)")
            .font(.caption2.monospaced())
            .foregroundStyle(.white)
            .padding(6)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false)
            .accessibilityIdentifier("duoReadout")
    }
}

private struct DuoStandFoldKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}

extension EnvironmentValues {
    /// Set while standing: the detail screen draws its Stand page (time on one page,
    /// controls on the other), split at this fold. Nil everywhere else.
    var duoStandFold: CGRect? {
        get { self[DuoStandFoldKey.self] }
        set { self[DuoStandFoldKey.self] = newValue }
    }
}
