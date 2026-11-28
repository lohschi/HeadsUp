# HeadsUp for Mac: a sound overlay for your desk

HeadsUp for Mac listens around a deaf or hard-of-hearing person while they work at the Mac. When something worth knowing happens, a small circle pops up at the edge of the screen **in the direction of the sound**, above every app and also over full-screen apps. The circle shows what it was (icon and name): the doorbell, a smoke alarm, someone calling you, a dog barking. Typing, music, videos and fans are filtered out. There are no notifications.

The screen works as a map seen from above, with you in the middle:
- The top edge is ahead and the bottom edge is behind you.
- The left and right edges are left and right of you.
- A dog barking behind you on the right pops up in the bottom-right corner. Someone calling from your left pops up at the middle of the left edge.
- A sound without a direction shows at the top middle with "Around you".

It lives in the menu bar (ear icon). There is no Dock icon and no window that takes focus.

## How it works

```
microphone (built-in, USB array, or file)
   │
   ├─ Apple's on-device sound classifier (303 labels, free, private)  ──► candidate: "door_bell 82 %"
   │        rules: confidence, duration (water > 8 s), ignore list
   │
   ├─ last 3.5 s of audio ──► Gemini (only for candidates) ──► relevant? what exactly? how urgent? near or far?
   │
   ├─ direction: microphone array (SRP-PHAT)  or  iPhones as ears (loudness)  or  none
   │
   └─► pop-up circle at that spot on the screen edge: colour + icon + name, fades out on its own
```

| File | What it does |
| --- | --- |
| `HeadsUpMac/HeadsUpMacApp.swift` | Menu bar app, settings window, launch options |
| `HeadsUpMac/AppModel.swift` | Decides what to show: on-device candidates, asking Gemini, rate limits, fallbacks, expiry |
| `HeadsUpMac/AlarmPatternDetector.swift` | Recognises fire (temporal-3), CO (temporal-4), steady beeping and low-battery chirps from their rhythm |
| `HeadsUpMac/SceneBaseline.swift` | Learns which sounds are usual where you are, so steady background stops popping up |
| `HeadsUpMac/AudioListener.swift` | Input device choice (CoreAudio), levels, background noise, classifier, rolling 6 s buffer |
| `HeadsUpMac/GeminiJudge.swift` | Gemini `generateContent` call with inline 16 kHz WAV and a JSON schema |
| `HeadsUpMac/ArrayDirection.swift` | Direction from a microphone array (SRP-PHAT) |
| `HeadsUpMac/EarHub.swift` | iPhones as extra microphones (same protocol as the iPhone app's multi-phone mode) |
| `HeadsUpMac/OverlayPanel.swift` | The click-through full-screen panel, direction → screen position, the pop-up circles |
| `HeadsUpMac/MenuViews.swift` | Menu bar menu and Settings |
| `HeadsUpMac/Keychain.swift` | Stores the Gemini key in the login Keychain |
| `Tools/scene-check/` | Builds bar / library / walk-in / office test recordings for the learned baseline |
| `Tools/alarm-check/main.swift` | Command-line check of the alarm detector on synthetic alarms, look-alikes and ESC-50 |

## Run it

1. Build and run the **HeadsUpMac** scheme (My Mac). It is signed to run locally, so no team is needed.
2. Allow the microphone when macOS asks. If you rebuild, macOS may ask again.
3. Copy your Gemini API key, click the ear in the menu bar and press **Paste key from clipboard and save**. The line below should say "Key works". (The field below the button also accepts ⌘V.)
   - With "Sign to Run Locally", every rebuild changes the app's signature, and macOS asks again whether HeadsUp may read its Keychain item. Choose **Always Allow**. To stop the prompts, select the HeadsUpMac target in Xcode, go to Signing & Capabilities, and set **Team** to your Apple ID (a free personal team is enough).
4. Use **Test alert** in the menu to see the pop-ups. Each press shows another sample: doorbell on the left, smoke alarm behind, someone calling ahead right, a cat behind, a little to the left (a minor sound: small and grey, close to the edge), dog behind right, phone without a direction.

The pop-ups can't be clicked; clicks go through to the app below. A circle stays 5 s for minor sounds, 8 s for important ones and 15 s for urgent ones, counted from the last time the sound was heard. If the sound moves, the circle glides along the edge with it. At most four show at once; a circle that would cover another one moves a little towards the middle. Nothing blinks. Circles fade in and out, and with Reduce Motion they only fade and jump instead of gliding. The colour is red for urgent and amber for important. **Minor sounds** (info: a cat, a sound Gemini rates as worth knowing but not acting on) show as a small grey circle (42 pt instead of 64), slightly see-through, with just the name, and closer to the screen edge (6 pt instead of 26 pt), so at the bottom they sit lower and out of the way. Important and urgent sounds stay big and bright. Fire and CO alarms are bigger still (see below). A tiny green dot in the top-right corner shows that HeadsUp is listening (it can be turned off).

## Learning what is usual here

In a bar, an open office or on the underground, people talk all the time; that chatter isn't news. In a library or at
home, one person speaking is. HeadsUp learns which sounds are usual **where you are right now** and stops showing them,
while anything new still shows.

- For every sound the classifier knows, HeadsUp tracks how much of the last couple of minutes it was present and how loud the room was while it was.
- **Usual here** = present at least 25 % of the last ~2 minutes **and** going on just before (most of the 10 s before the last 2.5 s). So after a conversation ends, the next remark counts as new again right away.
- A usual sound still shows when it **stands out**: at least 9 dB louder than it usually is here, for example someone talking right next to you in a bar.
- **A new place:** when the mix of sounds or the background level changes a lot and stays that way for 8 s, HeadsUp learns fast for 30 s, so walking into a café causes one pop-up, not a stream of them. The first 20 s after launch work as before.
- **Never learned away:** alarms (fire, CO, smoke battery, others), sirens, screams, glass, bangs, a crying baby, running water. They also never count as a "new place".
- Usual sounds are not sent to Gemini at all (saves requests). Gemini gets one sentence about the place with each clip ("Usual background here: speech 89 % of the time…"), so it can judge what stands out.
- Without Gemini, ordinary speech used to be ignored always. Now it shows when it is unusual for the place (the library), and is hidden where it is usual (the bar).
- The menu shows what is usual here ("Usual here, not shown: speech") with a **Relearn** button. It can be turned off under Settings › General › Learn which sounds are normal here.

## Fire and CO alarms: the emergency level

Some sounds must never be missed or held up by a network round trip. Smoke and CO alarms beep in rhythms fixed by
standards, so HeadsUp recognises them from the beep timing alone, on the Mac, in a few microseconds per audio frame.

| Rhythm | What it is | What HeadsUp does |
| --- | --- | --- |
| 3 beeps of about 0.5 s, then 1.5 s quiet, repeating (temporal-3, ISO 8201 / NFPA 72) | Fire or smoke alarm | **Emergency** |
| 4 short beeps, then about 5 s quiet (temporal-4, NFPA 720) | Carbon monoxide alarm | **Emergency** |
| The same high beep at a steady rhythm | Many European smoke alarms (EN 14604 doesn't require temporal-3), but also ovens and timers | Gemini decides (without Gemini: "Appliance beeping") |
| One short chirp at a fixed interval of 20–90 s, three times | Smoke alarm battery low | A small info pop-up |

- **How a beep is found:** a tone between 2 and 4.5 kHz that stands at least 18 dB above the rest of that band and 15 dB above its usual level. A pattern counts only when it repeats: **two full groups**, at the same pitch. So a microwave's single "beep beep beep" never counts. Recognition takes about **7–8 s** from the first beep.
- **Emergency look:**
  - a bigger circle (96 pt) with what to do ("Check for smoke or fire. Leave if needed." / "Get to fresh air and leave the room.")
  - a red glow around the whole screen that slowly brightens and dims, once every 2 s (well below the 3-flashes-per-second limit); with Reduce Motion it stays still
  - the menu bar icon becomes a flame
  - it stays while the alarm is heard and for 20 s after
- **Dismiss alarm (2 min)** in the menu hides it. If the alarm is still sounding after two minutes, it comes back.
- **Films and videos:** if the Mac itself is playing audio when the rhythm is heard, HeadsUp shows a smaller "Possible fire alarm" and asks Gemini first. Gemini can confirm it (emergency) or reject it as computer audio (then not asked again for a minute). If Gemini can't be reached, it is shown as an emergency: safety first. When the Mac is not playing audio, the emergency appears right away, without Gemini.
- Gemini alone can never raise an emergency. Its answer options don't include fire/CO or the emergency level, so it can't turn an alarm clock into a fire alarm.

## Gemini: what is sent, when, and what it costs

- **Only for candidates.** Gemini hears a clip only when the on-device classifier hears something from the list (doorbell, knock, alarm, phone, speech, baby, dog, beeps, siren, horn, glass, bang, water), or when a sound is very loud and has no useful label. Silence, typing and music never leave the Mac.
- **What is sent:** the last 3.5 s as 16 kHz mono WAV (about 110 KB, about 110 audio tokens), a prompt, and whether the Mac is playing audio itself (`kAudioDevicePropertyDeviceIsRunningSomewhere`). Gemini uses that last one to ignore sirens or doorbells in videos.
- **What comes back:** a JSON object: `relevant`, `category`, `label` (2–4 words), `urgency`, `distance` (near / in the room / another room / outside), `confidence`, `reason`.
- **Limits:**
  - **One request per moment.** A sound often matches several labels at once (a knock is also "door"; a baby crying first sounds like "a loud sound"). Labels heard while a request is still waiting to be sent join it, and Gemini's single answer covers them all. Labels heard after the clip has gone wait for the answer and ask again only if it didn't cover them.
  - At most one request every 2.5 s, and at most 120 an hour (adjustable).
  - The same kind of sound reuses the last answer for 30 s.
  - After a rate-limit answer (HTTP 429), HeadsUp uses on-device detection only for a minute.
- **Speed:** sirens, alarms, screams, glass and bangs that the classifier is at least 80 % sure of appear immediately. Gemini can take them back about 2 s later. Everything else waits for Gemini.
- **Fallback:** without a key, offline, or if the key is refused, the on-device result is shown. Ordinary speech is then ignored, and only shouting counts.
- **Model:** `gemini-3.5-flash-lite` by default (fast, cheap, stable), changeable in Settings. `gemini-2.5-flash` is not used, because Google is redirecting it on 1 December 2026.
- **The key** lives in the login Keychain (service `de.hackatum.carpilot.mac`). It is sent only in the `x-goog-api-key` header, never in a URL, and never written to the repository.
- **Keys starting with `AQ.`:** new AI Studio keys start with `AQ.`. Some developers report that these get HTTP 401 on the REST endpoint. If **Check** says "Key refused", create a key in a Google Cloud project, or check its API restrictions.

## Direction

The built-in MacBook microphone is **one channel**, and so is an iPhone's Continuity microphone. One microphone can't tell where a sound comes from. HeadsUp supports two ways to get a direction. **Settings › Direction › Direction from: Automatic** uses the microphone array when it hears something clearly, and the iPhones otherwise.

### 1. A microphone array (the hardware way)

Plug in a USB microphone that delivers **several raw channels**, and choose it under **Settings › Direction › Input**.

| Hardware | Setting | What you get |
| --- | --- | --- |
| Seeed **ReSpeaker USB Mic Array v2.0** with its 6-channel firmware | preset "ReSpeaker USB Mic Array" (channels 2–5, radius 32 mm) | all around, 360° |
| Any other circular array (for example miniDSP UMA-8) | Circular, number of mics, radius, first channel, numbering direction | all around |
| A stereo USB mic, or two mics into a 2-channel interface | preset "Stereo mic", set the spacing | left / right only; the arrow also shows its mirror image faintly |

How it works: SRP-PHAT. For each pair of microphones, the cross-spectrum is reduced to pure phase, which keeps only the timing difference. It is averaged over half a second, weighted by how loud the sound is above the background. Then every direction in 2° steps is tried, and the one where all pairs agree wins. Frequencies from 200 Hz to 5 kHz are used.

**Line it up:** put the array on the desk, make a sound straight in front of you (clap, or tap the desk), then press **The last sound came from straight ahead**.

A synthetic test with the ReSpeaker layout found the true direction within 1–2° for noise, and within 9° for a real siren recording (ESC-50) at a signal-to-noise ratio of 3. A real room has echoes, so expect it to be less precise there.

### 2. iPhones as ears (the fallback)

Phones placed around the desk act as extra microphones. The Mac advertises itself as the **hub** of the iPhone app's multi-phone mode (MultipeerConnectivity, service `headsup-ears`), so the iPhone app needs no changes.

1. On each iPhone, open HeadsUp, go to Ears, set the role to **Ear**, and choose its spot. The iPhone app's names map to the desk like this:
   - **Front left** means left of you.
   - **Front right** means right of you.
   - **Rear** means behind you.
2. The Mac's own microphone counts as an ear by the screen.
3. Phones send their loudness about twice a second (numbers only, never audio). A sound is loudest at the phone closest to it, so the loudness-weighted average of the positions points towards it.
4. **Calibrate:** play a steady sound in the middle of the room for 5 s and press **Calibrate**. Microphones differ by a few dB, and this evens them out.

This gives a rough direction (left, right, behind), not degrees. With phones only on the left and right, the Mac can't tell ahead from behind.

## Testing without a microphone

Launch options, for example in the scheme's Arguments or from Terminal:

| Option | What it does |
| --- | --- |
| `--listen-file <path>` | Feeds a recording through the same processing in real time, instead of the microphone. Multi-channel files test the array. |
| `--log` | Prints every alert, every filtered sound and the classifier's top labels |
| `--test-alerts` | Shows four sample pop-ups at launch |
| `--snapshot <png>` | Renders the overlay to a PNG after 4.5 s (screenshots without Screen Recording permission) |
| `--snapshot-delay <s>` | Takes the snapshot later, for example 11 s for an alarm |
| `--no-keychain` | Doesn't read the Gemini key (avoids the Keychain prompt after a rebuild; on-device only) |

The alarm detector also has its own check, which needs no app:

```bash
xcrun swiftc -O -o /tmp/alarm-check Tools/alarm-check/main.swift HeadsUpMac/AlarmPatternDetector.swift && /tmp/alarm-check path/to/ESC-50-master --write-wav /tmp
```

## What was verified

- **Built** with Xcode 26.4 (macOS 14+ target). The iOS and watch targets still build.
- **Recordings (`--listen-file`, ESC-50 clips):**
  - A dog bark produced "Dog barking", on-device.
  - Keyboard typing produced no pop-up.
  - A siren rendered onto a simulated 5-channel ReSpeaker array from 250° produced "Siren · Left", 250°.
- **Overlay:** rendered with `--snapshot`. Each pop-up sat at the right edge spot: behind right (135°) in the bottom-right corner, 250° on the left just below the middle, behind (180°) at the bottom middle, ahead right (40°) near the top right, no direction at the top middle.
- **iPhones as ears:** the real iOS app on the iPhone simulator, set to Ear at "Front left", found the Mac hub, connected, and sent readings, which arrived as "Left of you".

- **Gemini** (`gemini-3.5-flash-lite`, real key, 28 Nov 2026). Answers came back in about 2 s:
  - The key check passed.
  - Dog: relevant, "Dog barking", outside.
  - Siren: relevant, "Civil defense siren", urgent. It was shown immediately on-device on the left, then confirmed by Gemini.
  - Knocking: "Someone knocking". With one request per moment, knock and door now share one request: "Door knocking".
  - Baby: "Baby crying".
  - Alarm clock: "Smoke alarm" and "Phone ringing".
  - Typing: never sent.
  - Live in the room: speech from the Mac's speakers was rejected as "Computer audio".

- **Fire and CO alarms** (synthetic recordings, `Tools/alarm-check`):
  - Recognised: fire alarm (3.15 kHz), fire alarm with sloppy timing, a fire alarm under noise as loud as the tone, a CO alarm (also under noise), steady beeping, and low-battery chirps.
  - Not mistaken for fire or CO: a microwave (once, and every 20 s), a melody in the alarm range, loud noise, a ding-dong doorbell, and two random chirps.
  - **All 2,000 ESC-50 recordings:** none of the 50 categories set off fire or CO. Steady beeping (Gemini decides) showed up for alarm clocks, as expected, and also for clock ticks, crickets, an engine and a pig. A first version of the battery rule (two chirps) fired on wind, clicks and knocks, so it now needs three evenly spaced chirps.
  - In the full app (`--listen-file`): fire alarm → emergency 8 s after the first beep, CO alarm → emergency, microwave → nothing.

- **Learned baseline** (recordings from `Tools/scene-check`, on device, no Gemini):
  - Bar: chatter learned within about 20 s and hidden after that. Shown: knock, someone talking right next to you ("20 dB louder than usual here"), fire alarm (emergency).
  - Library: a quiet voice showed ("not usual here").
  - Walking from quiet into a bar: one "Someone talking" on entering, the new place recognised and learned about 20 s later, a knock still shown after that.
  - Office: a conversation showed, was learned, and a remark 20 s after it ended showed again.
  - Tuning: the first version needed 40 s to notice a new place, and kept the first circle alive the whole time. A steady bar once counted as a "new place" because of label flicker. An office remark after a conversation was hidden at first. All are fixed, and the runs above are the final ones.

**Not verified yet:**
- The learned baseline in real places, and with Gemini's place sentence.
- A real smoke or CO alarm in a room (only synthetic ones).
- The Gemini check of an alarm while the Mac plays audio.
- A real microphone array.
- Direction from real iPhones in a room.
- The live microphone path, which needs the microphone permission.
- The overlay over a full-screen app on a real screen.

## Known limits

- One direction at a time: the microphones point at the loudest sound. With two sounds at once, only the newest circle follows it.
- A stereo mic can't tell ahead from behind.
- The iPhone direction is coarse and needs calibration.
- Gemini adds about 1–2 s for non-urgent sounds and needs internet. Every request costs a little and counts against your quota.
- Sounds from the Mac's speakers can still slip through when HeadsUp can't tell they are media.
- The overlay shows on the screen with the menu bar only.
- Any iPhone in range that is set to Ear can join; there is no pairing code yet.
- "Stands out" compares the whole loudness, not one sound's. A knock during chatter can make the chatter count as louder for a moment.
- An alarm starting can briefly look like a new place (relearning starts). Alarms themselves are never affected.
