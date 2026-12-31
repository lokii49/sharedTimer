//
//  ReadyPlanViews.swift
//  sharedTimer
//
//  1.0.18 Ready at screens (owner's picks 2026-12-26, canvas
//  https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb): board A to make a plan (bars
//  that end together on the ready line), board B while it runs (the next start, then
//  the checklist), way in 1 (a plan row at the top of Mine). Start anywhere here goes
//  through `LiveActivityActions.startPlanItem`, the same path as the start alarm's.
//

import SwiftUI

extension ReadyPlanStore {
    /// Posted after the app saves, starts or deletes a plan.
    static let changed = Notification.Name("ReadyPlanStore.changed")
    /// A start notification was tapped: open its plan.
    static let openRequested = Notification.Name("ReadyPlanStore.openRequested")
}

/// The colours plans draw their items in, in order.
enum ReadyPlanColors {
    static let all: [Color] = [GlassRoom.ember, GlassRoom.peach, GlassRoom.mist, GlassRoom.dusk, GlassRoom.night]
    static func color(_ index: Int) -> Color { all[index % all.count] }
}

// MARK: - Way in 1: the plan row on Mine

struct ReadyPlanRow: View {
    let plan: ReadyPlan
    let now: Date
    var timers: [String: TimerPayload] = [:]

    var body: some View {
        let next = plan.next
        HStack(spacing: 14) {
            Text(plan.readyAt.formatted(.dateTime.hour().minute()))
                .font(.footnote.weight(.semibold).monospacedDigit())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(width: 52, height: 52)
                .background(Circle().fill(.white.opacity(0.10)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: plan.name.isEmpty ? String(localized: "Ready at") : plan.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(verbatim: Self.detail(plan, at: now, timers: timers))
                    .font(.footnote)
                    .foregroundStyle(GlassRoom.sub)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let next, plan.plannedStart(of: next) > now {
                Text(TimeFormat.remaining(plan.plannedStart(of: next).timeIntervalSince(now)))
                    .font(.title2.weight(.light).monospacedDigit())
                    .foregroundStyle(GlassRoom.peach)
                    .accessibilityHidden(true)
            } else if next != nil {
                Image(systemName: "bell.fill")
                    .foregroundStyle(GlassRoom.peach)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(GlassRoom.ember.opacity(0.16), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(GlassRoom.peach.opacity(0.45), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: plan.name.isEmpty ? String(localized: "Ready at") : plan.name))
        .accessibilityValue(Text(verbatim: Self.detail(plan, at: now, timers: timers)))
        .accessibilityAddTraits(.isButton)
    }

    /// "Next: Potatoes at 6:50 PM · 2 of 3 to start", "Start Potatoes now", "All
    /// started · ready 7:35 PM".
    static func detail(_ plan: ReadyPlan, at now: Date, timers: [String: TimerPayload] = [:]) -> String {
        let waiting = plan.waiting
        guard let next = waiting.first else {
            let ready = plan.expectedReady(at: now, timers: timers).formatted(date: .omitted, time: .shortened)
            return String(localized: "All started · ready \(ready)")
        }
        let start = plan.plannedStart(of: next)
        if start <= now { return String(localized: "Start \(next.label) now") }
        let time = start.formatted(date: .omitted, time: .shortened)
        return String(localized: "Next: \(next.label) at \(time) · \(waiting.count) of \(plan.items.count) to start")
    }
}

// MARK: - Board B: the running plan

struct ReadyPlanView: View {
    let planID: String
    @Environment(\.dismiss) private var dismiss
    @State private var plan: ReadyPlan?
    @State private var confirmingDelete = false
    /// The items' timers as stored: a pause, +1:00 or Stop on one moves the plan.
    @State private var stored: [String: TimerPayload] = [:]

    private func reload() {
        plan = ReadyPlanStore.plan(id: planID)
        stored = Dictionary(TimerStore.loadAll().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ScrollView {
                    if let plan {
                        content(plan, now: context.date)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 32)
                    } else {
                        Text("This plan was deleted.")
                            .foregroundStyle(GlassRoom.sub)
                            .padding(.top, 80)
                    }
                }
            }
            .background(GlassRoomBackground())
            .navigationTitle(Text(verbatim: plan.map { $0.name.isEmpty ? String(localized: "Ready at") : $0.name } ?? ""))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete Plan", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
                }
            }
            .confirmationDialog(String(localized: "Delete this plan?"), isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Plan", role: .destructive) { delete() }
            } message: {
                Text("Timers it already started keep running.")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: ReadyPlanStore.changed)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .externalTimerStoreChange)) { _ in reload() }
    }

    @ViewBuilder private func content(_ plan: ReadyPlan, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ready at \(plan.readyAt.formatted(date: .omitted, time: .shortened))")
                    .font(.title3.weight(.semibold))
                let slip = plan.slip(at: now, timers: stored)
                if slip >= 60 {
                    Text("Running \(TimeFormat.remaining(slip)) late: ready \(plan.expectedReady(at: now, timers: stored).formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GlassRoom.peach)
                }
            }
            .foregroundStyle(.white)
            .padding(.top, 8)

            hero(plan, now: now)
            checklist(plan, now: now)
        }
    }

    @ViewBuilder private func hero(_ plan: ReadyPlan, now: Date) -> some View {
        if let next = plan.next {
            let start = plan.plannedStart(of: next)
            let late = start <= now
            VStack(alignment: .leading, spacing: 6) {
                Text(late ? "Now" : "Next")
                    .glassSectionTitle()
                Text("Start \(next.label)")
                    .font(.title2.weight(.semibold))
                    .lineLimit(2)
                if !late {
                    Text(TimeFormat.remaining(start.timeIntervalSince(now)))
                        .font(.system(size: 64, weight: .ultraLight).monospacedDigit())
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .accessibilityLabel(Text(Duration.seconds(start.timeIntervalSince(now)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))))
                }
                HStack {
                    Text(late ? String(localized: "It was due at \(start.formatted(date: .omitted, time: .shortened))")
                              : String(localized: "at \(start.formatted(date: .omitted, time: .shortened))"))
                        .font(.footnote)
                        .foregroundStyle(GlassRoom.sub)
                    Spacer()
                    Button("Start Now") { startItem(plan, next) }
                        .buttonStyle(GlassPrimaryPill())
                        .accessibilityIdentifier("planStartNow")
                }
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [GlassRoom.ember.opacity(0.30), GlassRoom.ember.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(GlassRoom.peach.opacity(0.45), lineWidth: 1))
        } else {
            let ready = plan.expectedReady(at: now, timers: stored)
            VStack(alignment: .leading, spacing: 6) {
                Text(ready > now ? "Everything's started" : "Ready").glassSectionTitle()
                if ready > now {
                    Text(TimeFormat.remaining(ready.timeIntervalSince(now)))
                        .font(.system(size: 64, weight: .ultraLight).monospacedDigit())
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPane(radius: 28)
        }
    }

    private func checklist(_ plan: ReadyPlan, now: Date) -> some View {
        let ordered = plan.items.enumerated().sorted { plan.plannedStart(of: $0.element) < plan.plannedStart(of: $1.element) }
        let nextID = plan.next?.id
        return VStack(spacing: 0) {
            ForEach(ordered, id: \.element.id) { index, item in
                ReadyChecklistRow(item: item, color: ReadyPlanColors.color(index), plannedStart: plan.plannedStart(of: item),
                                  isNext: item.id == nextID, now: now, timers: stored)
                Divider().overlay(.white.opacity(0.1))
            }
            HStack(spacing: 14) {
                Circle().fill(.white).frame(width: 26, height: 26).accessibilityHidden(true)
                Text("Everything ready").font(.body.weight(.semibold))
                Spacer()
                Text(plan.expectedReady(at: now, timers: stored).formatted(date: .omitted, time: .shortened))
                    .font(.body.monospacedDigit())
            }
            .frame(minHeight: 58)
            .accessibilityElement(children: .combine)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .glassPane(radius: 24)
    }

    private func startItem(_ plan: ReadyPlan, _ item: ReadyPlan.Item) {
        Task {
            await LiveActivityActions.startPlanItem(planID: plan.id, itemID: item.id)
            await MainActor.run {
                reload()
                NotificationCenter.default.post(name: ReadyPlanStore.changed, object: nil)
            }
        }
    }

    private func delete() {
        guard let plan else { return }
        ReadyPlanStore.delete(id: plan.id)
        ReadyPlanNotifications.cancel(plan)
        Task { await AlarmController.cancelPlanStarts(planID: plan.id, itemIDs: plan.items.map(\.id)) }
        NotificationCenter.default.post(name: ReadyPlanStore.changed, object: nil)
        dismiss()
    }
}

private struct ReadyChecklistRow: View {
    let item: ReadyPlan.Item
    let color: Color
    let plannedStart: Date
    let isNext: Bool
    let now: Date
    let timers: [String: TimerPayload]

    var body: some View {
        HStack(spacing: 14) {
            dot.frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.label).font(.body.weight(.semibold)).lineLimit(2)
                Text(note).font(.footnote).foregroundStyle(GlassRoom.sub)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(trailing).font(.body.monospacedDigit())
        }
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var dot: some View {
        if item.startedAt != nil {
            Circle().fill(color).overlay(Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(GlassRoom.ink))
        } else if isNext {
            Circle().strokeBorder(color, lineWidth: 3).shadow(color: color, radius: 6)
        } else {
            Circle().strokeBorder(.white.opacity(0.4), lineWidth: 2)
        }
    }

    private var note: String {
        let length = RecentTimer.lengthText(item.duration)
        guard let started = item.startedAt else { return length }
        if item.isDone(at: now, timers: timers) { return String(localized: "Done · \(length)") }
        if item.isPaused(timers: timers) { return String(localized: "Paused") }
        return String(localized: "Running · started \(started.formatted(date: .omitted, time: .shortened))")
    }

    private var trailing: String {
        if let end = item.end(at: now, timers: timers), !item.isDone(at: now, timers: timers) {
            return TimeFormat.remaining(end.timeIntervalSince(now))
        }
        if item.startedAt != nil { return "" }
        return plannedStart.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Board A: making a plan

struct NewReadyPlanSheet: View {
    struct Draft: Identifiable, Equatable {
        let id = UUID()
        var label = ""
        var hours = 0
        var minutes = 10
        var duration: TimeInterval { TimeInterval(hours * 3600 + minutes * 60) }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var readyAt = NewReadyPlanSheet.defaultReadyAt()
    @State private var drafts: [Draft] = [Draft()]
    @FocusState private var focusedDraft: UUID?
    /// While typing on a short iPhone screen, Start moves to the top bar: riding the
    /// keyboard, the big button covered the rows and lost its tap (the open iPhone Duo,
    /// 669 pt tall, 2026-12-26). Short = an iPhone window under `shortWindow` tall: the
    /// open Duo, or a phone turned sideways. Read from the window, since a sheet on the
    /// Duo inherits its list pane's compact size class. An upright iPhone (844 pt and
    /// up) and every iPad keep the big button (owner's pick, A).
    @State private var startInTopBar = false
    static let shortWindow: CGFloat = 700

    /// Pure: whether Start goes to the top bar while typing.
    static func startsInTopBar(phone: Bool, windowHeight: CGFloat) -> Bool {
        phone && windowHeight < shortWindow
    }

    private static var windowIsShort: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return startsInTopBar(phone: UIDevice.current.userInterfaceIdiom == .phone, windowHeight: window?.bounds.height ?? .infinity)
    }
    let onCreate: (ReadyPlan) -> Void

    static func defaultReadyAt(now: Date = Date()) -> Date {
        // An hour ahead, on a five-minute mark.
        let ahead = now.addingTimeInterval(3600)
        let seconds = ahead.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (seconds / 300).rounded(.up) * 300)
    }

    private var items: [Draft] { drafts.filter { $0.duration >= 60 } }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Form {
                    Section {
                        TextField("Name, like Dinner", text: $name)
                            .onChange(of: name) { old, new in name = ComposeRules.cappedLabel(new, previous: old) }
                            .accessibilityIdentifier("planName")
                        DatePicker("All ready at", selection: $readyAt, in: context.date..., displayedComponents: [.date, .hourAndMinute])
                            .accessibilityIdentifier("planReadyAt")
                    }
                    if !items.isEmpty {
                        Section {
                            ReadyPlanBars(readyAt: readyAt, items: items.map { ($0.label, $0.duration) }, now: context.date)
                                .frame(height: CGFloat(items.count) * 56 + 44)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets())
                        }
                    }
                    Section {
                        ForEach($drafts) { $draft in
                            DraftRow(draft: $draft, index: drafts.firstIndex(of: draft) ?? 0, focused: $focusedDraft)
                        }
                        .onDelete { drafts.remove(atOffsets: $0) }
                        Button {
                            let draft = Draft()
                            drafts.append(draft)
                            focusedDraft = draft.id
                        } label: { Label("Add Something", systemImage: "plus") }
                        .disabled(drafts.count >= ReadyPlan.maxItems)
                        .accessibilityIdentifier("planAddItem")
                    } header: {
                        Text("What needs to be ready")
                    } footer: {
                        Text(footer(at: context.date))
                    }
                }
                .scrollContentBackground(.hidden)
                .background(GlassRoomBackground())
                .navigationTitle("Ready at")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    if startInTopBar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Start") { create() }
                                .fontWeight(.semibold)
                                .disabled(ReadyPlan.problem(readyAt: readyAt, durations: items.map(\.duration), at: context.date) != nil)
                                .accessibilityIdentifier("planStart")
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !startInTopBar {
                        Button { create() } label: {
                            Text("Start the plan").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(GlassPrimaryPill())
                        .disabled(ReadyPlan.problem(readyAt: readyAt, durations: items.map(\.duration), at: context.date) != nil)
                        .accessibilityIdentifier("planStart")
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(GlassRoom.peach)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in startInTopBar = Self.windowIsShort }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in startInTopBar = false }
    }

    private func footer(at now: Date) -> String {
        switch ReadyPlan.problem(readyAt: readyAt, durations: items.map(\.duration), at: now) {
        case .noItems?:
            return String(localized: "Add each thing and how long it takes. You're told when to start each one.")
        case .readyInPast?:
            return String(localized: "Pick a time ahead.")
        case .tooSoon(let longest)?:
            let earliest = now.addingTimeInterval(longest).formatted(date: .omitted, time: .shortened)
            return String(localized: "Too soon for the longest: it needs \(RecentTimer.lengthText(longest)). Ready at \(earliest) or later.")
        case nil:
            let first = items.max { $0.duration < $1.duration }!
            let label = first.label.isEmpty ? String(localized: "Timer") : first.label
            let wait = readyAt.addingTimeInterval(-first.duration).timeIntervalSince(now)
            return wait < 60
                ? String(localized: "You're told when to start each one. First: \(label), now.")
                : String(localized: "You're told when to start each one. First: \(label), in \(RecentTimer.lengthText(wait)).")
        }
    }

    private func create() {
        let plan = ReadyPlan(name: name.trimmingCharacters(in: .whitespacesAndNewlines), readyAt: readyAt,
                             items: items.map { ReadyPlan.Item(label: $0.label.trimmingCharacters(in: .whitespacesAndNewlines), duration: $0.duration) })
        onCreate(plan)
        dismiss()
    }

    private struct DraftRow: View {
        @Binding var draft: Draft
        let index: Int
        var focused: FocusState<UUID?>.Binding

        var body: some View {
            HStack(spacing: 10) {
                Circle().fill(ReadyPlanColors.color(index)).frame(width: 12, height: 12).accessibilityHidden(true)
                TextField("Name, like Potatoes", text: $draft.label)
                    .focused(focused, equals: draft.id)
                    .onChange(of: draft.label) { old, new in draft.label = ComposeRules.cappedLabel(new, previous: old) }
                Picker("Hours", selection: $draft.hours) {
                    ForEach(0..<24, id: \.self) { Text("\($0) h").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Minutes", selection: $draft.minutes) {
                    ForEach(0..<60, id: \.self) { Text("\($0) min").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .pickerStyle(.menu)
        }
    }
}

/// Board A's picture: each item a bar from its start to the ready line, with "now".
struct ReadyPlanBars: View {
    let readyAt: Date
    let items: [(label: String, duration: TimeInterval)]
    let now: Date

    var body: some View {
        GeometryReader { geo in
            let longest = items.map(\.duration).max() ?? 60
            let begin = min(now, readyAt.addingTimeInterval(-longest))
            let span = max(readyAt.timeIntervalSince(begin), 60)
            let left: CGFloat = 16, right: CGFloat = 40
            let width = geo.size.width - left - right
            let x: (Date) -> CGFloat = { left + CGFloat($0.timeIntervalSince(begin) / span) * width }
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    let start = readyAt.addingTimeInterval(-item.duration)
                    let y = CGFloat(index) * 56 + 30
                    Capsule()
                        .fill(ReadyPlanColors.color(index))
                        .frame(width: max(8, x(readyAt) - x(start)), height: 26)
                        .offset(x: x(start), y: y)
                    Text("\(item.label.isEmpty ? String(localized: "Timer") : item.label) · \(RecentTimer.lengthText(item.duration)) · \(start.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(GlassRoom.sub)
                        .lineLimit(1)
                        .offset(x: left, y: y + 28)
                }
                Rectangle().fill(.white).frame(width: 2, height: geo.size.height - 22).offset(x: x(readyAt) - 1, y: 18)
                Text("Ready").font(.caption2.weight(.bold)).textCase(.uppercase).foregroundStyle(.white)
                    .fixedSize().offset(x: x(readyAt) - 22, y: 0)
                if now > begin {
                    Rectangle().fill(.white.opacity(0.5)).frame(width: 1, height: geo.size.height - 22).offset(x: x(now), y: 18)
                    Text("Now").font(.caption2).foregroundStyle(GlassRoom.sub).fixedSize().offset(x: x(now) - 10, y: 0)
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(items.map { "\($0.label), \(readyAt.addingTimeInterval(-$0.duration).formatted(date: .omitted, time: .shortened))" }
            .joined(separator: "; ")))
    }
}
