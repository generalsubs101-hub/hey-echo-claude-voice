"""Offline "Hey Echo" wake word for the Claude voice hotkey.

Listens on the default microphone with a tiny Vosk model. When it hears the phrase it drops
wake.trigger next to this file; voice-hotkey.ps1 picks that up and starts a voice session
(with live screen eyes). While a call is running (call-active.flag exists) the microphone is
released so the listener never hears the call itself.
"""
import json
import os
import sys
import time

import pyaudiowpatch as pyaudio
import pythoncom
import win32com.client
import winsound
from vosk import KaldiRecognizer, Model, SetLogLevel

HERE = os.path.dirname(os.path.abspath(__file__))
MODEL = os.path.join(HERE, "vosk-model-small-en-us-0.15")
TRIGGER = os.path.join(HERE, "wake.trigger")
CALL_FLAG = os.path.join(HERE, "call-active.flag")
LOG = os.path.join(HERE, "wake.log")

PHRASES = ("hey echo",)   # only the exact phrase wakes; "hi echo"/"a echo" stay in the grammar as decoys
WAKE_CONF = 0.9           # real "Hey Echo" scores 1.00; false wakes scored 0.5-0.83
# Restricted vocabulary: the phrase plus common words, so ordinary speech is not forced into "echo".
GRAMMAR = json.dumps([
    "hey echo", "hi echo", "a echo", "echo",
    "hey", "hi", "hello", "okay", "the", "a", "and", "i", "you", "it", "is", "what", "this", "that",
    "go", "yes", "no", "check", "call", "phone", "claude", "eco", "let", "get", "can", "do",
    "[unk]",
])
MIN_CONF = 0.75
# During a call: "thank you, goodbye" hangs up. Filler words keep normal talk from being forced into the phrase.
BYE_GRAMMAR = json.dumps([
    "thank you goodbye", "thanks goodbye", "thank you bye", "thank you", "goodbye", "bye", "thanks",
    "okay", "yes", "no", "the", "a", "and", "i", "you", "it", "is", "what", "this", "that", "do", "can",
    "go", "good", "see", "sir", "claude", "echo", "[unk]",
])
BYE_PHRASES = ("thank you goodbye", "thanks goodbye", "thank you bye")
RATE = 16000
CHUNK = 4000          # 0.25 s
COOLDOWN = 8          # seconds after a trigger before listening again
GREETING = "At your service, sir. Same session, or a new one?"
ANSWER_SECONDS = 6    # how long to wait for the spoken answer; silence = same session
ANSWER_GRAMMAR = json.dumps([
    "new", "new one", "new session", "fresh", "start over",
    "same", "same session", "same one", "resume", "continue", "last", "latest", "current", "old",
    "the", "a", "one", "session", "please", "sir", "[unk]",
])
NEW_WORDS = {"new", "fresh", "over"}
SAME_WORDS = {"same", "resume", "continue", "last", "latest", "current", "old"}


# Clips of Claude's own voice (cut from a recording of a voice call). Fallback: Windows voice.
CLIPS = {"greet": os.path.join(HERE, "voice", "greet.wav"),
         "resume": os.path.join(HERE, "voice", "same.wav"),
         "new": os.path.join(HERE, "voice", "new.wav")}


def no_duck():
    """Opt this process out of Windows ducking (which cuts other sounds by 80% during a call),
    so the clips play exactly as loud as Claude's own voice."""
    try:
        import io, wave as _w
        from pycaw.pycaw import AudioUtilities
        buf = io.BytesIO(); f = _w.open(buf, "wb")
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(16000); f.writeframes(b"\0" * 3200); f.close()
        winsound.PlaySound(buf.getvalue(), winsound.SND_MEMORY)   # creates this process's audio session
        pythoncom.CoInitialize()
        for sess in AudioUtilities.GetAllSessions():
            if sess.ProcessId == os.getpid():
                sess._ctl.SetDuckingPreferences(1)
                sess.SimpleAudioVolume.SetMasterVolume(1.0, None)
        log("Ducking opt-out set.")
    except Exception as e:
        log(f"Ducking opt-out failed: {e!r}")


def speak(clip, text, wait=True):
    if os.path.exists(CLIPS[clip]):
        flags = winsound.SND_FILENAME | (0 if wait else winsound.SND_ASYNC)
        winsound.PlaySound(CLIPS[clip], flags)
    else:
        say(text)


def say(text):
    pythoncom.CoInitialize()
    v = win32com.client.Dispatch("SAPI.SpVoice")
    for t in v.GetVoices():   # David: deeper, closer to a butler voice
        if "David" in t.GetDescription():
            v.Voice = t
    v.Rate = 1
    v.Speak(text)


def ask_mode(pa, model):
    """Greets, asks same/new session, and returns 'resume' or 'new' from the spoken answer."""
    speak("greet", GREETING)
    stream = pa.open(format=pyaudio.paInt16, channels=1, rate=RATE, input=True, frames_per_buffer=CHUNK)
    rec = KaldiRecognizer(model, RATE, ANSWER_GRAMMAR)
    mode = None
    try:
        until = time.time() + ANSWER_SECONDS
        while time.time() < until and not mode:
            data = stream.read(CHUNK, exception_on_overflow=False)
            done = rec.AcceptWaveform(data)
            text = json.loads(rec.Result())["text"] if done else json.loads(rec.PartialResult())["partial"]
            words = set(text.split())
            if words & NEW_WORDS:
                mode = "new"
            elif words & SAME_WORDS:
                mode = "resume"
    finally:
        stream.stop_stream(); stream.close()
    log(f"Answer: {mode or 'none (default same session)'}")
    mode = mode or "resume"
    # Start the call at once; the confirmation plays while it connects.
    with open(TRIGGER, "w") as f:
        f.write(mode)
    speak(mode, "New session, coming up." if mode == "new" else "Right away, sir.", wait=False)
    return mode


def log(msg):
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S  ") + msg + "\n")


def heard(result):
    words = result.get("result") or []
    text = " ".join(w["word"] for w in words)
    for p in PHRASES:
        if p in text:
            hits = [w for w in words if w["word"] in p.split()]
            conf = min((w["conf"] for w in hits), default=0)
            return conf >= WAKE_CONF, text, conf
    return False, text, 0


def main():
    SetLogLevel(-1)
    no_duck()
    model = Model(MODEL)
    pa = pyaudio.PyAudio()
    log("Listening for 'Hey Echo'.")
    stream = None
    rec = None
    mode = None
    while True:
        want = "call" if os.path.exists(CALL_FLAG) else "idle"
        if want != mode:                 # switch vocabulary: wake word when idle, goodbye during a call
            mode = want
            rec = None
        if not stream:
            try:
                stream = pa.open(format=pyaudio.paInt16, channels=1, rate=RATE, input=True,
                                 frames_per_buffer=CHUNK)
            except OSError as e:
                log(f"Microphone not available: {e}")
                time.sleep(5)
                continue
        if rec is None:
            rec = KaldiRecognizer(model, RATE, BYE_GRAMMAR if mode == "call" else GRAMMAR)
            rec.SetWords(True)
        data = stream.read(CHUNK, exception_on_overflow=False)
        if mode == "call":
            if rec.AcceptWaveform(data):
                res = json.loads(rec.Result())
                words = res.get("result") or []
                text = " ".join(w["word"] for w in words)
                if any(p in text for p in BYE_PHRASES):
                    conf = min(w["conf"] for w in words if w["word"] in ("thank", "you", "thanks", "goodbye", "bye"))
                    if conf >= MIN_CONF:
                        log(f"Goodbye: '{text}' conf={conf:.2f}")
                        with open(TRIGGER, "w") as f:
                            f.write("end")
                        rec = None
                        time.sleep(COOLDOWN)
                    else:
                        log(f"Ignored goodbye (low confidence): '{text}' conf={conf:.2f}")
            continue
        if rec.AcceptWaveform(data):
            ok, text, conf = heard(json.loads(rec.Result()))
            if ok:
                log(f"Wake: '{text}' conf={conf:.2f}")
                stream.stop_stream(); stream.close(); stream = None
                rec = None
                ask_mode(pa, model)
                time.sleep(COOLDOWN)
            elif conf:
                log(f"Ignored (low confidence): '{text}' conf={conf:.2f}")


if __name__ == "__main__":
    if "--once" in sys.argv:   # quick self-test: load model and exit
        SetLogLevel(-1); Model(MODEL); print("model ok"); sys.exit(0)
    while True:
        try:
            main()
        except Exception as e:   # never die silently; restart after a pause
            log(f"Crashed: {e!r}; restarting")
            time.sleep(5)
