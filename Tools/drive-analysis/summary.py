import csv, json, sys, collections
d = sys.argv[1]
KIND = {}
for k, labels, conf in [("siren", ["siren","ambulance_siren","police_siren","fire_engine_siren","civil_defense_siren","emergency_vehicle"], .45),
    ("train", ["train_horn","train_whistle"], .45), ("screech", ["vehicle_skidding"], .45), ("horn", ["car_horn","air_horn"], .6),
    ("reversing", ["reverse_beeps"], .6), ("bike", ["bicycle_bell"], .6), ("shout", ["shout","yell","screaming","children_shouting"], .6),
    ("people", ["crowd","chatter","cheering"], .6), ("turnSignal", ["tick","tick_tock","click"], .4), ("chime", ["beep","chime"], .4),
    ("engineKnock", ["engine_knocking"], .5)]:
    for l in labels: KIND[l] = (k, conf)
model = json.load(open(f"{d}/clock_model.json"))
def to_fr(n, t):  # time in file n -> time on the front-right clock
    m = model[n]; return (t - m["offset"]) / (1 + m["drift"])
top = {}
hits = collections.defaultdict(list)
for n in ["fl", "fr", "rear"]:
    c = collections.Counter()
    for r in csv.DictReader(open(f"{d}/class_{n}.csv")):
        t, lab, p = float(r["start"]), r["label"], float(r["confidence"])
        if p >= 0.3: c[lab] += 1
        if lab in KIND and p >= KIND[lab][1]:
            hits[KIND[lab][0]].append((round(to_fr(n, t) - 2.50, 1), n, lab, p))  # seconds after the start clap
    top[n] = c
print("Most common labels (windows with confidence >= 0.3):")
for n in ["fl", "fr", "rear"]:
    print(f"  {n:5s}", ", ".join(f"{l} {k}" for l, k in top[n].most_common(12)))
print("\nHeadsUp sounds above the app's thresholds (time = seconds after the start clap):")
for k, h in sorted(hits.items(), key=lambda kv: -len(kv[1])):
    by = collections.Counter(n for _, n, _, _ in h)
    times = sorted(set(int(t) for t, _, _, _ in h))
    print(f"  {k:12s} {len(h):4d} windows  (fl {by['fl']}, fr {by['fr']}, rear {by['rear']})  e.g. at {', '.join(f'{t//60}:{t%60:02d}' for t in times[:12])}{' …' if len(times)>12 else ''}")
json.dump({k: v for k, v in hits.items()}, open(f"{d}/hits.json", "w"))
