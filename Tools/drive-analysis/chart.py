import csv, json, sys, warnings, numpy as np
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json")); events = json.load(open(f"{d}/events.json"))
names = ["fl", "fr", "rear"]; LABEL = {"fl": "Front left (driver)", "fr": "Front right", "rear": "Back row middle"}
COL = {"fl": "#2f7cf6", "fr": "#e8710a", "rear": "#1d8f4e"}
sos = butter(4, [300, 5000], "bandpass", fs=sr, output="sos")
fig, axes = plt.subplots(3, 1, figsize=(15, 9), gridspec_kw={"height_ratios": [3, 1, 2.2]}, sharex=True)
for n in names:
    x = wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) / 32768
    y = sosfiltfilt(sos, x); h = sr; k = len(y) // h
    db = 10 * np.log10((y[:k*h].reshape(k, h) ** 2).mean(1) + 1e-12)
    t = ((np.arange(k) + 0.5) - model[n]["offset"]) / (1 + model[n]["drift"]) - CLAP
    axes[0].plot(t / 60, db, lw=0.7, color=COL[n], label=LABEL[n])
axes[0].set_ylabel("Level, 300 Hz–5 kHz (dBFS)"); axes[0].legend(loc="lower left", ncol=3); axes[0].grid(alpha=.3)
axes[0].set_title("Drive recording: three phones, aligned by the claps")
# music share per 10 s from the front-left classifier
mus = {}
for r in csv.DictReader(open(f"{d}/class_fl.csv")):
    if r["label"] == "music" and float(r["confidence"]) >= 0.5:
        b = int((float(r["start"]) - model["fl"]["offset"] - CLAP) // 10); mus[b] = mus.get(b, 0) + 1
bins = np.arange(0, 146); axes[1].bar(bins * 10 / 60, [min(1, mus.get(b, 0) / 20) for b in bins], width=10/60, color="#888", align="edge")
axes[1].set_ylabel("Radio music\n(share)"); axes[1].set_ylim(0, 1)
KC = {"siren": "#d42a2a", "train": "#d42a2a", "horn": "#b86e00", "reversing": "#5f49d4", "chime": "#0b8f83"}
for e in events:
    m = (e["start"] + e["end"]) / 2 / 60; strong = e["strength"] >= 0.15
    pr = max(e["prominence"].values())
    axes[2].scatter(m, list(KC).index(e["kind"]) if e["kind"] in KC else 5, s=20 + 6 * max(pr, 0), color=KC.get(e["kind"], "#555"),
                    alpha=0.9 if strong else 0.3, edgecolor="k" if strong else "none")
    if strong:
        axes[2].annotate(e["direction"], (m, list(KC).index(e["kind"])), textcoords="offset points", xytext=(4, 6), fontsize=7)
axes[2].set_yticks(range(5)); axes[2].set_yticklabels(["siren", "train horn", "horn", "reversing beeps", "chime"])
axes[2].set_ylim(-0.7, 4.7); axes[2].grid(alpha=.3)
axes[2].set_xlabel("Minutes after the start clap"); axes[2].set_title("Detected sounds (dot size = loudness above quiet; solid = clear direction, labelled)", fontsize=10)
plt.tight_layout(); plt.savefig(f"{d}/drive_overview.png", dpi=110)
