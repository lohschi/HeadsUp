# HeadsUp sensor pod: BLE protocol

The sensor pod (ESP32-S3 + three DFR0034 sound sensors, firmware `Hardware/sensorpod/sensorpod.ino`) tells the iPhone how loud a sound is on its left, right and rear sensor. The iPhone works out the direction from that, and names the sound with its own microphone. This page describes everything that goes over the air.

## Advertising

| | |
| --- | --- |
| Device name | `HeadsUp-Pod` (in the scan response: it doesn't fit next to a 128-bit UUID in the advertising packet) |
| Advertised service | `58FFC4DA-215D-4B18-8375-7776C37C2B84` |
| Connection | one central at a time, no pairing, no encryption. The pod advertises again as soon as the central disconnects. |

## Service `58FFC4DA-215D-4B18-8375-7776C37C2B84`

| Characteristic | UUID | Properties | Content |
| --- | --- | --- | --- |
| Levels | `8DDCAF8C-B090-45E0-B673-CDC9926692EF` | notify, read | the 20-byte packet below, 10 times a second |
| Command | `EB8BEF33-CD67-4807-BD17-3A10137AFB3E` | write, write without response | one command byte |

## Levels packet (20 bytes, little endian)

One packet per 100 ms window. 20 bytes fit the default ATT MTU (23 − 3), so no MTU negotiation is needed.

| Offset | Size | Type | Field | Meaning |
| --- | --- | --- | --- | --- |
| 0 | 1 | u8 | `version` | protocol version, currently `1`. A central must ignore packets with a version it doesn't know. |
| 1 | 2 | u16 | `seq` | packet counter, wraps at 65535. A gap means lost packets. |
| 3 | 4 | u32 | `ms` | `millis()` on the pod at the end of the window. Only differences are meaningful. |
| 7 | 2 | i16 | `prominence[left]` | dB above the sensor's background noise, after calibration, × 10. Never negative. |
| 9 | 2 | i16 | `prominence[right]` | same |
| 11 | 2 | i16 | `prominence[rear]` | same |
| 13 | 2 | i16 | `floor[left]` | background noise in dB re 1 ADC unit RMS, × 10. Can be negative in silence. |
| 15 | 2 | i16 | `floor[right]` | same |
| 17 | 2 | i16 | `floor[rear]` | same |
| 19 | 1 | u8 | `flags` | bit 0 calibrating, bit 1 clipping (a sample hit the ADC maximum in this window), bit 2 calibrated (offsets stored), bit 3 the last calibration failed |

Sensor order is always left, right, rear (GPIO4, GPIO5, GPIO6).

Example: `01 2A 00 10 27 00 00 7B 00 1E 00 3C 00 6E 00 73 00 70 00 04`
→ version 1, seq 42, 10000 ms, prominence 12.3 / 3.0 / 6.0 dB, floor 11.0 / 11.5 / 11.2 dB, calibrated.

### How the numbers are made

- The three ADC channels are sampled in turn at a fixed rate, as close to 8 kHz per channel as `analogRead` allows (about 5.7 kHz on the ESP32-S3; the firmware measures it at boot and prints it in `#INFO`).
- The DFR0034's output is clipped at 0 V, so only positive half-waves arrive. The resting value (lowest reading, rises at most 1 ADC unit per window) is subtracted and the RMS of what is above it is the window's level: `level = 20·log10(rms)`.
- `floor` is the 10th percentile of the last 5 s of levels: it drops to that at once and rises at most 0.4 dB/s (like `LiveListener.Meter` on the iPhone, but robust against single silent windows: in quiet moments the clipped output stays in the ADC dead zone above 0 V and reads exactly 0). RMS below 1 ADC unit counts as 0 dB.
- `prominence = max(0, level − floor + offset)`.
- There is no band-pass: after the 0 V clipping, frequencies are already folded into DC and harmonics, so a filter could no longer separate a siren from rumble. See the header of `sensorpod.ino`.

A central that needs the raw level can use `level = floor + prominence − offset`; the iPhone app only needs `level − floor = prominence`.

## Commands

Write one byte to the command characteristic:

| Byte | Command | What happens |
| --- | --- | --- |
| `0x01` | calibrate | For 5 s the pod averages each sensor's dB above noise. Play a steady sound (a siren video, pink noise) from the middle of the setup. Each offset becomes the difference to the average, so all three hear the middle equally loud. Offsets are stored in flash (NVS, namespace `sensorpod`) and survive a reboot. Needs at least 3 dB above noise on every sensor, otherwise flag bit 3 is set and the old offsets stay. While it runs, flag bit 0 is set. |
| `0x02` | reset | Sets all offsets to 0 and stores that. |

Other bytes are ignored.

## USB serial (debugging without the iPhone)

115200 baud (native USB, any baud works). The pod prints one JSON line per window:

```json
{"t":10000,"seq":42,"p":[12.3,3.0,6.0],"lvl":[23.3,14.5,17.2],"floor":[11.0,11.5,11.2],"avg":[10.8,3.4,5.1],"bearing":281,"strength":0.37,"n":568,"cal":0,"clip":0,"ble":1}
```

`p` = prominence (as in BLE), `avg` = mean prominence over the last second, `bearing`/`strength` = direction from `avg` with the same formula as the app (`null` when unclear), `n` = samples per channel in the window, `ble` = a central is connected. Lines starting with `#` are status (`#INFO {...}`, `#READY`, `#CAL ...`). Send `c` to calibrate, `r` to reset, `i` for the `#INFO` line. `Hardware/live_richtung.py` shows this live.

## The iPhone side

`CarPilot/Engine/SensorPodLink.swift` scans for the service, connects, subscribes, reconnects on its own and turns every packet into three `DeviceReading`s (`pod-left`, `pod-right`, `pod-rear`, positions from the measured layout, `level − floor = prominence`). `EarsCoordinator` combines them with the iPhone's own classifier result: the pod gives the direction, the iPhone gives the kind, confidence and loudness.

The pod can connect to the display iPhone directly, or to an iPhone in **Ear** mode next to it (the "sensor box" in the demo). An ear forwards every packet unchanged (the same 20 bytes, plus its hub-clock time) over the phones-as-ears link (`PodRelay` in `PeerLink.swift`), and the display treats it like a directly connected pod. Calibrate and Reset on the display are passed back through the ear.

## Changing the protocol

Bump `version` for any change in the packet layout, and keep the iPhone accepting the old version until every pod is reflashed. New fields go at the end; a packet longer than 20 bytes needs the central to negotiate a bigger MTU (iOS does that on its own, usually 185 bytes).
