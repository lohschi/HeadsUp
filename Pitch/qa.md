# HeadsUp: likely jury questions

Short answers first; details only if they ask more.

**"Doesn't iOS Sound Recognition already do this?"**
It only notifies: a banner that says "siren". HeadsUp shows *where* the sound is (clock position, and a glow on that side of the screen), *whether it's getting louder*, and *what to do* ("make way: pull over to the right"). It does this in a driving-safe view that is built for CarPlay. It also ignores plain speech, so passengers and the radio don't set it off.

**"How accurate is it?"**
Honest answer: we haven't measured it in a car yet. We use Apple's on-device classifier with our own confidence thresholds per sound, and we built a tool (`Tools/accuracy`) that measures detection rate and false alarms on labelled clips. We checked that every one of the 30 classifier labels we map to actually exists in Apple's model. The next step is recordings from inside real cars. *(If we've run the tool before the pitch, quote the numbers with the number of clips: "On N clips…")*

**"How do you know the direction with one phone?"**
Roughly. iPhones with stereo microphones give a left/right difference, and we show it as "approx.". One phone can't tell front from back, so in Live mode we don't pretend it can. Our browser prototype uses three phones (front left, front right, rear) for real direction including behind, and bringing that into the app is next.

**"Why CarPlay?"**
Because that's where the driver already looks. A navigation app on CarPlay may draw its own map, so we can put the sounds exactly where they are, and CarPlay alerts are designed to be glanceable. The iPhone app works without CarPlay too, for cars that don't have it.

**"Does CarPlay actually work?"**
The CarPlay screen is built (map template, sound alerts, Live/Demo and Test buttons). Apple's current simulators can't display navigation map templates: on iOS 26 Apple's CarPlay host crashes, and iOS 27 doesn't show the CarPlay window. A real car needs Apple to grant the CarPlay navigation entitlement, which we'd apply for.

**"Privacy?"**
Audio is analysed on the phone and never recorded, stored or uploaded. There's no account and no server. Location is only used to draw the map around you.

**"Isn't it distracting?"**
It's built to be glanced at, not read. There's one big alert at a time, and the most urgent sound wins. Every alert has colour plus an icon plus text. Critical sounds pulse at 1.5 Hz, below the 3 Hz photosensitivity limit, and all motion stops when Reduce Motion is on. Warnings disappear on their own, and the driver can dismiss a sound with one tap.

**"How is this different for older users?"**
Age-related hearing loss comes on slowly, and many people don't think of themselves as hard of hearing. So HeadsUp supports the largest system text sizes, has Larger bubbles and High contrast settings, has big tap targets, and starts with a three-screen intro in plain language. It also says that a family member can set it up.

**"What does it cost?"**
Nothing extra. It runs on an iPhone people already own, with no extra hardware.

**"What if it misses a siren?"**
HeadsUp is an extra pair of ears, not a replacement for looking. Drivers still check their mirrors, as they do today. We set lower thresholds for critical sounds so that they show earlier, and accept a few more false alarms for them.

**"Business model?"**
For a hackathon, free. Later options are partnerships with deaf associations, driving schools and insurers, or carmakers building it into their own systems.
