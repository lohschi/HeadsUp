# Stereo mix of the three phones, starting at the start clap: left = front left (+ half of the back phone),
# right = front right (+ half of the back phone). Lined up with the clock model, so it matches the replay timeline.
import json, sys, warnings, numpy as np
from scipy.io import wavfile
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50; DUR = 1447.0 + 3
model = json.load(open(f"{d}/clock_model.json"))
def track(n):
    x = wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float32) / 32768
    a = int(round(((0 + CLAP) * (1 + model[n]["drift"]) + model[n]["offset"]) * sr))
    y = x[a:a + int(DUR * sr)]
    return np.pad(y, (0, int(DUR * sr) - len(y)))
fl, fr, rear = track("fl"), track("fr"), track("rear")
L = fl + 0.5 * rear; R = fr + 0.5 * rear
peak = max(np.abs(L).max(), np.abs(R).max())
st = (np.stack([L, R], 1) / peak * 0.89 * 32767).astype(np.int16)
wavfile.write(f"{d}/drive-replay-stereo.wav", sr, st)
print("seconds", len(L) / sr, "peak", peak)

# Keep only the parts the replay plays at normal speed (around each sound), glued into one file, and record in
# drive-replay.json where each part sits in that file. Then: afconvert -f m4af -d aac -b 96000 -s 1 drive-replay-clips.wav drive-replay-sound.m4a
r = json.load(open(f"{d}/drive-replay.json"))
spans = sorted((max(0, e["start"] - 3.5), e["end"] + 1.5) for e in r["events"])
merged = []
for a, b in spans:
    if merged and a <= merged[-1][1] + 2: merged[-1][1] = max(merged[-1][1], b)
    else: merged.append([a, b])
x = st
parts, segs, off = [], [], 0.0
for a, b in merged:
    b = min(b, len(x) / sr)
    parts.append(x[int(a * sr):int(b * sr)])
    segs.append({"start": round(a, 2), "end": round(b, 2), "offset": round(off, 3)})
    off += (int(b * sr) - int(a * sr)) / sr
wavfile.write(f"{d}/drive-replay-clips.wav", sr, np.concatenate(parts))
r["audio"] = {"file": "drive-replay-sound", "segments": segs}
json.dump(r, open(f"{d}/drive-replay.json", "w"), separators=(",", ":"))
print("kept", round(off, 1), "s of sound in", len(segs), "parts")
