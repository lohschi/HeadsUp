import sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt, correlate
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000
x = {n: wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) for n in ["fl", "fr", "rear"]}
sos = butter(4, [300, 4000], "bandpass", fs=sr, output="sos")
rough = {"fl": 0.119, "rear": 0.316}
print("time(s)  fl-offset(ms) q    rear-offset(ms) q")
for t in range(10, 1440, 30):
    a = int(t * sr); L = int(3 * sr)
    ref = sosfiltfilt(sos, x["fr"][a:a+L])
    row = f"{t:6d}  "
    for n in ["fl", "rear"]:
        b = int((t + rough[n] - 0.05) * sr)
        s = sosfiltfilt(sos, x[n][b:b + L + int(0.1*sr)])
        c = correlate(s, ref, mode="valid", method="fft")
        i = int(np.argmax(np.abs(c)))
        q = abs(c[i]) / np.sqrt((ref**2).sum() * (s[i:i+L]**2).sum() + 1e-9)
        off = (b - a + i) / sr
        row += f"{off*1000:9.2f} {q:4.2f}   "
    print(row)
