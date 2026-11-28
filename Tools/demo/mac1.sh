#!/bin/zsh
# Mac 1 ("office Mac") for the demo: HeadsUp for Mac with the surround view in full screen.
#
#   Tools/demo/mac1.sh                build HeadsUpMac and open the surround view, full screen
#   Tools/demo/mac1.sh --no-build     reuse the last build
#   Tools/demo/mac1.sh --windowed     a normal window instead of full screen
#   Tools/demo/mac1.sh --fake-scene   synthetic sounds and pod levels, no iPhone needed (fallback / rehearsal)
#
# Safe to run again: it quits a running HeadsUp for Mac first. Leave full screen with Esc or ⌃⌘F.
set -euo pipefail

cd "$(dirname "$0")/../.."
DD=${HEADSUP_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/HeadsUp-demo}
BUILD=1
# --no-ear-hub: the sensor box (iPhone 12 in Ear mode) must join the display on Mac 2, not this Mac.
ARGS=(--surround --no-keychain --no-ear-hub)
for arg in "$@"; do
  case $arg in
    --no-build) BUILD=0 ;;
    --windowed|--fake-scene|--log) ARGS+=($arg) ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ -z ${DEVELOPER_DIR:-} ]] && ! xcrun --find xcodebuild >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if (( BUILD )); then
  print -P "%F{cyan}▸%f Building HeadsUp for Mac"
  xcodebuild -project CarPilot.xcodeproj -scheme HeadsUpMac -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" build -quiet
fi
APP=$DD/Build/Products/Debug/HeadsUpMac.app
[[ -d $APP ]] || { echo "No build at $APP. Run without --no-build." >&2; exit 1; }

pkill -f "HeadsUpMac.app/Contents/MacOS/HeadsUpMac" 2>/dev/null && sleep 1 || true
open -n "$APP" --args "${ARGS[@]}"
print -P "%F{cyan}▸%f Surround view starting. The status line at the bottom says when the iPhone is connected."
print "  The Gemini key is not read (--no-keychain); the desk overlay still works on-device."
