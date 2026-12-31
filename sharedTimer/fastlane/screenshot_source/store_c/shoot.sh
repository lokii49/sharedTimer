#!/bin/zsh
# Store screenshots, style C (1.0.17): capture, draw and compose one locale's set.
#
#   shoot.sh <store locale> <language> <locale> <time zone> [iphone|ipad|both|duo]
#   shoot.sh en-GB en-GB en_GB Europe/London
#
# duo (1.0.18): the iPhone Duo set on DUO_SIM (the Duo simulator, its real hinge), six
# open slides at 2853×2007 into fastlane/duo_screenshots/<store locale>/ (deliver can't
# upload that size: place_duo.rb does). CLOCK_TZ, if set, runs every screen but the
# celebration on that zone, for afternoon times in every language; the celebration keeps
# <time zone>, whose city it names.
#
# Simulators: IPHONE_SIM (6.9", 1320×2868) and IPAD_SIM (13", 2752×2064 landscape),
# UDIDs, booted here. WORK (default $TMPDIR/store_c) holds captures and slide HTML.
# Slides land in fastlane/screenshots/<store locale>/ (01–06 iPhone, 07–12 iPad).
# Optional: labels/<store locale>.json (seeded timer names) and
# captions/<store locale>.json (see compose.py).
set -e
HERE=${0:A:h}; PROJ=${HERE:h:h:h}
STORE=$1; LANG_=$2; LOC=$3; TZ_=$4; WHICH=${5:-both}
if [[ $WHICH == duo ]]; then DUO_SIM=${DUO_SIM:?set DUO_SIM}
else IPHONE_SIM=${IPHONE_SIM:?set IPHONE_SIM}; IPAD_SIM=${IPAD_SIM:?set IPAD_SIM}; fi
WORK=${WORK:-$TMPDIR/store_c}/$STORE; DD=${DD:-$TMPDIR/store_c/dd}
LABELS=$HERE/labels/$STORE.json; CAPTIONS=$HERE/captions/$STORE.json
rm -rf $WORK; mkdir -p $WORK/raw $WORK/shots

settle() {  # wait for the machine to calm down after a boot (at most 3 minutes)
  local i=0
  while (( i < 36 )) && (( $(sysctl -n vm.loadavg | awk '{print int($2)}') > 2 * $(sysctl -n hw.ncpu) )); do
    sleep 5; i=$((i + 1))
  done
}
restore() {  # put the simulators' own language back, also when a step fails
  for sim in ${IPHONE_SIM:-} ${IPAD_SIM:-}; do
    [[ -n $sim ]] || continue
    [[ -f ${WORK:h}/global-$sim.plist ]] || continue
    xcrun simctl shutdown $sim 2>/dev/null || true
    mv ${WORK:h}/global-$sim.plist ~/Library/Developer/CoreSimulator/Devices/$sim/data/Library/Preferences/.GlobalPreferences.plist
  done
}
trap restore EXIT

prepare() {  # <udid>. The iPad's status bar shows the date, so the iPad itself runs in the
             # locale's language (its own settings kept, put back at the end). Not the
             # iPhone: its bar shows only 9:41, and a language switch makes iOS redraw
             # every widget and the wallpaper, which can time out a screenshot.
  local prefs=~/Library/Developer/CoreSimulator/Devices/$1/data/Library/Preferences/.GlobalPreferences.plist
  if [[ $1 == $IPAD_SIM ]]; then
    if [[ ! -f $prefs ]]; then  # a new simulator writes its settings on its first boot
      xcrun simctl boot $1 2>/dev/null || true; xcrun simctl bootstatus $1 -b >/dev/null
    fi
    xcrun simctl shutdown $1 2>/dev/null || true
    [[ -f ${WORK:h}/global-$1.plist ]] || cp $prefs ${WORK:h}/global-$1.plist
    plutil -replace AppleLanguages -json "[\"$LANG_\"]" $prefs
    plutil -replace AppleLocale -string $LOC $prefs
  fi
  xcrun simctl boot $1 2>/dev/null || true
  xcrun simctl bootstatus $1 -b >/dev/null
  settle
  xcrun simctl status_bar $1 override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
}
seed() {  # <udid> <dir>. Installs this build first: the seed goes into its App Group,
          # which a new simulator doesn't have until the app is on it.
  xcrun simctl install $1 $DD/Build/Products/Debug-iphonesimulator/sharedTimer.app
  python3 -I $HERE/seed.py $1 $2 ${LABELS:+$([ -f $LABELS ] && echo $LABELS)}
}
runtests() {  # <udid> <dir> <test>
  env TEST_RUNNER_STORE_SHOTS_DIR=$2 TEST_RUNNER_TZ=$TZ_ TEST_RUNNER_STORE_SHOTS_LANG=$LANG_ TEST_RUNNER_STORE_SHOTS_LOCALE=$LOC \
      TEST_RUNNER_STORE_SHOTS_TZ=$TZ_ TEST_RUNNER_STORE_SHOTS_CLOCK_TZ=${CLOCK_TZ:-} \
    xcodebuild test-without-building -project $PROJ/sharedTimer.xcodeproj -scheme sharedTimer \
      -destination "id=$1" -derivedDataPath $DD -only-testing:$3 2>&1 | grep -E "Test run with|error:|failed|passed" || true
}
upright() {  # <raw dir> <device>
  mkdir -p $WORK/shots/$2
  [[ -x $WORK/upright ]] || swiftc -O $HERE/upright.swift -o $WORK/upright
  for f in $1/*.png; do $WORK/upright $f $WORK/shots/$2/${f:t} >/dev/null; done
}

frames() {  # the TV and PiP pictures, drawn by the app at the phone sheet's moment,
            # while the seeded Pasta still counts (the sky and "Ends" read the real clock)
  local dir=$1
  # The unit tests' host is the app itself: give it the locale's language and format.
  xcrun simctl spawn $IPHONE_SIM defaults write com.lokesh.sharedTimer AppleLanguages -array $LANG_
  xcrun simctl spawn $IPHONE_SIM defaults write com.lokesh.sharedTimer AppleLocale $LOC
  for attempt in 1 2; do  # a simulator just booted sometimes fails the first run ("Testing failed")
    runtests $IPHONE_SIM $dir "sharedTimerTests/StoreScreenshotFrames/tvAndPiPFrames()"
    [[ -f $dir/tv.png ]] && break
  done
  xcrun simctl spawn $IPHONE_SIM defaults delete com.lokesh.sharedTimer AppleLanguages 2>/dev/null || true
  xcrun simctl spawn $IPHONE_SIM defaults delete com.lokesh.sharedTimer AppleLocale 2>/dev/null || true
  cp $dir/tv.png $dir/pip.png $WORK/shots/
}

xcodebuild build-for-testing -project $PROJ/sharedTimer.xcodeproj -scheme sharedTimer \
  -destination "generic/platform=iOS Simulator" -derivedDataPath $DD -quiet

if [[ $WHICH == duo ]]; then
  prepare $DUO_SIM; seed $DUO_SIM $WORK/raw/duo
  for attempt in 1 2; do  # the Duo simulator's first launch often fails ("No such process")
    runtests $DUO_SIM $WORK/raw/duo sharedTimerUITests/StoreScreenshotTests/testDuoStoreScreens
    [[ -f $WORK/raw/duo/open-celebration.png ]] && break
  done
  upright $WORK/raw/duo duo
  missing=()
  for f in open-mine open-people open-plan open-show open-focus open-celebration; do
    [[ -f $WORK/raw/duo/$f.png ]] || missing+=(duo/$f); done
  if (( ${#missing} )); then echo "error: missing captures: ${missing[*]}" >&2; exit 1; fi
  python3 -I $HERE/duo.py $WORK/shots $PROJ/fastlane/duo_screenshots/$STORE ${CAPTIONS:+$([ -f $CAPTIONS ] && echo $CAPTIONS)}
  echo "captures: $WORK/shots"
  exit 0
fi

if [[ $WHICH != ipad ]]; then
  prepare $IPHONE_SIM; seed $IPHONE_SIM $WORK/raw/iphone
  runtests $IPHONE_SIM $WORK/raw/iphone sharedTimerUITests/StoreScreenshotTests/testIPhoneStoreScreens
  frames $WORK/raw/iphone
  upright $WORK/raw/iphone iphone
fi
xcrun simctl shutdown $IPHONE_SIM 2>/dev/null || true
if [[ $WHICH != iphone ]]; then
  prepare $IPAD_SIM; seed $IPAD_SIM $WORK/raw/ipad
  runtests $IPAD_SIM $WORK/raw/ipad sharedTimerUITests/StoreScreenshotTests/testIPadStoreScreens
  if [[ $WHICH == ipad ]]; then  # no iPhone sheet to match: draw them from the iPad's seed
    xcrun simctl shutdown $IPAD_SIM 2>/dev/null || true; prepare $IPHONE_SIM; frames $WORK/raw/ipad
    xcrun simctl shutdown $IPHONE_SIM 2>/dev/null || true
  fi
  upright $WORK/raw/ipad ipad
  xcrun simctl shutdown $IPAD_SIM 2>/dev/null || true   # one simulator at a time: two booted slowed every step
fi

missing=()  # a failed capture leaves a gap: never compose a slide around it
[[ $WHICH != ipad ]] && for f in mine plan focus people show-sheet celebration tv pip; do
  [[ -f $WORK/raw/iphone/$f.png ]] || missing+=(iphone/$f); done
[[ $WHICH != iphone ]] && for f in mine plan focus people show celebration; do
  [[ -f $WORK/raw/ipad/$f.png ]] || missing+=(ipad/$f); done
if (( ${#missing} )); then echo "error: missing captures: ${missing[*]}" >&2; exit 1; fi

python3 -I $HERE/compose.py $WORK/shots $PROJ/fastlane/screenshots/$STORE ${CAPTIONS:+$([ -f $CAPTIONS ] && echo $CAPTIONS)}
echo "captures: $WORK/shots"
