import PhotosUI
import SwiftUI

/// G10: a countdown that ends in a celebration. Presets fill the name, date, message
/// and emoji; the message, emoji and effect travel with the timer (owner's P1), each
/// person's own midnight is the default (P2), the alarm is off so a notification and
/// the person's tone end it (P3), and the photo stays on this phone (P4).
struct NewCelebrationSheet: View {
    enum Preset: String, CaseIterable, Identifiable {
        case newYear, christmas, birthday, holidays, launch, custom
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .newYear: "New Year"
            case .christmas: "Christmas"
            case .birthday: "Birthday"
            case .holidays: "Holidays"
            case .launch: "Launch"
            case .custom: "Custom"
            }
        }
    }

    let onCreate: (TimerPayload) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var preset: Preset = .newYear
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @State private var target = Date()
    @State private var floating = true
    @State private var yearly = false
    @State private var message = ""
    @State private var emojiText = ""
    @State private var effect: Celebration.Effect = .confetti
    /// A tap on an effect plays it here, once, so the person sees what friends will see
    /// (owner, 2026-12-18). Nil when nothing is playing.
    @State private var effectPreview: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alarm = false
    @State private var photoData: Data?
    @State private var photoItem: PhotosPickerItem?

    init(onCreate: @escaping (TimerPayload) -> Void) {
        self.onCreate = onCreate
        let values = Self.values(for: .newYear)
        _name = State(initialValue: values.name)
        _target = State(initialValue: values.target)
        _message = State(initialValue: values.message)
        _emojiText = State(initialValue: values.emoji)
        _floating = State(initialValue: values.floating)
        _yearly = State(initialValue: values.yearly)
        _effect = State(initialValue: values.effect)
    }

    struct Values: Equatable {
        var name: String, target: Date, message: String, emoji: String, floating: Bool, yearly: Bool
        var effect: Celebration.Effect = .confetti
    }

    /// What each preset fills in, read on `calendar` at `date`.
    static func values(for preset: Preset, at date: Date = Date(), calendar: Calendar = .current) -> Values {
        let today = calendar.startOfDay(for: date)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        // New Year and Christmas are Gregorian dates whatever calendar the phone shows.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let thisYear = gregorian.component(.year, from: date)
        switch preset {
        case .newYear:
            let year = thisYear + 1
            let midnight = gregorian.date(from: DateComponents(year: year, month: 1, day: 1))!
            return Values(name: String(localized: "New Year"), target: midnight,
                          message: String(localized: "Happy New Year \(String(year))!"), emoji: "🎆🥂✨", floating: true, yearly: false,
                          effect: .fireworks)
        case .christmas:
            // The next 25 December strictly after now: on the day itself, next year's.
            let thisOne = gregorian.date(from: DateComponents(year: thisYear, month: 12, day: 25))!
            let target = thisOne > date ? thisOne : gregorian.date(from: DateComponents(year: thisYear + 1, month: 12, day: 25))!
            return Values(name: String(localized: "Christmas"), target: target,
                          message: String(localized: "Merry Christmas!"), emoji: "🎄🎁⭐", floating: true, yearly: true,
                          effect: .emojiRain)
        case .holidays:
            return Values(name: String(localized: "Holidays"), target: tomorrow,
                          message: String(localized: "Happy holidays!"), emoji: "✨🕯️🎉", floating: true, yearly: false)
        case .birthday:
            return Values(name: String(localized: "Birthday"), target: tomorrow,
                          message: String(localized: "Happy birthday!"), emoji: "🎂🎈🎉", floating: true, yearly: true)
        case .launch:
            return Values(name: String(localized: "Launch"), target: calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow,
                          message: String(localized: "We’re live!"), emoji: "🚀🎉💜", floating: false, yearly: false)
        case .custom:
            return Values(name: "", target: tomorrow, message: "", emoji: "", floating: true, yearly: false)
        }
    }

    private func pick(_ next: Preset) {
        preset = next
        let values = Self.values(for: next)
        name = values.name; target = values.target; message = values.message
        emojiText = values.emoji; floating = values.floating; yearly = values.yearly
        effect = values.effect
    }

    private var isMidnight: Bool {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: target)
        return parts.hour == 0 && parts.minute == 0
    }

    private var timeText: String { target.formatted(date: .omitted, time: .shortened) }
    /// In the reader's language; a zone with no city gives its name ("GMT-05:00"): the
    /// identifier's last part was English everywhere, and "Etc/GMT+5" read as UTC+5,
    /// though it is UTC-5 (audit, celebrations #6).
    private var cityText: String {
        CelebrationMomentView.cityName(of: .current, at: target)
            ?? TimeZone.current.localizedName(for: .shortStandard, locale: .current)
            ?? TimeZone.current.identifier
    }

    private func canStart(at date: Date) -> Bool { target > date.addingTimeInterval(1) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    presets.padding(.bottom, 8)
                    row { Text("Name") } trailing: {
                        TextField("Name", text: $name)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(GlassRoom.sub)
                            .focused($nameFocused)
                            .accessibilityIdentifier("celebrationName")
                            .onChange(of: name) { _, value in
                                if value.count > ComposeRules.maxLabelLength { name = String(value.prefix(ComposeRules.maxLabelLength)) }
                            }
                    }
                    // The preset chips above are interactive glass, which takes touches
                    // ~24 pt outside its edges: a tap on this row's top half picked a
                    // preset and replaced the name (iPhone simulator, 2026-12-25). The
                    // row takes its own taps and goes to the field.
                    .contentShape(Rectangle())
                    .onTapGesture { nameFocused = true }
                    divider
                    VStack(alignment: .leading, spacing: 4) {
                        DatePicker("When", selection: $target, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                            .accessibilityIdentifier("celebrationWhen")
                        if yearly {
                            Text("Every year").font(.footnote).foregroundStyle(GlassRoom.sub)
                        }
                    }
                    .padding(.vertical, 10)
                    divider
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $floating) {
                            Text(isMidnight ? "Each person’s own midnight" : "Each person’s own clock")
                        }
                        .tint(.green)
                        .accessibilityIdentifier("celebrationFloating")
                        Text("Everyone celebrates at \(timeText) where they are. Off: all at the same moment, \(timeText) in your time zone (\(cityText)).")
                            .font(.footnote).foregroundStyle(GlassRoom.sub)
                    }
                    .padding(.vertical, 10)
                    divider
                    row { Text("Message") } trailing: {
                        TextField("Message", text: $message)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(GlassRoom.sub)
                            .accessibilityIdentifier("celebrationMessage")
                            .onChange(of: message) { _, value in
                                // What travels (280 bytes, ~93 Chinese characters), so
                                // nothing is cut silently on Start.
                                let kept = TimerPayload.clampedLabel(value, maxBytes: Celebration.maxMessageBytes)
                                if kept != value { message = kept }
                            }
                    }
                    divider
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Emoji")
                            Spacer()
                            TextField(String("🎉"), text: $emojiText)
                                .multilineTextAlignment(.trailing)
                                .font(.title3)
                                .frame(maxWidth: 140)
                                .accessibilityLabel("Emoji")
                                .accessibilityIdentifier("celebrationEmoji")
                                .onChange(of: emojiText) { _, value in
                                    let kept = Celebration.emoji(from: value).joined()
                                    if kept != value { emojiText = kept }
                                }
                        }
                        Text("Friends see the message, emoji and effect too.")
                            .font(.footnote).foregroundStyle(GlassRoom.sub)
                    }
                    .padding(.vertical, 10)
                    divider
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Effect")
                        ChipFlowLayout(spacing: 8) {
                            ForEach(Celebration.Effect.allCases) { option in
                                chip(Self.effectTitle(option), selected: effect == option) {
                                    withAnimation(.snappy(duration: 0.25)) { effect = option }
                                    effectPreview = Date()
                                }
                                .accessibilityIdentifier("effect-\(option.rawValue)")
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    divider
                    backgroundRow.padding(.vertical, 10)
                    divider
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Alarm", isOn: $alarm)
                            .tint(.green)
                            .accessibilityIdentifier("celebrationAlarm")
                        Text(alarm ? "Rings full screen at the moment, like an alarm." : "Ends with a notification and your tone. Nothing covers the moment.")
                            .font(.footnote).foregroundStyle(GlassRoom.sub)
                    }
                    .padding(.vertical, 10)
                    divider
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            // A bar, not an inset: the rows scrolling under Start blur away (iOS 26's
            // scroll edge effect) instead of running under the pill (G10).
            .safeAreaBar(edge: .bottom) { startButton }
            .background(GlassRoomBackground())
            // The picked effect, played over the form exactly as the moment plays it. It
            // takes no touches and VoiceOver skips it; Reduce Motion shows its resting
            // frame briefly instead.
            .overlay {
                if let effectPreview {
                    CelebrationEffect(effect: effect, emoji: Celebration.emoji(from: emojiText), start: effectPreview)
                        .id(effectPreview)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .task(id: effectPreview) {
                            try? await Task.sleep(for: .seconds(reduceMotion ? 1.5 : CelebrationEffect.length))
                            if self.effectPreview == effectPreview {
                                withAnimation(.easeOut(duration: 0.4)) { self.effectPreview = nil }
                            }
                        }
                }
            }
            .navigationTitle("New Celebration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .onChange(of: photoItem) { _, picked in
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self) {
                    let small = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: TimerPhotos.downscaledJPEG(data))
                        }
                    }
                    photoData = small ?? data
                }
                photoItem = nil
            }
        }
    }

    static func effectTitle(_ effect: Celebration.Effect) -> LocalizedStringKey {
        switch effect {
        case .confetti: "Confetti"
        case .fireworks: "Fireworks"
        case .emojiRain: "Emoji rain"
        case .calm: "Calm glow"
        }
    }

    private var presets: some View {
        ChipFlowLayout(spacing: 8) {
            ForEach(Preset.allCases) { option in
                chip(option.title, selected: preset == option) {
                    withAnimation(.snappy(duration: 0.25)) { pick(option) }
                }
                .accessibilityIdentifier("preset-\(option.rawValue)")
            }
        }
        .padding(.top, 4)
    }

    private func chip(_ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? GlassRoom.ink : .white)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .contentShape(Capsule())
                .glassEffect(selected ? .regular.tint(.white.opacity(0.92)).interactive() : .regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var backgroundRow: some View {
        HStack(alignment: .center, spacing: 12) {
            if let photoData, let image = UIImage(data: photoData) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "photo").foregroundStyle(GlassRoom.sub).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Background")
                Text("Stays on this phone. Others see the sky.")
                    .font(.footnote).foregroundStyle(GlassRoom.sub)
            }
            Spacer(minLength: 8)
            if photoData != nil {
                Button("Remove", role: .destructive) { photoData = nil }
                    .buttonStyle(.borderless)
            }
            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                Text(photoData == nil ? "Choose" : "Change")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .accessibilityIdentifier("celebrationPhoto")
        }
    }

    private var startButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Button {
                guard canStart(at: Date()) else { return }
                let payload = TimerPayload.composeCelebration(
                    label: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Celebration") : name,
                    target: target, message: message.trimmingCharacters(in: .whitespacesAndNewlines),
                    emoji: Celebration.emoji(from: emojiText), effect: effect, floating: floating, yearly: yearly,
                    alarmEnabled: alarm, from: DisplayNameStore.name)
                if let photoData { TimerPhotos.save(photoData, for: payload.id) }
                onCreate(payload)
                dismiss()
            } label: {
                Label("Start", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GlassPrimaryPill())
            .disabled(!canStart(at: context.date))
            .opacity(canStart(at: context.date) ? 1 : 0.5)
            .accessibilityIdentifier("celebrationStart")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
    }

    @ViewBuilder
    private func row<L: View, T: View>(@ViewBuilder _ leading: () -> L, @ViewBuilder trailing: () -> T) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) { leading(); trailing() }
                .padding(.vertical, 10)
        } else {
            HStack(spacing: 12) { leading(); Spacer(minLength: 12); trailing() }
                .frame(minHeight: 44)
                .padding(.vertical, 4)
        }
    }
}
