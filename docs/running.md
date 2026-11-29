# Running HeadsUp: simulators, CarPlay and the browser prototype

Moved here from the old README. The demo runbook with both Macs and the sensor box is [demo-setup.md](demo-setup.md).

## Run it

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

## CarPlay in the simulator: what works where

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

**For the demo:** Mac 2 shows the CarPlay screen with the **CarPlay preview** (`-carplayPreview`, an 800×480 frame on a plain iPhone simulator, started by `Tools/demo/mac2.sh`). Since this table was written, an iOS 18 simulator ("HeadsUp iOS18") has shown the real CarPlay screen; `Tools/demo/record-drive.sh` records the demo video from it. In a car, CarPlay needs Apple's entitlement first.

## CarPlay entitlement

CarPlay only shows apps that have a CarPlay entitlement. CarPilot uses the navigation entitlement (`com.apple.developer.carplay-maps`) because it is the only category that may draw its own map. The entitlement in `CarPilot/CarPilot.entitlements` works in the simulator. To install on a real iPhone, Apple must first grant it to your team ([request it here](https://developer.apple.com/contact/carplay/)); until then, remove the entitlement for device builds (the iPhone screen still works, CarPlay will not appear).

## Browser prototype

Open `index.html` in a browser. Sounds are simulated; the **Demo** button triggers single sounds or replays the scene.

### Presenter mode (for live demos)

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

### Live with three phones (real sounds, real direction)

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
