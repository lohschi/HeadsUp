#!/usr/bin/env python3
"""Runs the recorded drive's sound through Gemini, the same way the HeadsUp Sensor does live, and stores the answers
in the replay file, so the Recorded drive shows Gemini's sounds without a network or a key.

The replay keeps 129.5 s of the drive's audio (CarPilot/Replay/drive-replay-sound.m4a, the parts that play at normal
speed). This cuts it into 3 s clips, sends each to gemini-3.5-flash-lite with the sensor's prompt and schema
(HeadsUpSensor/GeminiScene.swift), and writes the answers into drive-replay.json as `gemini`: one entry per clip with
the replay time its clip ends, Gemini's sounds (label, category, loudness, SoundKind or null) and its summary.

This sends the drive's audio to Google (about 45 clips). The key comes from GEMINI_API_KEY or is asked for; it is
only sent in the x-goog-api-key header and never stored or printed.

    python3 Tools/drive-analysis/gemini_replay.py
"""
import base64
import getpass
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import wave

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
REPLAY = os.path.join(ROOT, "CarPilot", "Replay", "drive-replay.json")
SOUND = os.path.join(ROOT, "CarPilot", "Replay", "drive-replay-sound.m4a")
MODEL = "gemini-3.5-flash-lite"
CLIP = 3.0
RATE = 16000

# Same as HeadsUpSensor/GeminiScene.swift and CarPilot/Model/SoundKind.swift.
CATEGORIES = ["engine", "road", "vehicle", "siren_alarm", "horn", "speech", "music", "water", "wind_weather",
              "animal", "nature", "household", "machine_tool", "impact", "electronic", "other"]
KINDS = ["siren", "train", "screech", "horn", "reversing", "bike", "shout", "people", "help",
         "turnSignal", "chime", "engineKnock"]


def prompt(seconds, previous):
    p = (
        f"This is a {round(seconds)}-second audio clip from a microphone placed in a car or a room. It is for a "
        "deaf person who wants to know everything that can be heard around them.\n\n"
        "1. List every distinct sound you can hear, including quiet background sounds: engine, road or tyre noise, "
        "traffic, sirens, horns, people talking, shouting, music, radio, water running, rain, wind, birds, dogs, doors, "
        "footsteps, keyboard, beeps, and anything else. One entry per sound source. People speaking are an entry too "
        "(for example \"Woman speaking\"). Continuous background noise counts as well: if you hear a hum, rumble, hiss or "
        "drone, list it, with your best guess of its source (for example \"Engine rumble\" or \"Low hum\"). Do not invent "
        "sounds; only if it is truly silent, return an empty list.\n"
        "   - label: 2 to 4 words in English, for example \"Water running\" or \"Two people talking\".\n"
        "   - category: the closest category.\n"
        "   - loudness: faint, clear or loud.\n"
        "   - distance: near, far or unknown.\n"
        "   - kind: one of the listed values when the sound is exactly that (siren, train horn = train, screeching "
        "tyres = screech, car horn = horn, reversing beeps = reversing, bicycle bell = bike, shout, people = a group of "
        "people talking, turn signal = turnSignal, warning chime = chime, engine knocking = engineKnock, someone calling "
        "for help = help), otherwise none.\n"
        "2. Speech: list people speaking as a sound entry (for example \"Two people talking\"). Do not transcribe the "
        "words.\n"
        "3. engine_or_road_noise: true if a running engine or the road noise of a moving vehicle is audible.\n"
        "4. summary: one short sentence describing the scene."
    )
    if previous:
        p += f"\n\nThe previous clip, just before this one, was summarised as: \"{previous}\". Use the same labels for the same sounds."
    return p


SCHEMA = {
    "type": "OBJECT",
    "properties": {
        "sounds": {
            "type": "ARRAY",
            "items": {
                "type": "OBJECT",
                "properties": {
                    "label": {"type": "STRING"},
                    "category": {"type": "STRING", "enum": CATEGORIES},
                    "loudness": {"type": "STRING", "enum": ["faint", "clear", "loud"]},
                    "distance": {"type": "STRING", "enum": ["near", "far", "unknown"]},
                    "kind": {"type": "STRING", "enum": KINDS + ["none"]},
                },
                "required": ["label", "category", "loudness", "distance", "kind"],
                "propertyOrdering": ["label", "category", "loudness", "distance", "kind"],
            },
        },
        "engine_or_road_noise": {"type": "BOOLEAN"},
        "summary": {"type": "STRING"},
    },
    "required": ["sounds", "engine_or_road_noise", "summary"],
    "propertyOrdering": ["sounds", "engine_or_road_noise", "summary"],
}


def decode_audio():
    """The m4a as 16 kHz mono 16-bit samples (bytes), using macOS's afconvert."""
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "drive.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", SOUND, out], check=True)
        with wave.open(out) as w:
            assert w.getframerate() == RATE and w.getnchannels() == 1 and w.getsampwidth() == 2
            return w.readframes(w.getnframes())


def wav_bytes(pcm):
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(pcm)
    return buf.getvalue()


def ask(key, pcm, previous):
    seconds = len(pcm) / 2 / RATE
    body = {
        "contents": [{"role": "user", "parts": [
            {"text": prompt(seconds, previous)},
            {"inline_data": {"mime_type": "audio/wav", "data": base64.b64encode(wav_bytes(pcm)).decode()}},
        ]}],
        "generationConfig": {"responseMimeType": "application/json", "responseSchema": SCHEMA,
                             "temperature": 0, "maxOutputTokens": 2048},
    }
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent"
    for attempt in range(6):
        req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                     headers={"Content-Type": "application/json", "x-goog-api-key": key})
        try:
            with urllib.request.urlopen(req, timeout=40) as r:
                answer = json.load(r)
            text = answer["candidates"][0]["content"]["parts"][0]["text"]
            return json.loads(text)
        except urllib.error.HTTPError as e:
            message = e.read().decode(errors="replace")[:200]
            if e.code == 429:
                print(f"  rate limited, waiting 30 s ({attempt + 1}/6)")
                time.sleep(30)
                continue
            if e.code in (400, 401, 403):
                sys.exit(f"Gemini refused the request (HTTP {e.code}): {message}")
            print(f"  HTTP {e.code}, retrying: {message}")
        except (urllib.error.URLError, TimeoutError, KeyError, json.JSONDecodeError) as e:
            print(f"  {type(e).__name__}, retrying")
        time.sleep(3 + attempt * 2)
    sys.exit("Gemini didn't answer after 6 tries.")


def main():
    key = os.environ.get("GEMINI_API_KEY") or getpass.getpass("Gemini API key (not shown): ").strip()
    if not key:
        sys.exit("No key.")
    with open(REPLAY) as f:
        replay = json.load(f)
    pcm = decode_audio()
    bytes_per_s = 2 * RATE

    clips = []
    for seg in replay["audio"]["segments"]:
        length = seg["end"] - seg["start"]
        n = 0
        while n * CLIP < length - CLIP / 2:  # whole clips, plus a last one of at least half a clip
            a = seg["offset"] + n * CLIP
            b = seg["offset"] + min((n + 1) * CLIP, length)
            clips.append((seg["start"] + (b - seg["offset"]), a, b))
            n += 1

    print(f"{len(clips)} clips of up to {CLIP:.0f} s to {MODEL}")
    results, previous = [], None
    for i, (t, a, b) in enumerate(clips):
        chunk = pcm[int(a * bytes_per_s) // 2 * 2:int(b * bytes_per_s) // 2 * 2]
        r = ask(key, chunk, previous)
        previous = r.get("summary")
        sounds = [{"label": s["label"], "category": s["category"], "loudness": s["loudness"],
                   "kind": None if s["kind"] == "none" else s["kind"]} for s in r.get("sounds", [])]
        results.append({"t": round(t, 2), "clip": round(b - a, 2), "sounds": sounds, "summary": r.get("summary", "")})
        names = ", ".join(s["label"] + (f" [{s['kind']}]" if s["kind"] else "") for s in sounds) or "(nothing)"
        print(f"{i + 1:2}/{len(clips)}  t={t:7.1f} s  {names}")
        time.sleep(0.5)

    replay["gemini"] = results
    with open(REPLAY, "w") as f:
        json.dump(replay, f, separators=(",", ":"), sort_keys=True)
    print(f"Wrote {len(results)} Gemini answers into {os.path.relpath(REPLAY, ROOT)}.")


if __name__ == "__main__":
    main()
