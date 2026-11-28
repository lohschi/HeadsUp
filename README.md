# Zubackend

## HeadsUp

Code name in the repo: CarPilot (folders, target, bundle id and Swift types keep that name).

A CarPlay app for deaf and hard-of-hearing drivers, and for older drivers with age-related hearing loss. It listens for important sounds around the car and shows them on a navigation-style map, on the CarPlay screen and on the iPhone:

- Sirens, train horns, screeching tyres, car horns, reversing vehicles, bicycle bells, shouts and crowds pop up as bubbles on the map.
- The louder the sound, the bigger its bubble. An arrow in each bubble shows its direction from the driver's seat.
- The most urgent sound becomes a large alert: what it is, where it is (clock position), whether it is getting closer, and what to do. On CarPlay this is a navigation alert banner; critical sounds stay until they are gone.
- The screen edge facing a sound glows. Critical sounds pulse at 1.5 Hz, below the 3 Hz photosensitivity limit, and all motion stops when Reduce Motion is on.
- For older drivers and anyone who wants a calmer screen: text follows the system text size up to the largest accessibility sizes, and the menu has **Larger bubbles** and **High contrast**. A short first-run intro explains the app in plain language.

`index.html` is the original browser prototype. It runs in any browser, with simulated sounds, a presenter mode for demos, and a live mode that uses three phones as microphones (see [Browser prototype](#browser-prototype) below).

### How it hears

- **Recognition:** Apple's on-device sound classifier (`SoundAnalysis`, `SNClassifierIdentifier.version1`). The label mapping is in `CarPilot/Model/SoundKind.swift`. Plain speech is ignored so passengers and the radio don't trigger alerts. Audio never leaves the phone and is not recorded. (The separate **HeadsUp Sensor** app can additionally ask Google Gemini about every sound around and transcribe speech; it sends audio clips to Google only while a Gemini key is set, and says so on its screen.)
- **Loudness and trend:** the level over the last second compared with the background noise. A sound that gets louder is shown as getting closer.
- **Direction (approximate):** on iPhones that support stereo capture, the left/right level difference gives a rough left or right. One phone cannot tell front from back, so live sounds are drawn in front of the car and marked "direction approx."; without stereo they show as "around you". This assumes the phone is mounted facing the driver. It can be turned off in the menu.
- **Distance** is only shown for demo sounds. Live sounds show loudness instead, because a single microphone cannot measure distance.

### The demo setup

A **sensor box** sits in the middle: a real iPhone 12 as the microphone (the small **HeadsUp Sensor** app in `HeadsUpSensor/`: it says what a sound is) with the **sensor pod** next to it (an ESP32-S3 with three sound sensors on the left, right and behind, see [Hardware/README.md](Hardware/README.md): it says which side the sound comes from). Later the box becomes one small device. It sends only sound names and loudness to the driver's iPhone, here a simulator on **Mac 2** running the actual app with its Apple Watch and the CarPlay screen. **Mac 1** shows a surround view of the sounds. Sounds appear on the iPhone and CarPlay as a light along the screen edge on their side. How to run it: [docs/demo-setup.md](docs/demo-setup.md).

### Demo mode

**Demo drive** replays the prototype's simulated city drive: a train on the right, people on the left, then an ambulance from behind. **Recorded drive** plays a real test drive. Neither has a switch in the app or on CarPlay, as in the real product: they run in the background, set by launch arguments (`-mode demo`, `-mode replay`, `-mode live`) or `Tools/demo/mac2.sh --demo-drive` / `--recorded-drive`, and the app just says "Listening". Single test sounds are under developer tools (long press on the HeadsUp name, then Menu › Sensor box…). The simulator starts in demo mode; a real iPhone starts on the live microphone.

### Project layout

| Folder | What's in it |
| --- | --- |
| `CarPilot/Model` | Sound types, sound events, the alert text |
| `CarPilot/Engine` | `SoundEngine` (shared state and alert choice), `LiveListener` (microphone and classifier), `DemoSimulator`, `LocationTracker` |
| `CarPilot/Map` | The map (MapKit, tilted camera following the car) and the sound overlay drawing |
| `CarPilot/CarPlay` | CarPlay scene: map template, navigation alerts, test list |
| `CarPilot/Phone` | iPhone screen (SwiftUI) |
| `Tools/accuracy` | Measures the classifier's detection rate and false alarms on labelled clips |
| `Pitch` | Pitch script, demo script, jury Q&A, Devpost text, screenshots |

### Run it

**From Xcode (Xcode 26 or 27):**

1. Open `CarPilot.xcodeproj`. The iOS simulator platform must be installed (Xcode > Settings > Components).
2. Pick an iPhone simulator as the run destination (not "Any iOS Device") and press **Run**.
3. Allow the microphone and location prompts on the simulated iPhone.
4. **Features > Location > Freeway Drive** (or City Run) makes the map follow a moving car.
5. CarPlay: in the Simulator app choose **I/O > External Displays > CarPlay**, then tap **HeadsUp** on the CarPlay home screen. Read the next section first: on the current runtimes this does not work.

**From the terminal:**

```bash
xcrun simctl list runtimes                       # which iOS simulators are installed
UDID=$(xcrun simctl create "HeadsUp iPhone" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
xcrun simctl boot $UDID && open -a Simulator
xcodebuild -project CarPilot.xcodeproj -scheme CarPilot -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/dd build
xcrun simctl install $UDID build/dd/Build/Products/Debug-iphonesimulator/CarPilot.app
xcrun simctl privacy $UDID grant microphone de.hackatum.carpilot
xcrun simctl privacy $UDID grant location de.hackatum.carpilot
xcrun simctl launch $UDID de.hackatum.carpilot
```

The iPhone app works on every runtime we tried (iOS 26.4, 27.0, 27.2), portrait and landscape, light and dark.

### CarPlay in the simulator: what works where

Tested on a Mac with Xcode 27.2 (November 2026) and on a Mac with Xcode 26.6:

| Simulator runtime | CarPlay window opens | HeadsUp on the CarPlay home screen | Opening HeadsUp |
| --- | --- | --- | --- |
| iOS 26.4 (Xcode 27.2) | yes | yes | Apple's CarPlay host crashes, back to the home screen |
| iOS 26.5 (Xcode 26.6) | yes | yes | same crash |
| iOS 27.0 beta and 27.2 (Xcode 27.2) | no: the device starts a CarPlay session, but Simulator never shows the window | – | – |
| iOS 18.x | not tested: Xcode 27.2 no longer offers iOS 18 simulators for download | | |

**The iOS 26 crash** is in Apple's code, not ours. The CarPlay host process (`CarPlayTemplateUIHost`) throws `-[CPSTemplateInstance vehicleSupportsDestinationSharing]: unrecognized selector` from `-[CPSMapTemplateViewController _updateShareButtonVisibility]`, called from that view controller's `viewDidLoad`. It happens before any of the app's template settings are read, and an empty `CPMapTemplate` crashes the same way, so there is no code-level workaround for a navigation app. Crash reports: `~/Library/Logs/DiagnosticReports/CarPlayTemplateUIHost-*.ips`. Check with:

```bash
xcrun simctl spawn booted log show --last 5m --style compact --predicate 'eventMessage CONTAINS "unrecognized selector"'
```

**What we checked on our side:** the CarPlay entitlement ends up in the simulator build (`CarPilot.app-Simulated.xcent` contains `com.apple.developer.carplay-maps`), the scene manifest points at `CarPlaySceneDelegate`, and HeadsUp appears on the CarPlay home screen. The app itself does not crash.

**For the demo:** use the iPhone app in landscape. It shows the same map, bubbles, edge glow and big alert side by side. CarPlay can be shown on an older Xcode with an iOS 18 simulator, or in a car once Apple grants the CarPlay entitlement.

### CarPlay entitlement

CarPlay only shows apps that have a CarPlay entitlement. CarPilot uses the navigation entitlement (`com.apple.developer.carplay-maps`) because it is the only category that may draw its own map. The entitlement in `CarPilot/CarPilot.entitlements` works in the simulator. To install on a real iPhone, Apple must first grant it to your team ([request it here](https://developer.apple.com/contact/carplay/)); until then, remove the entitlement for device builds (the iPhone screen still works, CarPlay will not appear).

### Browser prototype

Open `index.html` in a browser. Sounds are simulated; the **Demo** button triggers single sounds or replays the scene.

#### Presenter mode (for live demos)

Open `index.html#presenter`, or press `P` (or use **Demo → Presenter mode**). Random sounds stop and the car drives slower, so each moment is easy to follow. Click the page once so it receives key presses.

| Key | What happens |
| --- | --- |
| `A` | Play the full story (about one minute): train, cyclist, ambulance, horn, shouting, all clear |
| `1` | Ambulance coming up from behind and passing |
| `2` | Train horn at the level crossing ahead |
| `3` | Cyclist's bell in the blind spot |
| `4` | Car horn from the left lane |
| `5` | People shouting near the crossing |
| `0` | Clear all sounds |
| `C` | Show or hide the captions |
| `P` | Leave presenter mode |

#### Live with three phones (real sounds, real direction)

Three phones become the car's ears: front left, front right and rear, for example held at the open windows. Each one measures how loud it is (300 Hz to 5 kHz) and runs Google's YAMNet sound model (MediaPipe, on the phone) to name what it hears. It sends only those numbers to the CarPilot screen, never the audio. The loudest phone gives the direction, including front versus back. How far the sound is above the phone's quiet level gives the distance, and the model gives the name.

1. Open `index.html#live` on the laptop (or press `L`, or **Demo → Live with phones**). It shows a 4-letter code and three QR codes.
2. Scan one QR code with each phone: **Front left**, **Front right**, **Rear**. Alternatively open `mic.html` and type the code. Tap **Start listening** and allow the microphone.
3. Stay quiet for about 10 seconds so each phone learns its quiet level. When all three are connected, the pairing panel shrinks to a status strip. Click it or press `Q` to bring the codes back.

Things to know:

- The pages must be served over HTTPS (for example GitHub Pages), otherwise phones block the microphone. Every device needs internet. Mobile data is fine; the phones connect through PeerJS (WebRTC).
- Each phone also records its audio as a backup. **Stop and save recording** downloads it.
- Keep each phone's page open with the screen on. Turn the radio off and keep talking in the car to a minimum.
- Wind at open windows drowns everything out at speed. Drive slowly and cover the microphone with a sock or foam.
- Test first while parked: walk around the car with a Bluetooth speaker playing a siren video.
- Desk test without microphones: `mic.html?room=CODE&role=left&test=siren&gain=1`. Also try `test=horn` and `test=bell`, and use `gain` to make one phone louder than the others.

### Not done yet

- Testing in a real car: how well the classifier works through the cabin, with engine and road noise, and whether the stereo direction is useful.
- CarPlay dashboard and instrument-cluster views.
