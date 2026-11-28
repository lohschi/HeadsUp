#!/usr/bin/env python3
"""
Richtung ueber LAUTSTAERKE statt Laufzeit: welcher Sensor hoert ein Geraeusch am lautesten?
Funktioniert auch bei Dauergeraeuschen (Sirene), braucht keine exakten Zeiten.

Wertet eine vorhandene Aufnahme von record.py aus (raw.npz):

  python3 lautstaerke_richtung.py aufnahmen/<ordner>/raw.npz
  python3 lautstaerke_richtung.py aufnahmen/<ordner>/raw.npz --erwartet vorne,rechts,hinten,links
  python3 lautstaerke_richtung.py aufnahmen/<ordner>/raw.npz --layout t   # Aufbau erzwingen

Testablauf (Aufnahme mit: python3 record.py --minutes 1.5):
  10 s still, dann je 5 s Geraeusch (z.B. Sirenen-Video auf dem Handy, ca. 1-2 m entfernt)
  von VORNE, 5 s still, RECHTS, 5 s still, HINTEN, 5 s still, LINKS, 5 s still.
  Mit --erwartet vergleicht das Skript seine Richtungen mit dieser Reihenfolge.

Ausgabe: jedes laute Stueck mit Zeit, Pegel pro Sensor, geschaetzter Richtung,
plus richtung.csv mit den Werten alle 0.1 s.
"""

import argparse
import csv
import json
import math
import os

import numpy as np

import record as rec
from record import SECTORS, sector

WINDOW_S = 0.2         # Mittelungsfenster
STEP_S = 0.1           # Schrittweite
LOUD_FACTOR = 3.0      # laut = Pegel > LOUD_FACTOR * Ruhepegel
MIN_SEGMENT_S = 0.5    # kuerzere laute Stuecke ignorieren
MERGE_GAP_S = 0.4      # Luecken kuerzer als das zusammenfassen


def levels(raw, fs):
    """Pegel (RMS um den Ruhewert) pro Sensor in gleitenden Fenstern."""
    x = raw.astype(np.float64)
    x -= np.median(x, axis=0)
    win, step = int(WINDOW_S * fs), int(STEP_S * fs)
    sq = np.vstack([np.zeros((1, 3)), np.cumsum(x ** 2, axis=0)])
    starts = np.arange(0, len(x) - win, step)
    rms = np.sqrt((sq[starts + win] - sq[starts]) / win)
    t = (starts + win / 2) / fs
    return t, rms


def direction(lv):
    """Lautstaerke-gewichteter Vektor aus den Sensor-Richtungen -> Winkel (0 = vorne, 90 = rechts)."""
    pos = rec.MIC_POS_CM
    unit = pos / np.linalg.norm(pos, axis=1, keepdims=True)
    w = lv - lv.mean()          # nur die UNTERSCHIEDE zaehlen
    v = (w[:, None] * unit).sum(axis=0)
    ang = math.degrees(math.atan2(v[0], v[1])) % 360.0
    contrast = (lv.max() - lv.min()) / max(lv.mean(), 1e-9)
    return ang, contrast


def segments(mask, t):
    segs, start = [], None
    for i, m in enumerate(mask):
        if m and start is None:
            start = i
        if not m and start is not None:
            segs.append([start, i - 1])
            start = None
    if start is not None:
        segs.append([start, len(mask) - 1])
    merged = []
    for s in segs:
        if merged and t[s[0]] - t[merged[-1][1]] < MERGE_GAP_S:
            merged[-1][1] = s[1]
        else:
            merged.append(s)
    return [s for s in merged if t[s[1]] - t[s[0]] + STEP_S >= MIN_SEGMENT_S]


def main():
    ap = argparse.ArgumentParser(description="Richtung ueber Lautstaerke-Vergleich")
    ap.add_argument("raw_npz")
    ap.add_argument("--erwartet", help="erwartete Richtungen der lauten Stuecke, z.B. vorne,rechts,hinten,links")
    ap.add_argument("--ohne-abgleich", action="store_true",
                    help="Sensoren NICHT auf gleiche Empfindlichkeit abgleichen")
    ap.add_argument("--layout", choices=sorted(rec.LAYOUTS),
                    help="Sensor-Aufbau (Standard: der in der Aufnahme gespeicherte, bei alten Aufnahmen t)")
    args = ap.parse_args()

    d = np.load(args.raw_npz, allow_pickle=False)
    raw, t_us = d["raw"], d["t_us"]
    meta = json.loads(str(d["meta"])) if "meta" in d else {}
    rec.set_layout(rec.layout_for(meta, args.layout))
    fs = (len(t_us) - 1) / (t_us[-1] / 1e6)
    t, rms = levels(raw, fs)

    quiet = np.percentile(rms, 20, axis=0)
    total = rms.sum(axis=1)
    loud = total > LOUD_FACTOR * quiet.sum()
    segs = segments(loud, t)

    # Empfindlichkeits-Abgleich: jeder Sensor im Mittel ueber alle lauten Stuecke gleich laut.
    # Sinnvoll, wenn der Test aus allen Richtungen gleich viel Geraeusch hatte.
    gain = np.ones(3)
    if segs and not args.ohne_abgleich:
        idx = np.concatenate([np.arange(a, b + 1) for a, b in segs])
        med = np.median(rms[idx], axis=0)
        gain = med.mean() / np.maximum(med, 1e-9)
    norm = rms * gain

    print(f"{len(t) * STEP_S:.0f} s ausgewertet, {fs:.0f} Hz, Fenster {WINDOW_S * 1000:.0f} ms")
    print(f"Aufbau '{rec.LAYOUT}': " + ", ".join(rec.label(c) for c in range(3)))
    print(f"Ruhepegel S1/S2/S3: {quiet[0]:.1f} / {quiet[1]:.1f} / {quiet[2]:.1f}")
    print(f"Abgleich-Faktoren S1/S2/S3: {gain[0]:.2f} / {gain[1]:.2f} / {gain[2]:.2f}"
          + ("  (aus)" if args.ohne_abgleich else ""))
    print(f"\n{len(segs)} laute Stuecke:")
    print("   von -   bis    Pegel S1  S2  S3   lautester  Richtung            Kontrast")

    expected = [e.strip() for e in args.erwartet.split(",")] if args.erwartet else []
    hits = 0
    results = []
    for k, (a, b) in enumerate(segs):
        lv = norm[a:b + 1].mean(axis=0)
        ang, contrast = direction(lv)
        sec = sector(ang)
        line = (f"  {t[a]:6.1f} - {t[b]:6.1f} s  {lv[0]:6.1f} {lv[1]:5.1f} {lv[2]:5.1f}   "
                f"{rec.NAMES[int(np.argmax(lv))]:<9} {ang:5.0f} Grad {sec:<13} {contrast:5.2f}")
        if k < len(expected):
            ok = expected[k] == sec or expected[k] in sec.split()
            hits += ok
            line += f"   erwartet {expected[k]}: {'OK' if ok else 'FALSCH'}"
        print(line)
        results.append({"von_s": round(t[a], 2), "bis_s": round(t[b], 2),
                        "pegel": [round(float(v), 2) for v in lv],
                        "winkel_grad": round(ang, 1), "richtung": sec,
                        "kontrast": round(contrast, 3)})

    if expected:
        print(f"\nTreffer: {hits} von {min(len(expected), len(segs))}")
        if len(segs) != len(expected):
            print(f"Achtung: {len(segs)} laute Stuecke gefunden, aber {len(expected)} erwartet.")
    print("\nKontrast = wie unterschiedlich laut die Sensoren hoeren. Unter ca. 0.15 ist die Richtung "
          "eher Zufall -> Sensoren weiter auseinander / in verschiedene Richtungen montieren.")

    outdir = os.path.dirname(os.path.abspath(args.raw_npz))
    with open(os.path.join(outdir, "richtung.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, delimiter=";")
        w.writerow(["zeit_s", "pegel_S1", "pegel_S2", "pegel_S3", "laut", "winkel_grad", "richtung", "kontrast"])
        for i in range(len(t)):
            ang, con = direction(norm[i])
            w.writerow([round(t[i], 2), *[round(float(v), 2) for v in norm[i]],
                        "ja" if loud[i] else "nein", round(ang, 1), sector(ang), round(con, 3)])
    with open(os.path.join(outdir, "richtung.json"), "w", encoding="utf-8") as f:
        json.dump({"aufbau": rec.LAYOUT, "sensoren": rec.NAMES, "abgleich": gain.round(3).tolist(), "ruhepegel": quiet.round(2).tolist(),
                   "stuecke": results}, f, indent=2, ensure_ascii=False)
    print(f"Gespeichert: richtung.csv, richtung.json in {outdir}")


if __name__ == "__main__":
    main()
