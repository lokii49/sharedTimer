# Timer Roadmap

Status as of 2026-12-11 (1.0.12 build 18 in review; 1.0.13 plan below). Goal: beat the real App Store competitors (ShareTimer, ShareMyTimer,
Synced Timer Plus, TimeTo) by closing the live-sync gap and leaning into the one thing none of
them have — a real native iMessage extension — instead of routing sharing through a plain link
or QR code.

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

**Owner's picks on the canvas (2026-12-11):** TV link **A** (a row under Start: Copy Link / Share), admin role **D** (not shipped; owner-only admission stays), What's New **A** (one page, Show on Screen).

**A TV without a browser (2026-12-11):** the Sony test worked through Google Cast (catt, someone else's receiver), and the owner wants both AirPlay and Cast. **AirPlay in 1.0.13**: while the phone mirrors to a TV, Show on Screen draws the wide Corner layout on the TV as a separate screen (live: pause and extend reach it), with the phone keeping its own controls; phone-side look needs a mockup. **Cast decided later**, because both routes cost something: Google's Cast SDK sends a device ID, diagnostics and usage data to Google (the label would become "Data Not Linked to You"), and talking to a Chromecast without the SDK breaks Google's terms (apps have been blocked). Either route needs a receiver registered under the owner's Google account (one-time US$5), and a TV may close a non-media receiver after ~5 minutes idle. The TV link row is worded for browsers, since this Sony has none.

**AirPlay result on the Sony (2026-12-11):**
- **Second screen (#40): doesn't work.** With mirroring on, iOS gave Timer no second screen, so the code was removed.
- **AirPlay as video: works in a spike.** The countdown played full screen on the TV, with the phone free and no mirroring.
- **Next:** the owner said build the prototype (live changes, staying in time, background), with mockups for the phone side.

**Open questions with defaults applied (owner said "go ahead", 2026-12-11, no answers):** AirPlay phone side A or B (build the TV side first; A if still unpicked — B's buttons can go on top); #37's four: no stricter link decoder (wire change), "1 day before" = same clock time the day before, silent first occurrence kept without a new string, Spotlight simulator hang undecided pending a quiet re-run. TV link hidden for a view-only share (#38).

**Five decisions, Claude's picks (owner: "come up with these", 2026-12-11; each reversible):**
1. AirPlay phone side **A** (status card, phone free). B's Pause/+1:00 would break Show on Screen's read-only rule; it can go on top later. Built in #40 (stacked on #38). Merging #40 is blocked until a development build has been mirrored to the Sony: the simulator's TV-out screen isn't seen as a display, so falling back to mirroring is untested.
2. "1 day before" = **same clock time the previous day** (23 or 25 h across a clock change), as in #37. Known edge: the chip dims by run length against 24 h, so near a clock change a countdown within an hour of 24 h can show the chip dimmed when it would fit, or pickable when it won't fire. Not fixed.
3. Yearly reminder chip too close this time: **say so**. A note under the chips reads "Too close to remind this time. It will from the next one on.", in nine languages, app and Messages (#37). Compose already dims a chip that can't fire, so a pickable chip has to mean it reminds.
4. Huge links: **don't refuse**. The cap in #37 already stops the invalid end time. Refusing would touch three decoders, the 47 pinned web verdicts, the website copy and the Worker together, and links already sent stay out there forever. Open (low).
5. Spotlight hang: **give up after 8 s** (#37). Indexing continues, later waits on the same stuck run return at once, and Siri changes push to iCloud before waiting. The real-index test doesn't run its checks when Spotlight isn't answering. Both hanging tests pass on the iPhone 17 simulator.
