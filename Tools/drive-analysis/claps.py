import sys, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt
d = sys.argv[1]
names = ["fl", "fr", "rear"]
sos = butter(4, 1500, "highpass", fs=48000, output="sos")
def onsets(x, sr, t0, t1, k=6):
    a, b = int(t0*sr), int(min(t1*sr, len(x)))
    seg = sosfiltfilt(sos, x[a:b].astype(np.float64))
    hop = int(0.005*sr)
    n = len(seg)//hop
    e = np.sqrt((seg[:n*hop].reshape(n, hop)**2).mean(1)) + 1e-9
    db = 20*np.log10(e)
    # onset strength: jump vs. the previous 200 ms median
    base = np.array([np.median(db[max(0,i-40):max(1,i-2)]) for i in range(n)])
    jump = db - base
    out = []
    for i in np.argsort(-jump):
        if all(abs(i - j) > 100 for j, _, _ in out):
            out.append((i, jump[i], db[i]))
        if len(out) >= k: break
    return [(t0 + i*hop/sr, j, l) for i, j, l in sorted(out)]
for nm in names:
    sr, x = wavfile.read(f"{d}/{nm}.wav")
    dur = len(x)/sr
    print(f"== {nm}  {dur:.2f} s  peak {np.abs(x).max()}")
    print("  start:", ", ".join(f"{t:.2f}s(+{j:.0f}dB)" for t, j, l in onsets(x, sr, 0, 90)))
    print("  end:  ", ", ".join(f"{t:.2f}s(+{j:.0f}dB)" for t, j, l in onsets(x, sr, dur-90, dur)))
