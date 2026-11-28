# HeadsUp: 3-minute pitch

Timings are a guide; about 130 spoken words per minute. **[Brackets]** are stage directions.

---

## 0:00 – 0:30 · The problem

Imagine you're driving. Behind you, an ambulance has its siren on. Everyone else pulls over. You don't, because you can't hear it.

For deaf drivers and hard-of-hearing drivers, that happens every day. It also happens to a group that's much bigger and rarely talked about: older drivers whose hearing is slowly going. According to the WHO, more than a quarter of people over 60 have disabling hearing loss. Many of them still drive, often because they live where there's no other way to get around.

Their cars are silent to them. Sirens, train horns at a level crossing, a horn from the next lane, a cyclist's bell in the blind spot.

## 0:30 – 1:30 · Live demo

**[Switch to the iPhone in landscape on the dashboard mount. See demo.md.]**

This is HeadsUp. It listens through the iPhone's microphone and shows the sounds that matter on a map around your car.

**[Play the siren clip from behind.]**

There it is: a siren, behind us at about 7 o'clock, getting closer. The screen edge facing it glows. And there's one big instruction: make way, pull over to the right.

**[Siren passes, then the train horn.]**

Now a train horn ahead on the right. It's a different colour, a different icon and different text, so you never have to rely on colour alone.

**[Show the menu: Larger bubbles, High contrast; show the large-text screenshot.]**

For older drivers there are bigger bubbles, high contrast, and support for the largest system text sizes.

## 1:30 – 2:05 · How it works

HeadsUp uses Apple's on-device sound classifier, which already knows hundreds of sounds. We picked out the ones that matter on the road and set a confidence threshold for each: lower for critical sounds like sirens, higher for the rest. Plain speech is ignored, so passengers and the radio don't set it off.

How loud a sound is, and whether it's getting louder, tells us if it's coming closer. Phones with stereo microphones give a rough left or right, and we label it as approximate on screen. We never claim more precision than the microphone gives us.

Everything runs on the phone. Nothing is recorded, and nothing leaves the device.

The same view is built for CarPlay as a navigation app, with the most urgent sound shown as a CarPlay alert.

## 2:05 – 2:40 · Why it matters

The WHO says 430 million people need rehabilitation for disabling hearing loss today, and projects that by 2050 nearly 2.5 billion people will have some degree of hearing loss.

HeadsUp helps them keep their independence. For an older driver in the countryside, keeping the licence can mean keeping the doctor's appointments, the shopping and the visits to the grandchildren.

It also makes the road safer for everyone else: the ambulance gets through faster, and the cyclist gets seen. It costs almost nothing, because it runs on a phone people already own. And families get peace of mind. A son or daughter can set it up in a minute, and the intro is written in plain language.

## 2:40 – 3:00 · What's next

Next, we want to test it in real cars with deaf and older drivers, and measure accuracy with cabin noise. We also want to use several phones for real front-and-back direction, add a watch that taps your wrist, and get Apple's CarPlay entitlement so it runs on the car's own screen.

HeadsUp. Because every driver deserves a heads-up.

---

**Sources.** WHO fact sheet "Deafness and hearing loss", 3 March 2026, https://www.who.int/news-room/fact-sheets/detail/deafness-and-hearing-loss. It says: over 5% of the world's population, or 430 million people, require rehabilitation for disabling hearing loss; nearly 2.5 billion people are projected to have some degree of hearing loss by 2050; among people older than 60, over 25% are affected by disabling hearing loss; unaddressed hearing loss costs almost US$ 1 trillion a year.

**Don't say:** any accuracy percentage we haven't measured (see `Tools/accuracy/README.md`), "exact distance" for live sounds, or "works in any car today". CarPlay needs Apple's entitlement first.
