# Accuracy check

Measures how well Apple's on-device sound classifier, with HeadsUp's label mapping and thresholds, recognises the sounds we care about, and how often everyday background sound causes a false alarm.

```bash
swift Tools/accuracy/accuracy.swift --check-labels           # every mapped label exists in the classifier?
swift Tools/accuracy/accuracy.swift <clips-folder> --out Tools/accuracy/report.md
```

`<clips-folder>` has one subfolder per expected sound (`siren`, `train`, `screech`, `horn`, `reversing`, `bike`, `shout`, `people`) and a `background` folder (traffic, speech, music, rain, …). The output is Markdown: detection rate per sound, false alarms on background clips, and a confusion table.

The label mapping and thresholds are copied from `CarPilot/Model/SoundKind.swift`; keep them in sync. A clip counts as detected when at least one 1-second window (50% overlap) fires, the same rule the app uses before it shows a bubble.

**Limits:** this runs on clean recordings on a Mac. In a car the iPhone microphone also hears engine, road and wind noise, so real-world rates will be lower. Report numbers together with how many clips they are based on.

## Data

- **Our own recordings** (best for the pitch): record with an iPhone in a parked and a moving car, sort into the folders above.
- **ESC-50** (public, 40 clips per class, includes siren, car horn and train): download it from GitHub, check its licence, then run
  `python3 Tools/accuracy/prepare_esc50.py <ESC-50-master> <clips-folder>`.

## Checked so far

- 28 November 2026: `--check-labels` reports that all 30 labels in the mapping exist in `SNClassifierIdentifier.version1` (303 labels in total).
- No accuracy numbers yet: no labelled dataset has been run.
