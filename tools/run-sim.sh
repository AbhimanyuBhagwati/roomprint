#!/bin/sh
# Builds the app, puts it on the iPhone 17 Pro simulator and starts it. The simulator has
# no LiDAR, so this is for the screens, not the scanning. Anything after the script name
# is passed to the app, for example:   tools/run-sim.sh -sample
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
DEVICE="${ROOMPRINT_DEVICE:-iPhone 17 Pro}"
xcodebuild -project ios/Roomprint.xcodeproj -scheme Roomprint -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath ios/build \
  CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error|warning: [^M]|BUILD" | sort -u
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" >/dev/null
xcrun simctl install "$DEVICE" ios/build/Build/Products/Debug-iphonesimulator/Roomprint.app
xcrun simctl terminate "$DEVICE" app.roomprint.Roomprint 2>/dev/null || true
xcrun simctl launch "$DEVICE" app.roomprint.Roomprint "$@"
