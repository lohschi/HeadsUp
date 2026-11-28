#!/usr/bin/env python3
"""
Live-Anzeige fuer den Sensor-Pod (Sketch: sensorpod/sensorpod.ino), ohne iPhone.

Liest die JSON-Zeilen des ESP32 per USB, zeigt die drei Pegel (links / rechts / hinten) und die Richtung
und zaehlt beim Richtungstest Treffer pro Richtung.

  python3 live_richtung.py                      # Port automatisch, CSV nach richtungstest/<zeit>.csv
  python3 live_richtung.py --port /dev/cu.usbmodem101
  python3 live_richtung.py --file mitschnitt.jsonl   # alte Mitschrift abspielen (ohne ESP32)

Richtungstest (Sirene vom Handy/Lautsprecher, 1-2 m entfernt):
  Taste druecken, BEVOR das Geraeusch aus dieser Richtung kommt:
    v = vorne   r = rechts   h = hinten   l = links   0 = still (kein Geraeusch erwartet)
  ausserdem:  c = kalibrieren (5 s Dauerton aus der Mitte)   x = Kalibrierung loeschen   q = beenden
  Jeder Tastendruck startet einen neuen Versuch. Am Ende kommt eine Tabelle: Treffer pro Richtung.

Gespeichert werden:
  <name>.csv    jedes 100-ms-Fenster mit erwarteter und erkannter Richtung
  <name>.jsonl  die Rohzeilen vom ESP32 (zum spaeteren Abspielen mit --file)

Vorher: pip3 install pyserial   und den Serial Monitor der Arduino IDE schliessen.
"""

import argparse
import csv
import datetime as dt
import glob
import json
import math
import os
import select
import sys
import termios
import time
import tty

# Muss zu sensorpod.ino und CarPilot/Engine/SensorPodLevels.swift passen.
NAMES = ["links", "rechts", "hinten"]
POS_CM = [(-25.0, 0.0), (25.0, 0.0), (0.0, -25.0)]
FULL_DB = 6.0           # B (halber Unterschied gegenueberliegender Seiten) ab dem die Staerke 1 ist
MIN_STRENGTH = 0.25     # darunter (B < 1.5 dB): Richtung unklar (wie Fusion.podMinimumStrength)
LOUD_DB = 6.0           # ein Fenster zaehlt als "Geraeusch", wenn ein Sensor so weit ueber dem Rauschen liegt
KEYS = {"v": "vorne", "r": "rechts", "h": "hinten", "l": "links", "0": "still"}
QUADRANTS = ["vorne", "rechts", "hinten", "links"]


def direction(p):
    """Gleiche Formel wie Fusion.podDirection und sensorpod.ino: in dB passt p_i = A + B*cos(theta - phi_i)
    (phi_i = Richtung des Sensors von der Mitte) genau durch die drei Pegel. Bei links/rechts/hinten heisst das:
    s = (rechts - links) / 2, c = (links + rechts) / 2 - hinten, Winkel = atan2(s, c), B = hypot(s, c).
    Staerke = B / FULL_DB (0..1). Gibt (winkel oder None, staerke) zurueck."""
    units = [(x / math.hypot(x, y), y / math.hypot(x, y)) for x, y in POS_CM]
    # Kleinste Quadrate fuer p = A + s*ux + c*uy (bei 3 Sensoren exakt).
    rows = [(1.0, ux, uy) for ux, uy in units]
    m = [[sum(r[i] * r[j] for r in rows) for j in range(3)] for i in range(3)]
    b = [sum(r[i] * v for r, v in zip(rows, p)) for i in range(3)]
    sol = solve3(m, b)
    if sol is None:
        return None, 0.0
    _, sx, cy = sol
    strength = min(1.0, math.hypot(sx, cy) / FULL_DB)
    if strength < MIN_STRENGTH:
        return None, strength
    return math.degrees(math.atan2(sx, cy)) % 360, strength


def solve3(m, b):
    def det(a):
        return (a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]))
    d = det(m)
    if abs(d) < 1e-9:
        return None
    out = []
    for k in range(3):
        mk = [[b[i] if j == k else m[i][j] for j in range(3)] for i in range(3)]
        out.append(det(mk) / d)
    return out


def quadrant(bearing):
    if bearing is None:
        return "unklar"
    return QUADRANTS[int(((bearing + 45) % 360) // 90)]


def find_port():
    c = sorted(glob.glob("/dev/cu.usbmodem*")) + sorted(glob.glob("/dev/cu.usbserial*")) + \
        sorted(glob.glob("/dev/ttyACM*")) + sorted(glob.glob("/dev/ttyUSB*"))
    return c[0] if c else None


def bar(v, full=30.0, width=24):
    n = int(round(max(0.0, min(1.0, v / full)) * width))
    return "#" * n + "." * (width - n)


class Trial:
    def __init__(self, expected, start):
        self.expected = expected
        self.start = start
        self.windows = 0       # laute Fenster
        self.hits = 0
        self.unclear = 0
        self.votes = {q: 0 for q in QUADRANTS}
        self.contrast = []
        self.strength = []

    def add(self, quad, contrast, strength):
        self.windows += 1
        self.contrast.append(contrast)
        self.strength.append(strength)
        if quad == "unklar":
            self.unclear += 1
        else:
            self.votes[quad] += 1
            if quad == self.expected:
                self.hits += 1

    def verdict(self):
        if self.expected == "still" or self.windows == 0:
            return None
        best = max(self.votes, key=self.votes.get)
        if self.votes[best] == 0:
            return "unklar"
        return best


def summary(trials, out=sys.stdout):
    rows = {}
    for t in trials:
        if t.expected == "still":
            continue
        r = rows.setdefault(t.expected, {"versuche": 0, "versuche_ok": 0, "fenster": 0, "treffer": 0,
                                         "unklar": 0, "kontrast": [], "staerke": []})
        r["versuche"] += 1
        r["versuche_ok"] += t.verdict() == t.expected
        r["fenster"] += t.windows
        r["treffer"] += t.hits
        r["unklar"] += t.unclear
        r["kontrast"] += t.contrast
        r["staerke"] += t.strength
    still = [t for t in trials if t.expected == "still"]
    print("\nRichtung  Versuche  richtig  laute Fenster  Treffer  unklar  Kontrast dB (median)  Staerke (median)", file=out)
    for q in QUADRANTS:
        if q not in rows:
            continue
        r = rows[q]
        med = lambda xs: sorted(xs)[len(xs) // 2] if xs else float("nan")
        pct = 100.0 * r["treffer"] / r["fenster"] if r["fenster"] else 0.0
        print(f"{q:<9} {r['versuche']:>8} {r['versuche_ok']:>8} {r['fenster']:>14} {r['treffer']:>5} ({pct:3.0f} %)"
              f" {r['unklar']:>6} {med(r['kontrast']):>21.1f} {med(r['staerke']):>17.2f}", file=out)
    if still:
        loud = sum(t.windows for t in still)
        print(f"still: {len(still)} Abschnitte, {loud} Fenster trotzdem laut (Fehlalarme)", file=out)
    return rows


def lines_from_serial(port):
    import serial
    ser = serial.Serial(port, 115200, timeout=0.05)
    ser.dtr = False
    ser.rts = False
    buf = b""
    def send(cmd):
        ser.write(cmd.encode())
        ser.flush()
    def gen():
        nonlocal buf
        while True:
            buf += ser.read(4096)
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                yield line.decode("utf-8", "replace").strip()
            yield None
    return gen(), send


def lines_from_file(path, speed):
    def gen():
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                yield line
                if line.startswith("{") and speed > 0:
                    time.sleep(0.1 / speed)
                    yield None
    return gen(), lambda cmd: None


def main():
    ap = argparse.ArgumentParser(description="Live-Richtung vom Sensor-Pod")
    ap.add_argument("--port")
    ap.add_argument("--file", help="JSON-Zeilen aus einer Datei statt vom ESP32 lesen")
    ap.add_argument("--speed", type=float, default=1.0, help="Abspielgeschwindigkeit fuer --file (0 = so schnell wie moeglich)")
    ap.add_argument("--keys", default="", help="Tastendruecke fuer --file: 'sekunde:taste,...', z.B. '5:l,12:r,20:h'")
    ap.add_argument("--out", default="richtungstest", help="Ordner fuer CSV und Mitschrift")
    ap.add_argument("--name", help="Dateiname ohne Endung (Standard: Datum_Uhrzeit)")
    args = ap.parse_args()

    if args.file:
        source, send = lines_from_file(args.file, args.speed)
    else:
        port = args.port or find_port()
        if not port:
            sys.exit("Kein ESP32 gefunden (oder --port angeben).")
        source, send = lines_from_serial(port)
        send("i")

    os.makedirs(args.out, exist_ok=True)
    name = args.name or dt.datetime.now().strftime("%Y-%m-%d_%H-%M-%S")
    csv_path = os.path.join(args.out, name + ".csv")
    raw_path = os.path.join(args.out, name + ".jsonl")
    f_csv = open(csv_path, "w", newline="", encoding="utf-8")
    w = csv.writer(f_csv, delimiter=";")
    w.writerow(["t_ms", "seq", "erwartet", "p_links", "p_rechts", "p_hinten", "avg_links", "avg_rechts", "avg_hinten",
                "laut", "winkel_grad", "staerke", "erkannt", "treffer", "kalibriert_gerade", "clipping"])
    f_raw = None if args.file else open(raw_path, "w", encoding="utf-8")

    scripted = []
    for item in filter(None, args.keys.split(",")):
        s, k = item.split(":")
        scripted.append((float(s), k))
    scripted.sort()

    interactive = sys.stdin.isatty() and not args.file
    old_tty = None
    if interactive:
        old_tty = termios.tcgetattr(sys.stdin)
        tty.setcbreak(sys.stdin.fileno())

    trials = []
    current = None
    status = ""
    first_t = None
    lost = 0
    last_seq = None
    info = {}
    try:
        for line in source:
            key = None
            if interactive and select.select([sys.stdin], [], [], 0)[0]:
                key = sys.stdin.read(1).lower()
            if line is None and key is None:
                continue
            if key:
                if key == "q":
                    break
                if key == "c":
                    send("c")
                elif key == "x":
                    send("r")
                elif key in KEYS:
                    current = Trial(KEYS[key], time.time())
                    trials.append(current)
            if not line:
                continue
            if f_raw:
                f_raw.write(line + "\n")
            if line.startswith("#"):
                status = line
                if line.startswith("#INFO "):
                    try:
                        info = json.loads(line[6:])
                    except ValueError:
                        pass
                continue
            if not line.startswith("{"):
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if first_t is None:
                first_t = d["t"]
            secs = (d["t"] - first_t) / 1000.0
            while scripted and scripted[0][0] <= secs:
                _, k = scripted.pop(0)
                current = Trial(KEYS[k], secs)
                trials.append(current)
            if last_seq is not None:
                lost += max(0, (d["seq"] - last_seq - 1) % 65536)
            last_seq = d["seq"]

            p, avg = d["p"], d["avg"]
            bearing, strength = direction(avg)
            quad = quadrant(bearing)
            loud = max(avg) >= LOUD_DB
            contrast = max(avg) - min(avg)
            expected = current.expected if current else ""
            hit = ""
            if current and loud:
                current.add(quad, contrast, strength)
                if expected != "still":
                    hit = "ja" if quad == expected else "nein"
            w.writerow([d["t"], d["seq"], expected, *p, *avg, "ja" if loud else "nein",
                        "" if bearing is None else round(bearing, 1), round(strength, 3), quad, hit,
                        d.get("cal", 0), d.get("clip", 0)])

            if args.file and args.speed == 0:
                continue
            out = ["\033[H\033[J", "HeadsUp Sensor-Pod  (v vorne, r rechts, h hinten, l links, 0 still | c kalibrieren, x reset, q ende)\n\n"]
            for i in range(3):
                out.append(f"  {NAMES[i]:<7} {p[i]:5.1f} dB  {bar(p[i])}   1 s: {avg[i]:5.1f}\n")
            arrow = "  -" if bearing is None else f"{bearing:5.0f} Grad"
            out.append(f"\n  Richtung (1 s): {arrow}  {quad:<7} Staerke {strength:4.2f}  Kontrast {contrast:4.1f} dB"
                       f"  {'LAUT' if loud else 'leise'}\n")
            flags = []
            if d.get("cal"): flags.append("KALIBRIERT GERADE")
            if d.get("clip"): flags.append("CLIPPING")
            if d.get("ble"): flags.append("iPhone verbunden")
            out.append(f"  {' | '.join(flags)}\n")
            if info:
                out.append(f"  {info.get('rate_hz', '?')} Hz pro Sensor, Offsets {info.get('offsets')}\n")
            out.append(f"  {status}\n  verlorene Fenster: {lost}\n")
            if current:
                v = current.verdict() or "-"
                out.append(f"\n  Versuch {len(trials)}: erwartet {current.expected}, {current.windows} laute Fenster, "
                           f"{current.hits} Treffer, {current.unclear} unklar -> {v}\n")
            sys.stdout.write("".join(out))
            sys.stdout.flush()
    except KeyboardInterrupt:
        pass
    finally:
        if old_tty:
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_tty)
        f_csv.close()
        if f_raw:
            f_raw.close()

    summary(trials)
    with open(os.path.join(args.out, name + "_zusammenfassung.txt"), "w", encoding="utf-8") as f:
        summary(trials, out=f)
    print(f"\nGespeichert: {csv_path}" + ("" if args.file else f", {raw_path}"))


if __name__ == "__main__":
    main()
