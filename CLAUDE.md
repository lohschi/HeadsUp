# CLAUDE.md — HeadsUp (code name CarPilot)

Read this first. It describes what the project is for, what the finished demo must look like, how the pieces fit, and the rules for working in this repo.

## 0. FROZEN: the sensor app and the sensor code are final — don't change them

**The owner declared the sensor side finished (2026-11-28, commit "HeadsUp Sensor: 3 s Gemini clips by default; sensor side frozen").** This is the current final version of the sensor app and the sensor code. **Do not change anything here.** Work only on **Mac 1** and **Mac 2** (see the list below). If a Mac 1 / Mac 2 task seems to need a change in a frozen file, stop and ask the owner first; don't edit it "just a little".

Frozen (no edits, no renames, no moves, no reformatting):
- `HeadsUpSensor/**`: the HeadsUp Sensor app (microphone + Apple's classifier, live captions, Gemini scene, driving detector, pod link, UI), and its target and build settings in `project.pbxproj`.
- `Hardware/**`: the ESP32 pod firmware (`Hardware/sensorpod/sensorpod.ino`) and the Python tools; `docs/sensor-pod-ble.md` (the BLE protocol).
- The files from `CarPilot/` that the sensor app compiles in (they're shared, so editing them changes the sensor too): `CarPilot/Engine/ChimeClassifier.swift`, `EarRole.swift`, `Fusion.swift`, `KeywordSpotter.swift`, `LiveListener.swift`, `PeerLink.swift`, `SensorPodLevels.swift`, `SensorPodLink.swift`, `CarPilot/Model/SoundEvent.swift`, `SoundKind.swift`.
- What the sensor sends and expects, so the display keeps understanding it: `EarReading`, `PodRelay`, `PodCommand`, `EarScene`, the 20-byte BLE packet, the Multipeer service `headsup-ears` with roles `hub` / `ear` and `kind: display`, and the ear sending to **every** display nearby (one session and clock per display).

Later exceptions, also on the owner's request: the sensor's captions run in one language with a visible status (they stayed empty with two recognizers), and Gemini no longer transcribes speech (words come from the captions). Changed: `KeywordSpotter.swift` (languages, server fallback, status; the HeadsUp app's defaults unchanged) and `HeadsUpSensor/`.

One exception was made after the freeze, on the owner's request (2026-11-28): the sensor now sends to **all** HeadsUp displays it finds instead of only the first one (it had joined a friend's display on the same Wi-Fi instead of Mac 2's). Changed: the ear side of `PeerLink.swift` and the display list in `HeadsUpSensor/`. A second exception, also approved by the owner (2026-11-28): the sensor sends each Gemini answer to the displays as `EarScene` (`PeerLink.swift`: the message, `send(scene:)` re-stamped per display like the others; one send in `SensorBox.handle(_:latency:)`). That state is frozen again.

A third exception, on the user's request (2026-11-29): a **Fake fire alarm** button on the sensor's screen for demos. It plays a building's fire alarm (`HeadsUpSensor/fire-alarm.mp3`, looped, via `AlarmPlayer.swift`) for 10 s on the iPhone's audio output (a paired Bluetooth speaker). Meanwhile it sends a classifier-style `EarReading` with the kind `fireAlarm` (0.9, 28 dB above the background) to every display twice a second, replacing the microphone's readings, plus one `EarScene` with the sound "Fire alarm" (kind `fireAlarm`) (`SensorBox.toggleFakeAlarm`). A second tap stops it. While it runs and for 2 s after, the sensor sends nothing real to the displays: no classifier readings, no Gemini answers that arrive meanwhile or whose clip covers the alarm, no captions heard during it (the microphone hears the alarm and would add "Siren"); only the pod's levels keep flowing, for the direction. Mac 1 also hides a siren while the fire alarm shows (`SensorListener.publish`). `fireAlarm` is not one of the app's `SoundKind`s (shared and frozen): **Mac 1** knows it (`SceneKind.fireAlarm` in `HeadsUpMac/SceneReceiver.swift`: "Fire alarm", flame icon, urgent red) and shows it as an edge light from the pod's direction; the HeadsUp app (Mac 2) ignores the reading and shows the scene sound as the text "Fire alarm". Changed: `HeadsUpSensor/` and Mac 1 only; no shared file changed. The wire format is the same; only a new kind string travels in it.

Open for changes (Mac 1 and Mac 2):
- **Mac 1:** `HeadsUpMac/**` (edge lights and corner view `SceneOverlay.swift`, surround drawing `SurroundView.swift`, `SceneReceiver.swift`, the rest of the Mac app), `Tools/demo/mac1.sh`.
- **Mac 2:** the display side of the HeadsUp app and its screens: `CarPilot/Engine/SoundEngine.swift`, `SceneRelay.swift`, `EarsCoordinator.swift`, `WatchBridge.swift`, `CarPilot/Map/**`, `CarPilot/Phone/**`, `CarPilot/CarPlay/**`, `CarPilot/CarPlayPreview/**`, `CarPilot/Ears/**`, `CarPilot/Watch/**`, `HeadsUpWatch/**`, `Tools/demo/mac2.sh`, and the docs for them (`docs/demo-setup.md`, `docs/scene-relay.md`).
- If Mac work needs new shared code, put it in a new file under the Mac 2 / Mac 1 folders instead of extending a frozen file.
- Every commit must still build the **HeadsUpSensor** scheme (it's in the build check below): a Mac 2 change that breaks the sensor build isn't allowed.

## 1. The goal

**HeadsUp tells deaf and hard-of-hearing people, and older drivers with age-related hearing loss, which important sounds are around them, and where they come from.** A siren, a train horn, screeching tyres, a car horn, a reversing vehicle, a bicycle bell, a shout, people, and in-car sounds (turn signal left on, warning chime, engine knocking).

Every sound is answered with two things:

- **What** it is: recognised on the iPhone by Apple's on-device sound classifier (`SoundAnalysis`, `SNClassifierIdentifier.version1`), mapped in `CarPilot/Model/SoundKind.swift`. Audio never leaves the device and is never recorded.
- **Where** it comes from: worked out by comparing **loudness** on microphones placed around the listener. The **sensor pod** (ESP32-S3 + three sound sensors: left, right, behind) is the main source. Phones as ears and the iPhone's own stereo mics are fallbacks.

The person sees it at a glance: a light on the edge of the screen on the side the sound comes from, coloured by how serious it is. A big alert spells out what it is, where (clock position), whether it is getting closer, and what to do. On the Apple Watch the alert comes with a vibration pattern for each sound.

Long term (from the design sketch): the iPhone + ESP32 + sensors become **one small device**. For now they are separate boxes on a table or in a car.

## 2. The final demo (this is the target — keep it)

The demo shows the future product: a **sensor box** listens, and the **driver's own iPhone** runs HeadsUp with CarPlay and the Apple Watch. Today the sensor box is the real iPhone 12 (as microphone, in **Ear** mode) plus the ESP32-S3 pod; later it becomes one small device. The driver's iPhone is a simulator on Mac 2.

```
              DFR (left) ────  sensor box: iPhone 12 (Ear) + ESP32-S3  ──── DFR (right)
                                          │            │
                                     DFR (behind)      │ Multipeer (Wi-Fi): sound name + loudness 2×/s,
                                                       │ pod levels 10×/s (pod → iPhone 12 over BLE)
                                                       ▼
                    Mac 2: "HeadsUp iPhone" simulator = THE app (display)
                           + "HeadsUp Watch" simulator + "HeadsUp CarPlay" preview simulator
                                                       │ scene relay (Multipeer)
                                                       ▼
                    Mac 1 (office Mac): neon edge lights + small surround view, over normal work
```

| Device | What runs | What it shows |
| --- | --- | --- |
| **iPhone 12** (real) + **ESP32-S3 pod**, in the middle = the sensor box | **HeadsUp Sensor** app (`HeadsUpSensor/`); pod firmware `Hardware/sensorpod/sensorpod.ino` (BLE to the iPhone 12) | What it hears, the pod's direction and levels, connection status. No map, no alerts. Sends sound names, loudness and the pod's levels to the display as an ear. Never audio. |
| **Mac 2** (the stronger Mac) | `Tools/demo/mac2.sh`: **HeadsUp iPhone** (`-display`: hub, display only, shares its scene), **HeadsUp Watch** (paired with it), **HeadsUp CarPlay** (`-carplayPreview -mirror`) | The app as the driver sees it: map, sounds as **edge lights**, the big alert; the watch alert; the CarPlay screen in an 800×480 frame |
| **Mac 1** ("office Mac") | HeadsUpMac `--iphone-overlay --no-ear-hub --no-mic` (`Tools/demo/mac1.sh`) | The iPhone's sounds as **neon edge lights** over the whole screen, like the iPhone and CarPlay (urgent red, important amber, unimportant grey and faint), each with a small bubble (icon + name; grey icon only for minor sounds), plus a **small surround view** in the bottom-right corner. Both float above every app and let clicks through. Toggles and the display choice are in the menu bar; the big surround window is optional (menu, or `--surround`) |

Acceptance for the demo: play a siren from a speaker on one side of the setup. Within about 2 s "HeadsUp iPhone" on Mac 2 shows **"Siren"** with the edge light on that side; the CarPlay preview, the watch and Mac 1 follow within 0.5 s. Same for left, right and behind.

Full runbook, start order, fallbacks: `docs/demo-setup.md`. Data format between the iPhone and the Macs: `docs/scene-relay.md`.

## 3. Design rules (decided by the owner — don't undo)

- **iPhone and CarPlay show sounds only as the moving edge light** along the screen border (with one icon in it; on CarPlay a small black pill with icon + one word). **No radar** around the car, **no picture-in-picture** diagram (phones/pod) on the map. These were removed on purpose; don't bring them back. The top-down "radar" view lives only on **Mac 1** (`HeadsUpMac/SurroundView.swift`).
- Colour says how serious it is, the icon says what it is. Critical sounds pulse at 1.5 Hz (below the 3 Hz photosensitivity limit). All motion stops with Reduce Motion. Text follows Dynamic Type up to the largest accessibility sizes; **Larger bubbles** and **High contrast** stay in the menu.
- Behind the car, only an approaching siren or a horn becomes the big alert (`SoundEngine.updateAlert`).
- A new outside sound must be ≥ 8 dB above the background on the **iPhone microphone** before it shows (`SoundEngine.showAboveBackground`, tuned on a real drive). Keep `FusedSound.prominence` coming from the iPhone mic so this gate keeps working.
- **The app looks like the real product.** There is **no source switch** (Live / Demo drive / Recorded drive / Mirror) on the iPhone or CarPlay, not even in developer tools. **CarPlay has no demo controls** (no Demo/Test): its bar stays hidden until a tap on the map and holds only **Recent** (sounds heard on this drive, `CarPlay/RecentSounds.swift`); the CarPlay preview draws the same. The source is set in the background by launch arguments (`-mode live|demo|replay`, `-demo`, `-mirror`, `-display`) or the stored `mode` default; `Tools/demo/mac2.sh --demo-drive` / `--recorded-drive` do it for the demo. The status says "Listening" while a demo source runs. Test sounds and Share with Macs sit behind **developer tools** (`Phone/DevTools.swift`): off by default; switch on with a 1.5 s long press on the HeadsUp name, or launch with `-devTools`; they are then in the main menu's **Sensor box…** sheet. The app opens with a short start screen on iPhone and CarPlay (`Phone/LaunchSplash.swift`).
- Only numbers and labels go between our devices (ears, pod, scene relay). Never audio. Two exceptions send audio to Google Gemini, and say so on screen: **HeadsUp Sensor** with a Gemini key set (a clip every few seconds), and HeadsUpMac's desk overlay (a 3.5 s clip for candidates; see `README-mac.md`). The Macs in the car demo never call Gemini.

## 4. How it fits together

### iPhone app (`CarPilot/`, target **CarPilot**, bundle `de.hackatum.carpilot`, iOS 17+)

| Area | Files | Role |
| --- | --- | --- |
| Shared state | `Engine/SoundEngine.swift` | All current sounds (`events`), the big `alert`, modes (Live / Demo drive / Recorded drive / Mirror), `ingest` (one phone) and `ingestFused` (pod or phones) |
| Listening | `Engine/LiveListener.swift` | Mic, classifier (~2 results/s over 1 s windows), level and noise floor (300–3000 Hz) |
| Direction | `Engine/Fusion.swift`, `Engine/EarsCoordinator.swift`, `Engine/EarRole.swift` | Combines readings. With the pod: direction **only** from the pod; kinds, confidence and prominence **only** from phones |
| Sensor pod | `Engine/SensorPodLink.swift` (CoreBluetooth + fake pod), `Engine/SensorPodLevels.swift` (packet, layout, `PodLevels`, `DirectionSource`) | Scan/connect/subscribe/reconnect; each packet → readings `pod-left`, `pod-right`, `pod-rear` |
| Phones as ears / sensor box | `Engine/PeerLink.swift` | MultipeerConnectivity, service `headsup-ears`, hub/ear roles, clock sync. An ear also forwards its pod's packets (`PodRelay`, 10×/s) and passes pod commands on. An iPhone hub advertises `kind: display`; ears prefer it over the Mac's EarHub. An ear sends to **every** display it finds, each over its own session with its own clock sync (messages are re-stamped per display); a Mac EarHub is joined only while no display is around |
| Scene relay | `Engine/SceneRelay.swift` | Sends the scene (events, alert, arrow, `podLevels`) to Macs and mirrors 10×/s; Mirror mode shows another iPhone's scene |
| Watch | `Engine/WatchBridge.swift`, `Watch/` | Sends the alert to the watch; notifications when the watch app isn't reachable |
| Drawing | `Map/SoundMapView.swift`, `Map/SoundOverlayView.swift` | Tilted map following the car; edge lights. Shared by iPhone, CarPlay and the CarPlay preview |
| Screens | `Phone/`, `CarPlay/CarPlaySceneDelegate.swift`, `CarPlayPreview/` | iPhone UI + menu, CarPlay map template, CarPlay preview for Mac 2 |
| Ears UI | `Ears/` | Setup sheet (role, phones, calibration, **Sensor pod** section: state, three level bars, direction, Calibrate, Reset, direction source, fake pod in DEBUG), ear status screen |
| Model | `Model/` | `SoundKind` (labels, urgency, cabin sounds), `SoundEvent`, `SoundAlert` |

### Sensor app (`HeadsUpSensor/`, target **HeadsUpSensor**, bundle `de.hackatum.carpilot.sensor`, iOS 17+)
The iPhone in the sensor box. `SensorBox.swift`: microphone + Apple's classifier (`LiveListener`), the pod over BLE (`SensorPodLink`), direction from the pod's last second (`Fusion.podDirection`), and sends both to the display over `PeerLink` as an ear (`EarReading` + `PodRelay`). `SensorBoxView.swift`: one status screen. It reuses 10 files from `CarPilot/` through the project's membership exceptions (no copies): `Engine/ChimeClassifier, EarRole, Fusion, KeywordSpotter, LiveListener, PeerLink, SensorPodLevels, SensorPodLink`, `Model/SoundEvent, SoundKind`. Keep those free of app-only dependencies (map, SoundEngine, UI palette). No entitlements, so it signs with a free personal team. Console: `[Sensor HH:mm:ss] …` lines. Simulator test: `-fakeSensorPod -fakePodSiren`.

**Live captions on the sensor**: the speech recognition in `KeywordSpotter` hands its running transcription out through `onTranscription`; `SensorBox` shows it as a live line plus finished lines (split at pauses over 1.2 s or after 2.5 s without new words). On the sensor it runs in **one language** (`KeywordSpotter.languages`, the Deutsch / English switch): with two on-device recognizers at once (the HeadsUp app's default for "Help!"), the captions stayed empty on the iPhone 12. It runs on the iPhone when it has the language's model, otherwise on Apple's speech service (`allowServer`, sensor only). `KeywordSpotter.status` (language, on-device or service, last error) shows in the captions card and as `[Caption …]` console lines. The caption lines since the last Gemini answer travel to the displays and Mac 1 in `EarScene.transcript`, so words reach them without Gemini tokens.

**Gemini on the sensor** (`GeminiScene.swift`, `AudioClipBuffer.swift`, `SensorKeychain.swift`): with a key pasted on the sensor's screen (system Paste button or typed; stored in the iPhone's Keychain, never in the repo or defaults), the last 3 s (default; 6/10/15 selectable) of microphone audio (`LiveListener.onAudio` → ring buffer) go to `gemini-3.5-flash-lite` as 16 kHz WAV, one request per interval, never two at once, a minute's pause after HTTP 429, stop on a refused key. The JSON answer lists **every** sound (label, category, loudness, distance, and a `SoundKind` when it is one), `engine_or_road_noise` and a summary. **Gemini doesn't transcribe** (owner's decision: speech is only listed as a sound, e.g. "Man speaking"; words come from the live captions). **Driving** (`DrivingDetector`): engine/road noise in ≥ 60 % of clips over ≥ 100 s of the last 2 min starts it, a minute without stops it; the sounds list keeps running while driving. Console: `[Gemini HH:mm:ss] …`. Tested against the real API (2026-11-28): German speech over engine rumble → "Engine rumble", "Woman speaking", exact transcript, engine yes, 1.5 s; English speech over running water → "Water running", "Man speaking", exact transcript, 1.6 s; a 3 s clip answers in 1.2–1.3 s (sentences get cut at clip edges, quiet background sounds are dropped more often). `gemini-3.5-flash` timed out (20 s) and was dropped. After each answer the sensor sends it to the display as **`EarScene`** (reliable Multipeer message: Gemini's sounds with label, category, loudness and `SoundKind` if any, the transcript and its language, the driving flag; labels and text only). On the display (`Engine/GeminiNearby.swift`, `SoundEngine.ingestGemini`): Gemini sounds that are a `SoundKind` show like the classifier's (edge light, alert) with the **pod's direction** at that moment, and stay ~clip + 2 s; "faint" ones only when critical; cabin sounds stay with the classifier. Everything else is text: the last words said (else other sounds, not engine/road) for 10 s under "All clear" on the iPhone, and all of it in CarPlay's **Recent**. The scene relay carries it to mirrors as the optional `nearby` field (Mac 1 ignores it). Simulator: `-fakeGemini` on the display (`mac2.sh --fake` adds it). Tested with real hardware (2026-11-28): iPhone 12 sensor with a key + pod → display simulator on another Mac over Wi-Fi; each answer arrived with the pod's direction and the German transcript showed under "All clear". With the 15 s clip setting an answer comes every 15 s; keep 3 s for the demo, or Gemini-only sirens and horns show up late.

### Mac 1 (`HeadsUpMac/SceneOverlay.swift`, `SensorListener.swift`)
**Mac 1 hears the sensor directly; no display has to run.** `SensorListener` advertises Mac 1 as a display (`role: hub`, `kind: display`, name "<Mac> (Mac 1)"), so the sensor sends to it like to every display: classifier readings, pod packets, Gemini scenes (`EarScene`). It answers the sensor's clock pings, sticks to one sensor (another only after 3 s of silence), applies the display's gate (8 dB to show, 4 to keep, 2.5 s life), takes the direction from the pod's last second (same formula as `Fusion.podDirection`), and hands `SceneReceiver.ingestDirect` the same scene a display would relay. Gemini's HeadsUp kinds get the pod's direction; its other sounds show as faint grey pills at the top middle, and the last words as a grey caption for 8 s. While direct data flows, relays from displays are ignored; without the sensor, Mac 1 falls back to a display's relay. Its wire copies follow the frozen sensor format exactly.
`SceneDisplay` (menu bar: "Sounds at the screen edge", "Small surround view", "Show what people say (captions)": off hides the sensor's caption line at once and ignores new ones, display picker, "Large surround view…"). `SceneEdgeRenderer` ports the iPhone's `SoundOverlayView` edge light to a transparent click-through panel (`ClickThroughPanel`, level `.statusBar`, all Spaces): tiers from `SceneTier` (urgent: siren, train, screech, help, fire alarm (only from the sensor's demo button); important: horn, shout, reversing, bike; minor: people, in-car, unknown → grey, faint, icon-only bubble). Urgent pulses at 1.5 Hz, sirens alternate red/blue at 1 Hz, nothing moves with Reduce Motion. `MiniSurroundController`: 230×252 pt corner panel drawing `SurroundRenderer(compact: true)`. `SceneReceiver.preferredSource`: which display to show (menu, `--source <name>`); with a choice it only joins that display. `--no-mic` keeps the Mac's own microphone and desk pop-ups off. `--snapshot <png>` with `--iphone-overlay` writes the edge lights and `<png>-mini.png`.

### Watch app (`HeadsUpWatch/`, target **HeadsUpWatch**, watchOS 10+)
Alert view, haptic patterns per sound, drive session (physical therapy runtime) and polling. Details: `README-watch.md`.

### Mac app (`HeadsUpMac/`, target **HeadsUpMac**, macOS 14+)
Two jobs: (1) the desk overlay for a deaf person at a Mac (classifier, Gemini judge, alarm rhythm detector, learned baseline, mic array direction); (2) the demo's **surround view** (`SceneReceiver.swift`, `SurroundView.swift`), fed by the iPhone's scene relay. `SceneReceiver.swift` has a copy of the wire types: keep it in sync with `SceneRelay.swift`. Details: `README-mac.md`.

### Sensor pod (`Hardware/`)
See `Hardware/README.md` and `docs/sensor-pod-ble.md`. Key facts:

- **Layout** (x right, y forward, cm from the ESP32): left (−25, 0) on **GPIO4**, right (25, 0) on **GPIO5**, behind (0, −25) on **GPIO6**. Sensors: DFRobot DFR0034, red → 3V3, black → GND. If the layout changes, update together: `POS_CM` in `sensorpod.ino`, `POS_CM` in `live_richtung.py`, `PodSensor.offset` in `SensorPodLevels.swift`, the `pod` layout in `record.py`.
- **Why loudness, not arrival time:** the DFR0034 output is half-wave clipped at 0 V; the arrival-time attempt (`schallrichtung.ino`) gave 4 valid results out of 167 events.
- **Firmware:** ~5,650 samples/s per sensor, RMS above the resting value per 100 ms window, level in dB, noise floor = 10th percentile of the last 5 s (drops at once, rises ≤ 0.4 dB/s; robust against "silent" windows where the clipped signal sits in the ADC dead zone and reads exactly 0), prominence = level − floor + calibration offset (offsets in NVS). No band-pass on purpose (clipping folds frequencies).
- **BLE:** name `HeadsUp-Pod`, service `58FFC4DA-215D-4B18-8375-7776C37C2B84`, levels (notify) `8DDCAF8C-B090-45E0-B673-CDC9926692EF`, command (write) `EB8BEF33-CD67-4807-BD17-3A10137AFB3E`. 20-byte little-endian packet: version u8, seq u16, ms u32, prominence×10 i16 ×3, floor×10 i16 ×3, flags u8 (calibrating, clipping, calibrated, calibration failed). Commands: `0x01` calibrate (steady sound above the middle, 5 s), `0x02` reset. Also JSON lines over USB serial.
- **Direction formula** (same in firmware, `live_richtung.py` and `Fusion.podDirection`): fit `p = A + B·cos(θ − φ)` in dB through the three levels → `s = (R − L)/2`, `c = (L + R)/2 − rear`, `θ = atan2(s, c)`, strength = B / 6 dB. Unclear below 0.25, solid from 0.5. (The loudness-weighted centroid used for phones under-rates ahead/behind with this layout.)

### Fusion rules (don't break)
- Direction source: **Automatic** (pod while it sends fresh data, else phones), **Phones as ears**, **Sensor pod**.
- With the pod, the iPhone's own reading (dBFS) is never weighted against pod levels (ADC units).
- Pod direction uses the mean of the last ~1 s per sensor (same span as the classifier), not one 100 ms packet. Fusing is triggered by phone readings (~2 Hz), not by pod packets (10 Hz).
- The pod can sit next to the display (BLE straight to it) or next to an ear (the sensor box): the ear forwards each packet with its hub time, and the display treats it exactly like a directly connected pod (`PodStatus.relayedBy`). Calibrate/Reset on the display go through the ear.
- **Display only** (`EarsCoordinator.displayOnly`, launch argument `-display`, toggle in Ears setup): the hub doesn't start its microphone (`ListenerState.remote`) and shows only what the ears hear. Mac 2's simulator runs like this, so the Mac's own microphone never counts.
- `EarsCoordinator.hasActiveEars` is true while the pod is the source, so `SoundEngine.handleReading` routes the iPhone's reading into the fusion.
- `EarsCoordinator.podLevels: PodLevels?` (left, right, rear, bearing, strength, time) is the agreed interface for the relay. Keep the names. `time` is the iPhone's uptime, not wall-clock time.
- `EarsCoordinator` publishes at 10 Hz while the pod runs. **Views that sit around or inside the main SwiftUI `Menu` must not observe the whole coordinator**, or the menu won't open (see `EarsMenuItems`, `EarsOverlays`).

## 5. Working in this repo

- **Only `main`.** The owner wants no other branches. Commit to `main` in small steps with clear messages; don't create branches or PRs unless asked.
- **Before every commit:** build all four schemes and run fusion-check:
  ```bash
  xcodebuild -project CarPilot.xcodeproj -scheme CarPilot -destination "generic/platform=iOS Simulator" build CODE_SIGNING_ALLOWED=NO -quiet
  xcodebuild -project CarPilot.xcodeproj -scheme HeadsUpWatch -destination "generic/platform=watchOS Simulator" build CODE_SIGNING_ALLOWED=NO -quiet
  xcodebuild -project CarPilot.xcodeproj -scheme HeadsUpMac -destination "platform=macOS" build CODE_SIGNING_ALLOWED=NO -quiet
  xcodebuild -project CarPilot.xcodeproj -scheme HeadsUpSensor -destination "generic/platform=iOS Simulator" build CODE_SIGNING_ALLOWED=NO -quiet
  swiftc -o /tmp/fusion-check CarPilot/Engine/Fusion.swift CarPilot/Engine/EarRole.swift CarPilot/Engine/ChimeClassifier.swift CarPilot/Engine/SensorPodLevels.swift CarPilot/Model/SoundKind.swift CarPilot/Model/SoundEvent.swift Tools/fusion-check/main.swift && /tmp/fusion-check
  ```
  Other self-checks: `Tools/alarm-check`, `Tools/scene-check`, `Tools/accuracy` (see their headers / READMEs). `Tools/live-check/listen.swift` listens on the Mac's microphone like the app (classifier, 300–3000 Hz, 8 dB rule) and prints what it hears, for checking a room before a demo.
- **New Swift files need no project edits:** the targets use file-system-synchronized groups.
- **Don't commit Xcode's automatic `project.pbxproj` edits** (for example the one-line `CarPilot.entitlements` exception) unless a change really needs them.
- **Real device:** remove `com.apple.developer.carplay-maps` from `CarPilot/CarPilot.entitlements` and set the signing team **locally only**; never commit either. Never type passwords for the user.
- **Info.plist:** edit by hand. `plutil -insert` re-sorts the whole file and makes noisy diffs.
- Docs are plain, short English sentences, no marketing tone. Hardware Python tools and the older sketches are in German; keep each file's language.

### Running things
- **iPhone simulator:** starts in Demo drive. Test the pod chain without hardware: launch with `-fakeSensorPod -fakePodSiren -mode live` (or the fake-pod toggles in the Sensor box sheet). Add `-source` to share the scene with Macs. The demo display: `-display`. Sensor box with two simulators: one with `-ears.role ear -fakeSensorPod -fakePodSiren`, the other with `-display`.
- **CarPlay:** the CarPlay simulator doesn't work on current runtimes (see README). Use the CarPlay preview (`-carplayPreview`) instead; don't spend time on the real CarPlay simulator.
- **Mac 1 / Mac 2:** `Tools/demo/mac1.sh [--fake-scene] [--no-mini] [--surround] [--windowed]`, `Tools/demo/mac2.sh [--fake] [--demo-drive] [--recorded-drive] [--mirror-iphone] [--no-build] [--stop]` (`--fake`: no sensor box needed; `--demo-drive` / `--recorded-drive`: the display plays a drive in the background; `--mirror-iphone`: old layout with the real iPhone as display). HeadsUpMac `--snapshot <png>` renders the view without Screen Recording permission.
- **Demo video of the recorded drive:** `Tools/demo/record-drive.sh [--cut arrive|depart] [--seconds N] [--only phone|carplay]` records the phone screen and the real CarPlay screen of "HeadsUp iOS18" with `simctl recordVideo` (no Mac desktop), one take each, both starting at the drive's start (the drive restarts when HeadsUp opens on CarPlay), and adds the drive's sound from the app's `Replay audio` log lines (`Tools/demo/add-sound.swift`), and after both takes writes `demo-….mp4` with both side by side in device frames (`Tools/demo/compose.swift`). Whole drive ≈ 76 s; `--cut` (launch argument `-cut`, `cuts` in `drive-replay.json`) plays a 30 s version in real time: `arrive` = starts with a door closing, then horns and blinker, then parking in Garching (28.2 s); `depart` = reversing out with the seatbelt warning, then the drive (26.2 s). The recorded drive always plays its sound (`-replaySound NO` mutes it), cuts quiet stretches over 60 s (`DriveReplay.cutGap`) and names some sounds by ear for the demo (`CarPilot/Replay/ReplaySoundNames.swift`, event fields `label`/`symbol`/`looks` in `drive-replay.json`: seatbelt warning, orange, inside the car; door closing, yellow, outside; turn signals). The accent colour is the logo's red (`Palette.accent`, #FF5252); the start screen shows the `Logo` image. After an app icon change, the simulator keeps the old icon until the app is uninstalled and the simulator restarted. Gemini's answers for it are in `drive-replay.json` (`Tools/drive-analysis/gemini_replay.py`) but not played (`SoundEngine.replayPlaysGemini`): on this recording Gemini called the reversing beeps a siren and missed the horns.
- **Pod:** `arduino-cli` ships inside the Arduino IDE (`/Applications/Arduino IDE.app/Contents/Resources/app/lib/backend/resources/arduino-cli`), ESP32 core 3.3.11 installed. FQBN `esp32:esp32:esp32s3:CDCOnBoot=cdc` (native USB port, `/dev/cu.usbmodem*`).
  - **Auto-reset doesn't work:** before upload hold BOOT, tap RESET, release BOOT; after upload tap RESET.
  - Open the serial port with DTR/RTS released, or the chip drops into download mode; opening it restarts the firmware.
  - Live view and guided direction test: `python3 Hardware/live_richtung.py --gefuehrt` (beeps at each step, sends the calibration itself, writes `Hardware/richtungstest/*.csv`).
  - Raw recording: `python3 Hardware/record.py` (with `aufnahme.ino` flashed); `--layout t` for the old T layout.

## 6. Status (2026-11-28) and what's next

**Verified**
- Pod firmware builds, flashes and streams over USB (5,650 Hz per sensor).
- Whole chain in the simulator with the fake pod: siren shown with edge light from the fake pod's direction (ahead left, right, behind), Ears setup shows live levels, Calibrate works.
- Scene relay end to end: iPhone simulator → Mac 1 surround view shows the pod's levels and the siren in the pod's direction.
- HeadsUp Sensor app in the simulator (fake pod + fake siren): status, siren, pod direction and levels on screen and console; it joined one display and the display showed the siren from the pod's direction.
- Sensor box layout on one Mac: Ear simulator (fake pod + fake siren) → `-display` simulator ("Listening · sensor box", siren from the pod's direction) → Mac 1 surround view with the relayed pod levels.
- Real sensor box (iPhone 12 with HeadsUp Sensor + pod over BLE) → display simulator on another Mac over Wi-Fi (2026-11-28): connects within ~2 s after the app starts, pod levels relayed, classifier sounds with the pod's direction (e.g. car horn ahead, solid), Gemini answers with transcript. Display console: `Ears connected: …`, `Sensor pod: data through …`, `Gemini: …`.
- fusion-check 29/29; all three targets build.

**Not working yet / not tested**
- **Direction from the real pod is not reliable.** First test (phone siren at 1–2 m): behind 100 %, left 30 %, right 0 % (a calibration bug, since fixed in firmware), ahead not run. A phone siren raised the levels only 1–3 dB over the room. Next: flash the current firmware, repeat `--gefuehrt` with a louder speaker at 0.5–1 m, and mount the sensors facing outwards on a box so it shadows the far side.
- **The end-to-end demo with real hardware on two Macs** (the sensor box → display link itself works, see Verified): latency (sound → display) and hit rate per direction still to measure and write into `Hardware/README.md`.
- Haptics and background delivery on a real Apple Watch; the classifier in a real car.
- **Help words** (`Engine/KeywordSpotter.swift`, "Help!" / "Hilfe!" → red "Help" light): on-device speech recognition only, and the iOS simulator has none, so they are off there. Untested on a device: on the iPhone 12 (Ear mode or Live), allow speech recognition, shout "Help!" 1–2 m away; the display should show **Help** within ~1.5 s.

**Gotchas seen**
- A paired watch can wake the iPhone app in the background **without launch arguments**. That's why `mac2.sh` also writes the display's settings into the simulator's defaults (`ears.role`, `ears.displayOnly`, `mode`, `scene.share`, `ears.fakePod`, `ears.fakePhoneSiren`) and launches with `--terminate-running-process`. Keep both when changing the script.
- A build with `CODE_SIGNING_ALLOWED=NO` (the build check above) has no CarPlay entitlement, so the app is missing from the simulator's CarPlay screen. Fine for checking that it compiles; for running it, build normally (as `mac2.sh` does).
- The iOS simulator's CoreAudio can abort on mic start right after boot ("RPC timeout … deadlocked"); relaunch the app.
- Auto mode may block destructive git actions (deleting remote branches, changing the remote URL); ask the owner to run those.
- GitHub repo moved to `lohschi/HeadsUp`; the old URL redirects.
