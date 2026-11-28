# Demo setup: real iPhone → two Macs

The real iPhone sits in the middle of the setup and does all the listening. Two Macs show what it hears. How the data travels is in [scene-relay.md](scene-relay.md).

```
                ESP32-S3 sensor pod (left, right, behind)
                         │ BLE: loudness per sensor → direction
                         ▼
   real iPhone 12 · HeadsUp · Live microphone · "Share with Macs nearby" on
          │  Multipeer (Wi-Fi + Bluetooth, no internet), 10 snapshots/s, numbers only
          ├──────────────────────────────┐
          ▼                              ▼
   Mac 1 (office Mac)              Mac 2
   HeadsUpMac · Surround view      iPhone simulator (Mirror) + paired Watch simulator
   full screen                     + iPhone simulator (CarPlay preview)
```

## Who runs what

| Device | Runs | Start with |
| --- | --- | --- |
| **iPhone 12** (real) | HeadsUp, **Live microphone**, Menu › **Share with Macs nearby** on | Open the app |
| **ESP32 pod** | Sensor firmware `Hardware/sensorpod/` (flashing: [Hardware/README.md](../Hardware/README.md)) | Power on, near the iPhone |
| **Mac 1** | HeadsUp for Mac, surround view in full screen | `Tools/demo/mac1.sh` |
| **Mac 2** | 3 simulators: HeadsUp Mirror (iPhone), HeadsUp Watch, HeadsUp CarPlay (preview) | `Tools/demo/mac2.sh` |

Both Macs need this repo checked out on `main` and Xcode with the iOS and watchOS simulators (Mac 2) installed. Install HeadsUp on the iPhone from Xcode. Remove `com.apple.developer.carplay-maps` from `CarPilot/CarPilot.entitlements` **locally** first; don't commit that.

## The day before

1. Build once on each Mac, so the demo day doesn't wait for a compile: `Tools/demo/mac1.sh --windowed` on Mac 1, `Tools/demo/mac2.sh` on Mac 2.
2. On Mac 2, give the terminal **Accessibility** permission (System Settings › Privacy & Security › Accessibility) if you want the script to place the three simulator windows side by side. Otherwise drag them yourself. If the CarPlay window shows up in portrait, turn it with **⌘→**.
3. Rehearse without the iPhone: `Tools/demo/mac2.sh --source-sim` (a fourth simulator plays the Demo drive and stands in for the iPhone), and `Tools/demo/mac1.sh --fake-scene`.
4. The first time each app uses the local network, macOS and iOS ask for permission. Allow it on the iPhone ("find devices on local networks") and on both Macs.

## Start order on the day

1. **All devices on the same Wi-Fi, Bluetooth on.** Multipeer needs no internet. A phone hotspot or a travel router works too. Some venue Wi-Fi blocks devices from seeing each other; then turn Wi-Fi on but don't join any network: Multipeer falls back to peer-to-peer Wi-Fi and Bluetooth.
2. **iPhone:** open HeadsUp. Check Menu: Source **Live microphone**, **Share with Macs nearby** on. Set Do Not Disturb, maximum brightness, and Auto-Lock to Never.
3. **Pod:** power on. It connects to the iPhone over BLE by itself; Menu › Set up phones and sensor pod… shows "Connected" and three moving level bars.
4. **Mac 1:** `Tools/demo/mac1.sh`. Within a few seconds the status line at the bottom says "Connected to iPhone … · Live microphone · last packet 0.1 s ago".
5. **Mac 2:** `Tools/demo/mac2.sh --no-build`. The mirror iPhone's status pill switches from "Waiting for iPhone…" to "Mirror · iPhone …". The CarPlay preview shows the same sounds. The watch shows the alert.
6. Check: play a siren from a speaker behind the setup. Within about 2 s it should appear on the iPhone, and at the same moment (< 0.5 s) on all four Mac screens.

## When something hangs

| Symptom | Fix |
| --- | --- |
| Mac 1 says "Searching for the iPhone…" | Is HeadsUp open and in front on the iPhone, with Share with Macs nearby on? Same Wi-Fi, Bluetooth on? Then `Tools/demo/mac1.sh --no-build`. |
| Mac 2 simulators say "Waiting for iPhone…" | Same checks, then `Tools/demo/mac2.sh --no-build` (restarts all three cleanly). |
| Watch shows "iPhone not connected" | `Tools/demo/mac2.sh --no-build` (the watch app has to start after the iPhone app). |
| Connected, but "nothing for 5 s" | The iPhone app went to the background or the phone locked. Bring HeadsUp to the front. |
| The iPhone's map is fine, but no sounds | The room is too quiet or too noisy for the classifier. Use a fallback below. |
| Everything is stuck | Force-quit HeadsUp on the iPhone and open it again. The Macs reconnect by themselves within a few seconds. |
| A Mac simulator is frozen | `Tools/demo/mac2.sh --stop`, then `Tools/demo/mac2.sh --no-build`. |

## Fallbacks

Pick the first that works. All of them keep both Macs live, unless noted.

1. **Demo drive on the real iPhone:** Menu › Source › **Demo drive**. The iPhone keeps sharing, so both Macs show the simulated train, people and ambulance. Menu › Test a sound triggers single sounds on cue.
2. **Recorded drive on the real iPhone:** Menu › Source › **Recorded drive** (a real three-phone test drive, with its sound). Shared like 1.
3. **No real iPhone:** `Tools/demo/mac2.sh --source-sim` on Mac 2. "HeadsUp Source" plays the Demo drive and shares it. Mac 1 should find it too (a simulator source is used when no real iPhone is around); this was only tested with everything on one Mac.
4. **Mac 1 alone:** `Tools/demo/mac1.sh --fake-scene`: a siren circling the setup, a horn from the left, people behind, the turn signal, and synthetic pod levels, including a "Noise from the right" that the classifier can't name.
5. **Browser prototype** (`index.html#presenter`) or the pre-recorded video, as in `Pitch/demo.md`.

## What each screen shows

- **Mac 1, surround view:** the setup from above (top = ahead): the iPhone in the middle, the pod's three sensors (L, R, Rear) with live level bars, rings, each sound as an arc + icon + name in its direction (louder = closer to the middle and bigger), sounds without a direction as a ring "around", a 10 s trail, the iPhone's alert at the top, and the pod's raw direction as a dashed arrow even when nothing is recognised. With Reduce Motion nothing alternates or pulses; with Increase Contrast the lines get thicker.
- **Mac 2, HeadsUp Mirror:** exactly the iPhone app (map with edge lights, big alert), fed by the real iPhone.
- **Mac 2, HeadsUp CarPlay:** the real CarPlay map drawing (`CarMapViewController`) in an 800 × 480 frame with a side strip, labelled as a preview. Real CarPlay can't be shown in the simulator on the current runtimes (README, "CarPlay in the simulator").
- **Mac 2, HeadsUp Watch:** the alert with icon, direction and hint. The simulator doesn't vibrate.
