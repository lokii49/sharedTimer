//
//  TimerFieldsView.swift
//  Shared
//

import SwiftUI

/// What "Start" makes from the compose fields — the app's New Timer/Countdown sheet and
/// Messages' compose sheet use the same rules (pure, unit-tested from the app target).
/// How long an Undo toast stays (app list, History, Messages). Longer under VoiceOver,
/// which must reach Undo by swiping (UI audit B6); still inside the removal's
/// `CloudLinkStore.undoPendingLifetime`, so a pull keeps its tokens all the while.
enum UndoWindow {
    static let voiceOverSeconds: TimeInterval = 12
    static var seconds: TimeInterval { UIAccessibility.isVoiceOverRunning ? voiceOverSeconds : 5 }

    /// VoiceOver says what was removed, so its user knows Undo is there to find.
    static func announce(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

enum ComposeRules {
    /// Longest name typed into New Timer, Edit or Messages compose: a 500-character name
    /// wrapped over the Clip's and Messages' screens.
    static let maxLabelLength = 60

    /// `new` cut to the cap, unless it only grew a name already past it (kept as it was)
    /// or shrank one (allowed, so a long name can be shortened).
    static func cappedLabel(_ new: String, previous: String) -> String {
        guard new.count > maxLabelLength, new.count > previous.count else { return new }
        return previous.count > maxLabelLength ? previous : String(new.prefix(maxLabelLength))
    }

    /// Whether a running timer picked to share in Messages can still be sent: it must
    /// still be stored and not over (projected through its sequence or repeat).
    static func canReshare(_ stored: TimerPayload?, at date: Date = Date()) -> Bool {
        guard let stored else { return false }
        return !stored.advancedSequence(at: date).isExpired
    }

    /// A 0:00:00 timer or a countdown target already in the past would ring at once
    /// (compose clamps both to one second). A repeating countdown rolls a past date to
    /// its next occurrence, so it's always fine.
    static func canStart(kind: TimerKind, minutes: Double, targetDate: Date,
                         repeatFrequency: AnnualRecurrence.Frequency?, at date: Date) -> Bool {
        switch kind {
        case .timer: return minutes * 60 >= 1
        case .countdown: return repeatFrequency != nil || targetDate > date
        }
    }

    /// The repeat only applies to a countdown: switching the Type back to Timer ignores it.
    static func payload(label: String, kind: TimerKind, minutes: Double, targetDate: Date,
                        repeatFrequency: AnnualRecurrence.Frequency?, timeZone: TimeZone = .current,
                        alarmEnabled: Bool, vibrationEnabled: Bool) -> TimerPayload {
        if kind == .countdown, let repeatFrequency {
            return TimerPayload.composeAnnual(label: label, targetDate: targetDate, timeZone: timeZone, frequency: repeatFrequency,
                                              alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
        }
        return TimerPayload.compose(label: label.isEmpty ? (kind == .timer ? String(localized: "Timer") : String(localized: "Countdown")) : label,
                                    kind: kind, minutes: minutes, targetDate: targetDate,
                                    alarmEnabled: alarmEnabled, vibrationEnabled: vibrationEnabled)
    }
}

extension TimeZone {
    /// The zone as people read it, in their language ("Pacific Time"), not its id
    /// ("America/Los_Angeles"; UI audit B21). The id when the system has no name.
    static func displayName(forID id: String, locale: Locale = .current) -> String {
        TimeZone(identifier: id)?.localizedName(for: .generic, locale: locale) ?? id
    }
}

extension AnnualRecurrence.Frequency {
    /// "Every Tuesday at 9:00 AM in Western European Time." — what the rule will do.
    func composeFooter(targetDate: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = targetDate.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: timeZone))
        let zone = TimeZone.displayName(forID: timeZone.identifier)
        switch self {
        case .daily:
            return String(localized: "Every day at \(time) in \(zone).")
        case .weekly:
            let weekday = targetDate.formatted(Date.FormatStyle(timeZone: timeZone).weekday(.wide))
            return String(localized: "Every \(weekday) at \(time) in \(zone).")
        case .monthly:
            let day = calendar.component(.day, from: targetDate)
            return day > 28
                ? String(localized: "Every month on day \(day) at \(time) in \(zone). Shorter months use their last day.")
                : String(localized: "Every month on day \(day) at \(time) in \(zone).")
        case .yearly:
            return String(localized: "Repeats at this date and time in \(zone). February 29 uses February 28 in non-leap years. Open Timer each year to keep future reminders scheduled.")
        }
    }
}

/// Shared compose fields for creating a timer or a date-targeted countdown, as `Form`
/// sections. Embedded by both the Messages compose sheet and the main app's "New" sheet;
/// each host supplies its own trailing action (Start & Share vs. Start).
struct TimerFieldsView: View {
    @Binding var label: String
    @Binding var kind: TimerKind
    @Binding var minutes: Double
    @Binding var targetDate: Date
    @Binding var alarmEnabled: Bool
    @Binding var vibrationEnabled: Bool
    var labelFocused: FocusState<Bool>.Binding
    /// True when the host already asked "timer or countdown?" before this view ever
    /// appeared (the main app's "+" menu, or a Home Screen Quick Action) — showing the
    /// Type picker again would just re-ask a question the user already answered, so it
    /// is hidden instead (the navigation title already names the kind). Defaults false
    /// for the Messages compose sheet, which never pre-picks a kind.
    var kindLocked: Bool = false
    var yearlyCountdown: Bool = false
    /// A repeating countdown's frequency (1.0.7, D8): the footnote names its skip
    /// button. Yearly keeps the original "Next Year" sentences.
    var repeatFrequency: AnnualRecurrence.Frequency? = nil
    /// False in the main app's Edit sheet: a running timer's time changes through
    /// +1:00/Extend, so the length wheel and presets are hidden there.
    var showsTimerLength: Bool = true
    /// True when editing a paused countdown — moving the target of a paused countdown
    /// has no meaning until it resumes (resume re-derives the end from the time left).
    var targetDateDisabled: Bool = false
    /// AlarmKit denied (main app only — extensions never pass it): the footnote says the
    /// timer will only notify, with a way to Settings, instead of promising a full-screen
    /// alarm.
    var fullScreenAlarmsOff: Bool = false
    /// Composing in Messages: an extension can't use AlarmKit, so until the app next
    /// opens (and arms the alarm) only a notification is scheduled — don't promise a
    /// full-screen ring.
    var notificationOnlyHere: Bool = false
    /// Replaces the "When it ends" footnote — Messages' Edit sheet says an alarm change
    /// waits for the app (it can't move an alarm the app set through AlarmKit).
    var whenItEndsNote: Text? = nil
    /// Extra rows under the Alarm/Vibrate toggles — the main app's reminder chips
    /// (passed in, so each host decides when they apply — none for a sequence).
    var whenItEndsExtra: AnyView? = nil

    private let presets: [Double] = [1, 3, 5, 10, 15, 30, 60]
    private let datePresets: [(String, TimeInterval)] = [
        (String(localized: "Tomorrow"), 86400),
        (String(localized: "In a week"), 7 * 86400),
        (String(localized: "In a month"), 30 * 86400)
    ]

    var body: some View {
        Section {
            TextField("Label", text: $label)
                .focused(labelFocused)
                // Typing stops at `ComposeRules.maxLabelLength`; a longer name a timer
                // already has is kept, and can only get shorter (owner, 2026-12-17).
                .onChange(of: label) { old, new in
                    label = ComposeRules.cappedLabel(new, previous: old)
                }

            if !kindLocked {
                Picker("Type", selection: $kind) {
                    Text("Timer").tag(TimerKind.timer)
                    Text("Countdown").tag(TimerKind.countdown)
                }
                .pickerStyle(.segmented)
            }
        }

        Section {
            Toggle("Alarm", isOn: $alarmEnabled)
                // Root .tint(.white) would make the "on" track white-on-white; pin it
                // to the kind accent so it reads (orange for a timer, red for a countdown).
                .tint(kind.accentColor)
            // Independent of the alarm toggle on purpose — vibration can stay on with
            // the alarm off (a silent buzz instead of a ring) or off with the alarm on.
            Toggle("Vibrate", isOn: $vibrationEnabled)
                .tint(kind.accentColor)
            if let whenItEndsExtra { whenItEndsExtra }
        } header: {
            Text("When it ends")
        } footer: {
            if let whenItEndsNote {
                whenItEndsNote
            } else if fullScreenAlarmsOff && (alarmEnabled || vibrationEnabled) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Full-screen alarms are off for Timer, so this will only send a notification, which follows the silent switch.", systemImage: "exclamationmark.triangle.fill")
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("Turn on in Settings", destination: settings)
                            .fontWeight(.semibold)
                    }
                }
            } else if notificationOnlyHere && (alarmEnabled || vibrationEnabled) {
                Text("Sends a notification from here. Opening Timer makes it ring full-screen.")
            } else {
                Text(alarmFootnote)
            }
        }

        if kind == .timer {
            if showsTimerLength {
                timerLengthSection
            }
        } else {
            countdownDateSection
        }
    }

    private var timerLengthSection: some View {
        Section {
            HStack(spacing: 0) {
                wheelColumn(hoursBinding, range: 0...23, unit: String(localized: "hours"))
                wheelColumn(minutesBinding, range: 0...59, unit: String(localized: "min"))
                wheelColumn(secondsBinding, range: 0...59, unit: String(localized: "sec"))
            }
            .frame(height: 160)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { m in
                        Button("\(Int(m)) min") {
                            minutes = m
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(Int(minutes) == Int(m) ? kind.accentColor : nil)
                    }
                }
            }
        } footer: {
            Text("Ends at \(Date().addingTimeInterval(minutes * 60).formatted(date: .omitted, time: .shortened))")
        }
    }

    @ViewBuilder private var datePresetButtons: some View {
        ForEach(datePresets, id: \.0) { title, offset in
            Button(title) {
                targetDate = Date().addingTimeInterval(offset)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var countdownDateSection: some View {
        Section {
            DatePicker(
                "Target date",
                selection: $targetDate,
                in: Date()...,
                displayedComponents: [.date, .hourAndMinute]
            )

            // Stacks at large text sizes instead of squeezing three buttons into a row.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { datePresetButtons }
                VStack(alignment: .leading, spacing: 8) { datePresetButtons }
            }
        } footer: {
            Text(targetDateDisabled ? "Resume to change the date." : "Counting down to \(TimeFormat.dateDisplay(targetDate))")
        }
        .disabled(targetDateDisabled)
    }

    /// Either toggle alone reaches AlarmKit's full-screen Stop/Repeat panel now — a
    /// countdown ringing when a far-out date finally arrives is exactly the point. The
    /// alarm toggle picks the loud tone; vibration-only (alarm off) plays no audible
    /// sound (a silent asset), same full-screen/lock-screen presence either way.
    /// Whole sentences per case (not the button name interpolated), so translations
    /// can name the buttons the way the system alert does.
    private var alarmFootnote: String {
        if let repeatFrequency, repeatFrequency != .yearly, alarmEnabled || vibrationEnabled {
            return alarmEnabled
                ? String(localized: "Rings full-screen with Stop and a button to skip to the next one, even when the app is closed or the phone is on silent.")
                : String(localized: "Buzzes full-screen with Stop and a button to skip to the next one, no sound, even when the app is closed or the phone is on silent.")
        }
        switch (alarmEnabled, vibrationEnabled, yearlyCountdown) {
        case (true, _, false):
            return String(localized: "Rings full-screen with Stop and Repeat, even when the app is closed or the phone is on silent.")
        case (true, _, true):
            return String(localized: "Rings full-screen with Stop and Next Year, even when the app is closed or the phone is on silent.")
        case (false, true, false):
            return String(localized: "Buzzes full-screen with Stop and Repeat, no sound, even when the app is closed or the phone is on silent.")
        case (false, true, true):
            return String(localized: "Buzzes full-screen with Stop and Next Year, no sound, even when the app is closed or the phone is on silent.")
        default:
            return String(localized: "A quiet notification instead — no ringing.")
        }
    }

    // MARK: - Timer wheel (hours / minutes / seconds, derived from `minutes`)

    private var totalSeconds: Int {
        Int((minutes * 60).rounded())
    }

    private func setTotalSeconds(_ seconds: Int) {
        minutes = Double(max(0, seconds)) / 60.0
    }

    private var hoursBinding: Binding<Int> {
        Binding(
            get: { totalSeconds / 3600 },
            set: { setTotalSeconds($0 * 3600 + totalSeconds % 3600) }
        )
    }

    private var minutesBinding: Binding<Int> {
        Binding(
            get: { (totalSeconds % 3600) / 60 },
            set: { setTotalSeconds((totalSeconds / 3600) * 3600 + $0 * 60 + totalSeconds % 60) }
        )
    }

    private var secondsBinding: Binding<Int> {
        Binding(
            get: { totalSeconds % 60 },
            set: { setTotalSeconds((totalSeconds / 60) * 60 + $0) }
        )
    }

    private func wheelColumn(_ value: Binding<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        HStack(spacing: 4) {
            // Labelled with its unit (hidden visually): VoiceOver read a bare "5, adjustable".
            Picker(unit, selection: value) {
                ForEach(range, id: \.self) { v in
                    Text("\(v)").tag(v)
                }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
            .clipped()
            .accessibilityLabel(unit)

            Text(unit)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// Split pill: "+1:00" on the left adds a minute; the chevron on the right opens
/// +5/+10/+15/+30 and Custom…. Both halves are visible, so the extra amounts are
/// discoverable (a hidden long-press wasn't). Styled to match `.glassPill`. Used by
/// the detail screen and Messages; any interval works because
/// `TimerPayload.extended(by:)` takes one. Lives here (app + Messages only) so the
/// widget and Clip never compile it.
struct ExtendTimeMenu: View {
    let onExtend: (TimeInterval) -> Void
    /// Opens the Custom… sheet, which the caller presents from outside the timer's
    /// running-state branch — attached here it vanished mid-pick when the timer ended.
    let onCustom: () -> Void
    /// N3: the round "−" (1 minute) before the pill and a "Remove time" section in the
    /// menu, each disabled when that much isn't left (`TimerPayload.canShorten`).
    var canRemove: (TimeInterval) -> Bool = { _ in false }
    var onRemove: ((TimeInterval) -> Void)? = nil
    /// Fills the width it's given (Show on Screen's controls half on the open iPhone
    /// Duo, under a full-width Pause); elsewhere the pill hugs its text.
    var wide = false

    var body: some View {
        HStack(spacing: 12) {
            if let onRemove {
                Button { onRemove(60) } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .disabled(!canRemove(60))
                .opacity(canRemove(60) ? 1 : 0.45)
                .accessibilityLabel(String(localized: "Remove 1 minute"))
                .accessibilityIdentifier("-1:00")
            }
            splitPill
        }
    }

    private var splitPill: some View {
        HStack(spacing: 0) {
            Button { onExtend(60) } label: {
                Text("+1:00").frame(maxWidth: wide ? .infinity : nil)
            }
                .lineLimit(1)
                .fixedSize(horizontal: !wide, vertical: true)   // never "+1:\n00"; the caller moves Pause instead
                .buttonStyle(SplitPillSegmentStyle(leading: 22, trailing: 14))
                .accessibilityLabel(String(localized: "Add 1 minute"))
                // Stable hook for UI tests/automation, whatever the spoken label says.
                .accessibilityIdentifier("+1:00")

            Rectangle()
                .fill(.white.opacity(0.3))
                .frame(width: 1, height: 22)
                .accessibilityHidden(true)

            Menu {
                ForEach([5, 10, 15, 30], id: \.self) { minutes in
                    Button(String(localized: "+\(minutes) min")) { onExtend(TimeInterval(minutes * 60)) }
                }
                Button(String(localized: "Custom…")) { onCustom() }
                if let onRemove {
                    Section(String(localized: "Remove time")) {
                        ForEach([5, 10], id: \.self) { minutes in
                            Button(String(localized: "−\(minutes) min")) { onRemove(TimeInterval(minutes * 60)) }
                                .disabled(!canRemove(TimeInterval(minutes * 60)))
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
            }
            .menuStyle(.button)
            .buttonStyle(SplitPillSegmentStyle(leading: 12, trailing: 16))
            .accessibilityLabel(String(localized: "More time options"))
        }
        // One glass capsule around both halves (C8 · A).
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// One half of the split pill — `GlassPillButtonStyle`'s type and pressed highlight,
/// without its own capsule (the pill draws one around both halves).
private struct SplitPillSegmentStyle: ButtonStyle {
    let leading: CGFloat
    let trailing: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(.white)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.vertical, 11)
            .background(.white.opacity(configuration.isPressed ? 0.11 : 0))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Hours and minutes to add to a running timer — the "Custom…" choice.
struct CustomExtendSheet: View {
    let onAdd: (TimeInterval) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var hours = 0
    @State private var minutes = 5

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                // Clipped: side-by-side wheels otherwise steal each other's drags.
                Picker(String(localized: "hours"), selection: $hours) {
                    ForEach(0...23, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
                Text(String(localized: "hours")).foregroundStyle(.secondary)
                Picker(String(localized: "min"), selection: $minutes) {
                    ForEach(0...59, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .clipped()
                Text(String(localized: "min")).foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .navigationTitle(String(localized: "Add Time"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Add")) {
                        onAdd(TimeInterval(hours * 3600 + minutes * 60))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(hours == 0 && minutes == 0)
                }
            }
        }
        // iPad's form sheet is fixed size: a medium detent there cut the wheels (A7).
        .presentationDetents(UIDevice.current.userInterfaceIdiom == .pad ? [.large] : [.medium])
    }
}

/// "View only" / "Can make changes" for someone a timer was shared with — the owner's
/// choice in Manage Sharing. Shown on the detail screen and in Messages.
struct SharePermissionBadge: View {
    let readOnly: Bool

    var body: some View {
        Label(readOnly ? String(localized: "View only") : String(localized: "Can make changes"),
              systemImage: readOnly ? "eye" : "pencil")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.14), in: Capsule())
            .accessibilityHint(readOnly ? String(localized: "Only the owner can pause or change this timer.") : "")
    }
}
