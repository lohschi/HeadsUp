#!/usr/bin/env python3
"""Sort the ESC-50 dataset into the folder layout accuracy.swift expects, using symlinks (nothing is copied).

Usage:
    python3 Tools/accuracy/prepare_esc50.py <path-to-ESC-50-master> <output-folder>

ESC-50: https://github.com/karolpiczak/ESC-50 (2000 five-second clips, 50 classes, 40 clips each).
Check its licence before using it in public material.

Only classes that match a HeadsUp sound or make sense as road/cabin background are used.
Note: ESC-50's "train" class is general train noise, not only horns, so the train row understates
how well train horns are detected.
"""
import csv
import os
import sys

TO_KIND = {
    "siren": "siren",
    "car_horn": "horn",
    "train": "train",
}
# Sounds a driver hears that should NOT trigger an alert.
BACKGROUND = {
    "engine", "rain", "wind", "thunderstorm", "footsteps", "airplane", "helicopter",
    "clock_tick", "keyboard_typing", "coughing", "laughing", "door_wood_knock",
}


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, out = sys.argv[1], sys.argv[2]
    meta = os.path.join(src, "meta", "esc50.csv")
    audio = os.path.join(src, "audio")
    if not os.path.isfile(meta):
        sys.exit(f"Not found: {meta}")
    counts: dict[str, int] = {}
    with open(meta, newline="") as f:
        for row in csv.DictReader(f):
            cat = row["category"]
            group = TO_KIND.get(cat) or ("background" if cat in BACKGROUND else None)
            if group is None:
                continue
            os.makedirs(os.path.join(out, group), exist_ok=True)
            link = os.path.join(out, group, f"{cat}__{row['filename']}")
            if not os.path.exists(link):
                os.symlink(os.path.abspath(os.path.join(audio, row["filename"])), link)
            counts[group] = counts.get(group, 0) + 1
    for g, n in sorted(counts.items()):
        print(f"{g}: {n} clips")


if __name__ == "__main__":
    main()
