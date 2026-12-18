"""Live screen eyes for summoned voice calls.

Runs in the background (Startup shortcut "Claude screen watch"). While watch.flag exists (a call
started by Hey Echo or Ctrl+Alt+C), it grabs the screen every second and keeps the frames that
changed in live/, for the last few minutes. When the call ends, every frame is deleted.

`watch.py --sheet` (called by look-hook.ps1 on each spoken turn) builds live/recent.png: a grid of
the frames since the previous turn, each labelled with how long ago it was, so Claude sees what
happened on screen between turns, not just the current moment.
"""
import ctypes
import ctypes.wintypes as wt
import os
import re
import shutil
import sys
import time

import mss
from PIL import Image, ImageChops, ImageDraw, ImageFont, ImageStat

HERE = os.path.dirname(os.path.abspath(__file__))
FLAG = os.path.join(HERE, "watch.flag")
LIVE = os.path.join(HERE, "live")
LAST_TURN = os.path.join(LIVE, "last-turn.txt")
SHEET = os.path.join(LIVE, "recent.png")

INTERVAL = 1.0        # seconds between grabs
KEEP_SECONDS = 300    # rolling window
CHANGE = 0.002        # share of pixels that must change (0.2% = a line of new text) to keep a frame
HEARTBEAT = 15        # keep a frame at least this often even if nothing changed
FRAME_W = 960         # stored frame width
SHEET_MAX = 9         # most frames in one sheet (3x3)

# Watch and speak up: a new window (or a window renamed) whose title says something happened.
ALERT = os.path.join(HERE, "alert.txt")
EVENT = re.compile(r"(?i)\b(error|failed|failure|exception|crash(ed)?|not responding|warning|"
                   r"complete[d]?|finished|downloaded|download complete|done|succeeded|success)\b")
IGNORE_APPS = {"claude.exe", "explorer.exe", "searchhost.exe", "shellexperiencehost.exe",
               "textinputhost.exe", "powershell.exe", "python.exe", "pythonw.exe"}
ALERT_GAP = 20        # seconds between alerts
u32 = ctypes.windll.user32
k32 = ctypes.windll.kernel32


def windows():
    """Visible top-level windows with a title: {hwnd: (title, exe name)}."""
    found = {}

    def cb(h, _):
        if u32.IsWindowVisible(h):
            n = u32.GetWindowTextLengthW(h)
            if n:
                buf = ctypes.create_unicode_buffer(n + 1)
                u32.GetWindowTextW(h, buf, n + 1)
                pid = wt.DWORD()
                u32.GetWindowThreadProcessId(h, ctypes.byref(pid))
                exe = ""
                hp = k32.OpenProcess(0x1000, False, pid.value)
                if hp:
                    pb = ctypes.create_unicode_buffer(260); sz = wt.DWORD(260)
                    if k32.QueryFullProcessImageNameW(hp, 0, pb, ctypes.byref(sz)):
                        exe = os.path.basename(pb.value).lower()
                    k32.CloseHandle(hp)
                found[h] = (buf.value, exe)
        return True
    u32.EnumWindows(ctypes.WINFUNCTYPE(ctypes.c_bool, wt.HWND, wt.LPARAM)(cb), 0)
    return found


class Watcher:
    def __init__(self):
        self.seen = None
        self.last_alert = 0
        self.said = set()

    def reset(self):
        self.seen = None
        self.said.clear()

    def check(self):
        now = windows()
        if self.seen is None:            # call just started: what is already open is not news
            self.seen = now
            return
        for h, (title, exe) in now.items():
            old = self.seen.get(h)
            if old == (title, exe) or exe in IGNORE_APPS or not EVENT.search(title):
                continue
            if old and EVENT.search(old[0]):
                continue                 # it already said that
            key = (exe, title)
            if key in self.said or time.time() - self.last_alert < ALERT_GAP:
                continue
            self.said.add(key); self.last_alert = time.time()
            what = "A new window appeared" if not old else "A window changed its title"
            with open(ALERT, "w", encoding="utf-8") as f:
                f.write(f"[screen-watch, automatic] {what}: \"{title}\" ({exe or 'unknown app'}). "
                        "Look at the screen and tell me briefly, out loud, what happened and what I should do. "
                        "If it doesn't matter, just say so in a few words.")
        self.seen = now


def frames():
    if not os.path.isdir(LIVE):
        return []
    return sorted((float(f[:-4]), os.path.join(LIVE, f)) for f in os.listdir(LIVE) if f.endswith(".jpg"))


def start_overlay(name):
    """Starts a helper window (tokens.py) that lives while watch.flag exists."""
    import subprocess
    pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
    try:
        return subprocess.Popen([pyw if os.path.exists(pyw) else sys.executable, os.path.join(HERE, name)],
                                creationflags=0x08000000)   # no console window
    except OSError:
        return None


def record():
    last_img, last_kept = None, 0
    watcher = Watcher()
    tokens = None
    with mss.MSS() as sct:
        mon = sct.monitors[1]
        while True:
            if not os.path.exists(FLAG):
                if os.path.isdir(LIVE):
                    shutil.rmtree(LIVE, ignore_errors=True)   # call over: forget everything
                last_img = None
                watcher.reset()
                time.sleep(1)
                continue
            os.makedirs(LIVE, exist_ok=True)
            if tokens is None or tokens.poll() is not None:   # token counter, bottom-right; quits when the flag goes
                tokens = start_overlay("tokens.py")
            now = time.time()
            try:
                watcher.check()
            except Exception as e:
                with open(os.path.join(HERE, "watch.log"), "a") as f:
                    f.write(time.strftime("%Y-%m-%d %H:%M:%S  watcher: ") + repr(e) + "\n")
            shot = sct.grab(mon)
            img = Image.frombytes("RGB", shot.size, shot.rgb)
            img = img.resize((FRAME_W, FRAME_W * img.height // img.width), Image.BILINEAR)
            small = img.resize((480, 270)).convert("L")
            if last_img is None:
                diff = 1.0
            else:   # share of pixels that changed clearly (ignores video noise and anti-aliasing)
                d = ImageChops.difference(small, last_img).point(lambda v: 255 if v > 24 else 0)
                diff = ImageStat.Stat(d).mean[0] / 255
            if diff >= CHANGE or now - last_kept >= HEARTBEAT:
                img.save(os.path.join(LIVE, f"{now:.2f}.jpg"), quality=70)
                last_img, last_kept = small, now
            for t, path in frames():
                if now - t > KEEP_SECONDS:
                    os.remove(path)
            time.sleep(max(0.05, INTERVAL - (time.time() - now)))


def sheet():
    """Grid of frames since the last turn (evenly picked if many). Prints its path, or nothing."""
    now = time.time()
    since = now - 60
    if os.path.exists(LAST_TURN):
        try:
            since = max(now - KEEP_SECONDS, float(open(LAST_TURN).read().strip()))
        except ValueError:
            pass
    os.makedirs(LIVE, exist_ok=True)
    open(LAST_TURN, "w").write(f"{now:.2f}")
    picked = [(t, p) for t, p in frames() if t >= since]
    if len(picked) < 2:
        return
    if len(picked) > SHEET_MAX:
        step = (len(picked) - 1) / (SHEET_MAX - 1)
        picked = [picked[round(i * step)] for i in range(SHEET_MAX)]
    cols = 3 if len(picked) > 4 else 2
    rows = -(-len(picked) // cols)
    tw = 640
    th = tw * 9 // 16
    out = Image.new("RGB", (cols * tw, rows * (th + 22)), (20, 20, 20))
    draw = ImageDraw.Draw(out)
    try:
        font = ImageFont.truetype("segoeuib.ttf", 15)
    except OSError:
        font = ImageFont.load_default()
    for i, (t, p) in enumerate(picked):
        x, y = (i % cols) * tw, (i // cols) * (th + 22)
        out.paste(Image.open(p).resize((tw, th)), (x, y + 22))
        draw.text((x + 6, y + 3), f"{i + 1}.  {now - t:.0f}s ago", fill=(240, 160, 120), font=font)
    out.save(SHEET)
    print(f"recent={SHEET} frames={len(picked)} span={now - picked[0][0]:.0f}s")


if __name__ == "__main__":
    if "--sheet" in sys.argv:
        sheet()
    else:
        while True:
            try:
                record()
            except Exception as e:   # keep running; log next to the script
                with open(os.path.join(HERE, "watch.log"), "a") as f:
                    f.write(time.strftime("%Y-%m-%d %H:%M:%S  ") + repr(e) + "\n")
                time.sleep(5)
