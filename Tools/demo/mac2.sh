#!/bin/zsh
# Mac 2 for the demo: three screens that mirror the real iPhone at the setup.
#
#   1. "HeadsUp Mirror"   iPhone simulator, Mirror mode           (the iPhone screen)
#   2. "HeadsUp Watch"    Apple Watch simulator paired with it    (wrist alerts, via WatchBridge)
#   3. "HeadsUp CarPlay"  iPhone simulator, -carplayPreview       (the CarPlay screen in an 800×480 frame)
#
# Safe to run again at any time: it reuses the simulators, rebuilds, reinstalls and relaunches.
#
#   Tools/demo/mac2.sh               build, install, launch
#   Tools/demo/mac2.sh --no-build    reuse the last build (faster restart)
#   Tools/demo/mac2.sh --source-sim  also start "HeadsUp Source": a simulator in Demo drive that shares its scene,
#                                    for testing without the real iPhone
#   Tools/demo/mac2.sh --stop        quit the apps and shut the simulators down
#
# Needs Xcode with an iOS and a watchOS simulator runtime. Nothing is downloaded.
set -euo pipefail

cd "$(dirname "$0")/../.."
REPO=$PWD
BUNDLE=de.hackatum.carpilot
WATCH_BUNDLE=de.hackatum.carpilot.watchkitapp
# Outside the repo: the repo may sit in an iCloud folder, and codesign rejects the Finder metadata iCloud adds.
DD=${HEADSUP_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/HeadsUp-demo}

BUILD=1 SOURCE_SIM=0 STOP=0
for arg in "$@"; do
  case $arg in
    --no-build) BUILD=0 ;;
    --source-sim) SOURCE_SIM=1 ;;
    --stop) STOP=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

# xcode-select may point at the Command Line Tools, which have no simulators.
if [[ -z ${DEVELOPER_DIR:-} ]] && ! xcrun --find simctl >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun --find simctl >/dev/null || { echo "Xcode not found. Install Xcode or set DEVELOPER_DIR." >&2; exit 1; }

say() { print -P "%F{cyan}▸%f $*"; }

# UDID of an available simulator with this exact name, or nothing.
udid_named() {
  xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name:
            print(d["udid"]); sys.exit()
' "$1"
}

# Newest installed runtime for a platform ("iOS" or "watchOS").
newest_runtime() {
  xcrun simctl list runtimes available -j | /usr/bin/python3 -c '
import json, sys
rs = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == sys.argv[1] and r["isAvailable"]]
rs.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
print(rs[-1]["identifier"] if rs else "")
' "$1"
}

# First device type whose name is in the wish list, else the newest of that family.
device_type() {
  local family=$1; shift
  xcrun simctl list devicetypes -j | /usr/bin/python3 -c '
import json, sys
family, wishes = sys.argv[1], sys.argv[2:]
types = json.load(sys.stdin)["devicetypes"]
names = {t["name"]: t["identifier"] for t in types}
for w in wishes:
    if w in names: print(names[w]); sys.exit()
fam = [t for t in types if t.get("productFamily") == family]
print(fam[-1]["identifier"] if fam else "")
' "$family" "$@"
}

# Reuse the simulator called $1, or create it.
ensure_device() {
  local name=$1 type=$2 runtime=$3 udid
  udid=$(udid_named "$name")
  if [[ -z $udid ]]; then
    udid=$(xcrun simctl create "$name" "$type" "$runtime")
    say "Created simulator \"$name\"" >&2
  fi
  echo "$udid"
}

boot() { xcrun simctl boot "$1" 2>/dev/null || true; xcrun simctl bootstatus "$1" -b >/dev/null 2>&1 || true; }

if (( STOP )); then
  for name in "HeadsUp Mirror" "HeadsUp Watch" "HeadsUp CarPlay" "HeadsUp Source"; do
    u=$(udid_named "$name"); [[ -n $u ]] && xcrun simctl shutdown "$u" 2>/dev/null || true
  done
  say "Simulators shut down."
  exit 0
fi

IOS_RT=$(newest_runtime iOS)
WATCH_RT=$(newest_runtime watchOS)
[[ -n $IOS_RT ]] || { echo "No iOS simulator runtime installed (Xcode > Settings > Components)." >&2; exit 1; }
PHONE_TYPE=$(device_type iPhone "iPhone 17 Pro" "iPhone 16 Pro" "iPhone 15 Pro")
WIDE_TYPE=$(device_type iPhone "iPhone 17 Pro Max" "iPhone 16 Pro Max" "iPhone 15 Pro Max")
WATCH_TYPE=$(device_type "Apple Watch" "Apple Watch Series 11 (46mm)" "Apple Watch Series 10 (46mm)")

MIRROR=$(ensure_device "HeadsUp Mirror" "$PHONE_TYPE" "$IOS_RT")
CARPLAY=$(ensure_device "HeadsUp CarPlay" "$WIDE_TYPE" "$IOS_RT")
WATCH=""
if [[ -n $WATCH_RT ]]; then
  WATCH=$(ensure_device "HeadsUp Watch" "$WATCH_TYPE" "$WATCH_RT")
  if ! xcrun simctl list pairs | grep -A2 "$WATCH" | grep -q "$MIRROR"; then
    xcrun simctl pair "$WATCH" "$MIRROR" >/dev/null
    say "Paired \"HeadsUp Watch\" with \"HeadsUp Mirror\""
  fi
else
  say "No watchOS runtime installed: skipping the watch."
fi
SOURCE=""
(( SOURCE_SIM )) && SOURCE=$(ensure_device "HeadsUp Source" "$PHONE_TYPE" "$IOS_RT")

say "Booting simulators"
for u in $MIRROR $CARPLAY $WATCH $SOURCE; do boot "$u"; done
open -a Simulator

if (( BUILD )); then
  say "Building HeadsUp (iOS) and the watch app"
  xcodebuild -project CarPilot.xcodeproj -scheme CarPilot -destination "id=$MIRROR" -derivedDataPath "$DD" build -quiet
  [[ -n $WATCH ]] && xcodebuild -project CarPilot.xcodeproj -scheme HeadsUpWatch -destination "id=$WATCH" -derivedDataPath "$DD" build -quiet
fi
APP=$DD/Build/Products/Debug-iphonesimulator/CarPilot.app
WAPP=$DD/Build/Products/Debug-watchsimulator/HeadsUpWatch.app
[[ -d $APP ]] || { echo "No build at $APP. Run without --no-build." >&2; exit 1; }

# Install, allow microphone and location, skip the first-run intro and the watch notification sheet, relaunch.
prepare() {
  local u=$1
  xcrun simctl terminate "$u" $BUNDLE 2>/dev/null || true
  xcrun simctl install "$u" "$APP"
  xcrun simctl privacy "$u" grant microphone $BUNDLE 2>/dev/null || true
  xcrun simctl privacy "$u" grant location $BUNDLE 2>/dev/null || true
  xcrun simctl spawn "$u" defaults write $BUNDLE onboarding.done -bool YES
  xcrun simctl spawn "$u" defaults write $BUNDLE watchSetupShown -bool YES
}

say "Installing and launching"
# The watch app goes on first, so the phone app's WatchConnectivity session sees it when it starts.
HAS_WATCH_APP=0
if [[ -n $WATCH && -d $WAPP ]]; then
  xcrun simctl terminate "$WATCH" $WATCH_BUNDLE 2>/dev/null || true
  xcrun simctl install "$WATCH" "$WAPP"
  HAS_WATCH_APP=1
fi
if [[ -n $SOURCE ]]; then
  prepare "$SOURCE"
  xcrun simctl launch "$SOURCE" $BUNDLE -demo -source >/dev/null
fi
prepare "$MIRROR"
xcrun simctl launch "$MIRROR" $BUNDLE -mirror >/dev/null
prepare "$CARPLAY"
xcrun simctl launch "$CARPLAY" $BUNDLE -carplayPreview -mirror >/dev/null
if (( HAS_WATCH_APP )); then
  # Started after the phone app is up; started earlier it can stay on "iPhone not connected".
  sleep 6
  xcrun simctl launch "$WATCH" $WATCH_BUNDLE >/dev/null
fi

# Side by side: CarPlay preview on the left, then the iPhone, then the watch. Needs Accessibility permission for the
# terminal (System Settings › Privacy & Security › Accessibility); without it the windows stay where they are.
say "Arranging the Simulator windows"
sleep 2
osascript - "HeadsUp CarPlay" "HeadsUp Mirror" "HeadsUp Watch" <<'APPLESCRIPT' 2>/dev/null || say "Couldn't move the windows (allow the terminal under Accessibility, or drag them yourself)."
on run argv
  tell application "System Events" to tell process "Simulator"
    set x to 20
    repeat with wanted in argv
      repeat with w in windows
        if name of w starts with (wanted as text) then
          set position of w to {x, 60}
          set x to x + (item 1 of (get size of w)) + 20
          exit repeat
        end if
      end repeat
    end repeat
  end tell
end run
APPLESCRIPT

cat <<EOF

Mac 2 is running:
  HeadsUp CarPlay  CarPlay preview (turn the window to landscape with ⌘→ if it shows up portrait)
  HeadsUp Mirror   the iPhone screen, Mirror mode
  HeadsUp Watch    alerts on the wrist
They show "Waiting for iPhone…" until the real iPhone (HeadsUp open, Menu › Share with Macs nearby on) is nearby on
the same Wi-Fi with Bluetooth on.$( (( SOURCE_SIM )) && printf '\n"HeadsUp Source" plays the Demo drive and shares it, standing in for the real iPhone.')
If the watch says "iPhone not connected", run the script again with --no-build.
Restart everything: Tools/demo/mac2.sh --no-build    Stop: Tools/demo/mac2.sh --stop
EOF
