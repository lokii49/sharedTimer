import SwiftUI

/// iPhone Duo (1.0.17). Open, the app is regular × regular: each tab shows its list
/// beside the picked timer in Apple's split arrangement, which keeps both panes clear
/// of the fold when the phone bends and lets them meet at the centre when it lies
/// flat (the fold region exists only while bent). Closed (the cover, compact ×
/// regular) it is the phone. No hinge or fold code of our own: Apple's Human
/// Interface Guidelines ask for small moves as the phone folds, and the arrangement
/// makes them.
enum DuoPosture {
    /// Two panes: an iPhone-layout window that is regular both ways. The open Duo
    /// (and a large iPhone Mirroring window); never the cover (compact × regular), a
    /// Pro Max turned (regular × compact) or the iPad, which has its own split.
    static func spreads(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?,
                        iPadLayout: Bool) -> Bool {
        !iPadLayout && horizontal == .regular && vertical == .regular
    }

    #if DEBUG
    /// `-DuoReadout YES`: size, size classes, hinge and layout across the top.
    static var showsReadout: Bool { UserDefaults.standard.bool(forKey: "DuoReadout") }
    #else
    static var showsReadout: Bool { false }
    #endif
}

/// The list and the picked timer side by side on the open Duo: Apple's split
/// arrangement (iOS 27.1+), which divides at the fold when bent and down the middle
/// when flat. Earlier systems (never the Duo) get two halves.
struct DuoSplit<Primary: View, Secondary: View>: View {
    @ViewBuilder let primary: Primary
    @ViewBuilder let secondary: Secondary

    var body: some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            ArrangementView { primary } secondary: { secondary }
                .arrangementViewStyle(.split)
        } else {
            halves
        }
        #else
        halves
        #endif
    }

    private var halves: some View {
        HStack(spacing: 0) {
            primary.frame(maxWidth: .infinity)
            secondary.frame(maxWidth: .infinity)
        }
    }
}

/// DEBUG `-DuoReadout`: what the app sees, for a screenshot from the real device.
struct DuoReadout: View {
    let screen: CGSize
    let spread: Bool
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var hinge = "none"

    var body: some View {
        Text("\(Int(screen.width))×\(Int(screen.height)) · h \(horizontal == .regular ? "R" : "C") v \(vertical == .regular ? "R" : "C") · hinge \(hinge) · \(spread ? "spread" : "phone")")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityIdentifier("duoReadout")
            .allowsHitTesting(false)
            .modifier(HingeText(text: $hinge))
    }
}

private struct HingeText: ViewModifier {
    @Binding var text: String
    func body(content: Content) -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, new in
                text = new.hinge.map { hinge in
                    let status = hinge.status == .fullyOpen ? "open" : hinge.status == .partiallyOpen ? "half" : "closed"
                    return "\(status) \(Int(hinge.angle.degrees.rounded()))°"
                } ?? "none"
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// iPhone Duo open: keeps a floating piece (a toast, the Time's up banner, the New
/// panel) over the list's pane, so it never sits across the fold. `frame` is the
/// list pane's, in window space; nil anywhere else leaves the piece as it is.
struct DuoListPane: ViewModifier {
    let frame: CGRect?

    func body(content: Content) -> some View {
        if let frame, frame.width > 0 {
            content
                .frame(width: frame.width)
                .padding(.leading, frame.minX)
                .frame(maxWidth: .infinity, alignment: .leading)
                .ignoresSafeArea(.container, edges: .horizontal)
        } else {
            content
        }
    }
}

/// iPhone Duo open: the list pane's own horizontal safe area, measured outside its
/// navigation stack. nil everywhere else.
private struct DuoPaneInsetsKey: EnvironmentKey {
    static let defaultValue: EdgeInsets? = nil
}

extension EnvironmentValues {
    var duoPaneInsets: EdgeInsets? {
        get { self[DuoPaneInsetsKey.self] }
        set { self[DuoPaneInsetsKey.self] = newValue }
    }
}

/// iPhone Duo open: inside the list pane's navigation stack the system hands the
/// content the whole window's trailing safe area (the tab rail's 84 pt at the far right
/// of the screen), though the pane ends at the middle, so every card came out 84 pt
/// narrower with a dark band before the timer (iOS 27.3 simulator, flat and bent). The
/// stack's root takes the pane's own insets instead. Off the open Duo it does nothing.
struct DuoPaneSafeArea: ViewModifier {
    @Environment(\.duoPaneInsets) private var insets

    func body(content: Content) -> some View {
        if let insets {
            content
                .safeAreaPadding(.leading, insets.leading)
                .safeAreaPadding(.trailing, insets.trailing)
                .ignoresSafeArea(.container, edges: .horizontal)
        } else {
            content
        }
    }
}

extension View {
    /// See `DuoPaneSafeArea`: on each root and pushed screen of a list pane's stack.
    func duoPaneSafeArea() -> some View { modifier(DuoPaneSafeArea()) }
}
