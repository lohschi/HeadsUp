import csv, json, sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json"))
names = ["fl", "fr", "rear"]
POS = {"fl": np.array([-0.45, 0.5]), "fr": np.array([0.45, 0.5]), "rear": np.array([0.0, -0.6])}
def ft(n, t): m = model[n]; return (t + CLAP) * (1 + m["drift"]) + m["offset"]
x = {n: wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) / 32768 for n in names}
bands = {"reversing": [800, 3000], "horn": [300, 3000]}
filt = {k: {n: sosfiltfilt(butter(4, b, "bandpass", fs=sr, output="sos"), x[n][:int(200*sr)]) for n in names} for k, b in bands.items()}
def lvl(k, n, t0, t1):
    a, b = int(ft(n, t0) * sr), int(ft(n, t1) * sr); y = filt[k][n][a:b]
    return 10 * np.log10((y ** 2).mean() + 1e-12)
def quiet(k, n):  # 20th percentile of 0.5 s levels in 1:20–3:10, the calmer stretch after the beeps
    return np.percentile([lvl(k, n, t, t + 0.5) for t in np.arange(80, 190, 0.5)], 20)
Q = {k: {n: quiet(k, n) for n in names} for k in bands}
def sector(b): return ["ahead", "ahead right", "right", "behind right", "behind", "behind left", "left", "ahead left"][int(round(b / 45)) % 8]
def direction(k, t0, t1):
    p = {n: lvl(k, n, t0, t1) - Q[k][n] for n in names}
    w = {n: 10 ** (max(0, p[n]) / 20) for n in names}; c = sum(POS.values()) / 3
    v = sum(w[n] * (POS[n] - c) for n in names) / sum(w.values())
    s = min(1, np.linalg.norm(v) / max(np.linalg.norm(POS[n] - c) for n in names))
    return p, (np.degrees(np.arctan2(v[0], v[1])) + 360) % 360, s
# windows where any phone's classifier saw the sound
det = {"reversing": set(), "horn": set()}
for n in names:
    for r in csv.DictReader(open(f"{d}/class_{n}.csv")):
        t = (float(r["start"]) - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP
        if t > 190: continue
        if r["label"] == "reverse_beeps" and float(r["confidence"]) >= 0.6: det["reversing"].add(round(t * 2) / 2)
        if r["label"] in ("car_horn", "air_horn") and float(r["confidence"]) >= 0.45: det["horn"].add(round(t * 2) / 2)
out = []
for k in ["reversing", "horn"]:
    print(f"\n== {k}: per detected second (dB above quiet FL / FR / rear -> direction)")
    bear = []
    for t in sorted(det[k]):
        p, b, s = direction(k, t, t + 1)
        if max(p.values()) < 6: continue
        bear.append((b, s, max(p.values())))
        out.append({"t": t, "kind": k, "bearing": round(b), "strength": round(s, 2), "prominence": round(max(p.values()), 1)})
        print(f"  {int(t)//60}:{t%60:04.1f}  {p['fl']:5.1f} / {p['fr']:5.1f} / {p['rear']:5.1f}  -> {sector(b) if s >= 0.15 else 'unclear'} ({b:.0f}°, {s:.2f})")
    if bear:
        clear = [b for b, s, _ in bear if s >= 0.15]
        if clear:
            vx = np.mean([np.sin(np.radians(b)) for b in clear]); vy = np.mean([np.cos(np.radians(b)) for b in clear])
            print(f"  -> {len(clear)} of {len(bear)} seconds give a clear direction; average {sector((np.degrees(np.arctan2(vx, vy))+360)%360)}, consistency {np.hypot(vx, vy):.2f} (1 = always the same)")
json.dump(out, open(f"{d}/start_events.json", "w"), indent=1)
