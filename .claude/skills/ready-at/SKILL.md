---
name: ready-at
description: "1.0.18 features: Ready at plans (ReadyPlan.swift, ReadyPlanViews.swift, start alarms armPlanStarts/cancelPlanStarts, StartPlanItemIntent, ReadyPlanNotifications fallback), the typing bar (QuickEntry.parse, QuickEntryBar, QuickWords tables per language), and the sequence run-out warning (A6, NotificationScheduler.runOutWarningID). Read before changing any of these, the New panel's header, or the alarm owners in the stray sweep."
---

# Ready at, the typing bar and the run-out warning (1.0.18, branch `1.0.18`)

Owner's picks (2026-12-26, canvas https://claude.ai/artifact/FnfWx7XL2Fr8315PAxujTb, plan doc https://claude.ai/artifact/T1tUhNeyUmmuFxz1WcqBFj): typing bar B (a field at the top of the New panel), Ready at A + B (bars ending on one line to make the plan, next step + checklist while it runs), start alert 2 (a full alarm), way in 1 (a plan row at the top of Mine), iPad 2 (+ opens iPhone's panel as a popover).

### Typing bar (`sharedTimer/QuickEntry.swift`, `QuickEntryBar.swift`)

- `QuickEntry.parse(_:now:calendar:languages:)` is pure: the phone's first language's `QuickWords` table plus English. Durations take digits in any script and comma decimals; month names come from the system's calendar; clock times per language (7:30, 3pm, à 15h, pukul 15.00, 3点, 3 बजे, ৩টা, الساعة 3); English falls back to `NSDataDetector`. A timer is at most a year (`QuickEntry.longest`). Table-tested in `QuickEntryTests` (every language); add a row there for any new phrase shape.
- **Fillers** ("in", "à", "de") are removed only next to the time or at the ends. An accent left out is forgiven ("a 15h"), an accent typed must be the filler's (`Input.isFiller`): French "thé" read as English "the" and the bar's own hint made an unnamed timer (found 2026-12-26 by `WhatsNewTests.everyTypedExampleReads`).
- **Nothing starts without Start** (or the keyboard's go key). The preview row (`QuickEntryPreview`) opens New Timer filled in. Start is solid, not glass (glass takes taps ~24 pt around it, and the preview beside it opens the sheet).
- The field sits outside the panel's `ViewThatFits` so the keyboard can't rebuild it; the panel follows the on-screen keyboard, not focus (a hardware keyboard shows none). iPad's + is a popover holding the iPhone panel (a system menu can't hold a text field); its picks wait for the popover to close.
- Example text anywhere (the field's prompt, What's New's `TourSample`) is translated into something the bar reads in that language; `everyTypedExampleReads` checks the tour's.
- UI test `testTypingBarStartsWhatWasTyped` (iPhone + iPad).

### Ready at (`sharedTimer/ReadyPlan.swift`, `ReadyPlanViews.swift`, app only)

- A plan is a ready time and its items. **A waiting item is not a timer**: Start (in the app, on its start alarm, or on the fallback notification) makes an ordinary `TimerPayload` with the item's fixed `timerID`, through the usual save/arm/push path, so a second Start makes nothing (`ReadyPlanStore.start` under its `AppGroupLock`). `LiveActivityActions.startPlanItem` saves that timer before any await (an intent torn down midway must not leave an item started with no timer).
- Store: App Group `readyPlans.v1`, one blob per plan, lenient decode (`decodeIfPresent` + default for every later field), unreadable blobs kept on every write. No link, CloudKit, Messages, Clip, Watch, widget or web change. **Sharing plans is a later release** (owner asked 2026-12-26): keep ids stable and each item's `timerID`.
- Rules are pure on `ReadyPlan` (`ReadyPlanTests`): `plannedStart`, `expectedReady` and `slip` read the items' stored timers (a pause, +1:00 or Stop moves the ready time), `problem` (no items / ready time past / too soon for the longest), at most `maxItems` (12, each start is an alarm from the shared pool), finished plans leave Mine after an hour, abandoned ones 12 h past the later of ready time and last end; `prune` a day after.
- **Start alarm**: an alert-only AlarmKit alarm at `readyAt − duration`, id `AlarmController.planStartID` (`<plan>#start#<item>`), Start = `secondaryButton` `.custom` + `secondaryIntent: StartPlanItemIntent` (**`stopIntent` stays nil**, see CLAUDE.md). Every plan start id is owned in the stray sweep (`AlarmOwners(stored, plans:)`; the sweep skips when `ReadyPlanStore.readsWhole()` is false). A new alarm-id kind anywhere must join `AlarmOwners` the same way, or the sweep cancels it.
- **Fallback**: `armPlanStarts` reports which items' starts it covered; every other waiting start (no AlarmKit permission, the limit reached, a failed alarm) gets a notification with a Start action (`ReadyPlanNotifications`, category `readyPlanStart`, answered in `AppDelegate`), added through the notification budget turn; not time-sensitive (no entitlement, owner's choice). Re-armed on every foreground. A tap from a cold launch opens the plan (`ReadyPlanStore.pendingOpenID`).
- Screens: `NewReadyPlanSheet` (board A); Start sits in the top bar only on iPhone windows under 700 pt tall while typing (the open Duo, a phone turned), elsewhere the big button (`startsInTopBar`, unit-tested). Plan screen (board B: next start, checklist, "Running 5m late: ready …"). Mine's plan row (`planRow-<name>`), hidden under a tag filter.
- Verified on the iPhone 14 Pro (2026-12-26): the start alarm rings unlocked (UI test `testDeviceStartAlarmStartsTheItem`) and locked (owner: "It rang locked, Start worked"; `START_LOCKED=1` in the runner's environment locks first, unrun by a test). Simulator tests: `testReadyAtPlanStartsItsItems`, `testReadyAtNotificationStartsAndOpens` (no AlarmKit there, so the fallback path), Duo `testDuoRealHingeTypingBarAndReadyAt`. DEBUG `-SeedReadyPlan`, `-ClearReadyPlanSeeds`.
- Launch-crash lesson (2026-12-26, device only): adding the plan's sheet to `withPresentations` overflowed the iPhone's 1 MB main stack; sheets now sit behind `AnyView` in `withSheets` (CLAUDE.md Releases).

### Sequence run-out warning (A6)

A sequence longer than the pre-armed window (`sequenceWindow`, 8) rings only what was armed when the phone was locked. `AlarmController.runOutWarningDate` (pure) picks the end of the second-to-last covered ringing occurrence when ringing occurrences remain past the window; `NotificationScheduler` schedules one notification there ("Open Timer to keep the sequence ringing"), id `<timer>.runout`, with its own userInfo key, removed by every reschedule, pause, end and cancel (also before the finished-sequence return). Device test `runOutWarningFollowsTheAlarmWindow` (14 Pro, passed 2026-12-26).

### What's New 1.0.18

See the `whats-new-pages` skill (typing bar and Ready at pages).
