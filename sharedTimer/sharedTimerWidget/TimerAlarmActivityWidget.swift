//
//  TimerAlarmActivityWidget.swift
//  sharedTimerWidget
//
//  Renders the Live Activity / Dynamic Island for an AlarmKit alarm (see
//  AlarmController in the main app). AlarmKit drives one of these per running timer or
//  countdown whose "Alarm" or "Vibrate" toggle is on (`AlarmController.ownsAlert`),
//  replacing the custom per-timer TimerLiveActivityWidget — the custom one now only runs
//  when both toggles are off.
//
//  Kept deliberately plain for now: verify the AlarmKit Live Activity renders on device
//  before investing in the sky styling the rest of the app uses.
//

import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

struct TimerAlarmActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<TimerAlarmMetadata>.self) { context in
            let kind = context.attributes.metadata?.kind ?? .timer
            let symbol = context.attributes.metadata?.symbolName ?? kind.symbolName
            // The timer's own photo behind the card (owner's pick, 2026-11-28): then it
            // reads as dark, like the sky cards, instead of the system background.
            let photoID = context.attributes.metadata.map(\.timerID).flatMap { TimerCardPhoto.exists(for: $0) ? $0 : nil }
            // Stacked, not side-by-side with the countdown — an HStack + Spacer left
            // the label only the leftover width after the countdown text, truncating
            // any label longer than a few characters (see the "Alarm only cou…" report).
            // Full width to the label, wrapping up to 2 lines, fixes that.
            ActivityFamilySwitch {
            VStack(alignment: .leading, spacing: 4) {
                Label(context.attributes.metadata?.label ?? String(localized: "Timer"), systemImage: symbol)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if let caption = context.attributes.metadata?.sequenceCaption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .center) {
                    alarmCountdownText(context.state)
                        .font(.title2.weight(.medium))
                        .monospacedDigit()
                    Spacer(minLength: 8)
                    alarmControls(context)
                        .environment(\.liveControlInk, photoID == nil ? .primary : .white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background {
                if let photoID { CardPhotoBackground(timerID: photoID, fallback: Color(white: 0.14)) }
            }
            .darkOverPhoto(photoID != nil)
            // Tapping the card opens that timer's details.
            .widgetURL(context.attributes.metadata.map { TimerAppLink.url(for: $0.timerID) })
            } small: {
                SmallActivityTile(label: context.attributes.metadata?.label ?? String(localized: "Timer"),
                                  symbol: symbol, sky: alarmSky(context.state)) {
                    alarmCountdownText(context.state)
                }
            }
            .activityBackgroundTint(photoID == nil ? nil : Color.clear)
        } dynamicIsland: { context in
            let kind = context.attributes.metadata?.kind ?? .timer
            let symbol = context.attributes.metadata?.symbolName ?? kind.symbolName
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.metadata?.label ?? String(localized: "Timer"), systemImage: symbol)
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    alarmCountdownText(context.state)
                        .font(.title3.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if let caption = context.attributes.metadata?.sequenceCaption {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        alarmControls(context, size: 38)
                    }
                }
            } compactLeading: {
                Image(systemName: symbol)
                    .foregroundStyle(kind.accentColor)
            } compactTrailing: {
                NarrowIslandAware {
                    alarmCountdownText(context.state)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .frame(maxWidth: 70)
                } narrow: {
                    alarmRing(context.state, span: context.attributes.metadata?.span, tint: kind.accentColor)
                }
            } minimal: {
                Image(systemName: symbol)
                    .foregroundStyle(kind.accentColor)
            }
            .keylineTint(kind.accentColor)
            .widgetURL(context.attributes.metadata.map { TimerAppLink.url(for: $0.timerID) })
        }
        // Apple Watch Smart Stack and CarPlay (SmallActivityTile).
        .supplementalActivityFamilies([.small])
    }
}

/// The narrow island's ring from AlarmKit's own state: draining toward the fire date
/// over the whole run (`span` from the metadata — AlarmKit's `totalCountdownDuration`
/// is only what was left when the alarm was last armed, so a resumed or extended timer
/// would restart full), frozen while paused, empty once it rings.
private func alarmRing(_ state: AlarmPresentationState, span: TimeInterval?, tint: Color) -> CompactRing {
    switch state.mode {
    case .countdown(let countdown):
        let run = max(span ?? 0, countdown.totalCountdownDuration - countdown.previouslyElapsedDuration)
        let start = countdown.fireDate.addingTimeInterval(-run)
        return CompactRing(interval: start...max(start, countdown.fireDate), tint: tint)
    case .paused(let paused):
        let left = paused.totalCountdownDuration - paused.previouslyElapsedDuration
        let run = max(span ?? 0, paused.totalCountdownDuration)
        return CompactRing(fraction: run > 0 ? left / run : 0, tint: tint)
    default:
        return CompactRing(fraction: 0, tint: tint)
    }
}

/// The small tile's sky from AlarmKit's own state: draining toward the fire date,
/// mist while paused, overcast once it's ringing.
private func alarmSky(_ state: AlarmPresentationState) -> LinearGradient {
    switch state.mode {
    case .countdown(let countdown):
        return Sky.gradient(endDate: countdown.fireDate, pausedRemaining: nil)
    case .paused(let paused):
        let remaining = paused.totalCountdownDuration - paused.previouslyElapsedDuration
        return Sky.gradient(endDate: Date().addingTimeInterval(remaining), pausedRemaining: remaining)
    default:
        return Sky.gradient(endDate: .distantPast, pausedRemaining: nil)
    }
}

/// Pause/Resume + Stop (Next/Cancel for a sequence phase). Hidden while alerting —
/// the full-screen alert carries its own Stop/Repeat/Next/Cancel — and for an alarm
/// scheduled before 1.0.4 that has no metadata to address a timer with.
@ViewBuilder
private func alarmControls(_ context: ActivityViewContext<AlarmAttributes<TimerAlarmMetadata>>, size: CGFloat = 44) -> some View {
    if let metadata = context.attributes.metadata {
        switch context.state.mode {
        case .countdown, .paused:
            let isPaused: Bool = { if case .paused = context.state.mode { return true } else { return false } }()
            LiveActivityControls(
                timerID: metadata.timerID,
                isPaused: isPaused,
                secondary: secondaryAction(for: metadata),
                size: size
            )
        default:
            EmptyView()
        }
    }
}

private func secondaryAction(for metadata: TimerAlarmMetadata) -> LiveActivitySecondaryAction {
    guard let phaseIndex = metadata.phaseIndex else { return .stop }
    return metadata.isFinalPhase == true ? .cancelSequence : .next(phaseIndex: phaseIndex)
}

@ViewBuilder
private func alarmCountdownText(_ state: AlarmPresentationState) -> some View {
    switch state.mode {
    case .countdown(let countdown):
        // Always the self-ticking system view, at any duration: AlarmKit — not this
        // app — owns this Live Activity's update cadence, so a static formatted string
        // here (e.g. a day-count snapshot) would freeze until AlarmKit next happens to
        // push a state update, unlike the sibling TimerLiveActivityWidget's equivalent,
        // which the main app's own LiveActivityController keeps refreshing. If a
        // far-future countdown still doesn't render at this width, the fix is a wider
        // frame on the caller, not a switch away from `Text(timerInterval:)`.
        Text(timerInterval: Date.now...max(Date.now, countdown.fireDate), countsDown: true)
    case .paused(let paused):
        Text(TimeFormat.remaining(paused.totalCountdownDuration - paused.previouslyElapsedDuration))
    case .alert:
        Text("Time's up")
    @unknown default:
        Text("")
    }
}

private extension View {
    /// Dark text styles over a timer's photo; otherwise the card keeps the system's.
    @ViewBuilder func darkOverPhoto(_ on: Bool) -> some View {
        if on { environment(\.colorScheme, .dark) } else { self }
    }
}
