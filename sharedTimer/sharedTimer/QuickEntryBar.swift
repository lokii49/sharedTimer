//
//  QuickEntryBar.swift
//  sharedTimer
//
//  1.0.18 typing bar, owner's pick B (2026-12-26, canvas
//  https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb): a field at the top of the New
//  panel. What's typed is read by `QuickEntry.parse`; when it reads as something, a
//  preview row shows it with Start. Tapping the preview opens New Timer filled in, to
//  change it first. Nothing starts without Start (or the keyboard's start key).
//

import SwiftUI

struct QuickEntryBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onStart: (QuickEntry) -> Void
    let onChange: (QuickEntry) -> Void

    private var entry: QuickEntry? { QuickEntry.parse(text) }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(GlassRoom.peach)
                    .accessibilityHidden(true)
                TextField(text: $text, prompt: Text("Try “tea 4 min”").foregroundStyle(GlassRoom.sub)) {
                    Text("Type a timer or a date")
                }
                .focused(focused)
                .submitLabel(.go)
                .autocorrectionDisabled()
                .onSubmit { if let entry { onStart(entry) } }
                .onChange(of: text) { _, new in if new.count > 200 { text = String(new.prefix(200)) } }
                .accessibilityIdentifier("quickEntryField")
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(GlassRoom.sub)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .font(.body)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(focused.wrappedValue ? GlassRoom.peach : .white.opacity(0.16), lineWidth: focused.wrappedValue ? 1.5 : 1))

            if let entry {
                QuickEntryPreview(entry: entry, onStart: { onStart(entry) }, onChange: { onChange(entry) })
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: entry != nil)
    }
}

/// What the typed text will make: its ring, name and when, with Start.
struct QuickEntryPreview: View {
    let entry: QuickEntry
    let onStart: () -> Void
    let onChange: () -> Void

    var body: some View {
        let payload = entry.payload()
        HStack(spacing: 12) {
            Button(action: onChange) {
                HStack(spacing: 12) {
                    GlassRing(color: entry.isCountdown ? GlassRoom.night : GlassRoom.ember, fraction: entry.isCountdown ? 0.08 : 1,
                              symbol: entry.isCountdown ? "calendar" : "timer", size: 40)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: payload.label)
                            .font(.body.weight(.semibold))
                            .lineLimit(2)
                        Text(verbatim: Self.detail(entry))
                            .font(.footnote)
                            .foregroundStyle(GlassRoom.sub)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens it to change before starting")
            .accessibilityIdentifier("quickEntryPreview")

            // Solid, not glass: interactive glass takes taps ~24 pt around it, and the
            // preview beside it opens New Timer.
            Button(action: onStart) {
                Text("Start")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(GlassRoom.ink)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quickEntryStart")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GlassRoom.ember.opacity(0.16), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(GlassRoom.ember.opacity(0.45), lineWidth: 1))
    }

    /// "Timer · 4:00", "Countdown · Mon, 3 May 2027 · every year".
    static func detail(_ entry: QuickEntry, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        switch entry.kind {
        case .timer(let seconds):
            return String(localized: "Timer · \(TimeFormat.remaining(seconds))")
        case .countdown(let date, let yearly):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let midnight = calendar.startOfDay(for: date) == date
            var style = Date.FormatStyle(timeZone: timeZone).locale(locale).weekday(.abbreviated).day().month(.abbreviated).year()
            if !midnight { style = style.hour().minute() }
            let when = date.formatted(style)
            return yearly ? String(localized: "Countdown · \(when) · every year") : String(localized: "Countdown · \(when)")
        }
    }
}

extension QuickEntry {
    var isCountdown: Bool {
        if case .countdown = kind { return true }
        return false
    }
}
