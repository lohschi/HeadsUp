#!/bin/zsh
# Mac 2 for the demo: the driver's iPhone (the actual app), its Apple Watch and the CarPlay screen, as simulators.
#
#   1. "HeadsUp iPhone"   iPhone simulator, -display: THE app. Shows what the sensor box hears (the real iPhone 12
#                         in Ear mode + the ESP32 pod next to it), shares its scene with the CarPlay preview and Mac 1
#   2. "HeadsUp Watch"    Apple Watch simulator paired with it    (wrist alerts, via WatchBridge)
#   3. "HeadsUp CarPlay"  iPhone simulator, -carplayPreview       (the CarPlay screen in an 800×480 frame)
#
# Safe to run again at any time: it reuses the simulators, rebuilds, reinstalls and relaunches.
#
#   Tools/demo/mac2.sh                  build, install, launch
#   Tools/demo/mac2.sh --no-build       reuse the last build (faster restart)
#   Tools/demo/mac2.sh --fake           rehearse without the sensor box: a fake pod (a sound circling), a fake siren
#                                       and fake Gemini answers (words, a siren, a dog, a horn every 3 s)
#   Tools/demo/mac2.sh --demo-drive     fallback without the sensor box: the simulated city drive, in the background
#   Tools/demo/mac2.sh --recorded-drive fallback without the sensor box: the recorded test drive, in the background
#   Tools/demo/mac2.sh --mirror-iphone  old layout: the real iPhone is the display, "HeadsUp iPhone" mirrors it
#   Tools/demo/mac2.sh --stop           quit the apps and shut the simulators down
#
# Needs Xcode with an iOS and a watchOS simulator runtime. Nothing is downloaded.
set -euo pipefail

cd "$(dirname "$0")/../.."
REPO=$PWD
BUNDLE=de.hackatum.carpilot
WATCH_BUNDLE=de.hackatum.carpilot.watchkitapp
# Outside the repo: the repo may sit in an iCloud folder, and codesign rejects the Finder metadata iCloud adds.
DD=${HEADSUP_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/HeadsUp-demo}

BUILD=1 FAKE=0 MIRROR_IPHONE=0 STOP=0 DRIVE=
for arg in "$@"; do
  case $arg in
    --no-build) BUILD=0 ;;
    --fake) FAKE=1 ;;
    --demo-drive) DRIVE=demo ;;
    --recorded-drive) DRIVE=replay ;;
    --mirror-iphone) MIRROR_IPHONE=1 ;;
    --stop) STOP=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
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
  for name in "HeadsUp iPhone" "HeadsUp Watch" "HeadsUp CarPlay" "HeadsUp Mirror" "HeadsUp Source"; do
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

PHONE=$(ensure_device "HeadsUp iPhone" "$PHONE_TYPE" "$IOS_RT")
CARPLAY=$(ensure_device "HeadsUp CarPlay" "$WIDE_TYPE" "$IOS_RT")
WATCH=""
if [[ -n $WATCH_RT ]]; then
  WATCH=$(ensure_device "HeadsUp Watch" "$WATCH_TYPE" "$WATCH_RT")
  # Pair the watch with "HeadsUp iPhone"; an older pair (for example with "HeadsUp Mirror") is undone first.
  PAIR=$(xcrun simctl list pairs -j | /usr/bin/python3 -c '
import json, sys
watch, phone = sys.argv[1], sys.argv[2]
for pid, p in json.load(sys.stdin)["pairs"].items():
    if p["watch"]["udid"] == watch:
        print(("ok " if p["phone"]["udid"] == phone else "other ") + pid); break
' "$WATCH" "$PHONE")
  if [[ $PAIR != ok* ]]; then
    [[ $PAIR == other* ]] && xcrun simctl unpair "${PAIR#other }" >/dev/null 2>&1 || true
    xcrun simctl pair "$WATCH" "$PHONE" >/dev/null
    say "Paired \"HeadsUp Watch\" with \"HeadsUp iPhone\""
  fi
else
  say "No watchOS runtime installed: skipping the watch."
fi

say "Booting simulators"
for u in $PHONE $CARPLAY $WATCH; do boot "$u"; done
open -a Simulator

if (( BUILD )); then
  say "Building HeadsUp (iOS) and the watch app"
  xcodebuild -project CarPilot.xcodeproj -scheme CarPilot -destination "id=$PHONE" -derivedDataPath "$DD" build -quiet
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
# The settings also go into the app's defaults: iOS can relaunch the app without launch arguments (the paired watch
# wakes it in the background), and it must come back in the same role. --terminate-running-process makes sure an
# instance woken that way is replaced by one with the arguments.
setdef() { xcrun simctl spawn "$1" defaults write $BUNDLE "$2" "$3" "$4"; }
prepare "$PHONE"
if (( MIRROR_IPHONE )); then
  setdef "$PHONE" mode -string mirror; setdef "$PHONE" ears.displayOnly -bool NO
  setdef "$PHONE" ears.fakePod -bool NO; setdef "$PHONE" ears.fakePhoneSiren -bool NO
  xcrun simctl launch --terminate-running-process "$PHONE" $BUNDLE -mirror >/dev/null
elif [[ -n $DRIVE ]]; then
  # The app has no source switch on screen: the drive is set here and runs in the background ("Listening").
  setdef "$PHONE" mode -string $DRIVE; setdef "$PHONE" scene.share -bool YES
  setdef "$PHONE" ears.role -string hub; setdef "$PHONE" ears.displayOnly -bool NO
  setdef "$PHONE" ears.fakePod -bool NO; setdef "$PHONE" ears.fakePhoneSiren -bool NO
  xcrun simctl launch --terminate-running-process "$PHONE" $BUNDLE -mode $DRIVE -source >/dev/null
else
  setdef "$PHONE" mode -string live; setdef "$PHONE" scene.share -bool YES
  setdef "$PHONE" ears.role -string hub; setdef "$PHONE" ears.displayOnly -bool YES
  if (( FAKE )); then F=YES; else F=NO; fi
  setdef "$PHONE" ears.fakePod -bool $F; setdef "$PHONE" ears.fakePhoneSiren -bool $F
  if (( FAKE )); then EXTRA=(-fakeGemini); else EXTRA=(); fi
  xcrun simctl launch --terminate-running-process "$PHONE" $BUNDLE -display "${EXTRA[@]}" >/dev/null
fi
prepare "$CARPLAY"
setdef "$CARPLAY" mode -string mirror
xcrun simctl launch --terminate-running-process "$CARPLAY" $BUNDLE -carplayPreview -mirror >/dev/null
if (( HAS_WATCH_APP )); then
  # Started after the phone app is up; started earlier it can stay on "iPhone not connected".
  sleep 6
  xcrun simctl launch "$WATCH" $WATCH_BUNDLE >/dev/null
fi

# Side by side: CarPlay preview on the left, then the iPhone, then the watch. Needs Accessibility permission for the
# terminal (System Settings › Privacy & Security › Accessibility); without it the windows stay where they are.
say "Arranging the Simulator windows"
sleep 2
osascript - "HeadsUp CarPlay" "HeadsUp iPhone" "HeadsUp Watch" <<'APPLESCRIPT' 2>/dev/null || say "Couldn't move the windows (allow the terminal under Accessibility, or drag them yourself)."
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

if (( MIRROR_IPHONE )); then
  ROLE="the real iPhone's screen, Mirror mode"
  WAIT='It shows "Waiting for iPhone…" until the real iPhone (HeadsUp open, Menu › Share with Macs nearby on) is nearby.'
elif [[ $DRIVE == demo ]]; then
  ROLE='the app, playing the simulated city drive (train, people, then an ambulance from behind)'
  WAIT='Nothing to wait for: the drive starts at once.'
elif [[ $DRIVE == replay ]]; then
  ROLE='the app, playing the recorded test drive'
  WAIT='Nothing to wait for: the recording starts at once.'
elif (( FAKE )); then
  ROLE='the app, with a fake sensor pod and a fake siren (no hardware needed)'
  WAIT='Nothing to wait for: a siren circles the car.'
else
  ROLE='the app (display); it shows what the sensor box hears'
  WAIT='It says "Waiting for sensor box" until the iPhone 12 (HeadsUp, Ear mode, pod connected) joins on the same Wi-Fi.'
fi
cat <<EOF

Mac 2 is running:
  HeadsUp CarPlay  CarPlay preview (turn the window to landscape with ⌘→ if it shows up portrait)
  HeadsUp iPhone   $ROLE
  HeadsUp Watch    alerts on the wrist
$WAIT
If the watch says "iPhone not connected", run the script again with --no-build.
Restart everything: Tools/demo/mac2.sh --no-build    Stop: Tools/demo/mac2.sh --stop
EOF
