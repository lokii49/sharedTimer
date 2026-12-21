//
//  TimerLiveActivityWidget.swift
//  sharedTimerWidget
//

import ActivityKit
import WidgetKit
import SwiftUI

struct TimerLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TimerActivityAttributes.self) { context in
            ActivityFamilySwitch {
                LockScreenTimerView(timerID: context.attributes.timerID, label: liveLabel(context), kind: liveKind(context), state: liveState(context), isFinished: isFinished(context))
                    .padding()
                    // C6: a scrim under the trailing digits/caption, which sit on the
                    // bright end of the sky.
                    .background {
                        ZStack {
                            Sky.gradient(endDate: liveState(context).endDate, pausedRemaining: liveState(context).pausedRemaining)
                            // The timer's own photo over its sky, when it has one.
                            CardPhotoBackground(timerID: context.attributes.timerID)
                            // Above the photo too: the digits and caption sit at the
                            // trailing edge, bright on a sky or a sunny picture.
                            SkyCornerScrim(widthFraction: 0.6, heightFraction: 1.2, anchorY: 0.7)
                        }
                    }
                    // Tapping the card opens that timer's details.
                    .widgetURL(TimerAppLink.url(for: context.attributes.timerID))
            } small: {
                SmallActivityTile(label: liveLabel(context), symbol: liveSymbol(context),
                                  sky: Sky.gradient(endDate: liveState(context).endDate, pausedRemaining: liveState(context).pausedRemaining)) {
                    liveActivityRemainingText(liveState(context))
                }
            }
            .activityBackgroundTint(Color.clear)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(liveLabel(context), systemImage: liveSymbol(context))
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    liveActivityRemainingText(liveState(context))
                        .font(.title3.weight(.medium))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 96, alignment: .trailing)
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Spacer()
                        if !isFinished(context) {
                        LiveActivityControls(
                            timerID: context.attributes.timerID,
                            isPaused: liveState(context).pausedRemaining != nil,
                            secondary: .stop,
                            size: 38
                        )
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: liveSymbol(context))
                    .foregroundStyle(liveKind(context).accentColor)
            } compactTrailing: {
                NarrowIslandAware {
                    // Scales instead of truncating: "1:23:45" didn't fit a fixed 44 pt.
                    compactCountdownText(state: liveState(context))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .frame(maxWidth: 70)
                } narrow: {
                    compactRing(context)
                }
            } minimal: {
                Image(systemName: liveSymbol(context))
                    .foregroundStyle(liveKind(context).accentColor)
            }
            .widgetURL(TimerAppLink.url(for: context.attributes.timerID))
        }
        // Apple Watch Smart Stack and CarPlay (SmallActivityTile).
        .supplementalActivityFamilies([.small])
    }
}

/// Lock Screen banner under the timer's sky: small-caps label leading, thin live
/// countdown trailing — the same light-as-time language as everywhere else.
/// Past its end (or marked stale by the system at `staleDate` = endDate): render the
/// finished state instead of a 0:00 that would otherwise sit there for hours, since the
/// app may not be running to end the activity. See LiveActivityController.endFinished.
/// A sequence's stale render moves on to its next quiet phase (`current(at:)`) instead.
private func isFinished(_ context: ActivityViewContext<TimerActivityAttributes>) -> Bool {
    let state = liveState(context)
    let advanced = state.endDate != context.state.endDate
    return state.pausedRemaining == nil && ((context.isStale && !advanced) || state.endDate <= Date())
}

private func liveState(_ context: ActivityViewContext<TimerActivityAttributes>) -> TimerActivityAttributes.ContentState {
    context.state.current(at: Date())
}

/// Label/kind from the content state (they change with each phase and with Edit),
/// falling back to the attributes for an activity started by an older build.
private func liveLabel(_ context: ActivityViewContext<TimerActivityAttributes>) -> String {
    liveState(context).label ?? context.attributes.label
}

private func liveKind(_ context: ActivityViewContext<TimerActivityAttributes>) -> TimerKind {
    liveState(context).kind ?? context.attributes.kind
}

/// The kind's symbol, or sparkles for a celebration.
private func liveSymbol(_ context: ActivityViewContext<TimerActivityAttributes>) -> String {
    liveKind(context).symbolName(celebration: liveState(context).celebration)
}

private struct LockScreenTimerView: View {
    let timerID: String
    let label: String
    let kind: TimerKind
    let state: TimerActivityAttributes.ContentState
    let isFinished: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .skyLabel(12)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                liveActivityRemainingText(state)
                    .font(.system(size: 30, weight: .light))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 150, alignment: .trailing)
                    .foregroundStyle(.white)
            }
            HStack(alignment: .center) {
                if isFinished {
                    Text("Finished")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                } else if state.pausedRemaining != nil {
                    Text("Paused")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                } else if kind == .countdown {
                    Text(TimeFormat.dateDisplay(state.endDate))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 8)
                // ✕ ends a plain timer; on a sequence (only both-toggles-off phases
                // land on this custom Live Activity) it ends the whole sequence — see
                // LiveActivityActions.stop.
                if !isFinished {
                    LiveActivityControls(
                        timerID: timerID,
                        isPaused: state.pausedRemaining != nil,
                        secondary: .stop
                    )
                }
            }
        }
    }
}

/// The card's big time. Unlike the widgets' `remainingText`, a running countdown under
/// a week ticks live even past 24h ("30:12:05"): a Live Activity only redraws on an
/// update or at its stale date, so a static "1d 6h" stayed on screen long after it had
/// dropped under a day. Further out (or paused) the static string is fine.
@ViewBuilder
private func liveActivityRemainingText(_ state: TimerActivityAttributes.ContentState) -> some View {
    // One clock read: `Date.now...endDate` read the clock again after `remaining > 0`,
    // and a range whose start passed its end in between traps.
    let now = Date.now
    let remaining = state.endDate.timeIntervalSince(now)
    if state.pausedRemaining == nil && remaining > 0 && remaining < 7 * 86400 {
        Text(timerInterval: now...state.endDate, countsDown: true)
    } else if state.pausedRemaining == nil && state.noOvertime != true && remaining <= 0 && -remaining < TimerPayload.overtimeLimit {
        // Overtime (1.0.7, D2): counts up from the end, live, for an hour — the card
        // re-renders at its stale date (the end), so this starts on its own.
        HStack(spacing: 0) {
            Text(verbatim: "+")
            Text(timerInterval: state.endDate...state.endDate.addingTimeInterval(TimerPayload.overtimeLimit), countsDown: false)
        }
        .foregroundStyle(Sky.overtimeInk)
    } else {
        remainingText(endDate: state.endDate, pausedRemaining: state.pausedRemaining)
    }
}

/// The narrow island's ring for the custom card; digits when the activity came from a
/// build without `span`.
@ViewBuilder
private func compactRing(_ context: ActivityViewContext<TimerActivityAttributes>) -> some View {
    let state = liveState(context)
    let tint = liveKind(context).accentColor
    if let span = state.span, span > 0, let start = state.ringStart {
        if let paused = state.pausedRemaining {
            CompactRing(fraction: paused / span, tint: tint)
        } else if isFinished(context) {
            CompactRing(fraction: 0, tint: tint)
        } else {
            CompactRing(interval: start...max(start, state.endDate), tint: tint)
        }
    } else {
        compactCountdownText(state: state)
            .monospacedDigit()
            .foregroundStyle(.white)
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .frame(maxWidth: 44)
    }
}

/// Ultra-compact counterpart for the ~44pt Dynamic Island compact slot.
@ViewBuilder
private func compactCountdownText(state: TimerActivityAttributes.ContentState) -> some View {
    if let pausedRemaining = state.pausedRemaining {
        Text(pausedRemaining >= 86400 ? TimeFormat.compactSnapshot(pausedRemaining) : TimeFormat.remaining(pausedRemaining))
    } else if state.endDate.timeIntervalSinceNow >= 100 * 3600 {
        // Live below 100 h ("99:59:59" is the width the slot already shows under a
        // day). A coarse "1d" here never redrew — the card only re-renders on an
        // update or at its end — so it read "1d" through the whole last day.
        Text(TimeFormat.compactSnapshot(state.endDate.timeIntervalSinceNow))
    } else {
        Text(timerInterval: Date.now...max(Date.now, state.endDate), countsDown: true)
    }
}
