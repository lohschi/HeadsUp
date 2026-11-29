# Demo setup: sensor box → the driver's iPhone (Mac 2) → Mac 1

The **sensor box** sits in the middle of the setup and listens: today it is the real iPhone 12 running **HeadsUp Sensor** (a separate small app: its microphone says what a sound is, no map, no alerts) with the ESP32-S3 sensor pod next to it (three sensors say where it comes from). Later the box becomes one small device. It sends only sound names and loudness, never audio.

**Mac 2** plays the driver's own iPhone: the actual HeadsUp app in a simulator, as **display**, with its Apple Watch and the CarPlay screen. **Mac 1** shows the surround view. How the scene travels to the Macs is in [scene-relay.md](scene-relay.md).

```
   Sensor box: iPhone 12 (HeadsUp Sensor app) + ESP32-S3 pod (left, right, behind)
          pod → iPhone 12: Bluetooth LE, levels 10×/s
          │  Multipeer (Wi-Fi), "phones as ears" link: sound name, confidence, loudness 2×/s + pod levels 10×/s
          ▼
   Mac 2: "HeadsUp iPhone" simulator = THE app (display: edge light, alert)
          ├── "HeadsUp Watch" simulator (paired, alerts on the wrist)
          │  scene relay (Multipeer), 10 snapshots/s, numbers only
          ├──────────────────────────────┐
          ▼                              ▼
   Mac 2: "HeadsUp CarPlay"        Mac 1: HeadsUpMac · edge lights + corner view
          (CarPlay preview)               full screen
```

## Who runs what

| Device | Runs | Start with |
| --- | --- | --- |
| **iPhone 12** (real, sensor box) | **HeadsUp Sensor** (scheme `HeadsUpSensor`) | Open the app; it shows the microphone, the sensor pod, the display it sends to, what it hears and the pod's direction. (The full HeadsUp app in Ear mode does the same job.) |
| **ESP32 pod** (sensor box) | Firmware `Hardware/sensorpod/` (flashing: [Hardware/README.md](../Hardware/README.md)) | Power on (USB power bank), next to the iPhone 12 |
| **Mac 2** (the stronger Mac) | 3 simulators: HeadsUp iPhone (display), HeadsUp Watch, HeadsUp CarPlay (preview) | `Tools/demo/mac2.sh` |
| **Mac 1** | HeadsUp for Mac: the sensor's sounds as neon edge lights over the screen, small surround view bottom right. It hears the sensor box directly, so it works even without Mac 2 | `Tools/demo/mac1.sh` |

Both Macs need this repo on `main` and Xcode; Mac 2 also needs the iOS and watchOS simulators (Xcode › Settings › Components). The CarPlay simulator is **not** needed: the CarPlay preview runs on a plain iPhone simulator.

Install **HeadsUp Sensor** on the iPhone 12 from Xcode: scheme `HeadsUpSensor`, device iPhone 12, your team, Run. It needs no special entitlements, so it also signs with a free personal team. Its console prints one line per sound (`[Sensor …] Siren 85 % · 18 dB above background · 270° Left (pod, solid) · pod L 14 R 3 Rear 8 dB`). The sensor sends to every HeadsUp display nearby (its screen lists them), so a second display on the same Wi-Fi (for example a friend's simulator) gets the sounds too; Mac 1 still shows one display's scene.

## The day before

1. Build once on each Mac: `Tools/demo/mac1.sh --windowed` on Mac 1, `Tools/demo/mac2.sh` on Mac 2.
2. On Mac 2, give the terminal **Accessibility** permission (System Settings › Privacy & Security › Accessibility) if you want the script to place the three simulator windows side by side. If the CarPlay window shows up in portrait, turn it with **⌘→**.
3. Rehearse without the sensor box: `Tools/demo/mac2.sh --fake` (a fake pod with a sound circling the car and a fake siren) and `Tools/demo/mac1.sh --fake-scene`.
4. The first time each app uses the local network, iOS and macOS ask for permission. Allow it on the iPhone 12 ("find devices on local networks") and on both Macs. On the iPhone 12 also allow Bluetooth (for the pod).
5. Calibrate the pod: in HeadsUp Sensor on the iPhone 12, Calibrate, with a steady sound right above the middle of the pod.
6. Live captions work without any key: allow speech recognition, pick Deutsch or English in the Live captions card. They run on the iPhone only (if it says on-device recognition isn't available, add the language under Settings › General › Keyboard › Dictation Languages).
7. Optional, Gemini: copy the Gemini API key on a Mac, then tap **Paste** in HeadsUp Sensor's Gemini card (Universal Clipboard), or type it. "Key works" means it's set. The sensor then shows every sound around (water, people talking, music…), transcribes speech and shows "Driving" after about two minutes of engine noise. This sends audio clips to Google, one per interval (20 a minute at the default 3 s): check the quota of your key in Google AI Studio. The display shows Gemini's results too: its sirens, horns etc. as edge lights from the pod's direction, the last words said under "All clear", and everything in CarPlay's Recent list.

## Start order on the day

1. **All devices on the same Wi-Fi, Bluetooth on.** Multipeer needs no internet; a phone hotspot or travel router works. The display is a simulator, so it can only be reached through Mac 2's network: the iPhone 12 and Mac 2 **must be on the same Wi-Fi** (the "Wi-Fi on but no network joined" trick doesn't reach a simulator).
2. **Mac 2:** `Tools/demo/mac2.sh --no-build`. "HeadsUp iPhone" says **Waiting for sensor box**.
3. **Pod:** power on.
4. **iPhone 12:** open HeadsUp Sensor. Within a few seconds: "Microphone on", "Sensor pod connected", "Sending to the display (…)". On Mac 2 the status changes to **Listening · sensor box**. Set the iPhone 12 to Do Not Disturb and Auto-Lock Never, keep it plugged in.
5. **Mac 1:** `Tools/demo/mac1.sh`. The corner view's status line says "Sensor box (direct)" once the sensor sends to it (the sensor's screen lists "<Mac> (Mac 1)" among its displays). Without the sensor it shows a display's relay instead ("HeadsUp iPhone"). If several HeadsUp displays are on the Wi-Fi, pick Mac 2's in the menu bar (ear icon › iPhone sensor box › Display); it's remembered.
6. Check: play a siren from a speaker on one side of the box. Within about 2 s "HeadsUp iPhone" shows **Siren** with the edge light on that side, the CarPlay preview and the watch follow, and Mac 1 draws it in that direction.

## When something hangs

| Symptom | Fix |
| --- | --- |
| "HeadsUp iPhone" stays on "Waiting for sensor box" | Is HeadsUp Sensor open on the iPhone 12, screen on? Same Wi-Fi as Mac 2? Then reopen it. |
| iPhone 12 says "No display connected" | Same checks; then `Tools/demo/mac2.sh --no-build` on Mac 2. |
| Mac 2's display isn't in the sensor's list | Same Wi-Fi? Reopen HeadsUp Sensor; it sends to every display it finds. |
| iPhone 12 shows "Sensor pod: looking for the pod…" | Pod powered? Bluetooth allowed for HeadsUp Sensor? Press RESET on the ESP32. |
| Sounds show but always "around you" (no direction) | The pod isn't reaching the display: check the pod line on the iPhone 12. |
| Mac 1 says "Searching for the iPhone…" / "Waiting for …" | `Tools/demo/mac1.sh --no-build`; Mac 1 must be on the same Wi-Fi as Mac 2; check the Display choice in the menu bar. |
| Mac 1 shows another display's sounds | Menu bar › iPhone sensor box › Display: choose Mac 2's display ("HeadsUp iPhone"). |
| Watch shows "iPhone not connected" | `Tools/demo/mac2.sh --no-build` (the watch app has to start after the iPhone app). |
| A Mac simulator is frozen | `Tools/demo/mac2.sh --stop`, then `Tools/demo/mac2.sh --no-build`. |

## Fallbacks

Pick the first that works.

1. **No sensor box:** `Tools/demo/mac2.sh --fake`. The display gets a fake pod (sound circling the car) and a fake siren; CarPlay preview, watch and Mac 1 all follow.
2. **Demo drive on the display:** `Tools/demo/mac2.sh --no-build --demo-drive` (the simulated train, people and ambulance) or `--recorded-drive` (a real test drive). The app has no source switch on screen; it runs the drive in the background and says "Listening". With developer tools on (long press on the HeadsUp name), Menu › Sensor box… › Test a sound triggers single sounds on cue. Everything stays shared.
3. **Old layout:** the real iPhone 12 as the display (Live microphone, Share with Macs nearby, pod connected to it) and `Tools/demo/mac2.sh --mirror-iphone`: "HeadsUp iPhone" mirrors the real one.
4. **Mac 1 alone:** `Tools/demo/mac1.sh --fake-scene`: a siren circling, a horn from the left, people behind, the turn signal and synthetic pod levels.
5. **Browser prototype** (`index.html#presenter`) or the pre-recorded video, as in `Pitch/demo.md`.

## What each screen shows

- **iPhone 12 (sensor box), HeadsUp Sensor:** microphone, pod and display status, what it hears, the pod's direction (arrow + clock position) and the three level bars, Calibrate / Reset for the pod. No map, no alerts.
- **Mac 2, HeadsUp iPhone:** the app as the driver sees it: map with the car, each sound as a light along the screen edge on its side, the big alert (what, where, closer or not, what to do).
- **Mac 2, HeadsUp CarPlay:** the real CarPlay map drawing (`CarMapViewController`) in an 800 × 480 frame with a side strip, labelled as a preview. Real CarPlay can't be shown in the simulator on the current runtimes (README, "CarPlay in the simulator").
- **Mac 2, HeadsUp Watch:** the alert with icon, direction and hint. The simulator doesn't vibrate.
- **Mac 1, edge lights:** each sound as a neon light along the screen border on its side (top = ahead, bottom = behind), longer and brighter when louder, with a small bubble: icon and name for urgent (red, sirens red/blue) and important (amber) sounds, a small grey icon for unimportant ones (people, in-car sounds), which also stay faint. Sounds without a direction glow faintly around the whole border. Clicks go through; the Mac can be used normally.
- **Mac 1, corner view (bottom right):** the setup from above with the pod's three sensors and level bars, the sounds as arcs in their direction, the pod's own direction as a dashed arrow, and the display it's connected to. The big surround window (menu › Large surround view…) shows the same with labels.

## What was tested

On one Mac (2026-11-28): simulator A as the sensor box (Ear, fake pod, fake siren) → simulator B with `-display` showed "Listening · sensor box" and the siren with the edge light from the pod's direction → HeadsUpMac `--surround --no-ear-hub` connected to B and showed the relayed pod levels. **Not tested yet:** the real iPhone 12 and the real pod as the sensor box, and two separate Macs.

## Recording a demo video

`Tools/demo/record-drive.sh` records the recorded drive as clean videos: only the simulator's screen, no Mac desktop or window frames. Take 1 is the phone, take 2 the real CarPlay screen of "HeadsUp iOS18" (open its CarPlay window first: I/O › External Displays › CarPlay; the script asks you to open HeadsUp there). Both takes start at the beginning of the drive, so they line up side by side in a video editor. The drive's real sound is added to each take; the silent originals are kept. Output: `~/Desktop/HeadsUp-video`. Options: `--cut arrive` or `--cut depart` for a 30 s version (arrive: starts with a door closing, then the horns and blinker, then parking in Garching; depart: reversing out with the seatbelt warning, then the drive), `--seconds 90`, `--only phone`, `--only carplay`. Without `--cut` a take is the whole drive, about 76 s. After both takes the script also writes `demo-….mp4`: the iPhone and CarPlay side by side in device frames on a dark 1920 × 1080 background, with the drive's sound once (`Tools/demo/compose.swift`, also usable on its own: `swift Tools/demo/compose.swift phone.mp4 carplay.mp4 out.mp4`). If you edit the single takes yourself, keep the sound of one take only.

