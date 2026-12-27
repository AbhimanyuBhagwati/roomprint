#!/bin/sh
# Taps through the app in the iPhone simulator the way a person would: picks things on the
# plan, types a tape size in and takes it back, zooms and drags, filters and searches the
# measurements, turns an AI's answer into a design, goes from 3D to the camera and back.
#   tools/ui-test.sh                                  every flow
#   tools/ui-test.sh testZoomingAndMovingThePlan      one of them
#   tools/ui-test.sh pictures FOLDER [SCAN-ID THING-ID]
#                                                     no checks: a picture of every screen, saved in FOLDER
#                                                     (ROOMPRINT_LOOK=dark before it: in dark;
#                                                     ROOMPRINT_GROUPS="SheetPictures": only some of them)
# A failed run leaves its screenshots in ios/build/ui-test.xcresult (open it with Xcode).
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEVICE="${ROOMPRINT_DEVICE:-iPhone 17 Pro}"
ONLY=""
PICTURES="${ROOMPRINT_GROUPS:-RoomPictures SheetPictures ArrangePictures CameraPictures}"
# The groups run at the same time, each in its own copy of the simulator.
SIDE_BY_SIDE="-parallel-testing-enabled YES -parallel-testing-worker-count ${ROOMPRINT_WORKERS:-4}"
if [ "$1" = "pictures" ]; then
  [ -n "$2" ] || { echo "Say where the pictures go: tools/ui-test.sh pictures FOLDER [SCAN-ID THING-ID]"; exit 2; }
  mkdir -p "$2"
  export TEST_RUNNER_ROOMPRINT_SHOTS="$(cd "$2" && pwd)" TEST_RUNNER_ROOMPRINT_SCAN="$3" TEST_RUNNER_ROOMPRINT_THING="$4"
  for group in $PICTURES; do ONLY="$ONLY -only-testing:RoomprintUITests/$group"; done
  # One after another, on the simulator itself: only that one can be told to be light or dark.
  ONLY="$ONLY -parallel-testing-enabled NO"
  xcrun simctl bootstatus "$DEVICE" -b >/dev/null
  xcrun simctl ui "$DEVICE" appearance "${ROOMPRINT_LOOK:-light}"
  xcrun simctl status_bar "$DEVICE" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
  trap 'xcrun simctl ui "$DEVICE" appearance light' EXIT
elif [ $# -gt 0 ]; then
  # Each flow is found in its group.
  for name in "$@"; do
    group="$(awk -v want="func $name(" '/^final class/ { c = $3; sub(/:.*/, "", c) } index($0, want) { print c; exit }' ios/RoomprintUITests/*.swift)"
    [ -n "$group" ] || { echo "There is no flow called $name."; exit 2; }
    ONLY="$ONLY -only-testing:RoomprintUITests/$group/$name"
  done
else
  # All of them.
  for group in $PICTURES Motion; do ONLY="$ONLY -skip-testing:RoomprintUITests/$group"; done
  ONLY="$ONLY $SIDE_BY_SIDE"
fi
rm -rf ios/build/ui-test.xcresult
LOG=ios/build/ui-test.log
# shellcheck disable=SC2086
xcodebuild -project ios/Roomprint.xcodeproj -scheme Roomprint -destination "platform=iOS Simulator,name=$DEVICE" \
  -derivedDataPath ios/build -resultBundlePath ios/build/ui-test.xcresult $ONLY test 2>&1 | tee "$LOG" \
  | grep --line-buffered -E "^Test [Cc]ase|error: -\[|\.swift:[0-9]+: error|Executed [0-9]+ tests?, with .* in .*\) seconds|\*\* TEST" \
  | sed -l -E -e "s/^Test Case .-\[RoomprintUITests\.[A-Za-z]* (.*)\]. (.*)$/  \2  \1/" \
              -e "s/^Test case '[A-Za-z]*\.([A-Za-z0-9]*)\(\)' ([a-z]*) on .* \(([0-9]+)\.[0-9]* seconds\)$/  \2  \1  (\3 s)/" \
  | awk '!seen[$0]++ { print; fflush() }'
if ! grep -q "\*\* TEST SUCCEEDED" "$LOG"; then
  # What went wrong, in the words of the checks. (Side by side, Xcode leaves them out of its log.)
  xcrun xcresulttool get test-results summary --path ios/build/ui-test.xcresult 2>/dev/null \
    | node -e 'let t="";process.stdin.on("data",d=>t+=d).on("end",()=>{try{for(const f of JSON.parse(t).testFailures||[])console.log("  "+f.testName+": "+f.failureText.slice(0,400))}catch{}})'
  exit 1
fi
