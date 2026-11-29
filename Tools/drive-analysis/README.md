# Drive analysis

Scripts used to analyse a test drive recorded with three iPhones (front left = driver, front right, back row middle),
synced with a clap at the start and end. They produced `CarPilot/Replay/drive-replay.json`, which the app plays as
**Recorded drive**. The audio itself is not in the repo.

Run from a working folder that has `audio/fl.wav`, `audio/fr.wav`, `audio/rear.wav` (48 kHz mono, e.g. `afconvert -f WAVE -d LEI16 in.m4a out.wav`):

| Step | Script | What it does |
| --- | --- | --- |
| 1 | `claps.py` | finds clap candidates near the start and end of each file |
| 2 | `align.py` | refines the claps by cross-correlation and fits a clock model (offset + drift) per phone → `clock_model.json`. Clap times are hard-coded from step 1; update them. |
| 3 | `offset_track.py` | checks how stable the alignment is along the drive |
| 4 | `classify.swift` | runs Apple's sound classifier (the one the app uses) on each file → `class_*.csv`. Build with `swiftc -O -o classify classify.swift`. |
| 5 | `summary.py` | applies the app's labels and thresholds → `hits.json` |
| 6 | `events.py` | groups hits into events and works out the direction from loudness above each phone's background → `events.json` |
| 7 | `start_dirs.py` | the same, second by second, for the start of the drive → `start_events.json` |
| 8 | `tdoa.py` | experiment: direction from arrival-time differences (did not give consistent results) |
| 9 | `chart.py` | overview chart → `drive_overview.png` |
| 10 | `route.swift` | driving route from Apple Maps (`./route "from" "via" "to" > route.json`) |
| 11 | `find_horn.py` | looks for short, tonal, loud bursts (horns the classifier missed) |
| 12 | `make_replay.py` | builds `drive-replay.json` from the events and the route |
| 14 | `gate_check.py` | simulates the app's loudness meter (300–3000 Hz, same filter) and checks the "clearly louder than the background" threshold against every classifier hit |
| 13 | `make_audio.py` | stereo mix of the phones (left = driver side, right = front right) cut to the parts the replay plays at normal speed → `drive-replay-sound.m4a` |

## What we learned from the first drive (Enhuberstraße → Garching)

- Clap alignment is good to about ±5 ms; phone clocks drift 2–4 ppm.
- Loudness differences between the phones locate sounds that are close to one phone well: reversing beeps behind / ahead / ahead right, honks ahead left, the car's own beeps on the driver side.
- During the drive the in-car noise was often mistaken for music, and from there for "air horn". These hits were weak (0–6 dB above background) and heard equally by all phones, so they could not be located. Real outside sounds need phones near the windows or outside.
- Arrival-time differences (TDOA) were not reliable with these recordings.
- Only alerting when a sound is at least 8 dB above the background, measured 300–3000 Hz, removed 59 of 60 false alarms during the drive and kept all three real horns (the 2:19 horn only on the front-right phone). Measuring across all frequencies instead would have hidden that horn.
- Gemini (3 Flash Preview) on 14 clips: found 4 of 5 real events, but reported a horn in 7 of 9 clips with nothing real, took 3–6 s per clip and hit rate limits. Not suitable for live alerts.
- Next time, play 5–10 s of a steady sound from the middle of the car right after the start clap, so the phones can be calibrated.

- `snap_route.swift`: fills long gaps in the GPS route with the road between them (Apple Maps directions), so the replay car doesn't cut across buildings. Run once; rewrites `route` in `CarPilot/Replay/drive-replay.json`.
- `gemini_replay.py`: sends the replay's kept sound in 3 s clips to Gemini with the sensor's prompt and stores the answers as `gemini` in the replay file. Asks for the key (or `GEMINI_API_KEY`). The app doesn't play them for now (`SoundEngine.replayPlaysGemini`).

