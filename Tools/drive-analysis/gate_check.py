# Simulates the app's loudness meter (LiveListener.Meter) on each phone and checks a "clearly louder than the
# background" threshold against every classifier hit of the drive.
import csv, json, sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfilt
import math
def rbj(hp, f, fs=48000):
    w = 2*math.pi*f/fs; c = math.cos(w); a = math.sin(w)/(2*0.7071); a0 = 1+a
    b = [(1+c)/2/a0, -(1+c)/a0, (1+c)/2/a0] if hp else [(1-c)/2/a0, (1-c)/a0, (1-c)/2/a0]
    return b + [1.0, -2*c/a0, (1-a)/a0]
SOS = np.array([rbj(True, 300), rbj(False, 3000)])  # exactly the app's BandPass (LiveListener.swift)
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json")); names = ["fl", "fr", "rear"]
OUT = {"siren": ["siren","ambulance_siren","police_siren","fire_engine_siren","civil_defense_siren","emergency_vehicle"], "train": ["train_horn","train_whistle"],
       "screech": ["vehicle_skidding"], "horn": ["car_horn","air_horn"], "reversing": ["reverse_beeps"], "bike": ["bicycle_bell"],
       "shout": ["shout","yell","screaming","children_shouting"], "people": ["crowd","chatter","cheering"]}
CONF = {"siren": .45, "train": .45, "screech": .45}
L2K = {l: k for k, ls in OUT.items() for l in ls}
meter = {}
for n in names:
    x = wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) / 32768
    x = sosfilt(SOS, x)
    hop = 4096; k = len(x) // hop
    ms = (x[:k*hop].reshape(k, hop) ** 2).mean(1)
    per_s = sr / hop
    level = 10 * np.log10(np.convolve(ms, np.ones(int(per_s)) / int(per_s), "same") + 1e-12)   # mean power over ~1 s
    db = 10 * np.log10(ms + 1e-12); floor = np.empty(k); f = db[0]
    for i in range(k):                                    # follows quiet moments at once, rises 0.4 dB/s
        f = db[i] if db[i] < f else f + 0.4 / per_s; floor[i] = f
    t_file = (np.arange(k) + 0.5) * hop / sr
    meter[n] = ((t_file - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP, level - floor)
def prom(n, t):
    tt, p = meter[n]; i = np.searchsorted(tt, t + 1.0); return p[min(i, len(p) - 1)]   # end of the 1 s window
rows = []
for n in names:
    for r in csv.DictReader(open(f"{d}/class_{n}.csv")):
        lab, c = r["label"], float(r["confidence"])
        if lab not in L2K or c < CONF.get(L2K[lab], 0.6): continue
        t = (float(r["start"]) - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP
        phase = "start (real)" if t < 150 else "arrival (real)" if t > 1420 else "drive (nothing real)"
        rows.append((phase, L2K[lab], t, n, prom(n, t)))
for th in [0, 6, 8, 10, 12]:
    kept = {ph: sum(1 for r in rows if r[0] == ph and r[4] >= th) for ph in ["start (real)", "drive (nothing real)", "arrival (real)"]}
    tot = {ph: sum(1 for r in rows if r[0] == ph) for ph in kept}
    print(f"threshold {th:2d} dB: start {kept['start (real)']}/{tot['start (real)']} kept, drive false alarms {kept['drive (nothing real)']}/{tot['drive (nothing real)']} kept, arrival {kept['arrival (real)']}/{tot['arrival (real)']} kept")
print("\nreal horns (any phone, best value):")
for name, t in [("leaving 1:10.8", 70.6), ("1:57.9", 117.6), ("2:19", 138.5)]:
    print(f"  {name}: " + ", ".join(f"{n} {max(prom(n, t + dt) for dt in np.arange(-1, 1.01, 0.25)):.1f} dB" for n in names))
print("\nfalse alarms during the drive that would pass 8 dB:")
for r in sorted(rows, key=lambda r: r[2]):
    if r[0] == "drive (nothing real)" and r[4] >= 8: print(f"  {int(r[2])//60}:{r[2]%60:04.1f} {r[1]} on {r[3]}: {r[4]:.1f} dB")
