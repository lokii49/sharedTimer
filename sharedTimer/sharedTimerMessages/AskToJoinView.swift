import SwiftUI

/// Opening a per-person share this person isn't on (an invite someone else already used,
/// or a forwarded link): ask the owner to let them in. Full-height screen in place of the
/// two alerts Messages used to show (owner's pick, canvas row "Messages: opening a link
/// someone already used", 2026-12-09). The ask itself is `onAsk`; this view only shows
/// where it stands.
struct AskToJoinView: View {
    enum Step: Equatable { case ask, sending, waiting, failed }

    let label: String
    let ownerName: String?
    /// Sends the request; true when iCloud took it.
    let onAsk: () async -> Bool
    let onClose: () -> Void
    /// Forgets the request on this phone (nothing tells the asker about a refusal).
    var onStopWaiting: (() -> Void)?

    @State private var step: Step
    @State private var problem: ShareInvites.ICloudProblem?

    init(label: String, ownerName: String?, step: Step = .ask,
         onAsk: @escaping () async -> Bool, onClose: @escaping () -> Void, onStopWaiting: (() -> Void)? = nil) {
        self.label = label
        self.ownerName = ownerName
        self.onAsk = onAsk
        self.onClose = onClose
        self.onStopWaiting = onStopWaiting
        _step = State(initialValue: step)
    }

    private var owner: String { ownerName ?? String(localized: "the owner") }

    var body: some View {
        // Scrolls only when it must (largest text sizes, compact height): the buttons
        // stay reachable instead of being pushed off the bottom.
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    header
                    timerCard
                    Spacer(minLength: 12)
                    message
                    Spacer(minLength: 12)
                    buttons
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Sky.room)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Color(red: 0.2, green: 0.07, blue: 0.35), Color(red: 1, green: 0.6, blue: 0.32)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text("Timer").font(.headline)
            Spacer()
        }
    }

    private var timerCard: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 14)
                .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.16, blue: 0.35),
                                              Color(red: 0.29, green: 0.23, blue: 0.55),
                                              Color(red: 0.77, green: 0.42, blue: 0.54)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).font(.headline).lineLimit(2)
                if let ownerName {
                    Text("From \(ownerName)").font(.subheadline).foregroundStyle(.white.opacity(0.66))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private var message: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Sky.overtimeInk)
                .frame(width: 72, height: 72)
                .background(Color.white.opacity(0.09), in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            switch step {
            case .ask, .sending:
                primary(String(localized: "Ask to Join"), busy: step == .sending) { ask() }
                secondary(String(localized: "Not Now"), action: onClose)
            case .waiting:
                secondary(String(localized: "Done"), action: onClose)
                // A refusal never reaches the asker: asking again stays possible, and
                // so does giving up (it waited two weeks with no way out, audit H3).
                HStack(spacing: 10) {
                    secondary(String(localized: "Ask Again")) { ask() }
                    if let onStopWaiting { secondary(String(localized: "Stop Waiting"), action: onStopWaiting) }
                }
            case .failed:
                primary(String(localized: "Try Again"), busy: false) { ask() }
                secondary(String(localized: "Not Now"), action: onClose)
            }
        }
    }

    private func primary(_ title: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(Sky.room) }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(Sky.room)
            .background(Color.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(busy ? String(localized: "Sending request") : title)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(.white)
                .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(step == .sending)
    }

    private func ask() {
        step = .sending
        Task { @MainActor in
            problem = await ShareInvites.iCloudProblem()
            guard problem == nil else { step = .failed; return }
            step = await onAsk() ? .waiting : .failed
        }
    }

    private var icon: String {
        switch step {
        case .ask, .sending: "person.badge.plus"
        case .waiting: "clock"
        case .failed: "exclamationmark.icloud"
        }
    }

    private var title: String {
        switch step {
        case .ask, .sending: String(localized: "Ask to join")
        case .waiting: String(localized: "Waiting for \(owner)")
        case .failed: String(localized: "Couldn't send the request")
        }
    }

    private var detail: String {
        switch step {
        case .ask, .sending:
            String(localized: "Each invite to “\(label)” is for one person. Ask \(owner) to let you in; they choose what you can do.")
        case .waiting:
            String(localized: "They get your request now. “\(label)” shows up in Timer when they let you in.")
        case .failed:
            ShareInvites.failureText(for: problem)
        }
    }
}
