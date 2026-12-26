#!/bin/zsh
# iMessage store screenshots (1.0.17, owner's pick B): capture and compose one locale's set.
#
#   imessage.sh <store locale> [iphone|ipad|both]
#   imessage.sh en-GB
#
# Same simulators and variables as shoot.sh (IPHONE_SIM, IPAD_SIM, WORK, DD). Both run
# portrait in the simulator's own language: StoreScreenshotTests.testIMessageScreens
# finds Messages' buttons by their English labels. Slides land in
# fastlane/screenshots/iMessage/<store locale>/ (01–02 iPhone, 03–04 iPad).
# The status bar shows the real time (a minute ahead, when the card is sent), so it
# agrees with the chat's "Today, 1:07 PM" and the card's "ends at". (An ISO date given
# to --time showed the wrong weekday on the iPad; a plain 24-hour time keeps today's.)
set -e
HERE=${0:A:h}; PROJ=${HERE:h:h:h}
STORE=$1; WHICH=${2:-both}
IPHONE_SIM=${IPHONE_SIM:?set IPHONE_SIM}; IPAD_SIM=${IPAD_SIM:?set IPAD_SIM}
WORK=${WORK:-$TMPDIR/store_c}/imessage-$STORE; DD=${DD:-$TMPDIR/store_c/dd}
CAPTIONS=$HERE/captions/$STORE.json
rm -rf $WORK; mkdir -p $WORK/raw $WORK/shots

settle() {  # wait for the machine to calm down after a boot (at most 3 minutes)
  local i=0
  while (( i < 36 )) && (( $(sysctl -n vm.loadavg | awk '{print int($2)}') > 2 * $(sysctl -n hw.ncpu) )); do
    sleep 5; i=$((i + 1))
  done
}

shoot() {  # <udid> <device>
  local sim=$1 dir=$WORK/raw/$2
  xcrun simctl boot $sim 2>/dev/null || true
  xcrun simctl bootstatus $sim -b >/dev/null
  settle
  xcrun simctl status_bar $sim override --time $(date -v+1M +%H:%M) --dataNetwork wifi --wifiMode active \
    --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
  xcrun simctl install $sim $DD/Build/Products/Debug-iphonesimulator/sharedTimer.app
  python3 -I $HERE/seed.py $sim $dir
  # Messages' "Shared with You" sheet marked seen. (A contact for the demo chat's number
  # changed only its avatar: the demo chats keep showing the number.)
  xcrun simctl spawn $sim defaults write com.apple.MobileSMS CollaborationOnboardingVersion -int 1
  for attempt in 1 2; do  # a simulator just booted sometimes fails the first run
    env TEST_RUNNER_STORE_SHOTS_DIR=$dir \
      xcodebuild test-without-building -project $PROJ/sharedTimer.xcodeproj -scheme sharedTimer \
        -destination "id=$sim" -derivedDataPath $DD \
        -only-testing:sharedTimerUITests/StoreScreenshotTests/testIMessageScreens 2>&1 | grep -E "Test run with|error:|failed|passed" || true
    [[ -f $dir/imessage-share.png && -f $dir/imessage-watch.png ]] && break
  done
  xcrun simctl status_bar $sim clear
  xcrun simctl shutdown $sim 2>/dev/null || true   # one simulator at a time
  mkdir -p $WORK/shots/$2
  [[ -x $WORK/upright ]] || swiftc -O $HERE/upright.swift -o $WORK/upright
  for f in $dir/imessage-*.png; do $WORK/upright $f $WORK/shots/$2/${f:t} >/dev/null; done
}

xcodebuild build-for-testing -project $PROJ/sharedTimer.xcodeproj -scheme sharedTimer \
  -destination "generic/platform=iOS Simulator" -derivedDataPath $DD -quiet

[[ $WHICH != ipad ]] && shoot $IPHONE_SIM iphone
[[ $WHICH != iphone ]] && shoot $IPAD_SIM ipad

missing=()  # never compose a slide around a failed capture
[[ $WHICH != ipad ]] && for f in imessage-share imessage-watch; do [[ -f $WORK/shots/iphone/$f.png ]] || missing+=(iphone/$f); done
[[ $WHICH != iphone ]] && for f in imessage-share imessage-watch; do [[ -f $WORK/shots/ipad/$f.png ]] || missing+=(ipad/$f); done
if (( ${#missing} )); then echo "error: missing captures: ${missing[*]}" >&2; exit 1; fi

python3 -I $HERE/compose.py $WORK/shots $PROJ/fastlane/screenshots/iMessage/$STORE ${CAPTIONS:+$([ -f $CAPTIONS ] && echo $CAPTIONS)}
echo "captures: $WORK/shots"
