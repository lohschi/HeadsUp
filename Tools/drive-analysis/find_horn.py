# Looks for short, loud, tonal bursts (like a car horn) between leaving the parking spot and 3:00.
import csv, json, sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt, stft
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json")); names = ["fl", "fr", "rear"]
def ft(n, t): m = model[n]; return (t + CLAP) * (1 + m["drift"]) + m["offset"]
x = {n: wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64)[:int(220*sr)] / 32768 for n in names}
sos = butter(4, [300, 3000], "bandpass", fs=sr, output="sos")
band = {n: sosfiltfilt(sos, x[n]) for n in names}
H = 0.1
def series(n, t0, t1):
    ts = np.arange(t0, t1, H)
    return ts, np.array([10*np.log10((band[n][int(ft(n,t)*sr):int(ft(n,t+H)*sr)]**2).mean()+1e-12) for t in ts])
def tonality(n, t0, t1):
    # share of the 300–3000 Hz energy in the 8 strongest frequency bins: horns are a few strong tones, road noise is spread
    a, b = int(ft(n,t0)*sr), int(ft(n,t1)*sr)
    f, _, Z = stft(x[n][a:b], sr, nperseg=4096); P = (np.abs(Z)**2).mean(1); m = (f >= 300) & (f <= 3000)
    p = np.sort(P[m])[::-1]; return p[:8].sum() / p.sum()
labels = {}
for n in names:
    for r in csv.DictReader(open(f"{d}/class_{n}.csv")):
        t = (float(r["start"]) - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP
        if 70 <= t <= 200 and r["label"] in ("car_horn", "air_horn", "vehicle_horn", "truck", "bus", "reverse_beeps", "beep"):
            labels.setdefault(round(t*2)/2, []).append(f"{n}:{r['label']}:{float(r['confidence']):.2f}")
ts, lv = zip(*[series(n, 70, 200) for n in names]); ts = ts[0]; L = np.mean(lv, axis=0)
base = np.array([np.median(L[max(0, i-30):max(1, i-5)]) for i in range(len(L))])
jump = L - base
cands = []
for i in np.argsort(-jump):
    if jump[i] < 6: break
    if all(abs(ts[i] - c) > 2 for c, _ in cands): cands.append((ts[i], jump[i]))
print("Loud short bursts 1:10–3:20 (all phones together), with tonality and what the classifier said:")
for t, j in sorted(cands)[:25]:
    ton = np.mean([tonality(n, t - 0.1, t + 0.6) for n in names])
    lab = labels.get(round(t*2)/2, []) + labels.get(round(t*2)/2 - 0.5, [])
    p = {n: lv[k][int(round((t - 70) / H))] for k, n in enumerate(names)}
    print(f"  {int(t)//60}:{t%60:04.1f}  +{j:4.1f} dB  tonal {ton:.2f}   FL {p['fl']:.1f} FR {p['fr']:.1f} rear {p['rear']:.1f} dBFS   {' '.join(sorted(set(lab)))[:110]}")
