# Lets Claude see the screen the way you do: what is on it, where your cursor is, and which app is in front.
# Saves look.png (whole screen, cursor ringed) and look-zoom.png (close-up around the cursor),
# then prints one line with the screen size, cursor position, app and window title.
# Coordinates match sketch.ps1, so a point read here can be drawn on there.
param([string]$OutDir = $PSScriptRoot, [int]$ZoomW = 600, [int]$ZoomH = 340)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class LookWin {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] public static extern int GetDeviceCaps(IntPtr dc, int i);
    // Display scaling: real pixels per pixel this (unscaled) script sees. Accessibility data uses real pixels.
    public static double Scale() {
        IntPtr dc = GetDC(IntPtr.Zero);
        int real = GetDeviceCaps(dc, 118), seen = GetDeviceCaps(dc, 8);   // DESKTOPHORZRES, HORZRES
        ReleaseDC(IntPtr.Zero, dc);
        return seen > 0 ? (double)real / seen : 1;
    }
}
"@
# Real screen pixels throughout (display scaling off for this process), so the picture is the whole screen
# and the cursor, element edges and sketch.ps1 all use the same coordinates.
[void][LookWin]::SetProcessDPIAware()

$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$cursor = [System.Windows.Forms.Cursor]::Position

$bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$g.SmoothingMode = 'AntiAlias'

# Ring the cursor so it is easy to spot in the picture.
$x = $cursor.X - $bounds.X; $y = $cursor.Y - $bounds.Y
$halo = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(110, 255, 255, 255)), 7
$ring = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 217, 119, 87)), 3
$g.DrawEllipse($halo, $x - 20, $y - 20, 40, 40)
$g.DrawEllipse($ring, $x - 20, $y - 20, 40, 40)
$g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 217, 119, 87))), $x - 3, $y - 3, 6, 6)

$full = Join-Path $OutDir 'look.png'
$bmp.Save($full, [System.Drawing.Imaging.ImageFormat]::Png)

$zx = [Math]::Max(0, [Math]::Min($bounds.Width - $ZoomW, $x - $ZoomW / 2))
$zy = [Math]::Max(0, [Math]::Min($bounds.Height - $ZoomH, $y - $ZoomH / 2))
$zoom = $bmp.Clone((New-Object System.Drawing.Rectangle $zx, $zy, $ZoomW, $ZoomH), $bmp.PixelFormat)
$zoomPath = Join-Path $OutDir 'look-zoom.png'
$zoom.Save($zoomPath, [System.Drawing.Imaging.ImageFormat]::Png)
$zoom.Dispose(); $g.Dispose(); $bmp.Dispose()

$h = [LookWin]::GetForegroundWindow()
$sb = New-Object System.Text.StringBuilder 512
[void][LookWin]::GetWindowText($h, $sb, 512)
$procId = 0; [void][LookWin]::GetWindowThreadProcessId($h, [ref]$procId)
$app = (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName

"screen={0}x{1} cursor={2},{3} zoomOrigin={4},{5} app={6} window=""{7}""" -f $bounds.Width, $bounds.Height, $cursor.X, $cursor.Y, ($zx + $bounds.X), ($zy + $bounds.Y), $app, $sb.ToString()
# Exact edges of what the cursor is on, from Windows accessibility data: draw on these, not on guesses.
try {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
    $k = 1   # already in real pixels
    $el = [System.Windows.Automation.AutomationElement]::FromPoint((New-Object System.Windows.Point ($cursor.X * $k), ($cursor.Y * $k)))
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    for ($i = 0; $el -and $i -lt 3; $i++) {
        $r = $el.Current.BoundingRectangle
        $name = ($el.Current.Name -replace '\s+', ' ')
        if ($name.Length -gt 90) { $name = $name.Substring(0, 90) + '...' }
        'under_cursor[{0}]: {1} rect={2},{3},{4},{5} name="{6}"' -f $i, $el.Current.ControlType.ProgrammaticName.Replace('ControlType.', ''),
            [int]($r.X / $k), [int]($r.Y / $k), [int]($r.Width / $k), [int]($r.Height / $k), $name
        $el = $walker.GetParent($el)
    }
} catch { "under_cursor: unavailable ($($_.Exception.Message))" }
"full=$full"
"zoom=$zoomPath"
