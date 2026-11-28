# HeadsUp: Devpost

## Elevator pitch (≤ 200 characters)

> HeadsUp shows deaf, hard-of-hearing and older drivers the sounds they can't hear (sirens, horns, trains), where they are and what to do, on iPhone and CarPlay.

(159 characters)

## About the project

Legend: ✅ built and working · 🧪 built but not yet tested where it matters · 🔜 planned

### Inspiration

A siren is designed so that every driver notices it. But not every driver can hear one. Deaf and hard-of-hearing people drive, and so do millions of older people whose hearing is fading. According to the WHO, more than a quarter of people over 60 have disabling hearing loss ([WHO fact sheet, 3 March 2026](https://www.who.int/news-room/fact-sheets/detail/deafness-and-hearing-loss)). For many of them, especially in rural areas, driving means staying independent. We wanted the car to show them what it hears.

### What it does

- ✅ Listens through the iPhone's microphone and recognises sirens, train horns, screeching tyres, car horns, reversing vehicles, bicycle bells, shouts and crowds. Plain speech is ignored.
- ✅ Shows each sound as a bubble on a tilted map that follows the car, with a glow on the screen edge facing the sound.
- ✅ One big alert at a time: what it is, where (clock position), whether it's getting louder or closer, and what to do.
- ✅ Rough left/right direction from the iPhone's stereo microphones, clearly marked "approx.".
- ✅ Demo mode with a simulated city drive, so it can be shown without a real siren.
- ✅ Readability for older drivers: Dynamic Type up to the largest accessibility sizes, Larger bubbles, High contrast, big tap targets, and a plain-language first-run intro that a family member can go through with them.
- 🧪 CarPlay navigation app: the sound map as the CarPlay map, the most urgent sound as a CarPlay navigation alert, and Live/Demo and Test buttons. It's built and appears on the CarPlay home screen, but Apple's current simulators can't display map templates, and real cars need Apple's CarPlay entitlement.
- ✅ Browser prototype with a live mode using three phones as the car's ears (front left, front right, rear) for real direction including behind.
- 🔜 Several iPhones in the app working together for front/back direction (in progress on the team).
- 🔜 Apple Watch haptics for critical sounds (in progress on the team).

### How we built it

- Swift and SwiftUI on iOS 17+, with the CarPlay framework (`CPMapTemplate`, `CPNavigationAlert`).
- Apple's SoundAnalysis framework with the built-in classifier (`SNClassifierIdentifier.version1`, over 300 sound labels), mapped to our sound types with per-sound confidence thresholds.
- Loudness and its trend from the audio level against the background noise; left/right from the stereo channels.
- MapKit with a tilted camera that follows the car, and our own Core Graphics overlay for bubbles, ripples and edge glow.
- A command-line accuracy tool (`Tools/accuracy`) that runs the same classifier and thresholds on labelled clips.
- The browser prototype uses Google's YAMNet via MediaPipe on each phone, with PeerJS to connect the phones.

### Challenges we ran into

- **CarPlay in the simulator.** On iOS 26.4 and 26.5, Apple's CarPlay host crashes on any navigation map template, even an empty one. On iOS 27 the CarPlay window doesn't appear at all. We traced the crash to Apple's own code and documented it, and we fall back to the iPhone in landscape for demos.
- **Honest direction.** One phone can't tell front from back, and it can't measure distance. We chose to show "approx." and loudness instead of fake precision.
- **Calm, not alarming.** Making critical sounds stand out without flashing faster than 3 Hz, and without relying on colour alone.

### Accomplishments that we're proud of

- A working iPhone app that recognises real sounds on the device and turns them into a clear "what, where, what to do" alert.
- Designing for older drivers from the start, not as an afterthought.
- Keeping everything private: no recording, no upload, no account.

### What we learned

- Apple's on-device classifier is good enough to build on, but thresholds per sound matter a lot.
- Accessibility features like Dynamic Type quickly show which layouts are fragile.
- CarPlay development needs Apple's entitlement and a working simulator. Plan for both early.

### What's next for HeadsUp

- 🔜 Test in real cars with deaf, hard-of-hearing and older drivers, and measure accuracy with cabin noise using our accuracy tool.
- 🔜 Multiple phones (or a small microphone array) for real front/back direction.
- 🔜 Apple Watch haptics.
- 🔜 Apply for the CarPlay navigation entitlement and test in a car.
- 🔜 CarPlay dashboard and instrument cluster views.
