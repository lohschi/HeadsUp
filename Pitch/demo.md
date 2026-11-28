# HeadsUp: demo script

The live demo happens between 0:30 and 1:30 of the pitch (see `pitch.md`). Two people: **Presenter** (talks) and **Operator** (laptop and speaker).

## What runs where

CarPlay can't be shown on our Mac's simulator: iOS 26 simulators crash Apple's CarPlay host, and iOS 27 simulators don't show the CarPlay window (details in the README). So the main demo is the **iPhone app in landscape**, which shows the same map, bubbles, edge glow and big alert as the CarPlay screen.

| Option | What the jury sees | When to use it |
| --- | --- | --- |
| A. Real iPhone, **Live** mode | The real classifier hearing a real sound from a speaker | Main demo, if the room is quiet enough |
| B. iPhone or simulator, **Demo** mode | The simulated drive: train, people, ambulance | If live detection fails or the room is noisy |
| C. Browser prototype in presenter mode (`index.html#presenter`) | Same story on the laptop, controlled with keys | If the iPhone fails completely |
| D. Pre-recorded screen video | Everything, no risk | Last resort |

### The two-Mac setup (iPhone → Macs)

With the sensor pod and two Macs, the real iPhone's result is shown live on every screen at once. Step by step, with restarts and fallbacks: [`docs/demo-setup.md`](../docs/demo-setup.md).

| Screen | What the jury sees |
| --- | --- |
| Real iPhone 12 + pod, Live | The classifier names the sound, the pod gives its direction |
| Mac 1, surround view (`Tools/demo/mac1.sh`) | The setup from above: each sound in its direction, the pod's live levels, a trail of the last 10 s |
| Mac 2 (`Tools/demo/mac2.sh`) | The same sound at once on a mirror iPhone, the CarPlay screen (preview frame, real CarPlay map code) and the Apple Watch |

All screens follow the iPhone within half a second (measured 2–3 ms between simulators, plus up to 0.1 s between snapshots). If the iPhone's live detection fails, restart Mac 2 with `Tools/demo/mac2.sh --no-build --demo-drive` (or `--recorded-drive`): the Macs keep mirroring it. Without the iPhone, `Tools/demo/mac2.sh --source-sim` and `Tools/demo/mac1.sh --fake-scene` keep both Macs running.

## Setup (before the pitch)

- **iPhone** in a dashboard-style holder on the table, in landscape, facing the jury. Mirror it to the projector (cable or AirPlay), or film it with a document camera.
- In the app, open **Menu**: Source is **Live microphone**, "Guess direction with iPhone mics" is on, and Larger bubbles is on (it reads better on a projector).
- Turn on **Do Not Disturb** and lock rotation in landscape. Set brightness to maximum.
- **Bluetooth speaker** about 1.5 m from the phone. For the siren, put it **behind** the phone's back left. For the train, put it ahead on the right.
- **Laptop** (Operator) with the sound files in a playlist, volume set beforehand.
- **Sound files**: a siren (ambulance passing, 10–15 s) and a train horn (5 s). Use clips we recorded or have the rights to, and write down where each one came from. Test the exact files with the exact speaker in the room. Some clips the classifier recognises much better than others.
- Video fallback: record option B on the simulator with `xcrun simctl io <UDID> recordVideo demo.mp4`, about 60 s, and keep it open in a second window.
- Test run in the room: the siren must show as SIREN within about 2 s. If it doesn't, use option B.

## Script

| Time | Presenter says | Operator does | Screen shows |
| --- | --- | --- | --- |
| 0:30 | "This is HeadsUp. It listens through the iPhone's microphone." | Nothing | Map, "All clear" |
| 0:38 | "Let's add an ambulance behind us." | Plays the siren behind the phone, rising volume | SIREN bubble, red/blue, edge glow; alert "Make way: pull over to the right" |
| 0:55 | "It tells you what it is, roughly where, whether it's getting louder, and what to do." | Lowers the volume gradually | Trend changes to "getting quieter" |
| 1:05 | "Now a train horn." | Plays the train horn from the front right | TRAIN HORN, "Watch for the level crossing" |
| 1:15 | "For older drivers: bigger bubbles, high contrast, the largest text." | Shows the `iphone-largest-text.png` screenshot on the slide | Large-text screenshot |
| 1:30 | Moves on to "How it works" | Stops audio | |

In Live mode, distances aren't shown (one microphone can't measure them), and the direction is labelled "approx.". Say "roughly", never "exactly".

## If something fails

- **No detection within 3 s:** say "the room is noisy, so here's the drive we recorded." Run `Tools/demo/mac2.sh --no-build --demo-drive` on Mac 2.
- **App crashes or the phone dies:** the Operator switches the projector to the laptop and opens `index.html#presenter`, presses `A` (full story) or `1` (ambulance) and `2` (train).
- **Projector or mirroring fails:** play the video from the laptop.
- **Someone asks about CarPlay:** point at the CarPlay preview on Mac 2 and say honestly that it is the real CarPlay map code in a preview frame: the CarPlay screen is built, but Apple's current simulators can't display map apps, and real cars need Apple's entitlement.
- **A Mac loses the iPhone:** `Tools/demo/mac1.sh --no-build` or `Tools/demo/mac2.sh --no-build` restarts it; it reconnects by itself within a few seconds.
