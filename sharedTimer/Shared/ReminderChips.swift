//
//  ReminderChips.swift
//  Shared
//
//  The "Heads-up" chips of the compose and edit sheets (app and Messages). Split out of
//  TimerReminders.swift so the notification service can compile the planning half and
//  re-plan a timer's reminders when a friend extends or resumes it (deeper audit G7).
//

import SwiftUI

/// The "Heads-up" chip row for the compose and edit sheets' "When it ends" section.
struct ReminderChips: View {
    let kind: TimerKind
    /// The run these reminders are for — dims ones that don't fit.
    let span: TimeInterval
    /// A repeating countdown's rule: its later occurrences decide what fits too.
    var repeating: AnnualRecurrence.Frequency? = nil
    /// A countdown's end: "1 day before" is judged by the clock (`fits(span:endingAt:)`).
    /// Nil judges by `span` alone.
    var end: Date? = nil
    /// A repeating countdown's own time zone (nil: this phone's).
    var timeZoneID: String? = nil
    @Binding var selection: Set<TimerReminder>

    private func fits(_ reminder: TimerReminder, repeating: AnnualRecurrence.Frequency?) -> Bool {
        guard let end else { return reminder.fits(span: span, repeating: repeating) }
        var calendar = Calendar.current
        if let zone = timeZoneID.flatMap(TimeZone.init(identifier:)) { calendar.timeZone = zone }
        return reminder.fits(span: span, endingAt: end, repeating: repeating, calendar: calendar)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Heads-up").font(.subheadline)
            ChipFlowLayout(spacing: 8) {
                ForEach(TimerReminder.choices(for: kind)) { reminder in
                    let on = selection.contains(reminder)
                    let fits = fits(reminder, repeating: kind == .countdown ? repeating : nil)
                    Button {
                        if on { selection.remove(reminder) } else { selection.insert(reminder) }
                    } label: {
                        Text(reminder.title)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(on ? kind.accentColor.opacity(0.85) : .white.opacity(0.14), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!fits)
                    .opacity(fits ? 1 : 0.4)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            // A repeating countdown's chip stays pickable when this occurrence is too
            // close for it (Claude's pick, delegated by the owner 2026-12-11): say so,
            // since a pickable chip otherwise means it will remind.
            if kind == .countdown, repeating != nil,
               selection.contains(where: { !fits($0, repeating: nil) && fits($0, repeating: repeating) }) {
                Text("Too close to remind this time. It will from the next one on.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ReminderNextTime")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Left-aligned wrapping row of chips — fills a line, then wraps to the next.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
