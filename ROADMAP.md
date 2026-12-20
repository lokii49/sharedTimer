# Timer Roadmap

Status as of 2026-12-13 (1.0.13 build 19 live; 1.0.14 plan below). Goal: beat the real App Store competitors (ShareTimer, ShareMyTimer,
Synced Timer Plus, TimeTo) by closing the live-sync gap and leaning into the one thing none of
them have — a real native iMessage extension — instead of routing sharing through a plain link
or QR code.

## 1.0.14 (plan written 2026-12-13)

1.0.13 (19) went live on 2026-12-13. Every 1.0.13 "build now" item shipped except three nobody reproduced (B8, B14, B22), carried below.

**Release rule from 1.0.14: approval is release.** 1.0.12 and 1.0.13 both went live the moment Apple approved them, while App Store Connect still read MANUAL. Every on-device check runs on the TestFlight build **before** `submit_beta`; never rely on the manual-release setting.

**First (owner):** the TV with AirPlay check on build 19, the App Store binary: iPhone 13 and the Sony on the same Wi-Fi, a 2-minute timer with the alarm on, Show on Screen → TV with AirPlay, phone locked. Expected: "Time's up" and "Alarm sounding" with the tone on the TV at 0:00, the buzz notification on the phone, the phone ringing about a minute later. If it fails, 1.0.14 starts as a fix release.

**Build now** (no decision needed; a failing test first; unreproduced items are reproduced first or closed as unreproduced):

| # | Item | Source |
|---|---|---|
| C1 | `testCalendarImportLoadsEventsWithFullAccess`: the Settings "Calendars" row isn't found on iOS 27.2, and it fails unless calendar access was granted beforehand | 1.0.13 release test run |
| C2 | B8: a request with an empty timer id | carried, unreproduced |
| C3 | B14: the notification service reads requesters without the extended-share entitlement (device only) | carried, unreproduced |
| C4 | B22: the Messages tap window right after a delete | carried, unreproduced |
| C5 | The lower Messages audit items of 2026-12-09: read again, write each one down, then fix | 1.0.13 "not started" |
| C6 | "1 day before" chip: judged against 24 h, so near a clock change it can show dimmed when it would fire, or pickable when it won't | 1.0.13 decision 2 (known edge) |
| C7 | CLAUDE.md: test counts, the App Review note (`fastlane/metadata/review_information/notes.txt`, update it each release), and the approval-is-release rule | housekeeping |

**Build-now status (2026-12-15, branch `build-now-1014`):**
- **C1 fixed:** the test resets Calendar permission before launch, so every run answers the real prompt; the Settings walk is gone. Denial and retry stay covered by the injected-source unit tests. **Cause, probed afterwards:** on the iOS 27.2 simulator "Open Settings" (`openSettingsURLString`) lands on Settings' root page, not Timer's, after a real denial and after `simctl revoke`; the switch is still at Apps › Timer › Calendars ("None", id `CALENDAR`). New owner check below; if a phone does the same, the denied message could name that path (copy + translations, not done).
- **C2 closed:** PR #39 already fills in the id on both paths; the app's fill is now `AccessRequestNeeded.withTimerID(fallback:)`, pinned by `AccessRequestTimerIDTests`. Not reproduced otherwise.
- **C3 built, #52** (owner: add it; needs the App ID capability from a signed-in Xcode build): the notification service lacks `icloud-extended-share-access`. One request alert came through it on 2026-12-09; three were missed on 2026-12-10, but a different cause (heard requests kept only in memory) was found and fixed for those. Adding the key changes its provisioning profile. Nothing changed in code.
- **C4 closed, unreproduced:** no test host and XCUITest can't reach the extension. Of PR #37's two paths, a tap on the still-selected bubble is audit item 2.11 (left as is) and a `didSelect` inside the Undo window bringing the timer back is intended.
- **C6 fixed:** "1 day before" fits when the day before's clock time falls inside the run (`fits(span:endingAt:calendar:)`), in the chips, `kept` and `fireDate`; a repeating countdown also fits when its period holds it.
- **C5:** the 2026-12-09 lower items were re-read from scratch (one read-only pass over `sharedTimerMessages/` and the `Shared/` code it calls); ten found, written down below. Fixed now only what was confirmed end to end, pinned by a `Shared/` test, and doesn't change sync semantics.

| # | Messages audit item (2026-12-15) | Severity | Status |
|---|---|---|---|
| 1 | Opening a linked bubble re-armed and re-requested a card for every timer the peek returned (a peek returns everything since the app's last pull), bringing back swiped-away cards for other timers; a pulled pause didn't cancel reminders | medium | **fixed** (`pulledChanges`) |
| 2 | Accepting a share pushes a local copy stamped newer than the record (e.g. a plain copy paused earlier) over everyone's timer; the app's accept has the same check. Whether a change stamped *before* the accept should win is an owner call, and `pushUp` must be read first to see if the missing `SyncBase` matters | medium | **built, #54** (joining only); two-phone check |
| 3 | A reload (iMessage arriving, a pull) silenced the in-view alert of a sequence phase or yearly occurrence that just ended | low | **fixed** (`shouldStopFinishLoop`) |
| 4 | Adopting a newer plain link that moved the finish kept the AlarmKit-armed flag and the old reminders | low | **fixed** |
| 5 | An accept that lands inside the Undo window leaves the share at once; Undo then restores an unlinked, editable copy | low | **built, #54** (toast drops) |
| 6 | With Sync with iCloud on, a peek stores the person's own private records without a link (Delete only local, Pause can't upload). Skipping them would also change what the notification service stores | medium | **built, #54** (Messages hands over linked only; notification service links own records) |
| 7 | Try Again / Send a Copy Anyway reuse the payload captured at Send, even if it changed or was deleted meanwhile | low | **built, #54** (newest copy) |
| 8 | Undo (Messages and the app) dropped a Stop, so a stopped finish counted overtime again | low | **fixed** (`TimerStore.restore`) |
| 9 | Sync with iCloud on and another of the person's devices shared the timer: Messages shows plain "Delete" (no confirmation) and deletes it for everyone | medium | **built, #54** (peek records the share; "Delete everywhere?" until it has); two-phone check |
| 10 | Tapping another bubble of the timer inside its Undo window brings back that bubble's snapshot, not the removed copy | low | **built, #54** (tap = Undo, then the bubble opens) |

Also found by reading: a refused change's revert re-armed a notification beside the AlarmKit alarm — **fixed in #54** (never reproduced). With Messages in front the finish notification may sound on top of the in-view loop — **not confirmed**, a device check.

**Found while testing (2026-12-15):**
- **Fixed in #53 (test only):** `testShareSheetPeopleAndFallbacks` fails at line 527: the "Switch to invites?" alert doesn't appear after Give People Different Rights… (3 of 3 runs on the branch, and the same on `main`). Pre-existing; not investigated yet.

**Picks (2026-12-15).** The owner said "go with your recommendation", so these are **Claude's picks** (reversible). Canvas: https://claude.ai/artifact/AaVmr2Kadh1cPv3FCRkTUw
- **D1 Keep:** the phone rings and the TV drops it, as today. A per-phase hand-off would cut through the pre-armed window, the sweep and the tick, and can only be checked with the owner at the TV; too risky now that approval is release. A single hand-off for yearly countdowns can come later if wanted.
- **D2 B:** a board of timers in the extra-large portrait size, if the size is offered where it matters. The SDK declares it for iOS 27 and macOS 27; which devices offer it is checked first.
- **D3 B:** wait until Apple documents `appEntityIdentifier`.
- **D4 B:** a real look for a scheduled sequence (list card, detail, Messages and Clip pending views). Not the mock as drawn: keep Delete (the only cancel), Start Now disabled for view-only, the end computed from phases × loops, the start shown as a time with a relative day (never a ticking countdown), and the "armed now" line only when it's true.

**Owner's decisions (2026-12-15, all as recommended):**
- **C3:** add `icloud-extended-share-access` to the notification service; check request alerts with Timer closed on two phones, on TestFlight before submitting.
- **Messages #2:** on accept, the shared timer wins: the private copy is replaced, nothing pushed (app and Messages); two-phone check.
- **Messages #5:** the Undo toast goes away once anything finishes the removal early (accept, send, another removal).
- **Messages #6:** Messages' peek skips the person's own unlinked records (the app stores them with their link); the notification service is unchanged.
- **Messages #7:** Try Again / Send a Copy Anyway send the newest stored copy; deleted meanwhile → cancel with a message.
- **Messages #9:** "Delete for Everyone" with the app's confirmation.
- **Messages #10:** a tap on another bubble of the removed timer inside the Undo window acts as Undo.
- **Two unconfirmed Messages items:** prove (test or reproduce), fix only what's confirmed.
- **C1 follow-up:** the denied Calendar message names Settings › Apps › Timer › Calendars now, without waiting for a phone.
- **First-phase text 1 h–1 d:** "5h" / "1h 30m" instead of "0d 5h"; a day or more unchanged.
- **`testShareSheetPeopleAndFallbacks`:** investigate and fix.
- **1.0.14 extras:** none (no yearly TV hand-off, no Start later for plain timers, no administrator role).

**Needs a pick** (mockups first; picked above):

| # | Item | Notes |
|---|---|---|
| D1 | TV finish for sequences, yearly countdowns and vibrate-only timers | Today the phone rings and the TV drops; the Showing card says so. Sequences need a hand-off per phase. |
| D2 | iOS 27 extra-large portrait widget (`systemExtraLargePortrait`) | Same `#if compiler(>=6.4)` + `#available` gate as the narrow island |
| D3 | AlarmKit `appEntityIdentifier` (iOS 27) | Links each alarm to its timer; changes every alarm; device-only to check |
| D4 | One headline feature: an administrator role for Ask to Join, a real design for scheduled sequences, or "Start later" for plain timers | Owner-only admission was kept on 2026-12-10; the scheduled look is a placeholder; "Start later" is sequence-only by product choice |

**Owner's hands** (on screen, never checked): Calendar import → Don't Allow → Open Settings on a phone: does it land on Timer's page or Settings' root (C1); StandBy (day and night) and a tinted Home Screen; the Mac menu-bar Live Activity; Watch Control Center; the narrow Dynamic Island ring on an AlarmKit card on a device; a third Apple ID on a claimed invite link; request alerts reaching a closed app; native-speaker review of the translations.

**Not doing** (decided): a time-sensitive entitlement so the buzz comes through Do Not Disturb (owner, 2026-12-12); refusing huge links (capped instead, 1.0.13 decision 4); Google Cast while it would change the "Data Not Collected" label (decided later, 2026-12-11).

## 1.0.13 (plan written 2026-12-11)

No 1.0.13 plan existed before this; this list gathers every open item from ROADMAP, CLAUDE.md, the release notes kept in memory and the open PRs. 1.0.12 (18) is still in review and `main` has moved past it: a fix for a rejection must be cut from the build-18 commit (`d084cb3`), not from `main`.

**Build now** (no decision needed; a failing test first; findings marked unverified are reproduced first or listed as unreproduced; iCloud paths on the simulator and in unit tests only; no wire or CloudKit field change):

| # | Item | Source |
|---|---|---|
| B1 | Yearly "Next Year" from the detail screen leaves the screen stale until Spotlight answers: `LiveActivityActions` awaits `TimerSpotlightIndex.refreshAwaiting()` before posting `.externalTimerStoreChange` (fails `testYearlyCountdownImportCanSkipPauseResumeAndDelete` on the simulator). Post the UI refresh first. | 1.0.12 pre-submit run |
| B2 | Add tapped before iCloud answers keeps a dead copy; with Sync on, the request is dropped | 1.0.12 audit (lower) |
| B3 | Duplicate request alerts: `collect` reads `announced` outside the lock; app and notification service race on an in-process lock | 1.0.12 audit |
| B4 | A leaver's cancel isn't retried on a save conflict | 1.0.12 audit |
| B5 | A "Removed it" name is lost on a second reconcile | 1.0.12 audit |
| B6 | An in-flight invite's label is dropped by reconcile | 1.0.12 audit |
| B7 | Heard requests stay after Stop Sharing or an account change; "iCloud didn't respond" shown when it did | 1.0.12 audit |
| B8 | A request with an empty timer id (unverified) | 1.0.12 audit |
| B9 | Try Again after a timeout can make a second invite | 1.0.12 audit |
| B10 | "Nothing changed" may be false after a timeout | 1.0.12 audit |
| B11 | A request-alert tap can drop or close the People sheet | 1.0.12 audit |
| B12 | Duplicate accepts from `onAppear` plus foreground | 1.0.12 audit |
| B13 | A late Ask to Join callback can replace a half-filled Messages compose form | 1.0.12 audit |
| B14 | The notification service reads requesters without the extended-share entitlement (unverified) | 1.0.12 audit |
| B15 | 19 stale keys in the app's string catalog | 1.0.12 audit |
| B16 | `ViewOnlyShareTests` mostly test the test-only `prepareShare` | 1.0.12 audit |
| B17 | Reminder offsets across a daylight-saving change | 1.0.11 left open |
| B18 | Reminder chips on yearly countdowns | 1.0.11 left open |
| B19 | A History duplicate at a millisecond edge | 1.0.11 left open |
| B20 | The `syncAwaiting` generation token | 1.0.11 left open |
| B21 | The link `paused` cap | 1.0.11 left open |
| B22 | The Messages tap window right after a delete | 1.0.11 left open |
| B23 | Large text: People's View/Change switch doesn't scale; the Spanish detail line ("termina a las 14:…") truncates at AX5 | 1.0.12 pre-submit run |
| B24 | A unit test that `TimerPayload.from(url:)` ignores `display`; run the Worker tests against the display page | Show on Screen |
| B25 | CLAUDE.md test counts are out of date | CLAUDE.md |
| B26 | Code health: `ContentView.swift` expiry tick and cloud merge, duplicated sequence re-derive, `subtitle()` copied in 3 views, three record-and-prune helpers in AlarmController | 1.0.7 plan (opportunistic) |

**Not started:** B26 (waits until the fix PRs merge, since it rewrites the same files) and the lower Messages audit items of 2026-12-09, which were never written down item by item and need a fresh read before anything is built.

**Owner's picks on the canvas (2026-12-11):** TV link **A** (a row under Start: Copy Link / Share), admin role **D** (not shipped; owner-only admission stays), What's New **A** (one page, Show on Screen), later **B** (2026-12-12, after TV with AirPlay shipped: a second page, TV with AirPlay; canvas https://claude.ai/artifact/GdBo9LH7SN62rmdDsFyW97).

**A TV without a browser (2026-12-11):** the Sony test worked through Google Cast (catt, someone else's receiver), and the owner wants both AirPlay and Cast. **AirPlay**: the plan was a separate screen while mirroring (#40); the Sony gave none, so it was removed (#44) — see the result below. **Cast decided later**, because both routes cost something: Google's Cast SDK sends a device ID, diagnostics and usage data to Google (the label would become "Data Not Linked to You"), and talking to a Chromecast without the SDK breaks Google's terms (apps have been blocked). Either route needs a receiver registered under the owner's Google account (one-time US$5), and a TV may close a non-media receiver after ~5 minutes idle. The TV link row is worded for browsers, since this Sony has none.

**AirPlay result on the Sony (2026-12-11):**
- **Second screen (#40): doesn't work.** With mirroring on, iOS gave Timer no second screen, so the code was removed.
- **AirPlay as video: works in a spike.** The countdown played full screen on the TV, with the phone free and no mirroring.
- **Next:** the owner said build the prototype (live changes, staying in time, background), with mockups for the phone side.

**Open questions with defaults applied (owner said "go ahead", 2026-12-11, no answers):** AirPlay phone side A or B (build the TV side first; A if still unpicked — B's buttons can go on top); #37's four: no stricter link decoder (wire change), "1 day before" = same clock time the day before, silent first occurrence kept without a new string, Spotlight simulator hang undecided pending a quiet re-run. TV link hidden for a view-only share (#38).

**Five decisions, Claude's picks (owner: "come up with these", 2026-12-11; each reversible):**
1. AirPlay phone side **A** (status card, phone free). B's Pause/+1:00 would break Show on Screen's read-only rule; it can go on top later. Built in #40, then removed in #44: mirroring to the Sony gave Timer no second screen. AirPlay as video replaces it (prototype).
2. "1 day before" = **same clock time the previous day** (23 or 25 h across a clock change), as in #37. Known edge: the chip dims by run length against 24 h, so near a clock change a countdown within an hour of 24 h can show the chip dimmed when it would fit, or pickable when it won't fire. Not fixed.
3. Yearly reminder chip too close this time: **say so**. A note under the chips reads "Too close to remind this time. It will from the next one on.", in nine languages, app and Messages (#37). Compose already dims a chip that can't fire, so a pickable chip has to mean it reminds.
4. Huge links: **don't refuse**. The cap in #37 already stops the invalid end time. Refusing would touch three decoders, the 47 pinned web verdicts, the website copy and the Worker together, and links already sent stay out there forever. Open (low).
5. Spotlight hang: **give up after 8 s** (#37). Indexing continues, later waits on the same stuck run return at once, and Siri changes push to iCloud before waiting. The real-index test doesn't run its checks when Spotlight isn't answering. Both hanging tests pass on the iPhone 17 simulator.
