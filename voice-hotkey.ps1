# Ctrl+Alt+C toggles a voice chat in the Claude desktop app.
#   No call running: opens a new session and starts voice.
#   Call running:    ends the call.
# Run with -Check to list what it can see, without clicking anything.
param([switch]$Check)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @"
using System;
using System.Windows.Forms;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
public static class Native {
    [StructLayout(LayoutKind.Sequential)]
    public struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern int GetMessage(out MSG m, IntPtr h, uint min, uint max);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    // Sends a window to the back without activating it (NOSIZE|NOMOVE|NOACTIVATE).
    public static void ToBack(IntPtr h) { SetWindowPos(h, new IntPtr(1), 0, 0, 0, 0, 0x0013); }
    // Windows only lets the active app change focus; a tap of Alt lifts that lock.
    public static void GiveFocus(IntPtr h) { keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero); SetForegroundWindow(h); }
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);
    // Fully transparent windows still run and accept automated clicks, but cannot be seen.
    public static int Hide(IntPtr h) {
        int old = GetWindowLong(h, -20);
        SetWindowLong(h, -20, old | 0x80000);
        SetLayeredWindowAttributes(h, 0, 0, 2);
        return old;
    }
    public static void Unhide(IntPtr h, int old) {
        SetLayeredWindowAttributes(h, 0, 255, 2);
        SetWindowLong(h, -20, old);
    }
}

// Animated status pill at the top centre (under the laptop camera), always on top, that never takes focus and receives the hotkey.
public class Banner : Form {
    public bool Pressed, Clicked;
    string msg = "";
    System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    Timer tick = new Timer();
    float phase;
    bool hiding;
    int baseTop, curTop;
    double op;   // overall opacity, applied when the frame is pushed to the screen
    Color accent = Color.FromArgb(217, 119, 87);
    // Glowing capsule eyes in the right corner while Claude watches the screen; they follow the cursor.
    public static volatile bool Watching;
    float eyesA;                          // eyes fade 0..1
    float eyeX, eyeY;                     // smoothed look direction
    double nextBlink = 3, blinkStart = -1;
    Random rnd = new Random();

    public Banner() {
        FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
        Cursor = Cursors.Hand;
        BackColor = Color.FromArgb(31, 30, 29);
        Width = 210; Height = 34;
        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        const int NudgeRight = 188;   // shift right so it lines up under the camera
        Left = wa.Left + (wa.Width - Width) / 2 + NudgeRight;
        baseTop = wa.Top;   // flush with the top edge, like a notch
        TopMost = true;
        Top = baseTop; curTop = baseTop;
        Font = new Font("Segoe UI Semibold", 9.5f);
        tick.Interval = 15; tick.Tick += OnTick; tick.Start();
    }

    // Runs the banner on its own UI thread, so slow work in the script never stalls the animation.
    public static Banner Launch() {
        Banner b = null;
        System.Threading.ManualResetEvent ready = new System.Threading.ManualResetEvent(false);
        System.Threading.Thread t = new System.Threading.Thread(() => {
            b = new Banner(); IntPtr h = b.Handle; ready.Set(); Application.Run();
        });
        t.SetApartmentState(System.Threading.ApartmentState.STA); t.IsBackground = true; t.Start();
        ready.WaitOne();
        return b;
    }
    public bool RegisterHotkey() {
        return (bool)Invoke(new Func<bool>(() => Native.RegisterHotKey(Handle, 1, 0x4003, 0x43)));  // Ctrl+Alt+C, no repeat
    }
    protected override void OnClick(EventArgs e) { Clicked = true; base.OnClick(e); }

    public string Message {
        get { return msg; }
        set {
            if (InvokeRequired) { BeginInvoke(new Action(() => Message = value)); return; }
            if (value != msg) msg = value ?? "";
        }
    }
    public void FadeIn() {
        if (InvokeRequired) { BeginInvoke(new Action(FadeIn)); return; }
        hiding = false;
        if (!Visible) { op = 0; curTop = baseTop - Height; Show(); }
    }
    public void FadeOut() {
        if (InvokeRequired) { BeginInvoke(new Action(FadeOut)); return; }
        if (Visible) hiding = true;
    }

    static Color Target(string m) {
        // Claude app palette: warm dark surface, terracotta accent.
        if (m.StartsWith("Talking")) return Color.FromArgb(240, 160, 120);   // light terracotta
        if (m.StartsWith("Listening")) return Color.FromArgb(217, 119, 87);  // Claude orange #D97757
        if (m.StartsWith("Working")) return Color.FromArgb(204, 160, 110);   // warm tan
        if (m.StartsWith("Starting")) return Color.FromArgb(217, 119, 87);
        if (m.StartsWith("Needs")) return Color.FromArgb(224, 96, 80);       // warm red
        return Color.FromArgb(156, 152, 142);                                // warm grey
    }
    static int Mix(int a, int b, float t) { return (int)(a + (b - a) * t); }

    void OnTick(object s, EventArgs e) {
        if (!Visible) return;
        phase = (float)clock.Elapsed.TotalSeconds * 2.4f;   // real time, so speed never depends on tick rate
        Color t = Target(msg);
        accent = Color.FromArgb(Mix(accent.R, t.R, 0.12f), Mix(accent.G, t.G, 0.12f), Mix(accent.B, t.B, 0.12f));
        double goal = hiding ? 0 : 0.96;
        op += (goal - op) * 0.2;
        if (hiding && op < 0.03) { op = 0; Hide(); hiding = false; return; }
        int ty = hiding ? baseTop - Height : baseTop;
        if (curTop != ty) curTop += Math.Sign(ty - curTop) * Math.Max(1, Math.Abs(ty - curTop) / 4);
        eyesA += ((Watching ? 1f : 0f) - eyesA) * (Watching ? 0.15f : 0.04f);   // quick to open, slow to close
        Render();
    }

    // Draws each frame into a bitmap with real per-pixel transparency, so every edge is smooth.
    [StructLayout(LayoutKind.Sequential)] struct PT { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] struct SZ { public int cx, cy; }
    [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BLEND { public byte op, flags, alpha, format; }
    [StructLayout(LayoutKind.Sequential)] struct BIH { public int size, width, height; public short planes, bits; public int compression, imageSize, xppm, yppm, used, important; }
    [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, ref PT pt, ref SZ sz, IntPtr src, ref PT srcPt, int key, ref BLEND b, int flags);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BIH bmi, uint usage, out IntPtr bits, IntPtr section, uint offset);

    void Render() {
        int w = Width, h = Height;
        using (Bitmap bmp = new Bitmap(w, h, System.Drawing.Imaging.PixelFormat.Format32bppPArgb)) {
            using (Graphics g = Graphics.FromImage(bmp)) DrawFrame(g);
            System.Drawing.Imaging.BitmapData data = bmp.LockBits(new Rectangle(0, 0, w, h),
                System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
            byte[] buf = new byte[w * h * 4];
            for (int y = 0; y < h; y++)
                Marshal.Copy(new IntPtr(data.Scan0.ToInt64() + (long)y * data.Stride), buf, y * w * 4, w * 4);
            bmp.UnlockBits(data);

            IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen), bits;
            BIH bih = new BIH { size = 40, width = w, height = -h, planes = 1, bits = 32 };
            IntPtr dib = CreateDIBSection(screen, ref bih, 0, out bits, IntPtr.Zero, 0);
            Marshal.Copy(buf, 0, bits, buf.Length);
            IntPtr old = SelectObject(mem, dib);
            try {
                PT dst = new PT { x = Left, y = curTop }, src = new PT();
                SZ sz = new SZ { cx = w, cy = h };
                BLEND bl = new BLEND { op = 0, flags = 0, alpha = (byte)Math.Max(0, Math.Min(255, op * 255)), format = 1 };
                UpdateLayeredWindow(Handle, screen, ref dst, ref sz, mem, ref src, 0, ref bl, 2);
            } finally {
                SelectObject(mem, old); DeleteObject(dib); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
            }
        }
    }

    const float F = 0, R = 14;   // no top flares; bottom corner radius
    // Shape that comes straight down out of the top edge: straight sides, rounded bottom.
    // closed=false leaves out the top line, so the outline is just the two sides and the bottom.
    // inset pulls the outline in so the whole pen stroke stays inside the window.
    static GraphicsPath Notch(float w, float h, bool closed, float inset) {
        GraphicsPath p = new GraphicsPath();
        float l = inset, r = w - inset, b = h - inset;
        p.AddLine(r, 0, r, b - R);
        p.AddArc(r - 2 * R, b - 2 * R, 2 * R, 2 * R, 0, 90);
        p.AddLine(r - R, b, l + R, b);
        p.AddArc(l, b - 2 * R, 2 * R, 2 * R, 90, 90);
        p.AddLine(l, b - R, l, 0);
        if (closed) p.CloseFigure();
        return p;
    }

    static GraphicsPath Round(RectangleF r, float d) {
        GraphicsPath p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    void DrawFrame(Graphics g) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        RectangleF r = new RectangleF(0, 0, Width, Height);
        using (GraphicsPath shape = Notch(Width, Height, true, 0)) {
            using (LinearGradientBrush bg = new LinearGradientBrush(r, Color.FromArgb(48, 48, 46), Color.FromArgb(31, 30, 29), 90f))
                g.FillPath(bg, shape);
            // Soft glow drifting left and right in the state colour.
            float cx = 24 + (float)((Math.Sin(phase * 1.1) + 1) / 2) * (Width - 48);
            using (GraphicsPath glow = new GraphicsPath()) {
                glow.AddEllipse(cx - 60, -30, 120, Height + 60);
                using (PathGradientBrush pb = new PathGradientBrush(glow)) {
                    pb.CenterColor = Color.FromArgb(70, accent);
                    pb.SurroundColors = new Color[] { Color.FromArgb(0, accent) };
                    g.SetClip(shape);
                    g.FillPath(pb, glow);
                    g.ResetClip();
                }
            }
            // Breathing border.
            int ba = 110 + (int)(90 * Math.Sin(phase * 1.6));
            using (GraphicsPath edge = Notch(Width, Height, false, 0.75f))
            using (Pen pen = new Pen(Color.FromArgb(ba, accent), 1.5f))
                g.DrawPath(pen, edge);
        }

        float ix = F + 18, iy = Height / 2f;
        if (msg.StartsWith("Talking")) {
            using (SolidBrush b = new SolidBrush(accent))
                for (int i = 0; i < 5; i++) {
                    float h = 4 + 11 * (float)Math.Abs(Math.Sin(phase * 4 + i * 0.9));
                    float x = ix - 9 + i * 4;
                    using (GraphicsPath bar = Round(new RectangleF(x, iy - h / 2, 2.5f, h), 2.5f)) g.FillPath(b, bar);
                }
        } else if (msg.StartsWith("Listening")) {
            float t = (phase * 0.7f) % 1f;
            float rr = 3.5f + 7 * t;
            using (Pen ring = new Pen(Color.FromArgb((int)(220 * (1 - t)), accent), 1.5f))
                g.DrawEllipse(ring, ix - rr, iy - rr, rr * 2, rr * 2);
            using (SolidBrush b = new SolidBrush(accent)) g.FillEllipse(b, ix - 3.5f, iy - 3.5f, 7, 7);
        } else if (msg.StartsWith("Working") || msg.StartsWith("Starting")) {
            float start = (phase * 260) % 360;
            float sweep = 110 + 70 * (float)Math.Sin(phase * 2);
            using (Pen arc = new Pen(accent, 2f)) {
                arc.StartCap = LineCap.Round; arc.EndCap = LineCap.Round;
                g.DrawArc(arc, ix - 6, iy - 6, 12, 12, start, sweep);
            }
        } else {
            int a = msg.StartsWith("Needs") ? 130 + (int)(125 * Math.Sin(phase * 4)) : 255;
            using (SolidBrush b = new SolidBrush(Color.FromArgb(a, accent))) g.FillEllipse(b, ix - 4, iy - 4, 8, 8);
        }

        if (eyesA > 0.02f) DrawEyes(g);
        RectangleF tr = new RectangleF(F + 30, 0, Width - 2 * F - 42 - 22 * eyesA, Height);
        using (StringFormat sf = new StringFormat()) {
            sf.Alignment = StringAlignment.Center; sf.LineAlignment = StringAlignment.Center;
            sf.Trimming = StringTrimming.EllipsisCharacter; sf.FormatFlags = StringFormatFlags.NoWrap;
            using (SolidBrush shadow = new SolidBrush(Color.FromArgb(120, 0, 0, 0)))
                g.DrawString(msg, Font, shadow, new RectangleF(tr.X + 1, tr.Y + 1, tr.Width, tr.Height), sf);
            using (SolidBrush fg = new SolidBrush(Color.FromArgb(245, 244, 238)))
                g.DrawString(msg, Font, fg, tr, sf);
        }
    }

    void DrawEyes(Graphics g) {
        float cy = Height / 2f - 1, gap = 11;
        float cx = Width - 22;                               // midpoint between the two eyes
        // Look toward the cursor: direction from the eyes to the mouse, eased so the eyes glide.
        Point m = Control.MousePosition;
        float dx = m.X - (Left + cx), dy = m.Y - (curTop + cy);
        float dist = (float)Math.Sqrt(dx * dx + dy * dy) + 0.001f;
        float reach = Math.Min(1f, dist / 120f);
        eyeX += (dx / dist * reach - eyeX) * 0.3f;
        eyeY += (dy / dist * reach - eyeY) * 0.3f;
        // Blink every few seconds (sometimes twice).
        double now = clock.Elapsed.TotalSeconds, open = 1;
        if (now >= nextBlink) { blinkStart = now; nextBlink = now + (rnd.NextDouble() < 0.2 ? 0.3 : 2.5 + rnd.NextDouble() * 3.5); }
        double bt = now - blinkStart;
        if (bt >= 0 && bt < 0.16) open = Math.Max(0.15, Math.Abs(1 - bt / 0.08));
        float ew = 4.2f, eh = 8.4f * (float)open;
        int a = (int)(255 * eyesA);
        Color core = Color.FromArgb(240, 160, 120);
        for (int i = -1; i <= 1; i += 2) {
            float ex = cx + i * gap / 2 + eyeX * 3.2f, ey = cy + eyeY * 2.6f;
            // Soft glow halos, then the bright capsule.
            float[] grow = { 3.4f, 2.0f }; int[] ga = { 35, 70 };
            for (int k = 0; k < 2; k++) {
                RectangleF hr = new RectangleF(ex - ew / 2 - grow[k], ey - eh / 2 - grow[k], ew + 2 * grow[k], eh + 2 * grow[k]);
                using (GraphicsPath p = Round(hr, Math.Min(hr.Width, hr.Height)))
                using (SolidBrush b = new SolidBrush(Color.FromArgb(ga[k] * a / 255, accent))) g.FillPath(b, p);
            }
            RectangleF er = new RectangleF(ex - ew / 2, ey - eh / 2, ew, eh);
            using (GraphicsPath p = Round(er, Math.Min(ew, eh)))
            using (SolidBrush b = new SolidBrush(Color.FromArgb(a, core))) g.FillPath(b, p);
        }
    }

    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get { CreateParams p = base.CreateParams; p.ExStyle |= 0x80000 | 0x08000000 | 0x80 | 0x8; return p; }  // layered, no-activate, tool window, topmost
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312) Pressed = true;
        base.WndProc(ref m);
    }
}
"@

Add-Type -Path (Join-Path $PSScriptRoot 'audio.cs')

$LogFile    = Join-Path $PSScriptRoot 'voice-hotkey.log'
# Summoned calls (hotkey or wake word) turn on live screen eyes: look-hook.ps1 captures the screen every turn.
$WatchFlag  = Join-Path $PSScriptRoot 'screen-eyes\watch.flag'
# Wake-word listener (wake\wake.py) drops this file when it hears "Hey Echo"; it pauses while CallFlag exists.
$WakeFile   = Join-Path $PSScriptRoot 'wake\wake.trigger'
$CallFlag   = Join-Path $PSScriptRoot 'wake\call-active.flag'
# Watch and speak up: screen-eyes\watch.py drops alert.txt when an error / finished window appears.
$AlertFile  = Join-Path $PSScriptRoot 'screen-eyes\alert.txt'
$EndName    = '^End call$'
$NewName    = '^(New|New session)$'
$VoiceName  = '(?i)^((start|use|open|enter) .*(voice|call).*|talk to claude|voice (mode|chat)|start call)$'

function Write-Log($text) { Add-Content -Path $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $text) -Encoding UTF8 }

function Get-ClaudeWindow {
    Get-Process claude -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne 0 } |
        Select-Object -First 1
}

function Get-Buttons($window) {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($window.MainWindowHandle)
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::Button)
    $root.FindAll('Descendants', $cond)
}

# Waits up to $seconds for a button whose name matches $pattern.
function Find-Button($window, $pattern, $seconds) {
    $until = (Get-Date).AddSeconds($seconds)
    do {
        $hit = Get-Buttons $window | Where-Object { $_.Current.Name -match $pattern -and $_.Current.IsEnabled } | Select-Object -First 1
        if ($hit) { return $hit }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $until)
}

function Invoke-Button($button) {
    $p = $null
    if ($button.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$p)) { $p.Invoke(); return }
    if ($button.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$p)) { $p.Toggle(); return }   # e.g. Show/Hide sidebar
    throw "Button '$($button.Current.Name)' cannot be pressed."
}

# Pauses while keeping the banner animating (replaces the built-in Start-Sleep in this script).
function Start-Sleep([int]$Milliseconds = 0, [int]$Seconds = 0) {
    $until = (Get-Date).AddMilliseconds($Milliseconds + 1000 * $Seconds)
    do { [System.Windows.Forms.Application]::DoEvents(); [System.Threading.Thread]::Sleep(15) } while ((Get-Date) -lt $until)
}

function Show-Problem($text) {
    Write-Log $text
    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = [System.Drawing.SystemIcons]::Warning
    $icon.Visible = $true
    $icon.ShowBalloonTip(4000, 'Voice hotkey', $text, 'Warning')
    Start-Sleep -Seconds 4
    $icon.Dispose()
}

function Set-Banner($text) {
    if (-not $banner) { return }
    if (-not $text) { $banner.FadeOut(); return }
    $banner.Message = $text
    $banner.FadeIn()
    [System.Windows.Forms.Application]::DoEvents()
}

# What the call is doing now, read from the app's own buttons. $null = no call.
function Get-CallState {
    $window = Get-ClaudeWindow
    if (-not $window) { return }
    $names = @(Get-Buttons $window | ForEach-Object { $_.Current.Name })
    if (-not ($names -match $EndName)) { return }
    if ($names -match '(?i)^(allow|approve|deny)\b') { return 'Needs your OK - click here' }
    if ($names -match '^Stop$') { return 'Working' }
    if ($names -match '(?i)^turn on microphone$') { return 'Microphone off' }
    'Listening'
}

# Claude is "talking" while the app is playing sound; short pauses between words are bridged.
function Get-BannerText($state) {
    if (-not $state) { return }
    if ($state -like 'Needs*') { return $state }
    if ([AppAudio]::Peak('claude') -gt 0.01) { $script:lastSound = Get-Date }
    if ($script:lastSound -and ((Get-Date) - $script:lastSound).TotalMilliseconds -lt 1200) { $state = 'Talking' }
    if ($state -eq 'Microphone off') { return $state }
    "$state..."
}

# Types a note into the summoned session's message box and sends it, without taking focus,
# so Claude gets a turn and speaks up on the call. Only if that session is still the one on screen.
function Send-Alert($text) {
    if (-not $text -or -not (Test-Path $WatchFlag) -or -not (Test-Path $CallFlag)) { return }
    $w = $null; try { $w = Get-Content $WatchFlag -Raw | ConvertFrom-Json } catch {}
    $window = Get-ClaudeWindow
    if (-not $window -or -not $w) { return }
    $now = (Get-Process -Id $window.Id).MainWindowTitle
    if ($w.title -and $now -ne $w.title) { Write-Log "Alert skipped: Claude shows '$now', not the call session."; return }
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($window.MainWindowHandle)
    $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ClassNameProperty, 'tiptap ProseMirror')
    $box = $root.FindFirst('Descendants', $cond)
    if (-not $box) { Write-Log 'Alert skipped: message box not found.'; return }
    $value = $box.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    if ($value.Current.Value.Trim()) { Write-Log 'Alert skipped: you have unsent text in the box.'; return }
    $value.SetValue($text)
    Start-Sleep -Milliseconds 300
    $send = Find-Button $window '^Send$' 2
    if ($send) {
        Invoke-Button $send; Write-Log "Alert sent: $text"
        # The call only speaks after you talk, so say "heads up" now in Claude's voice; you ask "what is it?".
        Start-Process pythonw -ArgumentList "`"$(Join-Path $PSScriptRoot 'wake\headsup.py')`"" -WindowStyle Hidden
    }
    else { $value.SetValue(''); Write-Log 'Alert skipped: Send button not found.' }
}
function Show-Claude {
    $window = Get-ClaudeWindow
    if (-not $window) { return }
    if ([Native]::IsIconic($window.MainWindowHandle)) { [void][Native]::ShowWindow($window.MainWindowHandle, 9) }
    [void][Native]::SetForegroundWindow($window.MainWindowHandle)
}

# -Resume: start voice in the session already open instead of a new one.
function Switch-Voice([switch]$Resume, [switch]$EndOnly) {
    $window = Get-ClaudeWindow
    if (-not $window) {
        Start-Process 'claude:'
        $until = (Get-Date).AddSeconds(20)
        while (-not $window -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 500; $window = Get-ClaudeWindow }
        if (-not $window) { Show-Problem 'Claude app did not open.'; return }
    }

    $end = Find-Button $window $EndName 1
    if ($end) {
        Invoke-Button $end
        Start-Sleep -Milliseconds 1200
        $hwnd = $window.MainWindowHandle
        if ((Find-Button $window $EndName 0) -and [Native]::IsIconic($hwnd)) {
            # A minimised window can ignore the click: repeat it with the window open but invisible.
            $style = [Native]::Hide($hwnd)
            try {
                [void][Native]::ShowWindow($hwnd, 4)
                Start-Sleep -Milliseconds 700
                $end = Find-Button $window $EndName 3
                if ($end) { Invoke-Button $end; Start-Sleep -Milliseconds 1000 }
            }
            finally { [void][Native]::ShowWindow($hwnd, 7); [Native]::Unhide($hwnd, $style) }
        }
        if (Find-Button $window $EndName 0) { Set-Banner $null; Show-Claude; Show-Problem 'Could not end the call.'; return }
        Remove-Item $WatchFlag -ErrorAction SilentlyContinue
        Remove-Item "$WatchFlag.paused" -ErrorAction SilentlyContinue
        Set-Banner 'Voice off'; Start-Sleep -Milliseconds 900; Set-Banner $null
        Write-Log 'Call ended.'; return
    }

    # "Thank you, goodbye" only ever ends a call: if it has already ended, do nothing.
    if ($EndOnly) { Write-Log 'Goodbye heard but no call is running: nothing to end.'; return }

    Set-Banner 'Starting voice...'
    $hwnd = $window.MainWindowHandle
    $prevFg = [Native]::GetForegroundWindow()
    $problem = $null
    # You are in Claude (same or new session): work in plain sight and leave the window as it is.
    $inPlace = ([Native]::GetForegroundWindow() -eq $hwnd) -and -not [Native]::IsIconic($hwnd)
    $style = if ($inPlace) { $null } else { [Native]::Hide($hwnd) }
    $wasIconic = [Native]::IsIconic($hwnd)
    try {
        if ([Native]::IsIconic($hwnd)) { [void][Native]::ShowWindow($hwnd, 4); Start-Sleep -Milliseconds 400 }   # restore without taking focus
        $t0 = Get-Date
        $openedNew = $false
        $new = if ($Resume) { $null } else { Find-Button $window $NewName 3 }
        if (-not $Resume -and -not $new) {
            # The sidebar (where "New" lives) is collapsed: open it, use New, then close it again.
            $side = Find-Button $window '^Show sidebar$' 2
            if ($side) {
                Invoke-Button $side; Start-Sleep -Milliseconds 500
                $new = Find-Button $window $NewName 5
                if ($new) { Invoke-Button $new; Start-Sleep -Milliseconds 500; $new = $null; $openedNew = $true }
                $hideSide = Find-Button $window '^Hide sidebar$' 2
                if ($hideSide) { Invoke-Button $hideSide }
                Write-Log 'Sidebar was collapsed: opened it for New session, then closed it.'
            }
        }
        if (-not $Resume -and -not $new -and -not $openedNew) { $problem = 'Could not find the New session button.' }
        else {
            if ($new) { Invoke-Button $new; Start-Sleep -Milliseconds 500 }
            $voice = Find-Button $window $VoiceName 8
            if (-not $voice) {
                $names = (Get-Buttons $window | ForEach-Object { $_.Current.Name } | Where-Object { $_ }) -join ' | '
                Write-Log "Buttons seen: $names"
                $problem = 'Could not find the voice button. Details are in voice-hotkey.log.'
            }
            else {
                Invoke-Button $voice
                Write-Log ("Voice button pressed after {0:n1}s." -f ((Get-Date) - $t0).TotalSeconds)
                if (Find-Button $window $EndName 15) {
                    Start-Sleep -Milliseconds 800
                    $title = (Get-Process -Id $window.Id).MainWindowTitle
                    Remove-Item "$WatchFlag.paused" -ErrorAction SilentlyContinue; Set-Content -Path $WatchFlag -Value (@{ session = ''; title = $title } | ConvertTo-Json -Compress) -Encoding UTF8
                    Write-Log 'Voice started (screen eyes on).'
                }
                else { $problem = 'Voice did not start. Check the Claude window.' }
            }
        }
    }
    finally {
        if (-not $inPlace) {
            # Put the window back exactly as it was: minimised stays minimised, open behind other apps stays there.
            # Minimise before making it visible again, so it never flashes on screen.
            # Claude may bring itself forward after opening a session: let it settle while still invisible.
            Start-Sleep -Milliseconds 1500
            if ($wasIconic) { [void][Native]::ShowWindow($hwnd, 7) }
            [Native]::Unhide($hwnd, $style)
            # Give focus back to whatever you were on (the desktop or another app).
            if ($prevFg -ne $hwnd -and [Native]::GetForegroundWindow() -eq $hwnd) { [Native]::ToBack($hwnd); [Native]::GiveFocus($prevFg) }
            # Claude can bring itself forward while the call connects: for 8 seconds, put it straight back.
            for ($i = 0; $i -lt 40; $i++) {
                Start-Sleep -Milliseconds 200
                if ($wasIconic -and -not [Native]::IsIconic($hwnd)) {
                    $st = [Native]::Hide($hwnd); [void][Native]::ShowWindow($hwnd, 7); [Native]::Unhide($hwnd, $st)
                    Write-Log 'Claude came forward on its own: minimised it again.'
                }
                elseif (-not $wasIconic -and $prevFg -ne $hwnd -and [Native]::GetForegroundWindow() -eq $hwnd) {
                    [Native]::ToBack($hwnd); [Native]::GiveFocus($prevFg)
                    Write-Log 'Claude came forward on its own: sent it back.'
                }
            }
        }
    }
    if ($problem) { Set-Banner $null; if ($inPlace) { Show-Claude }; Show-Problem $problem }
}

if ($Check) {
    $window = Get-ClaudeWindow
    if (-not $window) { 'Claude window: not found'; return }
    'Claude window: found'
    foreach ($p in @(@('End call', $EndName), @('New session', $NewName), @('Start voice', $VoiceName))) {
        $hit = Find-Button $window $p[1] 2
        '{0}: {1}' -f $p[0], $(if ($hit) { $hit.Current.Name } else { 'not visible' })
    }
    return
}

$mutex = New-Object System.Threading.Mutex($false, 'ClaudeVoiceHotkey')
if (-not $mutex.WaitOne(0)) { return }

$banner = [Banner]::Launch()

# MOD_ALT 1 + MOD_CONTROL 2 + MOD_NOREPEAT 0x4000, key C
if (-not $banner.RegisterHotkey()) {
    Show-Problem 'Ctrl+Alt+C is already used by another program.'
    return
}
Write-Log 'Listening for Ctrl+Alt+C.'

$state = $null
$script:misses = 0
$script:micCheck = Get-Date
$script:lastVoice = [datetime]::MinValue
$script:claudeVoice = [datetime]::MinValue
$next = Get-Date
while ($true) {
    [System.Windows.Forms.Application]::DoEvents()
    if ($banner.Clicked) { $banner.Clicked = $false; Show-Claude }
    if (Test-Path $WakeFile) {
        $mode = "$(Get-Content $WakeFile -Raw -ErrorAction SilentlyContinue)".Trim()
        Remove-Item $WakeFile -ErrorAction SilentlyContinue
        # "Thank you, goodbye" during a call ends it (Switch-Voice ends a running call).
        if ($mode -eq 'end') {
            if (Test-Path $CallFlag) {
                Write-Log 'Goodbye heard: ending the call.'
                try { Switch-Voice -EndOnly } catch { Set-Banner $null; Show-Problem "Failed: $($_.Exception.Message)" }
                $next = Get-Date
            }
        }
        # Wake word only starts a call; it never ends one. Answer 'resume' = same session, 'new' = new session.
        elseif (-not (Test-Path $CallFlag)) {   # cheap check; a full button scan costs about a second
            Write-Log "Wake word heard ($mode)."
            try { Switch-Voice -Resume:($mode -ne 'new') } catch { Set-Banner $null; Show-Problem "Failed: $($_.Exception.Message)" }
            $next = Get-Date
        }
    }
    if (Test-Path $AlertFile) {
        $alert = "$(Get-Content $AlertFile -Raw -Encoding UTF8)".Trim()
        Remove-Item $AlertFile -ErrorAction SilentlyContinue
        try { Send-Alert $alert } catch { Write-Log "Alert failed: $($_.Exception.Message)" }
    }
    if ($banner.Pressed) {
        try { Switch-Voice } catch { Set-Banner $null; Show-Problem "Failed: $($_.Exception.Message)" }
        [System.Windows.Forms.Application]::DoEvents()
        $banner.Pressed = $false
        $next = Get-Date
    }
    else {
        try {
            if ((Get-Date) -ge $next) {
                $state = Get-CallState
                $next = (Get-Date).AddMilliseconds(1200)
                # One missed scan is not a hang-up: only 3 misses in a row (~4 s) end the call's flags.
                if ($state) { $script:misses = 0 } else { $script:misses++ }
                $paused = "$WatchFlag.paused"
                if ($state) {
                    if (-not (Test-Path $CallFlag)) { New-Item $CallFlag -ItemType File -Force | Out-Null }
                    # Call visible again after a gap (e.g. an image viewer covered Claude): bring the eyes back.
                    # Renaming keeps the file's creation time, so the token counter keeps counting from the call start.
                    if ((Test-Path $paused) -and -not (Test-Path $WatchFlag)) {
                        if (((Get-Date) - (Get-Item $paused).LastWriteTime).TotalMinutes -lt 10) { Move-Item $paused $WatchFlag -Force; Write-Log 'Call visible again: screen eyes back on.' }
                        else { Remove-Item $paused -ErrorAction SilentlyContinue }
                    }
                }
                elseif ($script:misses -ge 3) {
                    Remove-Item $CallFlag -ErrorAction SilentlyContinue
                    # Call not visible (ended, or Claude covered): eyes off, but keep the flag aside in case it returns.
                    if (Test-Path $WatchFlag) {
                        (Get-Item $WatchFlag).LastWriteTime = Get-Date
                        Move-Item $WatchFlag $paused -Force -ErrorAction SilentlyContinue
                    }
                }
            }
            # Eyes show only while Claude is actually looking: for 6 s after each screen capture (look-hook writes the stamp).
            $stamp = Join-Path $PSScriptRoot 'screen-eyes\looking.stamp'
            # ...and for as long as you are talking (mic level), however long that is, plus while Claude works on it.
            if (((Get-Date) - $script:micCheck).TotalMilliseconds -gt 150) {
                $script:micCheck = Get-Date
                # Claude's own voice from the speakers leaks into the mic: ignore the mic while Claude is talking (and just after).
                if ([AppAudio]::Peak('claude') -gt 0.01) { $script:claudeVoice = Get-Date; $script:lastVoice = [datetime]::MinValue }
                elseif ($state -and ((Get-Date) - $script:claudeVoice).TotalMilliseconds -gt 600 -and [AppAudio]::MicPeak() -gt 0.01) { $script:lastVoice = Get-Date }
            }
            $talking = ((Get-Date) - $script:lastVoice).TotalSeconds -lt 2.5   # bridges the pauses between words
            $looked = (Test-Path $stamp) -and ((Get-Date) - (Get-Item $stamp).LastWriteTime).TotalSeconds -lt 6
            $looking = $talking   # eyes only while you speak
            [Banner]::Watching = [bool]$state -and (Test-Path $WatchFlag) -and $looking
            Set-Banner (Get-BannerText $state)
        } catch { Set-Banner $null }
    }
    Start-Sleep -Milliseconds 30
}
