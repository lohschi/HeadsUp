# HeadsUp

**HeadsUp shows deaf and hard-of-hearing people what is happening around them, and where.** Think of older drivers with age-related hearing loss, a deaf cyclist's parent at the wheel, or someone at a desk who can't hear the fire alarm. A siren behind the car, a train horn at the crossing, a horn from the next lane, a bicycle bell in the blind spot, someone shouting "Help!", or the indicator left on for two kilometres. HeadsUp hears it, names it, finds its direction and puts it in front of the driver, the watch and the office screen, all within about a second.

Code name in the repo: **CarPilot** (folders, targets, bundle IDs and Swift types keep that name).

> 🏆 **Winner of the IMC Challenge at hackaTUM 2026.** Built in 36 hours by a team of three ([Team](#team)): four apps (iPhone with CarPlay, Apple Watch, sensor iPhone, Mac), custom ESP32 hardware with its own firmware and Bluetooth protocol, a fusion engine, and a live multi-device demo.

---

## Contents

1. [What HeadsUp can do today](#what-headsup-can-do-today)
2. [The demo: what is real and what is staged](#the-demo-what-is-real-and-what-is-staged)
3. [Architecture](#architecture)
4. [Why we built it this way](#why-we-built-it-this-way)
5. [Repository layout](#repository-layout)
6. [Running it](#running-it)
7. [The final setup: better hardware](#the-final-setup-better-hardware)
8. [Team](#team)

---

## What HeadsUp can do today

### Hear what matters, ignore what doesn't
- **Twelve sound types that matter on the road**, recognised on the device by Apple's sound classifier: siren, train horn, screeching tyres, car horn, reversing vehicle, bicycle bell, shout, people, a call for help, and three sounds from inside the car (indicator left on, warning chime, engine knocking).
- **Our own Create ML model** for the seatbelt and warning chime, which Apple's classifier doesn't know.
- **"Help!" and "Hilfe!"** are spotted in speech and become a red alert.
- **Background-aware:** a sound must stand 8 dB above the background noise on the microphone before it shows (tuned on a real drive). Engine drone, road noise, the radio and passengers don't set it off.
- **A second opinion from Gemini** (optional, on the sensor box): every 3 s, Gemini describes *every* sound around ("water running", "man speaking", "engine rumble"), flags engine noise, and so detects **when you are driving** (engine in ≥ 60 % of clips over 100 s).
- **Live captions** of what people around you say, in German or English, on the sensor and as a caption line on the Mac.

### Know where it comes from
- **A custom sensor pod:** an ESP32-S3 with three sound sensors (left, right, behind) streams levels over Bluetooth LE 10 times a second.
- **A direction fit** through the three levels gives a bearing and how sure it is ("Left · 270°, solid").
- **Fallbacks:** extra iPhones as "ears" around the car, or the iPhone's own stereo microphones for a rough left/right.

### Show it so you can't miss it, and can't be distracted by it
- **An edge light** glows along the screen border on the side the sound comes from: on the iPhone, on CarPlay and across the whole Mac screen. Red for urgent, amber for important, faint grey for minor. One icon says what it is.
- **One big alert** for the most urgent sound: what it is, where it is (clock position), whether it is getting closer, and what to do ("Make way: pull over to the right").
- **Apple Watch:** a vibration pattern per sound type, with an extra left or right tap for the side. Critical sounds repeat until you confirm.
- **CarPlay** as a navigation app with the same map and edge light, plus **Recent**: every sound heard on this drive.
- **Accessible by design:** critical sounds pulse at 1.5 Hz (below the 3 Hz photosensitivity limit), all motion stops with Reduce Motion, text follows Dynamic Type up to the largest accessibility sizes, and colour is never the only cue.

### Beyond the car: the Mac
- **Mac 1 (office Mac)** hears the sensor box directly and shows its sounds as **neon edge lights over every app**, with a small surround view (a top-down "radar") in the corner. Both let clicks through, so they never get in the way of work. A menu bar toggle turns the live captions off in one click.
- **The desk overlay** (HeadsUp for Mac on its own) listens with the Mac's microphone and recognises **fire and CO alarms by their beep rhythm** (temporal-3 for fire, temporal-4 for CO, as the standards define them), with a full-screen emergency look. It learns what is usual in the room, so it doesn't pop up for the same conversation twice. Details: [README-mac.md](README-mac.md).

### Privacy
Only sound names, numbers and labels travel between our devices. **Never audio.** The classifier runs on the device. The single exception is Gemini, which only runs when a key is pasted in, and the screen says so.

---

## The demo: what is real and what is staged

### Working, with real hardware

| Piece | Status |
| --- | --- |
| Sensor box: iPhone 12 (**HeadsUp Sensor** app) + ESP32-S3 pod over Bluetooth LE | Works. Connects within ~2 s, levels stream 10×/s |
| Sensor box → driver's HeadsUp app over Wi-Fi (Multipeer) | Works with the real iPhone 12 and pod (tested 28 Nov 2026): car horn shown from the pod's direction |
| Apple's classifier on the iPhone, 8 dB background gate | Works |
| Gemini on the sensor (sounds, engine, driving) | Works against the real API: a 3 s clip answers in about 1.3 s |
| Live captions on the sensor (German or English) | Works; they reach the displays and Mac 1 |
| HeadsUp app: map, edge light, big alert, Recent | Works |
| Apple Watch alert and haptics | Works in the simulator |
| Mac 1: edge lights, corner surround view, captions toggle | Works, fed directly by the sensor box |
| Mac desk overlay: fire and CO alarm rhythm, learned baseline | Works on recordings (`Tools/alarm-check`, `Tools/scene-check`) |
| Pod firmware: 5,650 samples/s per sensor, noise floor, calibration | Works, flashes and streams |

### Staged for the demo (not how the product will ship)

| What you see | Why |
| --- | --- |
| **The driver's iPhone, watch and CarPlay are simulators on Mac 2** | One driver's phone, watch and car screen side by side on one table. The app is the real app, running as the display. |
| **The CarPlay screen is the "CarPlay preview"** (an 800×480 frame on an iPhone simulator) | Apple's CarPlay simulator can't open navigation apps on current runtimes, and a real car needs Apple's CarPlay entitlement. The preview draws the same view the CarPlay scene uses. |
| **The sensor box is two boxes** (iPhone 12 + ESP32 pod) | Later it becomes one small device (see the last section). |
| **"Fake fire alarm" button on the sensor** | Plays a building's fire alarm on a Bluetooth speaker for 10 s and sends "Fire alarm" to the displays, so the demo works in a noisy hall. While it runs, the sensor sends no real sounds at all (only the pod's levels, for the direction). Mac 1 shows it as a red "Fire alarm" light. |
| **Demo drive / Recorded drive** | The display can replay a scripted city drive or a real recorded drive (with its sound) in the background, for videos and rehearsals. There is deliberately no switch for this in the app: it looks like the product. |
| **Developer tools** (long press on the HeadsUp name) | Test sounds and "Share with Macs" for setting up the demo. Hidden by default. |
| **Fake pod, fake siren, fake Gemini** (`-fakeSensorPod`, `-fakePodSiren`, `-fakeGemini`, `mac2.sh --fake`) | To rehearse without the hardware. |

### Honest limits (not done yet)
- **Direction from the real pod is not reliable yet.** The sensors we could buy are cheap analog modules: a phone siren raised their levels by only 1 to 3 dB over the room. The fix is in the last section.
- No accuracy numbers yet (the tool is ready: `Tools/accuracy`). Not yet tested in a moving car, on a real Apple Watch, or with "Help!" on a real device.

---

## Architecture

```mermaid
flowchart TB
    subgraph BOX["Sensor box (today: two devices, later one)"]
        direction TB
        POD["ESP32-S3 sensor pod<br/>3 sound sensors: left, right, behind<br/>levels in dB, noise floor, calibration"]
        SENSOR["iPhone 12 · HeadsUp Sensor app<br/>microphone → Apple classifier (what)<br/>speech → live captions<br/>pod levels → direction fit (where)"]
        GEM["Google Gemini (optional)<br/>3 s clip → every sound, engine, driving"]
        POD -- "Bluetooth LE<br/>20-byte packet, 10×/s" --> SENSOR
        SENSOR -. "audio clip, only with a key" .-> GEM
        GEM -. "JSON: sounds, engine" .-> SENSOR
    end

    subgraph MAC2["Mac 2 · the driver's devices (simulators)"]
        direction TB
        APP["HeadsUp iPhone app (display)<br/>fusion · 8 dB gate · alert choice<br/>map + edge light + big alert"]
        WATCH["Apple Watch<br/>alert + haptic pattern"]
        CP["CarPlay preview<br/>map, edge light, Recent"]
        APP -- "WatchConnectivity" --> WATCH
        APP -- "scene relay, 10×/s" --> CP
    end

    subgraph MAC1["Mac 1 · office Mac"]
        OVER["HeadsUp for Mac<br/>neon edge lights over all apps<br/>corner surround view · captions"]
    end

    SENSOR == "Multipeer (Wi-Fi), service headsup-ears<br/>EarReading 2×/s · PodRelay 10×/s · EarScene per Gemini answer<br/>numbers and labels only" ==> APP
    SENSOR == "same messages, sent to every display" ==> OVER
    APP -. "scene relay (fallback when the sensor isn't heard)" .-> OVER
```

### Inside the sensor box

```mermaid
flowchart LR
    MIC["iPhone microphone"] --> LL["LiveListener<br/>1 s windows, ~2 results/s<br/>level + noise floor 300–3000 Hz"]
    LL --> CLS["Apple SoundAnalysis<br/>+ our chime model"]
    LL --> KW["Speech recognition<br/>captions + 'Help!'"]
    LL --> BUF["3 s ring buffer"] --> GEM["Gemini"]
    PODIN["Pod packets 10×/s"] --> FIT["Direction fit over the last 1 s<br/>p = A + B·cos(θ − φ)"]
    CLS --> OUT["PeerLink → every display"]
    KW --> OUT
    GEM --> OUT
    FIT --> OUT
```

### What travels between the devices

| Link | Message | Rate | Content |
| --- | --- | --- | --- |
| Pod → sensor iPhone | BLE notify, 20 bytes | 10×/s | sequence, time, prominence and noise floor for each of the 3 sensors, flags (calibrating, clipping, calibrated) |
| Sensor → displays | `EarReading` | ~2×/s | sound types with confidence, level, background level, synced clock time |
| Sensor → displays | `PodRelay` | 10×/s | the pod's raw packet, re-stamped with the display's clock |
| Sensor → displays | `EarScene` | per Gemini answer | Gemini's sounds (label, category, loudness, type), recent captions, driving flag |
| Display → watch, CarPlay, Macs | scene snapshot | 10×/s | current sounds, alert, direction, pod levels |

Every display gets its own Multipeer session and its own clock sync, so one sensor box can feed the driver's phone and the office Mac at the same time.

Full protocol details: [docs/scene-relay.md](docs/scene-relay.md), [docs/sensor-pod-ble.md](docs/sensor-pod-ble.md).

---

## Why we built it this way

**What and where come from different sensors.** The iPhone is very good at *what* a sound is (Apple's classifier knows 300 sounds and runs on the Neural Engine). It is bad at *where*: one phone can't tell front from back. The pod is the opposite: it can't name a sound, but its three sensors around a centre can say where it is loudest. So the fusion takes the type, confidence and background gate **only** from the phone, and the direction **only** from the pod. Their numbers are never mixed, because phone dBFS and pod ADC units don't compare.

**On-device classification.** No network in a tunnel, no latency, no cost per sound, and no audio leaving the car. Gemini is an optional extra on top, never a dependency.

**Loudness, not arrival time.** We first tried timing the arrival at each sensor (`Hardware/schallrichtung`). The DFR0034 modules clip the signal at 0 V, which destroys the waveform: 4 usable results out of 167 events. Comparing loudness survives clipping, so the firmware measures the RMS level per 100 ms window instead.

**A cosine fit instead of "the loudest sensor wins".** With sensors at left, right and behind, a loudness-weighted average under-rates sounds from ahead and behind. Fitting `p = A + B·cos(θ − φ)` through the three levels gives the bearing directly, and `B` says how clear it is (below 0.25 unclear, from 0.5 solid). The same formula runs in the firmware, the Python tools, the app and the Mac, so all of them agree.

**The direction from the last second, not the last packet.** The classifier judges 1 s windows, so the direction uses the pod's mean over the same second. A single 100 ms packet is too noisy.

**A noise floor that copes with a clipped signal.** The floor is the 10th percentile of the last 5 s, drops at once and rises slowly (≤ 0.4 dB/s), and ignores the "silent" windows where the clipped signal sits at exactly 0.

**Multipeer instead of a server.** It works in a car with no internet, needs no account, and finds devices on its own. Only numbers travel, so a message is a few hundred bytes.

**An edge light instead of a radar.** Our first version drew a radar around the car, but a radar has to be read. A light on the screen edge works with peripheral vision: you notice the side without looking. Colour says how serious, the icon says what. The radar now lives only on the office Mac, where nobody is driving.

**The 8 dB gate.** Tuned on our recorded test drive: 8 dB above the background lets real events through and keeps the engine and road drone out.

**Behind the car, only an approaching siren or a horn becomes the big alert.** A driver can't act on most sounds behind the car, so they stay as an edge light.

**Display-only mode for the demo.** The driver's app on Mac 2 doesn't use the Mac's microphone, so the hall's noise never counts. Everything comes from the sensor box, as it would in the car.

**CarPlay as a navigation app.** Navigation is the only CarPlay category that may draw its own map, which is what the edge light needs.

**Haptic patterns per sound on the watch.** A deaf driver may not look at the screen at all. A pattern they learn for each sound, plus a left or right tap, tells them without looking.

---

## Repository layout

| Folder | What's in it |
| --- | --- |
| `CarPilot/` | The HeadsUp iPhone app (target **CarPilot**): `Engine/` (SoundEngine, LiveListener, Fusion, PeerLink, SensorPodLink, SceneRelay, WatchBridge, GeminiNearby), `Map/` (map and edge light), `Phone/`, `CarPlay/`, `CarPlayPreview/`, `Ears/` (sensor setup), `Model/` (sound types), `Replay/` (recorded drive) |
| `HeadsUpSensor/` | The sensor box app (target **HeadsUpSensor**): microphone, pod, captions, Gemini, fake fire alarm |
| `HeadsUpWatch/` | The Apple Watch app: alert view and haptic patterns ([README-watch.md](README-watch.md)) |
| `HeadsUpMac/` | The Mac app: Mac 1 edge lights and surround view, the desk overlay with fire alarm detection ([README-mac.md](README-mac.md)) |
| `Hardware/` | ESP32-S3 pod firmware, recording and direction-test tools ([Hardware/README.md](Hardware/README.md)) |
| `Tools/` | `demo/` (Mac 1 and Mac 2 start scripts, demo video), `fusion-check`, `alarm-check`, `scene-check`, `accuracy`, `live-check`, `ChimeModel`, `drive-analysis` |
| `docs/` | [demo-setup.md](docs/demo-setup.md) (the runbook), [scene-relay.md](docs/scene-relay.md), [sensor-pod-ble.md](docs/sensor-pod-ble.md), [running.md](docs/running.md) |
| `Pitch/` | Pitch script, demo script, jury Q&A |
| `index.html`, `mic.html` | The first browser prototype (three phones as ears), see [docs/running.md](docs/running.md#browser-prototype) |

---

## Running it

- **The full demo** (sensor box, Mac 2, Mac 1): [docs/demo-setup.md](docs/demo-setup.md).
  ```bash
  Tools/demo/mac2.sh
  ```
  ```bash
  Tools/demo/mac1.sh
  ```
- **Without hardware:**
  ```bash
  Tools/demo/mac2.sh --fake
  ```
  ```bash
  Tools/demo/mac1.sh --fake-scene
  ```
- **The sensor app on the iPhone 12:** open `CarPilot.xcodeproj`, scheme **HeadsUpSensor**, your iPhone, Run. It needs no special entitlements, so a free personal team works.
- **Simulators, CarPlay and the browser prototype:** [docs/running.md](docs/running.md).
- **Checks before a commit:** see the build list in [CLAUDE.md](CLAUDE.md#5-working-in-this-repo) (four schemes and `fusion-check`).

---

## The final setup: better hardware

Today's sensor pod uses three DFRobot DFR0034 analog sound modules (a few euros each) on an ESP32-S3, 25 cm apart, on a table. That proved the whole chain end to end, but it is also the reason the direction isn't reliable yet:

- The modules **clip the signal at 0 V**, so the waveform, and with it the arrival time, is lost.
- The ESP32's ADC **samples the three channels one after another** at about 5,650 samples/s each. For arrival-time direction the channels must be sampled at the same instant, much faster.
- **25 cm apart on one board**, the three levels differ by only 1 to 3 dB for a sound a few metres away. That is too close to the noise.

### The setup we would build next

| Part | Example | Rough cost | What it fixes |
| --- | --- | --- | --- |
| **8 digital MEMS microphones**, IP67, automotive grade | InvenSense ICS-43434 or Infineon IM69D130 (I²S / PDM), behind grilles with foam wind shields | €5–30 each | Clean, unclipped audio up to 20 kHz. No analog noise on long cables |
| **Placed at the four corners of the car** (two per corner: bumpers or mirror housings) | – | – | 1.5–4.5 m between microphones instead of 25 cm. The car body shadows the far side, so front and back are never confused |
| **One synchronous multichannel front end** | XMOS xcore.ai (e.g. XVF3800) or a TDM audio ADC, all channels on one 48 kHz clock | €30–80 | Every channel sampled at the same instant: the basis for arrival-time direction |
| **An edge computer in the car** | NVIDIA Jetson Orin Nano, or a Raspberry Pi 5 with a Hailo AI accelerator | €100–500 | Runs direction finding and a sound model on all channels in real time, on the device |
| **The car's own data** | CAN bus / OBD-II (speed, gear, indicator), GNSS and IMU | €20–50 | Indicator and reverse gear are *known*, not guessed from sound. Bearings can be drawn on the map in the right place while turning |
| **Outputs** | CarPlay / Android Auto (with the entitlement), the watch, an LED strip along the windscreen base, seat vibration | €20–100 | A cue in the driver's peripheral vision and in the seat, even without looking at a screen |

**Total: roughly €300–900 for a prototype** (our estimate from typical part prices), far less in a series product where the car already has microphones, a computer and a CAN bus.

### Why this would work much better

- **Real direction from arrival time.** Sound needs about 13 ms to cross a 4.5 m car. At 48 kHz that is over 600 samples of difference between the corners. Standard methods (GCC-PHAT, SRP-PHAT, published since the 1970s and 1990s) turn those delays into a bearing of a few degrees, with front and back unambiguous. Today we can only say "left, right or behind".
- **Distance and approach.** With four corners, the delays also give a rough position, not just a bearing. Clean audio also shows a siren's **Doppler shift**, which says directly whether it is coming towards you or moving away.
- **Hearing through the noise.** Combining 8 microphones (beamforming) points the array at the siren and away from engine and wind noise: about 9 dB better signal-to-noise for uncorrelated noise, before any model sees it. Microphones outside the cabin also hear sirens before the cabin's insulation muffles them.
- **A model trained for the job.** On the edge computer, a sound model fine-tuned on recordings from outside real cars (sirens of each country, horns, bells) replaces a general-purpose classifier and its thresholds.
- **Still private.** All of it runs in the car. Only labels and bearings leave the box, exactly as today.

### Why it is feasible
- **The software is already built for it.** The fusion engine already separates "what" from "where", and everything downstream (the edge light, the big alert, the watch, CarPlay, the Macs) only needs a sound type and a bearing. A better pod is a drop-in replacement for the three readings `pod-left`, `pod-right`, `pod-rear`.
- **The parts are off the shelf** and used in voice assistants, conference speakers and robots.
- **The approach is proven in industry.** Car suppliers have shown roof-mounted microphone systems that detect emergency vehicles (for example ZF's Sound.AI), and robotaxis use external microphones to hear sirens. HeadsUp brings that to the people who need it most: drivers who can't hear.
- **The small device from our design sketch** (iPhone, ESP32 and sensors in one box) becomes a microphone ring around the car plus one small computer, connected to the phone the driver already owns.

---

## Team

| Name | GitHub | LinkedIn |
| --- | --- | --- |
| Kartik Krishnan | [@KartikKrishnan05](https://github.com/KartikKrishnan05) | [kartikkrishnan05](https://www.linkedin.com/in/kartikkrishnan05/) |
| Maximilian Lohscheller | [@lohschi](https://github.com/lohschi) | [maximilian-lohscheller](https://www.linkedin.com/in/maximilian-lohscheller/) |
| David Bakula | [@davidbakula77](https://github.com/davidbakula77) | [david-bakula](https://www.linkedin.com/in/david-bakula-29440230b/) |
