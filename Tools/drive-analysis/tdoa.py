import json, sys, warnings, numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt, correlate
warnings.filterwarnings("ignore")
d = sys.argv[1]; sr = 48000; CLAP = 2.50
model = json.load(open(f"{d}/clock_model.json"))
x = {n: wavfile.read(f"{d}/audio/{n}.wav")[1].astype(np.float64) for n in ["fl", "fr", "rear"]}
sos = butter(4, [800, 6000], "bandpass", fs=sr, output="sos")
def file_time(n, t_common):  # seconds after clap -> seconds in file n
    m = model[n]; return (t_common + CLAP) * (1 + m["drift"]) + m["offset"]
def lag(n, t0, t1, maxlag=0.010):
    """Arrival time at phone n minus at front right, in ms, using the clap clock model as zero."""
    a = int(file_time("fr", t0) * sr); L = int((t1 - t0) * sr)
    ref = sosfiltfilt(sos, x["fr"][a:a+L])
    b = int(file_time(n, t0) * sr) - int(maxlag * sr)
    s = sosfiltfilt(sos, x[n][b:b + L + 2*int(maxlag*sr)])
    c = correlate(s, ref, mode="valid", method="fft")
    i = int(np.argmax(c)); q = c[i] / np.sqrt((ref**2).sum() * (s[i:i+L]**2).sum() + 1e-9)
    return (i - int(maxlag*sr)) / sr * 1000, q
# also: the claps themselves, which define zero
for name, t0, t1 in [("start clap", -0.15, 0.25), ("chime 0:15", 15, 20), ("horn 0:54 (loudest rear)", 54, 57),
                     ("horn 1:01 (loudest front right)", 61, 68), ("beeps 23:53 (loudest front left)", 1433, 1436),
                     ("beeps 24:00 (loudest front left)", 1440, 1442)]:
    out = []
    for n in ["fl", "rear"]:
        l, q = lag(n, t0, t1); out.append(f"{n}: {l:+6.2f} ms (q {q:.2f})")
    print(f"{name:34s} " + "   ".join(out))
