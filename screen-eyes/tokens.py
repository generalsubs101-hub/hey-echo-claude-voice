"""Token counter in the bottom-right corner during summoned voice calls.

Started by watch.py when watch.flag appears; quits by itself when the flag is gone.
Counts the tokens of the Claude Code session that claimed the call (watch.flag "session"),
read from that session's transcript (~/.claude/projects/*/<session>.jsonl), since the call began.
It cannot see the voice assistant's own tokens: the Claude app does not expose them.

    tokens.py --test N [session-id]   show it for N seconds without a call (counts the last 30 min)
"""
import ctypes
import ctypes.wintypes as wt
import glob
import json
import os
import sys
import time
import tkinter as tk
from datetime import datetime

from PIL import Image, ImageDraw, ImageFont, ImageTk

HERE = os.path.dirname(os.path.abspath(__file__))
FLAG = os.path.join(HERE, "watch.flag")
LOCK = os.path.join(HERE, "tokens.pid")
PROJECTS = os.path.join(os.path.expanduser("~"), ".claude", "projects")

W, H, S = 150, 56, 3          # size (logical px) and render scale
MARGIN = 10
KEY = "#010101"
BG, ORANGE, LIGHT, TXT, DIM = (31, 30, 29), (217, 119, 87), (240, 160, 120), (245, 244, 238), (156, 152, 142)
TEST = len(sys.argv) > 2 and sys.argv[1] == "--test"
TEST_UNTIL = time.time() + float(sys.argv[2]) if TEST else 0
TEST_SESSION = sys.argv[3] if TEST and len(sys.argv) > 3 else None

u32 = ctypes.windll.user32


def work_area():
    r = wt.RECT()
    u32.SystemParametersInfoW(0x30, 0, ctypes.byref(r), 0)
    return r.left, r.top, r.right, r.bottom


BUDGET_FILE = os.path.join(HERE, "token-budget.txt")
DEFAULT_BUDGET = 10_000_000   # tokens per call that count as 100%


def budget():
    """Per-call budget the percentages are measured against: first number in token-budget.txt, else 10M."""
    try:
        for line in open(BUDGET_FILE, encoding="utf-8"):
            line = line.split("#")[0].strip().replace(",", "").replace("_", "")
            if line:
                return max(1, int(float(line)))
    except (OSError, ValueError):
        pass
    return DEFAULT_BUDGET


def short(n):
    return f"{n / 1e6:.1f}M" if n >= 1e6 else f"{n / 1e3:.1f}k" if n >= 1e3 else str(n)


class Counter:
    """Sums usage in one transcript since a start time, reading only new lines each time."""

    def __init__(self):
        self.path, self.pos, self.start = None, 0, 0.0
        self.msgs = {}   # message id -> (in, out); streamed entries repeat an id, the last one wins

    def reset(self, path, start):
        self.path, self.pos, self.start, self.msgs = path, 0, start, {}

    def totals(self):
        if self.path and os.path.exists(self.path):
            with open(self.path, encoding="utf-8", errors="ignore") as f:
                f.seek(self.pos)
                for line in f:
                    if '"usage"' not in line:
                        continue
                    try:
                        e = json.loads(line)
                        ts = datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
                        if ts < self.start:
                            continue
                        m = e["message"]; u = m["usage"]
                        tin = u.get("input_tokens", 0) + u.get("cache_creation_input_tokens", 0) + u.get("cache_read_input_tokens", 0)
                        self.msgs[m.get("id") or e.get("uuid")] = (tin, u.get("output_tokens", 0), ts)
                    except (KeyError, ValueError, TypeError):
                        continue
                self.pos = f.tell()
        tin = sum(v[0] for v in self.msgs.values())
        tout = sum(v[1] for v in self.msgs.values())
        return tin, tout

    def per_minute(self, window=120):
        """Burn speed: tokens per minute over the last `window` seconds (or since the call began)."""
        now = time.time()
        span = min(window, max(30, now - self.start))
        used = sum(v[0] + v[1] for v in self.msgs.values() if v[2] >= now - span)
        return used * 60 / span


def flame(d, x, y):
    d.polygon([(x * S, (y + 6) * S), ((x + 3) * S, (y - 5) * S), ((x + 6) * S, (y + 6) * S)], fill=ORANGE)
    d.ellipse([x * S, (y + 1) * S, (x + 6) * S, (y + 8) * S], fill=ORANGE)
    d.ellipse([(x + 1.8) * S, (y + 3.5) * S, (x + 4.2) * S, (y + 7.5) * S], fill=LIGHT)


class Panel:
    def __init__(self):
        self.root = tk.Tk()
        self.root.overrideredirect(True)
        self.root.attributes("-topmost", True, "-transparentcolor", KEY, "-alpha", 0.0)
        self.root.configure(bg=KEY)
        _, _, r, b = work_area()
        self.root.geometry(f"{W}x{H}+{r - W - MARGIN}+{b - H - MARGIN}")
        self.label = tk.Label(self.root, bg=KEY, bd=0, highlightthickness=0)
        self.label.pack()
        self.root.update_idletasks()
        hwnd = u32.GetParent(self.root.winfo_id())
        ex = u32.GetWindowLongW(hwnd, -20)
        u32.SetWindowLongW(hwnd, -20, ex | 0x80000 | 0x20 | 0x80 | 0x08000000)   # layered, click-through, tool, no-activate
        try:
            self.fb = ImageFont.truetype("segoeuib.ttf", 10 * S)
            self.fr = ImageFont.truetype("segoeui.ttf", 9 * S)
        except OSError:
            self.fb = self.fr = ImageFont.load_default()
        self.counter = Counter()
        self.session = None
        self.alpha, self.closing = 0.0, False
        self.last_read = 0.0
        self.tin = self.tout = 0
        self.call_start = time.time()
        self.tick()
        self.root.mainloop()

    def read_flag(self):
        if TEST:
            return TEST_SESSION or self.latest_session(), time.time() - 1800
        try:
            w = json.load(open(FLAG, encoding="utf-8-sig"))
            return w.get("session") or None, os.stat(FLAG).st_ctime   # creation time = call start
        except (OSError, ValueError):
            return None, time.time()

    @staticmethod
    def latest_session():
        files = glob.glob(os.path.join(PROJECTS, "*", "*.jsonl"))
        return os.path.splitext(os.path.basename(max(files, key=os.path.getmtime)))[0] if files else None

    def refresh(self):
        sid, start = self.read_flag()
        self.call_start = start
        if sid and sid != self.session:
            found = glob.glob(os.path.join(PROJECTS, "*", sid + ".jsonl"))
            self.session = sid
            self.counter.reset(found[0] if found else None, start)
        if self.session:
            self.tin, self.tout = self.counter.totals()

    def draw(self):
        img = Image.new("RGB", (W * S, H * S), (1, 1, 1))
        d = ImageDraw.Draw(img)
        d.rounded_rectangle([0, 0, W * S - 1, H * S - 1], radius=10 * S, fill=BG, outline=ORANGE, width=S)
        flame(d, 10, 8)
        d.text((22 * S, 3 * S), f"{short(self.tin + self.tout)} tokens", font=self.fb, fill=TXT)
        mins = int((time.time() - self.call_start) // 60)
        d.text((10 * S, 21 * S), f"in {short(self.tin)}  out {short(self.tout)}  {mins}m", font=self.fr, fill=DIM)
        rate = self.counter.per_minute() if self.session else 0
        used = (self.tin + self.tout) * 100 / budget()
        d.text((10 * S, 36 * S), f"Burning {rate * 100 / budget():.1f}%/min", font=self.fb, fill=LIGHT)
        u_txt = f"{used:.0f}% used"
        d.text(((W - 10) * S - d.textlength(u_txt, font=self.fr), 37 * S), u_txt, font=self.fr, fill=DIM)
        return img.resize((W, H), Image.LANCZOS)

    def tick(self):
        now = time.time()
        if now - self.last_read > 2:
            self.last_read = now
            if not os.path.exists(FLAG) and now > TEST_UNTIL:
                self.closing = True
            else:
                self.refresh()
            self.photo = ImageTk.PhotoImage(self.draw())
            self.label.configure(image=self.photo)
        self.alpha = max(0.0, min(0.96, self.alpha + (-0.08 if self.closing else 0.08)))
        self.root.attributes("-alpha", self.alpha)
        if self.closing and self.alpha <= 0:
            self.root.destroy()
            return
        self.root.after(30, self.tick)


def already_running():
    try:
        pid = int(open(LOCK).read())
        h = ctypes.windll.kernel32.OpenProcess(0x1000, False, pid)
        if h:
            code = wt.DWORD()
            ctypes.windll.kernel32.GetExitCodeProcess(h, ctypes.byref(code))
            ctypes.windll.kernel32.CloseHandle(h)
            return code.value == 259
    except (OSError, ValueError):
        pass
    return False


if __name__ == "__main__":
    if not already_running():
        open(LOCK, "w").write(str(os.getpid()))
        try:
            Panel()
        finally:
            try:
                os.remove(LOCK)
            except OSError:
                pass
