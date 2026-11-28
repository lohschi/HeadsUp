# Scene relay: iPhone → Macs and mirror iPhones

The iPhone at the setup sends what it shows (its *scene*) to every screen nearby: Mac 1's surround view, and the mirror iPhone, CarPlay preview and Apple Watch on Mac 2. It sends only numbers and labels, never audio.

| Side | File |
| --- | --- |
| iPhone (source and mirror) | `CarPilot/Engine/SceneRelay.swift`, Mirror mode in `CarPilot/Engine/SoundEngine.swift` |
| Mac (receiver) | `HeadsUpMac/SceneReceiver.swift` (a copy of the wire types: keep in sync) |

## Transport

- **MultipeerConnectivity** (Wi-Fi and Bluetooth, peer to peer, no internet needed), service type `headsup-ears`. It is the same service type as the phones-as-ears link, and it is already in `NSBonjourServices` in both `Info.plist`s.
- **Roles** come from the advertiser's `discoveryInfo`:

  | Who | Advertises | Browses for |
  | --- | --- | --- |
  | The display (scene source): Mac 2's `-display` simulator, or a real iPhone | `role: scene-source`, `sim: 0` or `1` | – |
  | Mirror iPhone, Mac surround view | – | `role == scene-source` only |
  | iPhone hub (phones as ears), Mac `EarHub` | `role: hub` | – |
  | iPhone ear | – | `role == hub` only |

  Each side ignores peers with the other role, so ears never join a scene source and mirrors never join a hub. The relay has its own `MCPeerID` and sessions, separate from `PeerLink`.
- **One session per receiver.** The source accepts up to 7 receivers and gives each one its own `MCSession`. A single shared session would be a mesh: Multipeer then also links the receivers with each other, and drops them when that fails. We saw that as connections flapping every ~2 s with three receivers.
- **Which source a receiver joins:** a real iPhone before a simulator (`sim: 0` first), then by name. A receiver sends one invitation at a time, waits half a second after a discovery so a real iPhone found right after a simulator still wins, and retries every 3 s while it is not connected. If it is showing a simulator and a real iPhone appears (for example a teammate's simulator on the same Wi-Fi), it switches to the iPhone.

## Messages

Each message is one JSON object, `SceneSnapshot`, encoded with Swift's synthesized `Codable`. Fields that are `nil` are left out.

| When | `type` | Delivery |
| --- | --- | --- |
| A receiver has just connected | `"hello"`: the full current state | reliable, to that receiver |
| Every 0.1 s while anyone is connected | `"scene"` | unreliable, to all receivers |

A receiver drops a `scene` whose `seq` is not newer than the last one from that peer. A `hello` resets the count, because the source may have restarted.

### SceneSnapshot

| Field | Type | Meaning |
| --- | --- | --- |
| `v` | Int | Format version, currently `1`. Receivers ignore higher versions. |
| `type` | String | `"hello"` or `"scene"` |
| `seq` | Int | Counts up with every message the source sends |
| `t` | Double | Sender's clock, seconds since 1970 |
| `mode` | String | Source mode: `"live"`, `"demo"`, `"replay"` |
| `source` | String | Source iPhone's name, for "Connected to …" |
| `events` | [SceneEventWire] | All current sounds (at most 6) |
| `alert` | SceneAlertWire? | The big alert the source shows; absent = "All clear" |
| `arrow` | SceneArrowWire? | Where the phones/pod agree the loudest sound is (`EarsCoordinator.arrow`) |
| `podLevels` | PodLevelsWire? | Sensor pod levels from `EarsCoordinator.podLevels`; absent while no pod is sending (see below) |
| `nearby` | SceneNearbyWire? | What Gemini on the sensor box heard lately: `id` (counts up per answer), `sounds` (`label`, `category`, `kind`?), `transcript`, `language`, `driving`, `age` (s). iPhone mirrors only; HeadsUpMac doesn't read it. Absent without a Gemini answer in the last 10 s |

### SceneEventWire

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | Int | Stable while the sound is shown. Mirrors reuse it, so animations stay smooth. |
| `kind` | String | `SoundKind` raw value: `siren`, `train`, `screech`, `horn`, `reversing`, `bike`, `shout`, `people`, `turnSignal`, `chime`, `engineKnock` |
| `bearing` | Double? | Degrees clockwise from straight ahead (0.1° steps). Absent when unknown, and always for cabin sounds. |
| `distance` | Double? | Metres, only when known (demo sounds) |
| `loudness` | Double | 0 (just audible) … 1 (very loud) |
| `prominence` | Double | dB above the visibility threshold; negative = too quiet to show |
| `directionSolid` | Bool | Several sensors clearly agree (not "approx.") |
| `isInCabin` | Bool | Turn signal, chime, engine knocking |
| `trend` | String | `"approaching"`, `"movingAway"`, `"steady"` |
| `age`, `life` | Double | Seconds since it appeared (negative = appears in a moment), and its total lifetime |
| `confidence` | Double | Classifier confidence 0…1 |
| `live` | Bool | Heard by a microphone (live, recorded drive), not simulated (demo) |

### SceneAlertWire

`id` (the event in `events`), `kind`, `title`, `whereLine` ("Behind left · 7 o'clock"), `detailLine` ("Loud · getting louder"), `hint` ("Make way: pull over to the right"), `urgency` (`"critical"` or `"warning"`, as on the watch), `bearing` (optional).

### SceneArrowWire

`bearing` (optional), `strength` 0…1, `devices` (how many microphones agreed), `isSolid`.

### PodLevelsWire

Same field names as `PodLevels` in `CarPilot/Engine/SensorPodLevels.swift`: `left`, `right`, `rear` (dB above each sensor's background, after calibration), `bearing` (optional, degrees clockwise from ahead), `strength` 0…1, `time`.

The source fills it from `ears.podLevels` in `SoundEngine.sceneSnapshot` (`SceneRelay.swift`): the latest 100 ms levels and the direction from the last second, sent while the pod (or the fake pod, `-fakeSensorPod`) is sending. `time` is the iPhone's uptime, only useful for staleness on the phone; use the snapshot's `t` for wall-clock time. `--fake-scene` on the Mac still sends synthetic levels without an iPhone.

### Example

```json
{"v":1,"type":"scene","seq":4211,"t":1795883911.42,"mode":"demo","source":"iPhone 12",
 "events":[{"id":17,"kind":"siren","bearing":212.4,"distance":38.2,"loudness":0.71,"prominence":21.3,
            "directionSolid":false,"isInCabin":false,"trend":"approaching","age":6.1,"life":40,
            "confidence":1,"live":false}],
 "alert":{"id":17,"kind":"siren","title":"Siren","whereLine":"Behind left · 7 o'clock",
          "detailLine":"38 m · approaching","hint":"Make way: pull over to the right","urgency":"critical","bearing":212}}
```

## Mirror mode (iPhone)

- The launch argument `-mirror` (or `-mode mirror`). There is no switch for it in the app or on CarPlay.
- No microphone, no demo, no replay. The events are replaced by each snapshot's, with the same ids. Positions come from bearing and loudness, the way `livePosition` places live sounds (radius 60 − 45 × loudness), or from `distance` when the source knows it. They glide there each frame.
- The alert follows the source's `alert.id`, so both screens always show the same alert. The Apple Watch paired with a mirror gets it through `WatchBridge`, unchanged.
- No snapshot for 3 s: the screen clears and shows "Waiting for iPhone…".
- A real iPhone shares its scene by default (**Menu › Share with Macs nearby**). A simulator only shares with `-source`, so a developer's simulator doesn't compete with the real iPhone at the demo.

## Measured

- Between simulators and HeadsUpMac on the same Mac (same clock, so `now − t` is the real delay): median 2–3 ms, max 12 ms over 200 packets. The 10 Hz send rate adds up to 100 ms. Source, mirror iPhone, CarPlay preview and the Mac showed the same sound in the same place.
- Real iPhone 12 (Live) → HeadsUpMac over Wi-Fi: connected within a second, median 70–80 ms between the iPhone's and the Mac's clocks (this includes the difference between the two clocks), max about 0.4 s. A teammate's simulator in Live mode on the same network was ignored in favour of the iPhone.
- Not measured yet: two separate Macs at once.
