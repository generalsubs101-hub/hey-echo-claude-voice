# UserPromptSubmit hook: when a message points at something on screen ("look at this", "this one",
# "what is this", "here"...), capture the screen with look.ps1 and hand Claude the result,
# so it sees what you mean without being asked. Silent for every other message.
$ErrorActionPreference = 'SilentlyContinue'
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$raw = [Console]::In.ReadToEnd()
try { $in = $raw | ConvertFrom-Json; $prompt = $in.prompt; $sid = $in.session_id } catch { exit 0 }
if (-not $prompt) { exit 0 }

# Live eyes: a call started by the hotkey or wake word leaves watch.flag. The first prompt within
# 2 minutes claims it for its session; from then on that session sees the screen every turn.
$flag = Join-Path $PSScriptRoot 'watch.flag'
if ($sid -and (Test-Path $flag)) {
    $w = $null; try { $w = Get-Content $flag -Raw | ConvertFrom-Json } catch {}
    $fresh = ((Get-Date) - (Get-Item $flag).LastWriteTime).TotalMinutes -lt 2
    if ($w -and -not $w.session -and $fresh) {
        $w.session = $sid
        Set-Content -Path $flag -Value ($w | ConvertTo-Json -Compress) -Encoding UTF8
    }
    if ($w -and $w.session -eq $sid) {
        # Remember which session Claude's window shows now (a new session gets its title after the first turn),
        # so a speak-up alert is only typed into this session.
        $t = (Get-Process claude -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1).MainWindowTitle
        if ($t -and $t -ne $w.title) {
            $w | Add-Member -NotePropertyName title -NotePropertyValue $t -Force
            Set-Content -Path $flag -Value ($w | ConvertTo-Json -Compress) -Encoding UTF8
        }
        # Tell the status bar Claude is looking right now: its eyes light up for a few seconds.
        Set-Content -Path (Join-Path $PSScriptRoot 'looking.stamp') -Value (Get-Date -Format o)
        $out = & (Join-Path $PSScriptRoot 'look.ps1') 2>$null
        # Replay: what changed on screen since the previous turn (watch.py records every second during the call).
        $recent = & python (Join-Path $PSScriptRoot 'watch.py') --sheet 2>$null
        # Camera. "Eyes up" = photo, then the user picks photo mode or video mode. "Eyes off" = camera off.
        $cam = ''
        $cw = Join-Path $PSScriptRoot 'camwatch.py'
        & python $cw running 2>$null; $video = ($LASTEXITCODE -eq 0)
        if ($prompt -match '(?i)(?<![\p{L}])(eyes?|ice|i''?s)[\s,.-]*(off|down|close)(?![\p{L}])') {
            if ($video) { & python $cw stop *> $null; $video = $false }
            $cam = 'The user said "Eyes off": camera video mode is now off. Confirm in a few words.'
        }
        elseif ($video) {
            $v = & python $cw sheet 2>$null
            if ($v) { $cam = "$v`nCAMERA VIDEO MODE is on (laptop webcam, 1 frame/s). camera_video= is a grid of camera frames since the user's last turn, oldest first. Answer from what the camera sees when the task is physical. The user says ""Eyes off"" to stop." }
        }
        elseif ($prompt -match '(?i)(?<![\p{L}])(eyes?|ice|i''?s)[\s,.-]*up(?![\p{L}])') {
            & (Join-Path $PSScriptRoot 'cam.ps1') *> $null
            $jpg = Join-Path $PSScriptRoot 'cam\cam.jpg'
            if (Test-Path $jpg) { $cam = @"
camera=$jpg
The user said "Eyes up": that is a laptop webcam photo taken just now. Read it and answer from what the camera sees (not the screen).
Unless they already said which, ask once, briefly: "Photo or video?"
- Photo: from now on, after every change you make in a physical task, take a photo yourself: powershell -NoProfile -File "$PSScriptRoot\cam.ps1" then read $jpg (add -Clip 6 for motion; read cam\sheet.jpg).
- Video: start it: Start-Process pythonw -ArgumentList '"$cw" start' -WindowStyle Hidden  (camera stays on; each turn brings a frame grid; "Eyes off" stops it; it stops when the call ends).
"@ }
            else { $cam = 'The user said "Eyes up" but the webcam photo failed; tell them.' }
        }
        if ($out) {
            $replay = if ($recent) { "$recent`nAlso read the recent= image: frames since the user's last turn, numbered oldest first with how long ago each was. Use it to follow what they did or what appeared on screen (errors, pages, results) between turns." } else { '' }
@"
[screen-eyes live] This voice session was summoned (wake word / hotkey), so its eyes are on the screen: captured just now, as the user spoke.
$($out -join "`n")
$replay
$cam
Read the full= image before answering (cursor is ringed; zoom= is around the cursor). Use it as what the user is looking at right now; don't describe it unless asked.
POINT WHILE TALKING: whenever your answer is about something on screen (a button, field, menu, error, line of text), point at it before you reply, so the user's eyes land on it while you talk:
  powershell -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\sketch.ps1" -Spec '[{"type":"point","at":[x,y],"label":"1-3 words"}]' -Seconds 8
Coordinates = full= image pixels (real screen pixels; under_cursor rects are exact element edges). Point at the element's centre; for text use "highlight" (x,y,w,h). Several things: one point each, in the order you mention them. It returns at once; don't wait for it. Nothing on screen to show: don't draw.
"@
            exit 0
        }
    }
}

# Phrases live in pointing-words.txt (one per line, # = note), so the list can grow without touching code.
$words = Get-Content (Join-Path $PSScriptRoot 'pointing-words.txt') -Encoding UTF8 |
    ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
if (-not $words) { exit 0 }
# Whole-word match that also works for Arabic: no letter or digit directly before or after the phrase.
$pointing = '(?i)(?<![\p{L}\p{N}])(' + ($words -join '|') + ')(?![\p{L}\p{N}])'
$hit = [regex]::Match($prompt, $pointing)
if (-not $hit.Success) { exit 0 }

$out = & (Join-Path $PSScriptRoot 'look.ps1') 2>$null
if (-not $out) { exit 0 }
@"
[screen-eyes] The user's message points at something on screen ("$($hit.Value)"), so the screen was just captured.
$($out -join "`n")
Read the full= image (cursor is ringed) and the zoom= image before answering; under_cursor rects are exact element edges.
To explain a location, draw on it: sketch.ps1 in the same folder (point / highlight on the exact element, real pixels).
"@
exit 0
