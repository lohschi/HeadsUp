import sys, json, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt, correlate
warnings.filterwarnings("ignore")
d = sys.argv[1]
sr = 48000
x = {n: wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) for n in ["fl", "fr", "rear"]}
sos = butter(4, 1000, "highpass", fs=sr, output="sos")
# rough clap times from claps.py; fr is the reference clock
rough = {"start": {"fl": 2.62, "fr": 2.50, "rear": 2.83}, "end": {"fl": 1447.25, "fr": 1447.12, "rear": 1447.44},
         "check1": {"fl": 13.60, "fr": 13.47, "rear": 13.81}, "check2": {"fl": 23.41, "fr": 23.30, "rear": 23.61}}
def seg(n, t, half=0.25):
    a = int((t - half) * sr); return sosfiltfilt(sos, x[n][a:a + int(2 * half * sr)]), a
res = {}
for ev, ts in rough.items():
    ref, ra = seg("fr", ts["fr"])
    res[ev] = {"fr": ts["fr"]}
    for n in ["fl", "rear"]:
        s, a = seg(n, ts[n])
        c = correlate(s, ref, mode="full", method="fft")
        lag = np.argmax(c) - (len(ref) - 1)
        # sub-sample peak
        i = np.argmax(c); y0, y1, y2 = c[i-1], c[i], c[i+1]; frac = 0.5 * (y0 - y2) / (y0 - 2*y1 + y2)
        offset = (a - ra + lag + frac) / sr        # time in file n = time in fr + offset
        corr = c[i] / np.sqrt((s**2).sum() * (ref**2).sum())
        res[ev][n] = offset
        print(f"{ev:7s} {n:5s} offset vs front right: {offset*1000:9.3f} ms   (match quality {corr:.2f})")
# linear clock model per file: t_n = t_fr * (1 + drift) + offset0
model = {}
for n in ["fl", "rear"]:
    t0, t1 = rough["start"]["fr"], rough["end"]["fr"]
    o0, o1 = res["start"][n], res["end"][n]
    drift = (o1 - o0) / (t1 - t0)
    model[n] = {"offset": o0 - drift * t0, "drift": drift}
    print(f"{n}: start offset {o0*1000:.2f} ms, end offset {o1*1000:.2f} ms, drift {drift*1e6:.1f} ppm")
    for ev in ["check1", "check2"]:
        pred = model[n]["offset"] + model[n]["drift"] * rough[ev]["fr"]
        print(f"   check {ev}: measured {res[ev][n]*1000:.2f} ms, model {pred*1000:.2f} ms, error {abs(res[ev][n]-pred)*1000:.2f} ms")
model["fr"] = {"offset": 0.0, "drift": 0.0}
json.dump(model, open(f"{d}/clock_model.json", "w"), indent=1)
