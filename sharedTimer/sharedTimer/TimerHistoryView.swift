//
//  TimerHistoryView.swift
//  sharedTimer
//
//  The History screen. 1.0.7 (mockup D9 · A) listed every run as a muted sky card;
//  1.0.10 (owner's pick A, https://claude.ai/artifact/UACWYmfb7fzjSVR77LZUim) groups
//  runs of the same timer on the same day (name + kind + length + repeat) into one
//  light row "Pasta ×3", with a round ↻ (Run again: a timer at its length, a sequence
//  from phase 1) or ↗ (Open a yearly countdown still stored). Tap a group for its runs.
//  Swipe → Forget (a group asks first), with a 5 s Undo toast; Clear sits in the ⋯ menu;
//  Stats is a labelled button. Opened from the clock button on the Timers toolbar.
//

import SwiftUI

struct TimerHistoryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False as a tab: nothing to dismiss.
    var showsDone = true
    let onRunAgain: (TimerPayload) -> Void
    let onOpen: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [TimerHistoryEntry] = TimerHistory.all()
    @State private var confirmingClear = false
    @State private var confirmingForget: TimerHistory.Group?
    /// The runs just forgotten, for the Undo toast (same 5 s as the main list).
    @State private var forgotten: (entries: [TimerHistoryEntry], title: String)?
    @State private var undoTask: Task<Void, Never>?
    /// G5: History's List / Stats switch.
    @State private var showingStats = false
    /// As a tab, the gear on the left (G5); the tab bar owns "+".
    var onSettings: (() -> Void)?

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("No history yet", systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("Finished timers show up here for 90 days. They stay on this iPhone.")
                    }
                } else {
                    VStack(spacing: 0) {
                        viewSwitch
                        if showingStats {
                            TimerStatsView(embedded: true)
                        } else {
                            runsList
                        }
                    }
                }
            }
            .background(GlassRoomBackground())
            .overlay(alignment: .bottom) { undoToast }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(showsDone ? .inline : .large)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationDestination(for: TimerHistory.Group.self) { group in
                groupDetail(group)
            }
            .toolbar {
                if showsDone {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                if let onSettings {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onSettings) { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                    }
                }
                if !entries.isEmpty && !showingStats {
                    // Clear left the toolbar's main capsule, where it sat beside Stats:
                    // a menu item with its confirmation.
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button(role: .destructive) { confirmingClear = true } label: {
                                Label("Clear History", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel(String(localized: "More"))
                    }
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    TimerHistory.clear()
                    entries = []
                }
            }
            .confirmationDialog(confirmingForget.map { String(localized: "Forget every “\($0.latest.label)” run from this day?") } ?? "",
                                isPresented: Binding(get: { confirmingForget != nil }, set: { if !$0 { confirmingForget = nil } }),
                                titleVisibility: .visible) {
                Button("Forget", role: .destructive) {
                    if let group = confirmingForget { forget(group.entries) }
                    confirmingForget = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: TimerHistory.changed)) { _ in
                entries = TimerHistory.all()
            }
        }
    }

    /// G5's grouped glass panel, row by row (a List row can't take `.glassPane`).
    private static var rowGlass: some View {
        Color(red: 0.086, green: 0.071, blue: 0.125).opacity(0.52).overlay(.ultraThinMaterial.opacity(0.5))
    }

    /// G5's List / Stats switch: a glass track, the shown side white.
    private var viewSwitch: some View {
        HStack(spacing: 0) {
            switchButton("List", on: !showingStats, id: "historyListButton") { showingStats = false }
            switchButton("Stats", on: showingStats, id: "statsButton") { showingStats = true }
        }
        .padding(3)
        .glassPane(radius: 20)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func switchButton(_ title: LocalizedStringKey, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(on ? .semibold : .medium))
                .foregroundStyle(on ? GlassRoom.ink : .white)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background { if on { Capsule().fill(.white) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }

    /// G5: each day's runs on one glass panel.
    private var runsList: some View {
        List {
            ForEach(TimerHistory.grouped(entries), id: \.day) { section in
                Section {
                    ForEach(section.groups) { group in
                        groupRow(group)
                    }
                } header: {
                    Text(dayTitle(section.day))
                        .glassSectionTitle()
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
            }
            if let start = TimerHistory.dataStart(entries) {
                Section {
                    Text("Since \(start.formatted(date: .abbreviated, time: .omitted)) · History keeps 90 days, up to 200 runs.")
                        .font(.footnote)
                        .foregroundStyle(GlassRoom.sub)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
    }

    @ViewBuilder
    private func groupRow(_ group: TimerHistory.Group) -> some View {
        let row = HistoryRow(entry: group.latest, count: group.entries.count, action: action(for: group.latest))
        Group {
            if group.entries.count > 1 {
                // Tapping the row opens its runs; the link sits behind it so the row
                // keeps the full width (no system chevron outside the card) and ↻ stays tappable.
                row.background(NavigationLink(value: group) { EmptyView() }.opacity(0))
            } else {
                row
            }
        }
        .listRowBackground(Self.rowGlass)
        .listRowSeparatorTint(.white.opacity(0.1))
        .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 10))
        // No full swipe: Forget is a tap after the swipe, with Undo after.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                if group.entries.count > 1 { confirmingForget = group } else { forget(group.entries) }
            } label: {
                Label("Forget", systemImage: "trash")
            }
            .tint(.red)
        }
    }

    private func groupDetail(_ group: TimerHistory.Group) -> some View {
        let current = group.entries.filter { run in entries.contains { $0.id == run.id } }
        return List {
            ForEach(current) { entry in
                HistoryRow(entry: entry, action: action(for: entry))
                    .listRowBackground(Self.rowGlass)
                    .listRowSeparatorTint(.white.opacity(0.1))
                    .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 10))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { forget([entry]) } label: {
                            Label("Forget", systemImage: "trash")
                        }
                        .tint(.red)
                    }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(GlassRoomBackground())
        .overlay(alignment: .bottom) { undoToast }
        .navigationTitle(group.latest.label)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var undoToast: some View {
        if let forgotten {
            HStack(spacing: 14) {
                Text(forgotten.title).lineLimit(1)
                Button("Undo") {
                    TimerHistory.restore(forgotten.entries)
                    self.forgotten = nil
                    undoTask?.cancel()
                }
                .fontWeight(.semibold)
            }
            .font(.subheadline)
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: Capsule())
            .padding(.bottom, 12)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func forget(_ runs: [TimerHistoryEntry]) {
        guard let first = runs.first else { return }
        TimerHistory.remove(ids: Set(runs.map(\.id)))
        entries = TimerHistory.all()
        withAnimation { forgotten = (runs, String(localized: "Forgot “\(first.label)”")) }
        undoTask?.cancel()
        UndoWindow.announce(String(localized: "Forgot “\(first.label)”"))
        undoTask = Task {
            try? await Task.sleep(for: .seconds(UndoWindow.seconds))
            guard !Task.isCancelled else { return }
            withAnimation { forgotten = nil }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func action(for entry: TimerHistoryEntry) -> HistoryRow.Action? {
        if entry.yearly {
            return TimerStore.loadAll().contains { $0.id == entry.timerID }
                ? .init(title: "Open", systemImage: "arrow.up.forward") { onOpen(entry.timerID); dismiss() }
                : nil
        }
        guard entry.canRunAgain, let payload = entry.runAgainPayload() else { return nil }
        return .init(title: "Run again", systemImage: "arrow.clockwise") { onRunAgain(payload); dismiss() }
    }
}

/// One History row (pick A): a small dot in the colours the run ended on, the name
/// (×n when several runs of the same timer that day fold together), what it was and
/// when, and a round ↻ / ↗ — light, so a busy day isn't a wall of skies.
struct HistoryRow: View {
    struct Action {
        let title: LocalizedStringKey
        var systemImage = "arrow.clockwise"
        let run: () -> Void
    }

    let entry: TimerHistoryEntry
    var count = 1
    let action: Action?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(entry: TimerHistoryEntry, count: Int = 1, action: Action?) {
        self.entry = entry
        self.count = count
        self.action = action
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(count > 1 ? "\(entry.label) ×\(count)" : entry.label)
                        .font(.body.weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    if let repeatTag = entry.repeatTag { pill(repeatTag) }
                }
                // G5: what it was on the left, when on the right; one line at
                // accessibility sizes, where a second column has no room.
                Text(typeSize.isAccessibilitySize ? subtitle : kindText)
                    .font(.footnote)
                    .foregroundStyle(GlassRoom.sub)
                    .lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
            }
            Spacer(minLength: 8)
            if !typeSize.isAccessibilitySize {
                Text(time)
                    .font(.footnote)
                    .foregroundStyle(GlassRoom.sub)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            if let action {
                Button(action: action.run) {
                    Image(systemName: action.systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .glassPane(radius: 22, light: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(action.title))
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var time: String { entry.endedAt.formatted(date: .omitted, time: .shortened) }

    /// G5's left line: "4m timer", "8m each", "Sequence · 1h", "Countdown".
    private var kindText: String {
        if entry.sequence != nil { return String(localized: "Sequence · \(lengthText)") }
        if entry.kind == .countdown { return String(localized: "Countdown") }
        return count > 1 ? String(localized: "\(lengthText) each") : String(localized: "\(lengthText) timer")
    }

    /// The whole line, with its time: spoken, and shown at accessibility sizes.
    private var subtitle: String {
        // No "4 phases" (an English plural built in code): the sequence's length instead.
        if entry.sequence != nil {
            return count > 1
                ? String(localized: "Sequence · \(lengthText) · last \(time)")
                : String(localized: "Sequence · \(lengthText) · \(time)")
        }
        if entry.kind == .countdown { return String(localized: "Countdown · reached \(time)") }
        return count > 1 ? String(localized: "\(lengthText) each · last \(time)") : String(localized: "\(lengthText) · ended \(time)")
    }

    private var accessibilityText: String {
        count > 1
            ? String(localized: "\(entry.label), \(subtitle), runs: \(count)")
            : String(localized: "\(entry.label), \(subtitle)")
    }

    /// "10 min", or "10 min (8 + 2 added)" when the run was extended.
    private var lengthText: String {
        let total = RecentTimer.lengthText(entry.length)
        guard entry.sequence == nil, entry.kind == .timer, entry.length - entry.duration >= 1 else { return total }
        return String(localized: "\(total) (\(RecentTimer.lengthText(entry.duration)) + \(RecentTimer.lengthText(entry.length - entry.duration)) added)")
    }

    /// Not named `tag`: inside a View that name can resolve to SwiftUI's `View.tag(_:)`,
    /// which nested the row inside itself without end — History crashed (stack
    /// overflow) as soon as a sequence or repeating-countdown run was on screen (1.0.9).
    private func pill(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.18), in: Capsule())
    }
}
