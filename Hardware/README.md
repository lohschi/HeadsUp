# HeadsUp sensor pod (ESP32-S3 + 3× DFR0034)

The iPhone's microphone says **what** a sound is (Apple's classifier). The sensor pod says **where** it comes from, by comparing how loud it is on three sound sensors: left, right and behind. It sends three levels to the iPhone over Bluetooth LE ten times a second. The iPhone combines both.

| File | What it is |
| --- | --- |
| `sensorpod/sensorpod.ino` | Firmware for the pod (levels, noise floor, calibration, BLE, JSON over USB) |
| `live_richtung.py` | Live view and direction test over USB, without the iPhone |
| `record.py` | Raw 3-channel recording (with `aufnahme/aufnahme.ino`), WAV + analysis |
| `lautstaerke_richtung.py` | Loudness direction from a `record.py` recording |
| `schallrichtung/schallrichtung.ino` | The first attempt: direction from arrival time (doesn't work, see below) |
| `aufnahmen/`, `richtungstest/` | Recordings and test logs |
| `../docs/sensor-pod-ble.md` | The BLE protocol |

## Layout and wiring

```
                 ahead (0°)

   LEFT (-25, 0) ---- ESP32 ---- RIGHT (25, 0)        cm from the ESP32, x right, y forward
                        |
                  BEHIND (0, -25)
```

All three sensors: red → 3V3, black → GND. Signal: left → GPIO4, right → GPIO5, behind → GPIO6. Change `POS_CM` in `sensorpod.ino`, `POS_CM` in `live_richtung.py`, `PodSensor.offset` in `CarPilot/Engine/SensorPodLevels.swift` and the `pod` entry in `record.py` together if the layout changes. `record.py --layout t` and `lautstaerke_richtung.py --layout t` analyse the old T layout (front / left / right); old recordings without a stored layout are read as `t` automatically.

## Why loudness and not arrival time

The DFR0034's output is clipped at 0 V, so only positive half-waves arrive, and the sensors' onsets are smeared. In the 2026-11-28 recording, the arrival-time method found 167 events but only 4 with a plausible direction. Loudness works for continuous sounds like sirens and needs no exact timing.

## Build and flash

The Arduino IDE ships `arduino-cli`; the ESP32 core 3.3.11 is installed through the IDE. The core's own BLE library runs on NimBLE on the S3, so no extra library is needed.

```bash
CLI="/Applications/Arduino IDE.app/Contents/Resources/app/lib/backend/resources/arduino-cli"
"$CLI" compile --fqbn "esp32:esp32:esp32s3:CDCOnBoot=cdc" Hardware/sensorpod
"$CLI" upload --fqbn "esp32:esp32:esp32s3:CDCOnBoot=cdc" -p /dev/cu.usbmodem101 Hardware/sensorpod
```

- The board is connected through its native USB port (USB-JTAG/serial, `303A:1001`), so `CDCOnBoot=cdc` is required, otherwise `Serial` goes nowhere.
- **Auto-reset doesn't work on this board.** Before uploading: hold BOOT, tap RESET, release BOOT. After uploading: tap RESET once (a software reset leaves it in download mode).
- Opening the serial port restarts the firmware (noise floors start over). Open it with DTR/RTS released, as `live_richtung.py` does, or the chip may drop into download mode.

## What the firmware measures

- ~5,650 samples per second per sensor (three `analogRead` take 141 µs; measured at boot and printed in `#INFO`), 565 samples per 100 ms window.
- Level = RMS above the resting value, in dB. There is no band-pass: after the 0 V clipping, frequencies are folded into DC and harmonics, so a filter could no longer separate a siren from rumble.
- Noise floor = 10th percentile of the last 5 s, drops at once, rises at most 0.4 dB/s. (The first version followed every quiet window at once, like the iPhone's meter. That broke: in quiet moments the clipped signal stays inside the ADC's dead zone and every sample reads exactly 0, so single "silent" windows dragged the floor down every few seconds.)
- Prominence = level − floor + calibration offset.
- Direction (serial output only; the iPhone recomputes it): in dB, `p = A + B·cos(θ − φ)` is fitted through the three levels. With left / right / behind that is `s = (R − L)/2`, `c = (L + R)/2 − rear`, `θ = atan2(s, c)`. Ahead means left and right hear the same and the rear sensor hears less. Strength = B / 6 dB. Below 0.25 the direction is "unclear", from 0.5 it is "solid".

The loudness-weighted average of the positions (what the app uses for phones as ears) under-rates ahead and behind with this layout: the rear sensor sits closer to the centroid than the side ones. On synthetic data it found left/right 98 % of the time but behind only 11 % and ahead 0 %; the fit finds all four.

## Calibration

Play a steady sound right above the middle of the pod (30–50 cm up) and send `c` over USB, or tap **Calibrate pod** in the app. For 5 s the pod averages each sensor's dB above noise; each offset becomes the difference to the average. Offsets are stored in flash (NVS) and survive a reboot. `r` (or **Reset pod calibration**) clears them.

## Direction test (2026-11-28) — results so far

Test: `python3 live_richtung.py --gefuehrt`. 20 s quiet, 9 s calibration with the siren above the middle, then left, right, behind, ahead, 10 s each with 6 s quiet between, siren played from a phone about 1–2 m away. Logs: `richtungstest/richtungstest-2.*`.

**Result: the direction is not reliable yet.** One round ran (left, right, behind; it ended before "ahead"):

| Direction | 100 ms windows with sound | Correct | Unclear | Median contrast |
| --- | --- | --- | --- | --- |
| left | 81 | 24 (30 %) | 23 | 2.9 dB |
| right | 79 | 0 (0 %) | 0 | 12.3 dB* |
| behind | 80 | 80 (100 %) | 0 | 9.3 dB |
| ahead | – | – | – | – |

\* Contrast here is from the miscalibrated levels.

What went wrong, from the raw levels (`lvl` in the log):

1. **The calibration was broken by the old noise floor.** During the "siren above the middle" step the right sensor's floor had collapsed (to −6 dB, see the dead-zone note above), so it reported 26 dB above noise against 8–10 dB on the others and got an offset of −11.4 dB. After that a sound from the right barely registered on the right sensor. Replaying the same levels through the new floor gives offsets within ±2 dB.
2. **A phone siren at 1–2 m is barely louder than the room for these sensors.** The room sat at 18–20 dB on every sensor; during the siren steps the levels rose by only 1–3 dB, and the differences between the sensors stayed around 1–3 dB, the same size as their normal fluctuation. Physically, with 50 cm between sensors and the source 1.5 m away, distance alone makes at most ~3 dB of difference. Larger differences have to come from shadowing (sensors facing outwards, something solid between them).
3. Behind worked: 100 % of windows, 9 dB contrast.

For comparison, the T-layout recording (2026-11-28 16:40) found 4 loud pieces with level ratios (contrast) between 0.19 and 0.92; it had no expected directions, so it can't be scored.

**What to try next**

- Reflash (the robust floor is in the firmware but wasn't on the board during this test) and repeat with `--gefuehrt`.
- A louder source (a Bluetooth speaker instead of a phone) and/or closer: 0.5–1 m.
- Mount the sensors facing outwards on the sides of a box, so the box shadows the far side. That should give several dB more contrast than open-air distance.
- In the car the sensors will be much further apart (windows, rear shelf), which also helps.

## iPhone

- `CarPilot/Engine/SensorPodLink.swift` connects over BLE; `EarsCoordinator` turns packets into readings `pod-left`, `pod-right`, `pod-rear`.
- Ears setup (Menu › Set up phones and sensor pod…) shows the connection, three live levels, the direction, Calibrate and Reset, and **Direction from**: Automatic (pod while connected), Phones as ears, Sensor pod.
- The simulator has no Bluetooth: launch with `-fakeSensorPod -fakePodSiren` (or the debug toggles in the setup) and switch to Live microphone. Verified: a circling fake sound shows as a siren whose arrow and edge glow follow it around (ahead left 326°, behind 193°, right 88°).
- Real iPhone 12 end to end, latency and hit rate: not measured yet.
