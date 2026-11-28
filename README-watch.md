# HeadsUp on Apple Watch, and sounds inside the car

Many deaf and older drivers notice a tap on the wrist more reliably than a screen. The iPhone keeps doing all the listening. The watch shows the current alert and plays a vibration pattern for each sound.

## How it fits together

| Part | File | What it does |
| --- | --- | --- |
| iPhone → watch | `CarPilot/Engine/WatchBridge.swift` | Observes `SoundEngine.shared.$alert` and sends a small dictionary: kind, title, SF Symbol, urgency, bearing, cabin flag, where text, hint, event id |
| Permission | `CarPilot/Watch/WatchSetupSheet.swift` | Explains notifications once, before iOS asks (only when a watch is paired) |
| Watch app | `HeadsUpWatch/` | `AlertReceiver` (WatchConnectivity, drive session, polling), `HapticPatterns`, `AlertView`, notification layout |
| In-car sounds | `CarPilot/Model/SoundKind.swift`, `CarPilot/Engine/CabinSoundGate.swift` | Turn signal left on, warning chime, engine knocking |
| Own chime model | `CarPilot/Engine/ChimeClassifier.swift`, `Tools/ChimeModel/` | Optional Create ML model for one specific chime |

## Vibration patterns

Each sound has its own rhythm, so the driver can tell them apart without looking. Pauses are at least 0.3 s, because the Taptic Engine drops haptics that come closer together. In the watch app, **Feel the patterns** plays each one, so drivers can learn them while parked.

| Sound | Urgency | Pattern (WKHapticType, pause before it) | Feels like |
| --- | --- | --- | --- |
| Siren | critical | directionUp, 0.5 s directionDown, 0.5 s directionUp, 0.5 s directionDown | rising and falling wail |
| Train horn | critical | notification, 1.0 s notification, 1.0 s notification | three long blasts |
| Screeching tyres | critical | failure, 0.6 s failure | two harsh bursts |
| Car horn | warning | stop, 0.3 s stop | honk-honk |
| Reversing vehicle | warning | start, 0.5 s start, 0.5 s start | beep, beep, beep |
| Bicycle bell | warning | success | ring-a-ding |
| Shout | warning | retry | three quick taps |
| People | warning | navigationGenericManeuver | one soft nudge |
| Turn signal on | warning (in car) | click, 0.3 s start, 0.6 s click, 0.3 s start | tick-tock, tick-tock |
| Warning chime | warning (in car) | directionDown, 0.7 s directionDown | ding-dong |
| Engine knocking | warning (in car) | retry, 0.45 s retry | knock-knock |

- **Critical sounds** repeat their pattern every 1.6 s until the driver taps **OK, stop vibrating**, the sound is gone, or 2 minutes pass. After each repetition, a sound clearly on the right (30–150°) adds `navigationRightTurn` and one on the left (210–330°) adds `navigationLeftTurn`.
- **Warnings** play once.
- **The screen is calm.** It shows colour (red for critical, amber for warnings), a big SF Symbol, the name, an arrow (or "In the car" / "Around you") and the hint. Nothing blinks. The only animation is a 0.25 s fade, and it is off when Reduce Motion is on.

## Getting the alert to the wrist: what we chose and why

watchOS does not let a phone wake a watch app at will. We combine four paths, most direct first:

1. **The watch app is in front.** The iPhone sends `sendMessage` as soon as a sound appears, and again at most once a second while its direction changes, plus a 4 s heartbeat. The watch plays our own patterns right away.
2. **A drive session keeps the watch app running.** Every time the watch app opens, it starts a `WKExtendedRuntimeSession` of type *physical therapy* (`WKBackgroundModes` in `HeadsUpWatch/Info.plist`). Only *physical therapy* and *smart alarm* sessions keep running in the background, and physical therapy lasts up to 1 hour. During the session the watch also **asks** the iPhone for the current alert every 2 s. Messages from the watch wake the iPhone app, but messages from the iPhone do not reliably reach a watch app that is not in front. Polling costs some battery, but it is the dependable direction.
3. **Application context.** The latest state is always waiting, so the watch is up to date the moment the app opens. Old context (more than 12 s) is ignored.
4. **Notifications from the iPhone.** When the watch app is not reachable, the iPhone posts a local notification: **time-sensitive** for critical sounds (it gets through Driving Focus if the user allows HeadsUp there) and **active** for warnings. There is at most one per sound kind every 20 s, a newer one replaces the older one, and they are removed when the sound is gone. iOS forwards a notification to the watch **only while the iPhone is locked** and the watch is on the wrist and unlocked. That is typical with CarPlay, where the phone stays locked. The watch then shows our alert card (`WKNotificationScene`), but **the haptic is the standard notification tap, not our pattern**.

Trade-offs:
- Critical Alerts (sound and haptics through mute and Focus) would be the strongest option, but they need a special Apple entitlement that is not granted for this kind of app. Time-sensitive is the best available without it.
- *Physical therapy* is not really what HeadsUp does. App Review could reject it for a store release. For the hackathon it is the only way to keep custom haptics working with the wrist down. The alternatives:
  - An `HKWorkoutSession` would also work, but it is also a misuse, and it shows up as a workout in Health.
  - With *smart alarm*, `notifyUser(hapticType:)` only works for scheduled alarms.
  - The user can also set **Settings > General > Return to Clock > HeadsUp > After 1 hour** on the watch, so the app stays in front.
- After an hour the drive session ends. The watch then taps once (`stop`) and asks the driver to open HeadsUp again. Path 4 still works.
- With the iPhone unlocked and HeadsUp open on it (for example mounted on the dashboard without CarPlay), iOS does not forward notifications. The watch then depends on paths 1–3.

## Sounds inside the car

Labels were checked on a Mac with `SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications` (303 labels).

| Sound | Classifier labels | Rule before it shows |
| --- | --- | --- |
| Turn signal on | `tick`, `tick_tock`, `click` | ticking without a pause (gaps up to 3 s) for **more than 20 s** |
| Warning chime | `beep`, `chime`, our own `seatbelt_chime` | 3 s |
| Engine knocking | `engine_knocking` | 4 s |

- Cabin sounds have `isInCabin` and never get a position (`SoundEvent.position` stays nil). The map shows them as "around you" rings at the car. The alert says "Inside the car", and the "others" chip says "· in the car". On the watch they show a car icon and "In the car".
- The time rule is in `CabinSoundGate`, applied in `SoundEngine.ingest`. A lane change (a few seconds of ticking) never triggers it.
- **Demo:** all three are in the iPhone's developer tools (**Menu › Sensor box… › Test a sound**). They also come up rarely in Demo drive. In the scripted scene, the turn signal is left on after the driver pulled over for the ambulance (about 37 s in). Demo cabin sounds appear immediately, as if the 20 s had already passed.

## Our own chime model (Create ML)

Apple's classifier knows "beep" and "chime" in general. A small model trained on the actual car is far more reliable for that one chime.

1. Record with the iPhone inside the car, windows closed:
   - **20+ clips** of the chime, each 1–3 s.
   - **A few minutes** of the same car without it: idling, driving, indicator, radio, talking.
2. Put them in `Tools/ChimeModel/data/seatbelt_chime/` and `Tools/ChimeModel/data/background/` (wav, m4a, caf or aiff). `data/` is git-ignored.
3. Optional, recommended: download [ESC-50](https://github.com/karolpiczak/ESC-50) (about 600 MB, CC BY-NC 3.0, so non-commercial only) for extra background examples.
4. Train. 20 % of the files are held back for the test at the end. Then check a recording the way the app hears it:

   ```bash
   swift Tools/ChimeModel/train.swift Tools/ChimeModel/data ~/Downloads/ESC-50-master
   ```

   ```bash
   swift Tools/ChimeModel/check.swift CarPilot/Engine/SeatbeltChime.mlmodel some-recording.m4a
   ```

5. Build the app. `CarPilot/Engine/SeatbeltChime.mlmodel` is compiled into the app automatically, and `ChimeClassifier` adds it to the live analyzer with `SNClassifySoundRequest(mlModel:)`. Without the file, only Apple's classifier is used.

## Testing

### Simulator (what we verified)
1. Boot a paired iPhone + Apple Watch simulator pair (Xcode > Window > Devices and Simulators shows the pairs).
2. Run the **CarPilot** scheme on the iPhone simulator and the **HeadsUpWatch** scheme on the paired watch simulator.
3. The iPhone simulator starts in Demo drive. Within seconds the watch shows "Train horn · Ahead right". The siren follows at about 13 s, and "Turn signal on · In the car" at about 37 s. For single sounds, switch on developer tools (long press on the HeadsUp name) and use **Menu › Sensor box… › Test a sound**.

The simulator does **not** vibrate, so haptic patterns can only be judged on a real watch. Notification forwarding from iPhone to watch also does not happen between simulators.

### Real Apple Watch
1. Remove `com.apple.developer.carplay-maps` from `CarPilot/CarPilot.entitlements` **locally**, so the app can be installed. Do not commit that.
2. In Xcode, set your team for both targets (CarPilot and HeadsUpWatch). Run CarPilot on the iPhone. The watch app installs with it (or install it from the Watch app on the iPhone > HeadsUp > Install).
3. Open HeadsUp on the watch. It should say "Listening via iPhone" and "Wrist alerts on until …". Tap **Feel the patterns** and check that the 11 patterns feel different.
4. On the iPhone, allow notifications in the "Feel alerts on your Apple Watch" sheet.
5. Foreground test: on the iPhone, choose **Menu > Test a sound > Siren**. The watch should show it and repeat the wail every ~2 s until you tap OK.
6. Wrist-down test: lower your wrist and wait 10 s, then trigger a siren from the iPhone. The watch should vibrate with the siren pattern within about 2 s.
7. Notification test: force-quit the watch app (press the side button, swipe it away), **lock the iPhone**, and keep it in Live mode. Play a siren sound from a speaker (YouTube) near the iPhone. The watch should get a "Siren" notification with the standard tap. Raise your wrist to see the alert card.
8. Driving Focus: Settings > Focus > Driving > Apps > add HeadsUp, or make sure **Time Sensitive Notifications** is on.
9. Turn signal: in a parked car, switch on the indicator for 30 s with the iPhone in Live mode. The alert appears after about 20 s.

## Known limits

- Haptic patterns, background delivery and notification forwarding are **not verified on a real watch yet**. Only the simulator UI and message flow were tested.
- The drive session lasts at most 1 hour, and the watch app must be opened again after that.
- Polling every 2 s while the watch app runs uses battery on both devices.
- `tick` / `click` can also come from the radio, a clock or a passenger's pen. The 20 s rule removes most of these, but not all.
- Engine knocking is hard to hear through the phone mic inside the cabin, and the classifier was not tested on real knocking.
- Notification permission is asked only when a watch is paired. Without a watch, HeadsUp never asks.
