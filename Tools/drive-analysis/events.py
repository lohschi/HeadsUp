import json, sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json"))
hits = json.load(open(f"{d}/hits.json"))
names = ["fl", "fr", "rear"]
# Positions inside the car in metres (x right, y forward), car centre at (0, 0).
POS = {"fl": np.array([-0.45, 0.5]), "fr": np.array([0.45, 0.5]), "rear": np.array([0.0, -0.6])}
LABEL = {"fl": "front left (driver)", "fr": "front right", "rear": "back row middle"}
sos = butter(4, [300, 5000], "bandpass", fs=sr, output="sos")
# 0.25 s band levels per phone on the common clock (seconds after the start clap)
HOP = 0.25
lev = {}
for n in names:
    x = wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) / 32768
    y = sosfiltfilt(sos, x)
    h = int(HOP * sr); k = len(y) // h
    db = 10 * np.log10((y[:k*h].reshape(k, h) ** 2).mean(1) + 1e-12)
    t_file = (np.arange(k) + 0.5) * HOP
    t_common = (t_file - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP
    lev[n] = (t_common, db)
def level(n, t0, t1):
    t, db = lev[n]; m = (t >= t0) & (t <= t1)
    return 10 * np.log10(np.mean(10 ** (db[m] / 10))) if m.any() else np.nan
def floor(n, t0, t1):  # quiet level around the event: 20th percentile of 30 s before and after
    t, db = lev[n]; m = ((t >= t0 - 30) & (t < t0 - 1)) | ((t > t1 + 1) & (t <= t1 + 30))
    return np.percentile(db[m], 20)
def sector(b):
    return ["ahead", "ahead right", "right", "behind right", "behind", "behind left", "left", "ahead left"][int(round(b / 45)) % 8]
events = []
for kind, hs in hits.items():
    hs = sorted(hs)
    groups, cur = [], []
    for h in hs:
        if cur and h[0] - cur[-1][0] > 3: groups.append(cur); cur = []
        cur.append(h)
    if cur: groups.append(cur)
    for g in groups:
        t0, t1 = g[0][0], g[-1][0] + 1.0
        phones = sorted(set(x[1] for x in g))
        p = {n: level(n, t0, t1) - floor(n, t0, t1) for n in names}
        w = {n: 10 ** (max(0, p[n]) / 20) for n in names}
        c = sum(POS.values()) / 3
        v = sum(w[n] * (POS[n] - c) for n in names) / sum(w.values())
        spread = max(np.linalg.norm(POS[n] - c) for n in names)
        strength = min(1, np.linalg.norm(v) / spread)
        bearing = (np.degrees(np.arctan2(v[0], v[1])) + 360) % 360
        loudest = max(names, key=lambda n: p[n])
        events.append(dict(kind=kind, start=t0, end=t1, windows=len(g), heard_by=phones, best=max(x[3] for x in g),
                           labels=sorted(set(x[2] for x in g)), prominence={n: round(p[n], 1) for n in names},
                           loudest=loudest, bearing=round(bearing), strength=round(strength, 2),
                           direction=sector(bearing) if strength >= 0.15 else "around / unclear"))
events.sort(key=lambda e: e["start"])
json.dump(events, open(f"{d}/events.json", "w"), indent=1)
fmt = lambda s: f"{int(s)//60}:{int(s)%60:02d}"
print(f"{'time':>11}  {'sound':11} {'heard by':16} {'dB above quiet: FL / FR / rear':31} {'loudest':20} direction")
for e in events:
    if e["kind"] in ("horn", "chime", "reversing") and e["windows"] < 2: continue
    pr = e["prominence"]
    print(f"{fmt(e['start']):>5}-{fmt(e['end']):<5}  {e['kind']:11} {','.join(e['heard_by']):16} "
          f"{pr['fl']:6.1f} / {pr['fr']:5.1f} / {pr['rear']:5.1f}           {LABEL[e['loudest']]:20} {e['direction']} ({e['bearing']}°, strength {e['strength']})")
