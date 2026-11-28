import json, sys, math
d = sys.argv[1]
route = json.load(open(f"{d}/route.json"))
per_sec = json.load(open(f"{d}/start_events.json"))
events_all = json.load(open(f"{d}/events.json"))
# Seconds where a beep was heard are beeps; "horn" seconds at the same moment are the classifier mistaking the beeps.
beep_secs = {e["t"] for e in per_sec if e["kind"] == "reversing"}
rows = [e for e in per_sec if e["kind"] == "reversing"]
rows += [e for e in per_sec if e["kind"] == "horn" and e["t"] not in beep_secs and e["t"] >= 100]   # 1:57 and later
# the clear car_horn at 2:18.5–2:19 was listed with the beeps (rear phone heard beeps too); count it as a horn
for e in rows:
    if 138 <= e["t"] <= 139.5: e["kind"] = "horn"
# end of the drive: the strong beeps at 23:53–24:02 from the full analysis
for e in events_all:
    if e["start"] > 1400 and e["kind"] == "reversing":
        rows.append({"t": e["start"], "kind": "reversing", "bearing": e["bearing"], "strength": e["strength"],
                     "prominence": max(e["prominence"].values()), "end": e["end"]})
rows.sort(key=lambda e: e["t"])
def close(a, b):
    return abs(((a - b) + 180) % 360 - 180) <= 50
merged = []
for e in rows:
    end = e.get("end", e["t"] + 1.0)
    clear = e["strength"] >= 0.15
    if merged:
        m = merged[-1]
        if m["kind"] == e["kind"] and e["t"] - m["end"] <= 1.0 and (m["bearing"] is None) == (not clear) and (not clear or close(m["bearing"], e["bearing"])):
            m["end"] = max(m["end"], end); m["prominence"] = max(m["prominence"], e["prominence"])
            m["_b"].append((e["bearing"], e["strength"])); continue
    merged.append({"kind": e["kind"], "start": e["t"], "end": end, "bearing": e["bearing"] if clear else None,
                   "prominence": e["prominence"], "_b": [(e["bearing"], e["strength"])]})
for m in merged:
    bs = m.pop("_b")
    if m["bearing"] is not None:
        x = sum(math.sin(math.radians(b)) for b, _ in bs); y = sum(math.cos(math.radians(b)) for b, _ in bs)
        m["bearing"] = round((math.degrees(math.atan2(x, y)) + 360) % 360)
    m["strength"] = round(sum(s for _, s in bs) / len(bs), 2)
    m["start"] = round(m["start"], 1); m["end"] = round(m["end"], 1); m["prominence"] = round(m["prominence"], 1)
# The horn when leaving Enhuberstraße (1:10.8): a short, very tonal burst the front-right phone's classifier called
# "air horn" (0.82); it was hidden among the reversing beeps. Direction from loudness, 300–3000 Hz (find_horn.py).
merged.append({"kind": "horn", "start": 70.6, "end": 71.8, "bearing": 161, "prominence": 18.0, "strength": 0.27})
merged.sort(key=lambda m: m["start"])
replay = {
    "title": "Enhuberstraße → Garching Forschungszentrum",
    "note": "Recorded with three iPhones (front left, front right, back row middle). Sounds and directions are from the recordings; the position on the route is estimated (constant speed between leaving and arriving).",
    "duration": 1447.0,          # start clap to end clap
    "startAt": 64.0,             # the replay starts here: ~5 s of the truck's beeps, then the horn as we leave
    "moveStart": 80.0,           # leaving the parking spot (1:20)
    "moveEnd": 1430.0,           # arriving (23:50)
    "route": route["coords"],
    "events": merged,
}
json.dump(replay, open(f"{d}/drive-replay.json", "w"), separators=(",", ":"))
fmt = lambda s: f"{int(s)//60}:{s%60:04.1f}"
dirs = ["ahead", "ahead right", "right", "behind right", "behind", "behind left", "left", "ahead left"]
for m in merged:
    print(f"{fmt(m['start'])}–{fmt(m['end'])}  {m['kind']:9s}  {dirs[int(round(m['bearing']/45))%8] if m['bearing'] is not None else 'around':12s} {m['prominence']:5.1f} dB  strength {m['strength']}")
print(len(merged), "events,", len(route["coords"]), "route points")
