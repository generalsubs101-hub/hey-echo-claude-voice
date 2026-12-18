"""Records what the speakers play (WASAPI loopback) for N seconds into voice-raw.wav.
Used once to capture Claude's own voice saying the wake greeting lines."""
import sys
import wave

import pyaudiowpatch as pyaudio

secs = int(sys.argv[1]) if len(sys.argv) > 1 else 120
out = sys.argv[2] if len(sys.argv) > 2 else "voice-raw.wav"
pa = pyaudio.PyAudio()
dev = pa.get_default_wasapi_loopback()
rate, ch = int(dev["defaultSampleRate"]), dev["maxInputChannels"]
w = wave.open(out, "wb"); w.setnchannels(ch); w.setsampwidth(2); w.setframerate(rate)
import time
start = time.time(); written = [0]
def cb(data, n, info, status):
    # Loopback delivers nothing while the speakers are silent: pad those gaps with silence.
    due = int((time.time() - start) * rate) - n
    if due > written[0] + rate // 10:
        w.writeframes(b"\0" * 2 * ch * (due - written[0])); written[0] = due
    w.writeframes(data); written[0] += n
    return (None, pyaudio.paContinue)
st = pa.open(format=pyaudio.paInt16, channels=ch, rate=rate, input=True,
             input_device_index=dev["index"], frames_per_buffer=1024, stream_callback=cb)
print(f"recording {secs}s from {dev['name']}", flush=True)
time.sleep(secs)
st.stop_stream()
w.close(); st.close(); pa.terminate()
print("done", flush=True)
