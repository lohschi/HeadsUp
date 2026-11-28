#!/usr/bin/env python3
"""
Nimmt alle 3 Sound-Sensoren vom ESP32-S3 auf (Sketch: aufnahme.ino) und speichert:

  audio_3kanal.wav   - alle 3 Sensoren als 3-Kanal-WAV (S1, S2, S3)
  S1.wav, S2.wav, S3.wav - jeder Sensor einzeln
  mix.wav            - Mono-Mix zum Anhoeren
  events.csv         - jedes erkannte Geraeusch mit Zeit, Pegeln, Laufzeiten, Richtung
  levels.csv         - Pegel (RMS + Spitze) aller Sensoren alle 100 ms
  raw.npz            - Rohdaten (ADC-Werte + Zeitstempel) fuer spaetere Auswertung
  info.json          - alle Einstellungen, Abtastrate, Rauschen, Schwellen, Zusammenfassung

Benutzung:
  python3 record.py                    # 5 Minuten aufnehmen (Port wird automatisch gesucht)
  python3 record.py --minutes 1        # andere Dauer
  python3 record.py --port /dev/cu.usbmodem1101
  python3 record.py --analyze aufnahmen/2026-11-28_16-40-00/raw.npz   # nur neu auswerten
  python3 record.py --layout t         # alter T-Aufbau (vorne/links/rechts) statt links/rechts/hinten

Vorher: pip3 install pyserial numpy   und den Serial Monitor in der Arduino IDE schliessen.
Mit Ctrl+C kann man frueher stoppen - es wird trotzdem alles gespeichert.
"""

import argparse
import csv
import datetime as dt
import glob
import json
import math
import os
import struct
import sys
import time
import wave

import numpy as np

# ---------------- Aufbau ----------------
# Mikrofon-Positionen in cm, x = rechts, y = vorne, Nullpunkt = ESP32 / Mitte des Aufbaus.
# Reihenfolge = Kanal S1/S2/S3 = GPIO4/5/6.
#   pod: neuer Aufbau fuer sensorpod.ino (links, rechts, hinten, je 25 cm von der Mitte)
#   t:   alter T-Aufbau wie schallrichtung.ino (vorne, links, rechts) - fuer die Aufnahme vom 28.11.
LAYOUTS = {
    "pod": {
        "pos": [[-25.0, 0.0],    # S1 GPIO4: links
                [25.0, 0.0],     # S2 GPIO5: rechts
                [0.0, -25.0]],   # S3 GPIO6: hinten
        "names": ["links", "rechts", "hinten"],
    },
    "t": {
        "pos": [[0.0, 28.3],     # S1 GPIO4: Ende kurzer Arm   (vorne)
                [-28.3, 0.0],    # S2 GPIO5: lange Leiste links
                [28.3, 0.0]],    # S3 GPIO6: lange Leiste rechts
        "names": ["vorne", "links", "rechts"],
    },
}
DEFAULT_LAYOUT = "pod"
LAYOUT = DEFAULT_LAYOUT
MIC_POS_CM = np.array(LAYOUTS[LAYOUT]["pos"])
NAMES = list(LAYOUTS[LAYOUT]["names"])
SPEED_OF_SOUND = 343.0   # m/s


def set_layout(name):
    """Aufbau umschalten (aendert MIC_POS_CM und NAMES fuer alle Module, die record.X lesen)."""
    global LAYOUT, MIC_POS_CM, NAMES
    if name not in LAYOUTS:
        raise SystemExit(f"Unbekannter Aufbau '{name}'. Moeglich: {', '.join(LAYOUTS)}")
    LAYOUT = name
    MIC_POS_CM = np.array(LAYOUTS[name]["pos"])
    NAMES = list(LAYOUTS[name]["names"])


def layout_for(meta, requested=None):
    """Welcher Aufbau gilt fuer eine Aufnahme: --layout, sonst der in der Aufnahme gespeicherte.
    Aufnahmen ohne Eintrag stammen aus der Zeit vor dem neuen Aufbau, also 't'."""
    return requested or meta.get("layout") or "t"


def label(ch):
    return f"S{ch + 1} ({NAMES[ch]})"

# ---------------- Auswertung ----------------
THRESHOLD_MIN = 40       # Mindest-Schwelle (ADC-Einheiten)
NOISE_FACTOR = 8.0       # Schwelle = max(THRESHOLD_MIN, NOISE_FACTOR * Grundrauschen)
DEADTIME_S = 0.35        # Mindestabstand zwischen zwei Ereignissen
ONSET_FRACTION = 0.3     # Ankunftszeit = wenn Signal 30 % seiner eigenen Spitze erreicht
PLAUSI_TOL = 0.5         # |u| muss zwischen 0.5 und 1.5 liegen

MAGIC = b"\xA5\x5AS3"
HDR = struct.Struct("<4sIIIHH")
SECTORS = ["vorne", "vorne rechts", "rechts", "hinten rechts",
           "hinten", "hinten links", "links", "vorne links"]


# =================================================================
#  Empfang
# =================================================================
class BlockParser:
    """Sucht Bloecke im Bytestrom und liefert (seq, tStart, tEnd, waits, data[n,3])."""

    def __init__(self, frames_per_block):
        self.fpb = frames_per_block
        self.size = HDR.size + frames_per_block * 3 * 2
        self.buf = bytearray()
        self.resyncs = 0

    def feed(self, data):
        self.buf += data
        out = []
        while True:
            i = self.buf.find(MAGIC)
            if i < 0:
                # letzte 3 Bytes behalten (Magic koennte geteilt sein)
                if len(self.buf) > 3:
                    del self.buf[:-3]
                break
            if i > 0:
                self.resyncs += 1
                del self.buf[:i]
            if len(self.buf) < self.size:
                break
            magic, seq, t0, t1, n, waits = HDR.unpack_from(self.buf, 0)
            if n != self.fpb:
                del self.buf[:4]          # kaputter Header -> weitersuchen
                self.resyncs += 1
                continue
            samples = np.frombuffer(bytes(self.buf[HDR.size:self.size]), dtype="<u2").reshape(n, 3)
            out.append((seq, t0, t1, waits, samples))
            del self.buf[:self.size]
        return out


def find_port():
    cands = sorted(glob.glob("/dev/cu.usbmodem*")) + sorted(glob.glob("/dev/cu.usbserial*")) \
        + sorted(glob.glob("/dev/cu.wchusbserial*")) + sorted(glob.glob("/dev/cu.SLAB*")) \
        + sorted(glob.glob("/dev/ttyACM*")) + sorted(glob.glob("/dev/ttyUSB*"))
    return cands[0] if cands else None


def wait_for_info(ser, timeout=12.0):
    """Schickt 'S' bis die #INFO-Zeile kommt. Gibt (info, restbytes) zurueck."""
    buf = bytearray()
    t_end = time.time() + timeout
    last_send = 0
    while time.time() < t_end:
        if time.time() - last_send > 1.5:
            ser.write(b"S")
            ser.flush()
            last_send = time.time()
        buf += ser.read(4096)
        i = buf.find(b"#INFO ")
        if i >= 0:
            j = buf.find(b"\n", i)
            if j >= 0:
                info = json.loads(buf[i + 6:j].decode("ascii", "replace"))
                return info, bytes(buf[j + 1:])
        if len(buf) > 200000:
            del buf[:-1000]
    raise RuntimeError("Keine Antwort vom ESP32. Ist aufnahme.ino hochgeladen und der Serial Monitor geschlossen?")


def record(port, seconds, outdir):
    import serial  # pyserial

    ser = serial.Serial()
    ser.port = port
    ser.baudrate = 921600
    ser.timeout = 0.1
    ser.dtr = False        # verhindert ungewollten Reset beim Oeffnen
    ser.rts = False
    ser.open()
    time.sleep(0.3)
    ser.write(b"X")
    time.sleep(0.3)
    ser.reset_input_buffer()

    print(f"Verbunden mit {port}. Starte Aufnahme ...")
    info, rest = wait_for_info(ser)
    fpb = info["frames_per_block"]
    rate = 1e6 / info["period_us"]
    print(f"ESP32: {rate:.0f} Hz pro Sensor, Lesezeit {info['frame_read_us']:.1f} us pro Frame")

    parser = BlockParser(fpb)
    blocks = []
    started = False
    expected_seq = 0
    lost_blocks = 0
    t_start_wall = dt.datetime.now()
    t0 = time.time()
    last_print = 0
    pending = parser.feed(rest)

    try:
        while True:
            for blk in pending:
                seq = blk[0]
                if not started:
                    if seq != 0:
                        continue      # alte Bloecke vom vorherigen Lauf
                    started = True
                if seq != expected_seq:
                    lost_blocks += max(0, seq - expected_seq)
                expected_seq = seq + 1
                blocks.append(blk)
            elapsed = time.time() - t0
            if elapsed >= seconds:
                break
            if elapsed - last_print >= 1.0 and blocks:
                last_print = elapsed
                recent = np.concatenate([b[4] for b in blocks[-int(rate / fpb) - 1:]])
                peaks = recent.max(axis=0)
                rem = seconds - elapsed
                print(f"\r  {int(elapsed // 60):02d}:{int(elapsed % 60):02d} aufgenommen | "
                      f"noch {int(rem // 60):02d}:{int(rem % 60):02d} | "
                      f"Spitze S1={peaks[0]:4d} S2={peaks[1]:4d} S3={peaks[2]:4d} | "
                      f"verloren: {lost_blocks}   ", end="", flush=True)
            pending = parser.feed(ser.read(65536))
    except KeyboardInterrupt:
        print("\nAbgebrochen - speichere, was bis jetzt aufgenommen wurde ...")
    finally:
        try:
            ser.write(b"X")
            ser.flush()
        except Exception:
            pass
        ser.close()
    print()

    if not blocks:
        raise RuntimeError("Keine Daten empfangen.")

    raw, t_us, gaps = assemble(blocks, info["period_us"])
    meta = {
        "start": t_start_wall.isoformat(timespec="seconds"),
        "port": port,
        "requested_seconds": seconds,
        "esp_info": info,
        "blocks": len(blocks),
        "lost_blocks": lost_blocks,
        "gaps_filled": gaps,
        "resyncs": parser.resyncs,
        "esp_buffer_waits": int(blocks[-1][3]),
        "layout": LAYOUT,
    }
    os.makedirs(outdir, exist_ok=True)
    np.savez_compressed(os.path.join(outdir, "raw.npz"), raw=raw, t_us=t_us,
                        meta=json.dumps(meta))
    return raw, t_us, meta


def assemble(blocks, period_us):
    """Bloecke zu einem durchgehenden Array zusammensetzen, Luecken mit Stille fuellen."""
    datas, times = [], []
    offset = 0           # fuer micros()-Ueberlauf
    prev_t1 = None
    gaps = 0
    for seq, ts, te, waits, d in blocks:
        ts_u = ts + offset
        te_u = te + offset
        if prev_t1 is not None and ts_u < prev_t1 - 2**31:
            offset += 2**32
            ts_u += 2**32
            te_u += 2**32
        if te_u < ts_u:                 # Ueberlauf innerhalb des Blocks
            te_u += 2**32
        if prev_t1 is not None:
            gap = ts_u - prev_t1
            missing = int(round(gap / period_us)) - 1
            if missing > 2:
                gaps += 1
                fill = np.zeros((missing, 3), dtype=np.uint16)
                datas.append(fill)
                times.append(np.linspace(prev_t1 + period_us, ts_u - period_us, missing))
        n = d.shape[0]
        datas.append(d)
        times.append(np.linspace(ts_u, te_u, n))
        prev_t1 = te_u
        if te_u >= 2**32 + offset:
            offset += 2**32
    raw = np.concatenate(datas).astype(np.uint16)
    t_us = np.concatenate(times).astype(np.float64)
    t_us -= t_us[0]
    return raw, t_us, gaps


# =================================================================
#  Auswertung
# =================================================================
def solve_direction(t_arrival_s):
    """Ebene Welle: (p_i - p_0) . u = -c (t_i - t_0). Gibt (winkel_grad, |u|) zurueck."""
    p = MIC_POS_CM / 100.0
    A = p[1:] - p[0]
    b = -SPEED_OF_SOUND * (np.asarray(t_arrival_s[1:]) - t_arrival_s[0])
    u = np.linalg.solve(A, b)
    ang = math.degrees(math.atan2(u[0], u[1])) % 360.0
    return ang, float(np.hypot(u[0], u[1]))


def sector(ang):
    return SECTORS[int((ang + 22.5) // 45) % 8]


def analyze(raw, t_us, meta, outdir):
    info = meta["esp_info"]
    fs = (len(t_us) - 1) / (t_us[-1] / 1e6) if t_us[-1] > 0 else 1e6 / info["period_us"]
    skew_s = info.get("channel_skew_us", 0.0) / 1e6
    x = raw.astype(np.float32)
    n = len(x)
    duration = n / fs

    # Ruhewert und Grundrauschen (aus den leisesten 100-ms-Fenstern)
    base = np.median(x, axis=0)
    y = x - base
    absy = np.abs(y)
    win = max(1, int(fs * 0.1))
    nwin = n // win
    if nwin >= 1:
        rms_w = np.sqrt((y[:nwin * win].reshape(nwin, win, 3) ** 2).mean(axis=1))
        peak_w = absy[:nwin * win].reshape(nwin, win, 3).max(axis=1)
        noise = np.percentile(rms_w, 20, axis=0)
    else:
        rms_w = peak_w = np.zeros((0, 3))
        noise = y.std(axis=0)
    thr = np.maximum(THRESHOLD_MIN, NOISE_FACTOR * noise)

    # --- Ereignisse finden ---
    trig_idx = np.flatnonzero((absy > thr).any(axis=1))
    dead = int(DEADTIME_S * fs)
    pre = int(0.0025 * fs) + 2
    post = int(0.010 * fs) + 2
    frame_idx = np.arange(n, dtype=np.float64)
    events = []
    k = 0
    while k < len(trig_idx):
        i = int(trig_idx[k])
        w0, w1 = max(0, i - pre), min(n, i + post)
        seg = absy[w0:w1]
        peaks = seg.max(axis=0)
        arrivals = []
        ok = True
        for ch in range(3):
            if peaks[ch] < thr[ch]:
                ok = False
                arrivals.append(float("nan"))
                continue
            level = max(ONSET_FRACTION * peaks[ch], 0.5 * thr[ch])
            above = np.flatnonzero(seg[:, ch] >= level)
            j = int(above[0])
            if j > 0:
                a, b_ = seg[j - 1, ch], seg[j, ch]
                frac = (level - a) / (b_ - a) if b_ > a else 0.0
                pos = w0 + j - 1 + frac
            else:
                pos = float(w0)
            t = np.interp(pos, frame_idx, t_us) / 1e6 + ch * skew_s
            arrivals.append(t)
        ev = {
            "nr": len(events) + 1,
            "zeit_s": round(t_us[i] / 1e6, 4),
            "peak": [int(v) for v in peaks],
            "zuerst": "",
            "dt2_us": "", "dt3_us": "",
            "winkel_grad": "", "richtung": "", "u_len": "",
            "gueltig": False,
            "grund": "",
        }
        if ok:
            arr = np.array(arrivals)
            ev["zuerst"] = f"S{int(np.argmin(arr)) + 1}"
            ev["dt2_us"] = round((arr[1] - arr[0]) * 1e6, 1)
            ev["dt3_us"] = round((arr[2] - arr[0]) * 1e6, 1)
            ang, ulen = solve_direction(arr)
            ev["winkel_grad"] = round(ang, 1)
            ev["richtung"] = sector(ang)
            ev["u_len"] = round(ulen, 3)
            if abs(ulen - 1.0) <= PLAUSI_TOL:
                ev["gueltig"] = True
            else:
                ev["grund"] = "unplausibel (Echo/Stoerung)"
        else:
            ev["zuerst"] = f"S{int(np.argmax(peaks)) + 1}"
            ev["grund"] = "nicht alle Sensoren ausgeloest"
        events.append(ev)
        k = int(np.searchsorted(trig_idx, i + dead))

    os.makedirs(outdir, exist_ok=True)
    start_wall = dt.datetime.fromisoformat(meta["start"])

    # --- events.csv ---
    with open(os.path.join(outdir, "events.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, delimiter=";")
        w.writerow(["nr", "zeit_s", "uhrzeit", "peak_S1", "peak_S2", "peak_S3", "zuerst",
                    "dt2_us", "dt3_us", "winkel_grad", "richtung", "u_len", "gueltig", "grund"])
        for ev in events:
            clock = (start_wall + dt.timedelta(seconds=ev["zeit_s"])).strftime("%H:%M:%S.%f")[:-3]
            w.writerow([ev["nr"], ev["zeit_s"], clock, *ev["peak"], ev["zuerst"], ev["dt2_us"],
                        ev["dt3_us"], ev["winkel_grad"], ev["richtung"], ev["u_len"],
                        "ja" if ev["gueltig"] else "nein", ev["grund"]])

    # --- levels.csv ---
    with open(os.path.join(outdir, "levels.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, delimiter=";")
        w.writerow(["zeit_s", "rms_S1", "rms_S2", "rms_S3", "peak_S1", "peak_S2", "peak_S3"])
        for wi in range(len(rms_w)):
            w.writerow([round(wi * win / fs, 2), *[round(float(v), 1) for v in rms_w[wi]],
                        *[int(v) for v in peak_w[wi]]])

    # --- WAV-Dateien ---
    sr = int(round(fs))
    peak_all = float(absy.max()) if n else 1.0
    gain = 30000.0 / max(peak_all, 1.0)
    pcm = np.clip(y * gain, -32767, 32767).astype("<i2")
    write_wav(os.path.join(outdir, "audio_3kanal.wav"), pcm, sr)
    for ch in range(3):
        write_wav(os.path.join(outdir, f"S{ch + 1}.wav"), pcm[:, ch:ch + 1], sr)
    mix = np.clip(y.mean(axis=1, keepdims=True) * gain, -32767, 32767).astype("<i2")
    write_wav(os.path.join(outdir, "mix.wav"), mix, sr)

    # --- info.json ---
    valid = [e for e in events if e["gueltig"]]
    per_sector = {s: sum(1 for e in valid if e["richtung"] == s) for s in SECTORS}
    summary = {
        **meta,
        "analysis": {
            "samples_per_sensor": int(n),
            "duration_s": round(duration, 2),
            "sample_rate_hz": round(fs, 2),
            "wav_sample_rate_hz": sr,
            "wav_gain": round(gain, 3),
            "baseline": [round(float(v), 1) for v in base],
            "noise_rms": [round(float(v), 2) for v in noise],
            "threshold": [round(float(v), 1) for v in thr],
            "layout": LAYOUT,
            "sensor_names": NAMES,
            "mic_pos_cm": MIC_POS_CM.tolist(),
            "settings": {
                "THRESHOLD_MIN": THRESHOLD_MIN, "NOISE_FACTOR": NOISE_FACTOR,
                "DEADTIME_S": DEADTIME_S, "ONSET_FRACTION": ONSET_FRACTION,
                "PLAUSI_TOL": PLAUSI_TOL, "SPEED_OF_SOUND": SPEED_OF_SOUND,
            },
            "events_total": len(events),
            "events_valid": len(valid),
            "valid_per_direction": per_sector,
        },
    }
    with open(os.path.join(outdir, "info.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2, ensure_ascii=False)

    # --- Ausgabe ---
    print(f"Dauer: {duration:.1f} s bei {fs:.0f} Hz pro Sensor")
    print(f"Aufbau '{LAYOUT}': " + ", ".join(label(c) for c in range(3)))
    print(f"Rauschen S1/S2/S3: {noise[0]:.1f} / {noise[1]:.1f} / {noise[2]:.1f}   "
          f"Schwellen: {thr[0]:.0f} / {thr[1]:.0f} / {thr[2]:.0f}")
    print(f"Ereignisse: {len(events)} erkannt, {len(valid)} mit gueltiger Richtung")
    for e in valid[:30]:
        print(f"  {e['zeit_s']:8.2f} s  {e['winkel_grad']:6.1f} Grad  ({e['richtung']})  zuerst {e['zuerst']}")
    if len(valid) > 30:
        print(f"  ... und {len(valid) - 30} weitere (siehe events.csv)")
    if meta.get("lost_blocks"):
        print(f"Achtung: {meta['lost_blocks']} Datenbloecke verloren (USB zu langsam?)")
    return summary


def write_wav(path, pcm, sr):
    with wave.open(path, "wb") as w:
        w.setnchannels(pcm.shape[1])
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(np.ascontiguousarray(pcm).tobytes())


# =================================================================
def main():
    ap = argparse.ArgumentParser(description="3-Sensor-Aufnahme vom ESP32-S3")
    ap.add_argument("--port", help="Serieller Port (Standard: automatisch)")
    ap.add_argument("--minutes", type=float, default=5.0, help="Aufnahmedauer in Minuten (Standard 5)")
    ap.add_argument("--out", default="aufnahmen", help="Ordner fuer Aufnahmen")
    ap.add_argument("--analyze", metavar="RAW_NPZ", help="vorhandene raw.npz nur neu auswerten")
    ap.add_argument("--layout", choices=sorted(LAYOUTS),
                    help="Sensor-Aufbau (Standard: pod beim Aufnehmen; beim Auswerten der in der Aufnahme "
                         "gespeicherte, bei alten Aufnahmen t)")
    args = ap.parse_args()

    if args.analyze:
        d = np.load(args.analyze, allow_pickle=False)
        meta = json.loads(str(d["meta"]))
        set_layout(layout_for(meta, args.layout))
        meta["layout"] = LAYOUT
        outdir = os.path.dirname(os.path.abspath(args.analyze))
        analyze(d["raw"], d["t_us"], meta, outdir)
        print(f"\nNeu ausgewertet: {outdir}")
        return

    set_layout(args.layout or DEFAULT_LAYOUT)
    port = args.port or find_port()
    if not port:
        sys.exit("Kein ESP32 gefunden. Ist er per USB verbunden? (oder --port angeben)")
    outdir = os.path.join(args.out, dt.datetime.now().strftime("%Y-%m-%d_%H-%M-%S"))
    raw, t_us, meta = record(port, args.minutes * 60.0, outdir)
    print("Werte aus ...")
    analyze(raw, t_us, meta, outdir)
    print(f"\nAlles gespeichert in: {os.path.abspath(outdir)}")


if __name__ == "__main__":
    main()
