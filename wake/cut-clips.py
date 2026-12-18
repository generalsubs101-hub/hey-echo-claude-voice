"""Cuts voice-raw.wav into speech segments, transcribes each with Vosk, and saves the ones that
match the wake lines as voice/greet.wav, voice/same.wav, voice/new.wav."""
import json
import os
import sys
import wave

import numpy as np
from vosk import KaldiRecognizer, Model, SetLogLevel

HERE = os.path.dirname(os.path.abspath(__file__))
src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "voice-raw.wav")
w = wave.open(src)
rate, ch = w.getframerate(), w.getnchannels()
x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).reshape(-1, ch)
mono = x.mean(axis=1)

win = rate // 50                                   # 20 ms
rms = np.sqrt(np.convolve(mono.astype(np.float64) ** 2, np.ones(win) / win, mode="same"))
loud = rms > max(150, rms.max() * 0.03)
segs, start, quiet = [], None, 0
gap = int(rate * 0.9)                              # a pause this long ends a segment
for i in range(0, len(loud), win):
    if loud[i]:
        start = i if start is None else start; quiet = 0
    elif start is not None:
        quiet += win
        if quiet >= gap:
            segs.append((start, i - quiet + win)); start = None; quiet = 0
if start is not None:
    segs.append((start, len(loud)))

SetLogLevel(-1)
model = Model(os.path.join(HERE, "vosk-model-small-en-us-0.15"))
want = {"greet": ("service",), "same": ("right away", "right of way"), "new": ("coming up", "come in up")}
os.makedirs(os.path.join(HERE, "voice"), exist_ok=True)
found = {}
for a, b in segs:
    if (b - a) / rate < 0.4:
        continue
    pad = int(rate * 0.15)
    a, b = max(0, a - pad), min(len(mono), b + pad)
    m16 = np.interp(np.arange(0, b - a, rate / 16000), np.arange(b - a), mono[a:b]).astype(np.int16)
    r = KaldiRecognizer(model, 16000); r.AcceptWaveform(m16.tobytes())
    text = json.loads(r.FinalResult())["text"]
    print(f"{a / rate:6.1f}s {(b - a) / rate:4.1f}s  {text}")
    for key, keys in want.items():
        if any(k in text for k in keys):
            found[key] = (a, b)                    # latest take wins
for key, (a, b) in found.items():
    out = wave.open(os.path.join(HERE, "voice", key + ".wav"), "wb")
    out.setnchannels(ch); out.setsampwidth(2); out.setframerate(rate)
    out.writeframes(x[a:b].tobytes()); out.close()
print("saved:", sorted(found))
