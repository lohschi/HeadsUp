#!/bin/zsh
# Mac 1 ("office Mac") for the demo: HeadsUp for Mac shows what the iPhone setup hears as neon lights at the screen
# edge (like the iPhone and CarPlay), with a small surround view in the bottom-right corner. Both float above every
# app and let clicks through, so the Mac can be used normally. Both can be switched in the menu bar (ear icon).
#
#   Tools/demo/mac1.sh                build HeadsUpMac, edge lights + small surround view
#   Tools/demo/mac1.sh --no-build     reuse the last build
#   Tools/demo/mac1.sh --no-mini      edge lights only, no corner view
#   Tools/demo/mac1.sh --surround     also open the big surround window, full screen (--windowed: as a window)
#   Tools/demo/mac1.sh --fake-scene   synthetic sounds and pod levels, no iPhone needed (fallback / rehearsal)
#
# Safe to run again: it quits a running HeadsUp for Mac first. Leave full screen with Esc or ⌃⌘F.
set -euo pipefail

cd "$(dirname "$0")/../.."
DD=${HEADSUP_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/HeadsUp-demo}
BUILD=1
# --no-ear-hub: the sensor box must join the display on Mac 2, not this Mac. --no-mic: this Mac doesn't listen itself.
ARGS=(--iphone-overlay --no-keychain --no-ear-hub --no-mic)
for arg in "$@"; do
  case $arg in
    --no-build) BUILD=0 ;;
    --windowed|--fake-scene|--log|--no-mini|--surround) ARGS+=($arg) ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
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
print -P "%F{cyan}▸%f Starting. The corner view's status line (and the menu bar's ear icon) says when the iPhone display is connected."
print "  The Gemini key is not read (--no-keychain); the desk overlay still works on-device."
