//
//  SequencePlanBar.swift
//  sharedTimer
//
//  One loop of a scheduled sequence as a strip of phases, each as wide as its share of
//  the loop, in its phase's sky family, every other one lighter (1.0.14 D4 B, Claude's pick). Detail screen only: the list card is a fixed
//  104 pt, and Messages and the Clip show the end time as text instead.
//

import SwiftUI

struct SequencePlanBar: View {
    let phases: [SequencePhase]

    /// Past this many phases the strip would be slivers; the caption above already
    /// says how many there are.
    static let maxPhases = 12
    /// A 5-second phase beside a 16-hour one still gets a visible segment.
    private static let minWidth: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            let widths = Self.widths(for: phases.map(\.duration), total: geometry.size.width, spacing: 4, minimum: Self.minWidth)
            HStack(spacing: 4) {
                ForEach(Array(zip(phases.indices, widths)), id: \.0) { index, width in
                    segment(phases[index], at: index, width: width)
                }
            }
        }
        .frame(height: 34)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Each loop"))
        .accessibilityValue(Text(verbatim: phases.map { "\($0.label), \(Self.spoken($0.duration))" }.joined(separator: "; ")))
    }

    private func segment(_ phase: SequencePhase, at index: Int, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            // Neighbours in the same sky family (every phase under an hour is ember)
            // would merge into one bar: every other segment is lighter.
            .fill(Self.color(for: phase.duration).opacity(index.isMultiple(of: 2) ? 0.95 : 0.6))
            .overlay(alignment: .leading) {
                // Name and length, else the name, else nothing: a clipped "Work…" hid
                // the length anyway. The line under the start time and VoiceOver still
                // name every phase.
                ViewThatFits(in: .horizontal) {
                    segmentText("\(phase.label) \(RecentTimer.lengthText(phase.duration))")
                    segmentText(phase.label)
                    Color.clear.frame(width: 0, height: 0)
                }
                .padding(.horizontal, 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .frame(width: width)
    }

    private func segmentText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// The phase's own sky, as it will look when it starts: ember under an hour, dusk
    /// under a day, night beyond (the middle stop of each fresh family).
    private static func color(for duration: TimeInterval) -> Color {
        let family = duration < 3600 ? Sky.ember : (duration < 86400 ? Sky.dusk : Sky.night)
        return family.stops(drain: 0)[1]
    }

    private static func spoken(_ duration: TimeInterval) -> String {
        Duration.seconds(max(0, duration.rounded())).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
    }

    /// Widths proportional to `durations`, none under `minimum`, filling `total` less the
    /// gaps. Pure, for the unit test.
    static func widths(for durations: [TimeInterval], total: CGFloat, spacing: CGFloat, minimum: CGFloat) -> [CGFloat] {
        guard !durations.isEmpty else { return [] }
        let available = max(0, total - spacing * CGFloat(durations.count - 1))
        var fixed = Set<Int>()
        // Pin segments that would fall under the minimum, then share the rest out again.
        while true {
            let free = available - minimum * CGFloat(fixed.count)
            let sum = durations.indices.filter { !fixed.contains($0) }.reduce(0) { $0 + max(0, durations[$1]) }
            let widths = durations.indices.map { i -> CGFloat in
                if fixed.contains(i) { return minimum }
                return sum > 0 ? free * CGFloat(max(0, durations[i]) / sum) : free / CGFloat(durations.count - fixed.count)
            }
            let under = durations.indices.filter { !fixed.contains($0) && widths[$0] < minimum }
            if under.isEmpty || fixed.count + under.count == durations.count {
                return under.isEmpty ? widths : durations.map { _ in available / CGFloat(durations.count) }
            }
            fixed.formUnion(under)
        }
    }
}
