# Store screenshots, style C (1.0.17)

The owner's picks (canvas https://claude.ai/artifact/SwVUpv4SC6nPaqma1UDiy3, 2026-12-21):
iPhone style C (headline over the phone, real screens) and the iPad set in landscape,
six slides each.

```
IPHONE_SIM=<6.9" iPhone UDID> IPAD_SIM=<13" iPad UDID> \
  fastlane/screenshot_source/store_c/shoot.sh en-GB en-GB en_GB Europe/London
```

What it does, per locale:

1. `seed.py` writes seven timers (Pasta, Laundry, Focus, Bread proof, Trip to Goa,
   Mom's birthday, Roast) and a Ready at plan (Dinner) into the simulator's App Group through its preferences daemon, and
   `seed.json` with Pasta's end. The app must already be installed on the simulator.
2. `StoreScreenshotTests` (UI tests, skipped unless this script runs them) captures the
   real screens: Mine, People, the Focus sequence, the Show on Screen sheet (iPhone) or
   Show on Screen itself (iPad), and the celebration at midnight
   (`-CelebrationShowsMidnight`, DEBUG) in the time zone given.
3. `StoreScreenshotFrames` (unit test, same gate) draws the TV picture and the Picture in
   Picture window with the app's own views, at the moment the phone's sheet was
   captured, so the TV and the phone show the same time.
4. `upright.swift` bakes each capture's orientation into its pixels; `compose.py` lays
   out the slides and renders them with headless Chrome at the exact App Store sizes:
   iPhone 1320×2868 as `01`–`06`, iPad 2752×2064 as `07`–`12`, into
   `fastlane/screenshots/<locale>/`.

Optional per locale: `labels/<locale>.json` maps the seeded English names to
translations; `captions/<locale>.json` gives `{"iphone": [[headline, subline], …],
"ipad": [...]}` (iPhone lines break at `\n`).

The status bar reads 9:41 (`simctl status_bar override`). Picture in Picture's host app
is drawn: the simulator has no PiP. Upload with `fastlane update_screenshots`, then check
App Store Connect for duplicates (see the fastlane notes).

## Product page header

`header.py <shots dir> <out.png> [--guide]` draws the 1.0.17 product page header (the
owner's pick R2 D: the real app fanned on the room's sky, Mine in the middle) from a
`shoot.sh` capture folder's iPhone captures, at 3840×1646 RGB. `--guide` outlines the
safe area (1646×661 at x 1097, y 493), where Mine's title, its status line and the first row sit. The
en-GB render is `fastlane/product_page/header.png`; fastlane can't upload it: it goes in
App Store Connect by hand (the version's Product Page Information › Header and Search
Results).

## Per-language header and Search Results image (1.0.18)

Each language has its own header and Search Results image: English in
`fastlane/product_page/header.png` and `search_results.png`, the other ten in
`fastlane/product_page/<store locale>/`. After a language's `shoot.sh` run:

```
python3 -I header.py <WORK>/<store>/shots fastlane/product_page/<store>/header.png
python3 -I search_results.py <WORK>/<store>/shots <store> fastlane/product_page/<store>/search_results.png
```

Both go into App Store Connect by hand, per language. Check every set by eye: the
iPad People sheet once didn't open in time (zh-Hans), and the celebration's confetti can
have fallen by the capture (iPad): reshoot that device's set rather than keep an older
slide, since an older celebration slide can carry a year already past. Nothing on a slide
should date it: the celebration seed's message has no year.

`place_product_page.rb` uploads the headers and Search Results images to App Store
Connect and places them on the editable version, every language (see its header).

The Search Results image is the owner's pick S1 (2026-12-30): the Timers slide's words
beside Mine, everything that matters inside the slot's safe area (`--guide` draws it).
It needs the language's iPhone captures (`mine`), so a run that shot only the iPad
can't make it.
