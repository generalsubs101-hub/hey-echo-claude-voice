# One-command setup for Hey Echo (Windows 11 + Claude desktop app).
#   .\install.ps1             install packages, download the speech model, add startup shortcuts, start everything
#   .\install.ps1 -AddHook    also add the screen-eyes hook to %USERPROFILE%\.claude\settings.json (backup made first)
#   .\install.ps1 -Uninstall  stop everything and remove the startup shortcuts (the hook stays; remove it by hand)
param([switch]$AddHook, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$startup = [Environment]::GetFolderPath('Startup')
$links = @{
    'Claude voice hotkey' = 'voice-hotkey.ps1'
    'Claude wake word'    = 'wake\wake.py'
    'Claude screen watch' = 'screen-eyes\watch.py'
}

function Stop-HeyEcho {
    Get-CimInstance Win32_Process | Where-Object {
        $_.CommandLine -and $_.CommandLine -like "*$root*" -and $_.ProcessId -ne $PID -and
        ($_.CommandLine -match 'voice-hotkey\.ps1|wake\.py|watch\.py')
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
    Stop-HeyEcho
    foreach ($n in $links.Keys) { Remove-Item (Join-Path $startup "$n.lnk") -ErrorAction SilentlyContinue }
    Write-Host 'Stopped and removed startup shortcuts. Remove the look-hook.ps1 entry from your Claude settings.json if you added it.'
    return
}

# 1. Python + packages
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if (-not $py -or $py -like '*WindowsApps*') { throw 'Python 3.10+ is required (python.org installer, tick "Add to PATH").' }
$pyw = Join-Path (Split-Path $py) 'pythonw.exe'
Write-Host 'Installing Python packages...'
& $py -m pip install --quiet -r (Join-Path $root 'requirements.txt')
if ($LASTEXITCODE) { throw 'pip install failed.' }

# 2. Speech model (~40 MB, offline, English)
$model = Join-Path $root 'wake\vosk-model-small-en-us-0.15'
if (-not (Test-Path $model)) {
    Write-Host 'Downloading the Vosk speech model...'
    $zip = Join-Path $env:TEMP 'vosk-model-small-en-us-0.15.zip'
    Invoke-WebRequest 'https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip' -OutFile $zip -UseBasicParsing
    Expand-Archive $zip -DestinationPath (Join-Path $root 'wake') -Force
    Remove-Item $zip
}

# 3. Startup shortcuts (run hidden at sign-in)
$sh = New-Object -ComObject WScript.Shell
foreach ($n in $links.Keys) {
    $file = Join-Path $root $links[$n]
    $l = $sh.CreateShortcut((Join-Path $startup "$n.lnk"))
    if ($file -like '*.ps1') {
        $l.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
        $l.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$file`""
    } else {
        $l.TargetPath = $pyw
        $l.Arguments = "`"$file`""
    }
    $l.WorkingDirectory = Split-Path $file
    $l.Save()
}

# 4. Optional: screen-eyes hook in Claude settings
if ($AddHook) {
    $settings = Join-Path $env:USERPROFILE '.claude\settings.json'
    $cmd = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $root 'screen-eyes\look-hook.ps1')`""
    $s = if (Test-Path $settings) {
        Copy-Item $settings "$settings.bak-heyecho" -Force
        Get-Content $settings -Raw | ConvertFrom-Json
    } else { New-Item -ItemType Directory -Force (Split-Path $settings) | Out-Null; [pscustomobject]@{} }
    if ((Get-Content $settings -Raw -ErrorAction SilentlyContinue) -match 'look-hook\.ps1') {
        Write-Host 'Hook already present in settings.json.'
    } else {
        if (-not $s.hooks) { $s | Add-Member hooks ([pscustomobject]@{}) }
        $entry = [pscustomobject]@{ hooks = @([pscustomobject]@{ type = 'command'; command = $cmd; timeout = 20 }) }
        $list = @($s.hooks.UserPromptSubmit) | Where-Object { $_ }
        $s.hooks | Add-Member UserPromptSubmit (@($list) + $entry) -Force
        $s | ConvertTo-Json -Depth 20 | Set-Content $settings -Encoding UTF8
        Write-Host "Hook added to $settings (backup: settings.json.bak-heyecho)."
    }
}

# 5. Start now
Stop-HeyEcho
foreach ($n in $links.Keys) { Start-Process (Join-Path $startup "$n.lnk") }
Write-Host ''
Write-Host 'Done. Say "Hey Echo" or press Ctrl+Alt+C with the Claude desktop app open.'
if (-not $AddHook) { Write-Host 'Screen eyes need the hook: run .\install.ps1 -AddHook, or paste hooks.example.json into your settings.json.' }
