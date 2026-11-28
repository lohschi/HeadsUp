# Zubackend

## CarPilot

A CarPlay app for deaf and hard-of-hearing drivers. It listens for important sounds around the car and shows them on a navigation-style map, on the CarPlay screen and on the iPhone:

- Sirens, train horns, screeching tyres, car horns, reversing vehicles, bicycle bells, shouts and crowds pop up as bubbles on the map.
- The louder the sound, the bigger its bubble. An arrow in each bubble shows its direction from the driver's seat.
- The most urgent sound becomes a large alert: what it is, where it is (clock position), whether it is getting closer, and what to do. On CarPlay this is a navigation alert banner; critical sounds stay until they are gone.
- The screen edge facing a sound glows. Critical sounds pulse at 1.5 Hz, below the 3 Hz photosensitivity limit, and all motion stops when Reduce Motion is on.

`index.html` is the original browser prototype with simulated sounds.

### How it hears

- **Recognition:** Apple's on-device sound classifier (`SoundAnalysis`, `SNClassifierIdentifier.version1`). The label mapping is in `CarPilot/Model/SoundKind.swift`. Plain speech is ignored so passengers and the radio don't trigger alerts. Audio never leaves the phone and is not recorded.
- **Loudness and trend:** the level over the last second compared with the background noise. A sound that gets louder is shown as getting closer.
- **Direction (approximate):** on iPhones that support stereo capture, the left/right level difference gives a rough left or right. One phone cannot tell front from back, so live sounds are drawn in front of the car and marked "direction approx."; without stereo they show as "around you". This assumes the phone is mounted facing the driver. It can be turned off in the menu.
- **Distance** is only shown for demo sounds. Live sounds show loudness instead, because a single microphone cannot measure distance.

### Demo mode

**Demo drive** replays the prototype's simulated city drive: a train on the right, people on the left, then an ambulance from behind. Single sounds can be triggered from the iPhone menu or from **Test** on the CarPlay screen, in either mode. The simulator starts in demo mode; a real iPhone starts on the live microphone.

### Project layout

| Folder | What's in it |
| --- | --- |
| `CarPilot/Model` | Sound types, sound events, the alert text |
| `CarPilot/Engine` | `SoundEngine` (shared state and alert choice), `LiveListener` (microphone and classifier), `DemoSimulator`, `LocationTracker` |
| `CarPilot/Map` | The map (MapKit, tilted camera following the car) and the sound overlay drawing |
| `CarPilot/CarPlay` | CarPlay scene: map template, navigation alerts, test list |
| `CarPilot/Phone` | iPhone screen (SwiftUI) |

### Run it

1. Open `CarPilot.xcodeproj` in Xcode 26 or later (iOS 17+ deployment target). The iOS platform must be installed (Xcode > Settings > Components).
2. Run on an iPhone simulator. To see CarPlay: in the Simulator menu choose **I/O > External Displays > CarPlay**.
3. In the simulator, use **Features > Location > Freeway Drive** to make the map follow a moving car.

### Known simulator bug (iOS 26.5)

In the iOS 26.5 simulator, Apple's CarPlay host process (`CarPlayTemplateUIHost`) crashes as soon as any app shows a navigation map template: `-[CPSTemplateInstance vehicleSupportsDestinationSharing]: unrecognized selector`. CarPilot appears on the CarPlay home screen, but opening it drops back to the home screen. An empty `CPMapTemplate` crashes the same way, so this is not caused by CarPilot. Test the CarPlay screen on an older simulator runtime (for example iOS 18) or in a real car.

### CarPlay entitlement

CarPlay only shows apps that have a CarPlay entitlement. CarPilot uses the navigation entitlement (`com.apple.developer.carplay-maps`) because it is the only category that may draw its own map. The entitlement in `CarPilot/CarPilot.entitlements` works in the simulator. To install on a real iPhone, Apple must first grant it to your team ([request it here](https://developer.apple.com/contact/carplay/)); until then, remove the entitlement for device builds (the iPhone screen still works, CarPlay will not appear).

### Not done yet

- Testing in a real car: how well the classifier works through the cabin, with engine and road noise, and whether the stereo direction is useful.
- CarPlay dashboard and instrument-cluster views.
