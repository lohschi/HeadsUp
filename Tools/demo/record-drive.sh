#!/bin/zsh
# Records the recorded drive for a video: the phone screen and the real CarPlay screen, each as its own clean video
# (only the simulator's screen: no Mac desktop, widgets or window frames).
#
# The Simulator records video only, so the drive's real sound is added afterwards (Tools/demo/add-sound.swift, from
# the app's "Replay audio" log lines): you get phone-….mp4 / carplay-….mp4 with sound, the silent originals, and
# demo-….mp4 with both side by side in a phone frame and a car-display frame (Tools/demo/compose.swift).
#
# A simulator records one screen at a time, so this makes two takes. Each starts when the app logs
# "Recorded drive: started": take 1 at launch (phone), take 2 when you open HeadsUp on the CarPlay screen (the drive
# starts over then; the script opens the CarPlay window and HeadsUp on it itself). Both takes begin at the same point of the drive, so they line up side by side in a video editor.
#
#   Tools/demo/record-drive.sh                       both takes of the whole drive (~76 s each), into ~/Desktop/HeadsUp-video
#   Tools/demo/record-drive.sh --cut arrive          the 30 s version: drive with horns, then parking in Garching
#   Tools/demo/record-drive.sh --cut depart          the 30 s version: reversing out, then the drive with horns
#   Tools/demo/record-drive.sh --seconds 90          shorter takes
#   Tools/demo/record-drive.sh --only phone|carplay  one take
#   Tools/demo/record-drive.sh --device <name|udid>  another simulator (default "HeadsUp iOS18": real CarPlay works
#                                                    on iOS 18; open its CarPlay window with I/O › External Displays)
#
# The app must already be installed on the simulator (with the CarPlay entitlement, so not a CODE_SIGNING_ALLOWED=NO
# build). Stop early with Ctrl-C: the take so far is kept.
set -euo pipefail
zmodload zsh/datetime
cd "$(dirname "$0")/../.."

SECONDS_PER_TAKE="" CUT="" ONLY="" DEVICE="HeadsUp iOS18" OUT="$HOME/Desktop/HeadsUp-video" OPEN=1
while (( $# )); do
  case $1 in
    --seconds) SECONDS_PER_TAKE=$2; shift ;;
    --only) ONLY=$2; shift ;;
    --cut) CUT=$2; shift ;;
    --device) DEVICE=$2; shift ;;
    --out) OUT=$2; shift ;;
    --no-open) OPEN=0 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

BUNDLE=de.hackatum.carpilot
# One run is as long as the cut (or the whole drive) plus the 2.2 s start screen.
if [[ -z $SECONDS_PER_TAKE ]]; then
  SECONDS_PER_TAKE=$(python3 - "$CUT" <<'PY'
import json, sys
d = json.load(open("CarPilot/Replay/drive-replay.json"))
cut = sys.argv[1]
if cut:
    if cut not in d.get("cuts", {}): sys.exit(f"no cut called {cut}; there are: {', '.join(d.get('cuts', {}))}")
    print(round(sum(b - a for a, b in d["cuts"][cut]) + 2.4, 1))
else:
    print(76)
PY
) || exit 1
fi
CUT_ARGS=(); [[ -n $CUT ]] && CUT_ARGS=(-cut "$CUT")
UDID=$(xcrun simctl list devices -j | python3 -c "
import json, sys
want = sys.argv[1]
for runtime, devs in json.load(sys.stdin)['devices'].items():
    for d in devs:
        if d['udid'] == want or d['name'] == want:
            print(d['udid'], d['name'], sep='\t'); sys.exit()
" "$DEVICE")
[[ -n $UDID ]] || { echo "No simulator called \"$DEVICE\"." >&2; exit 1; }
NAME=${UDID#*$'\t'}; UDID=${UDID%%$'\t'*}
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
mkdir -p "$OUT"
say() { print -P "%F{cyan}▸%f $*"; }
STAMP=$(date +%H%M%S)
LOG=$(mktemp -t headsup-record)

# Launches the app in the recorded drive and follows its console in the background.
launch() {
  : > "$LOG"
  xcrun simctl launch --terminate-running-process --console-pty "$UDID" $BUNDLE -mode replay -replaySound YES $CUT_ARGS > "$LOG" 2>&1 &
  APP_PID=$!
}

# The simulator's CarPlay window, opened if needed (Simulator › I/O › External Displays › CarPlay), then HeadsUp
# pressed on its home screen. macOS UI scripting: the terminal needs Accessibility permission (System Settings ›
# Privacy & Security › Accessibility). Prints "ok" or why not.
open_carplay() {
  # At most 20 s: macOS may first ask whether the terminal may control the Simulator, and waits for an answer.
  local out=$(mktemp -t headsup-cp)
  open_carplay_script > "$out" 2>&1 &
  local pid=$! waited=0
  while kill -0 $pid 2>/dev/null && (( waited < 100 )); do sleep 0.2; (( ++waited )); done
  if kill -0 $pid 2>/dev/null; then
    kill $pid 2>/dev/null
    pkill -f "osascript - $NAME" 2>/dev/null
    echo "no answer within 20 s; allow the terminal under Privacy & Security › Accessibility and Automation"
  elif grep -q "assistive access\|not allowed" "$out"; then
    echo "the terminal needs Accessibility permission (System Settings › Privacy & Security › Accessibility)"
  else
    tail -1 "$out"
  fi
  rm -f "$out"
}

open_carplay_script() {
  osascript - "$NAME" <<'APPLESCRIPT'
on run argv
  set dev to item 1 of argv
  set cpName to dev & " – CarPlay"
  tell application "Simulator" to activate
  tell application "System Events" to tell process "Simulator"
    if not (exists window cpName) then
      repeat with w in windows
        if name of w starts with (dev & " – ") then perform action "AXRaise" of w
      end repeat
      delay 0.3
      click menu item "CarPlay" of menu 1 of menu item "External Displays" of menu 1 of menu bar item "I/O" of menu bar 1
      repeat 40 times
        if exists window cpName then exit repeat
        delay 0.25
      end repeat
      if not (exists window cpName) then return "no CarPlay window"
      delay 3
    end if
    repeat 20 times
      set found to missing value
      repeat with e in (entire contents of window cpName)
        try
          if role of e is "AXButton" and (name of e is "HeadsUp" or description of e is "HeadsUp") then
            set found to e
            exit repeat
          end if
        end try
      end repeat
      if found is not missing value then
        perform action "AXPress" of found
        return "ok"
      end if
      delay 0.5
    end repeat
    return "HeadsUp icon not found on the CarPlay screen"
  end tell
end run
APPLESCRIPT
}

# Waits until the app has logged "Recorded drive: started" `count` times.
wait_for_start() {
  local count=$1
  until (( $(grep -c "Recorded drive: started" "$LOG" 2>/dev/null || true) >= count )); do sleep 0.1; done
}

# Records one screen ("internal" = phone, "external" = CarPlay) for SECONDS_PER_TAKE seconds, then adds the sound.
record() {
  local display=$1 name=$2
  local silent="$OUT/$name-silent.mp4" cues="$OUT/.$name.cues" err=$(mktemp -t headsup-rec)
  local mask=(); [[ $display == internal ]] && mask=(--mask=black)
  local from=$(wc -l < "$LOG")
  xcrun simctl io "$UDID" recordVideo --codec=h264 --display=$display $mask --force "$silent" 2>"$err" &
  local rec=$!
  until grep -q "Recording started" "$err" 2>/dev/null; do sleep 0.02; done
  print "rec $EPOCHREALTIME" > "$cues"
  # How long after the drive (re)started this recording began, for lining up the takes (compose.swift).
  local started=$(grep -o "Recorded drive: started at [0-9.]*" "$LOG" | tail -1 | awk '{print $NF}')
  [[ -n $started ]] && print $(( EPOCHREALTIME - started )) > "$OUT/.$name.lead"
  local stopped=0
  trap "stopped=1" INT
  local end=$(( EPOCHREALTIME + SECONDS_PER_TAKE ))
  while (( ! stopped && EPOCHREALTIME < end )); do sleep 0.2; done
  trap - INT
  kill -INT $rec 2>/dev/null; wait $rec 2>/dev/null || true
  rm -f "$err"
  # The app's sound lines during this take: "Replay audio: play <offset> at <time>" / "pause at <time>".
  tail -n +$(( from + 1 )) "$LOG" | sed -nE 's/.*Replay audio: play ([0-9.]+) at ([0-9.]+).*/play \1 \2/p; s/.*Replay audio: pause at ([0-9.]+).*/pause \1/p' >> "$cues"
  if swift Tools/demo/add-sound.swift "$silent" "$cues" CarPilot/Replay/drive-replay-sound.m4a "$OUT/$name.mp4" 2>/dev/null; then
    say "Saved $OUT/$name.mp4 (with sound)"
  else
    say "Saved $silent (adding the sound failed)"
  fi
  rm -f "$cues"
  (( stopped )) && { kill $APP_PID 2>/dev/null; rm -f "$LOG"; exit 0 }
  return 0
}

if [[ -z $ONLY || $ONLY == phone ]]; then
  say "Take 1: the phone. Starting the recorded drive…"
  launch
  wait_for_start 1
  say "Recording the phone screen for $SECONDS_PER_TAKE s"
  record internal "phone-$STAMP"
  kill $APP_PID 2>/dev/null || true
fi

if [[ -z $ONLY || $ONLY == carplay ]]; then
  say "Take 2: CarPlay. Starting the app…"
  launch
  wait_for_start 1
  sleep 2  # let CarPlay show its home screen after the relaunch
  say "Opening HeadsUp on the CarPlay screen…"
  result=$(open_carplay)
  if [[ $result != ok ]]; then
    say "Couldn't open it myself ($result)."
    say "Open the CarPlay window (I/O › External Displays › CarPlay) and tap HeadsUp there."
  fi
  wait_for_start 2
  say "Recording the CarPlay screen for $SECONDS_PER_TAKE s (tap the map once if you want to show Recent)"
  record external "carplay-$STAMP"
  kill $APP_PID 2>/dev/null || true
fi

# Both takes: one demo video with the iPhone and CarPlay side by side (Tools/demo/compose.swift).
if [[ -z $ONLY && -f "$OUT/phone-$STAMP.mp4" && -f "$OUT/carplay-$STAMP.mp4" ]]; then
  DEMO="$OUT/demo${CUT:+-$CUT}-$STAMP.mp4"
  say "Putting both side by side…"
  LEADS=($(cat "$OUT/.phone-$STAMP.lead" "$OUT/.carplay-$STAMP.lead" 2>/dev/null))
  # When the first cut comes, in seconds after the drive starts: the start screen plus the cut's first part.
  if [[ -n $CUT && ${#LEADS} -eq 2 ]]; then
    LEADS+=($(python3 -c "import json; d=json.load(open('CarPilot/Replay/drive-replay.json')); a,b=d['cuts']['$CUT'][0]; print(round(2.2+b-a,2))"))
  fi
  if swift Tools/demo/compose.swift "$OUT/phone-$STAMP.mp4" "$OUT/carplay-$STAMP.mp4" "$DEMO" $LEADS 2>/dev/null | tail -1; then
    say "Saved $DEMO (iPhone + CarPlay, with sound)"
  fi
fi

rm -f "$LOG" "$OUT"/.*-$STAMP.lead
say "Done: $OUT"
if (( OPEN )); then open "$OUT"; fi
