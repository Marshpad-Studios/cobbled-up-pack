@echo off
title Cobbled Up Setup
echo ============================================
echo   Cobbled Up - Prism Launcher setup
echo ============================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s = [IO.File]::ReadAllText('%~f0'); $i = $s.IndexOf('#PS' + 'START'); iex $s.Substring($i)"
echo.
pause
exit /b

#PSSTART
$ErrorActionPreference = 'Stop'
$PackUrl  = 'https://raw.githubusercontent.com/Marshpad-Studios/cobbled-up-pack/main/pack/pack.toml'
$BootUrl  = 'https://github.com/packwiz/packwiz-installer-bootstrap/releases/latest/download/packwiz-installer-bootstrap.jar'
$InstName = 'Cobbled Up'

function Say($t) { Write-Host $t -ForegroundColor Cyan }
$NoBom = New-Object System.Text.UTF8Encoding $false
function WriteText($path, $text) { [IO.File]::WriteAllText($path, $text, $NoBom) }
$ThemeUrl = 'https://raw.githubusercontent.com/Marshpad-Studios/cobbled-up-pack/main/setup/prism-theme'

# 1. Prism Launcher
$prismData = Join-Path $env:APPDATA 'PrismLauncher'
$prismExe  = @("$env:LOCALAPPDATA\Programs\PrismLauncher\prismlauncher.exe", "$env:ProgramFiles\PrismLauncher\prismlauncher.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $prismExe) {
    Say 'Installing Prism Launcher (this can take a minute)...'
    try {
        winget install -e --id PrismLauncher.PrismLauncher --accept-package-agreements --accept-source-agreements --silent | Out-Host
    } catch {
        Write-Host 'Could not install Prism automatically. Get it from https://prismlauncher.org/download/windows then run this setup again.' -ForegroundColor Yellow
        Start-Process 'https://prismlauncher.org/download/windows/'
        return
    }
    $prismExe = @("$env:LOCALAPPDATA\Programs\PrismLauncher\prismlauncher.exe", "$env:ProgramFiles\PrismLauncher\prismlauncher.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
} else { Say 'Prism Launcher is already installed.' }

# 2. Instance
$instances = Join-Path $prismData 'instances'
$inst = Join-Path $instances $InstName
$mc = Join-Path $inst 'minecraft'
$fresh = -not (Test-Path $inst)
if (-not $fresh) {
    Say "A '$InstName' instance already exists in Prism - keeping it and only refreshing the updater."
}
New-Item -ItemType Directory -Force -Path $mc | Out-Null

$cfg = @"
[General]
ConfigVersion=1.2
InstanceType=OneSix
name=$InstName
iconKey=cobbledup
OverrideCommands=true
PreLaunchCommand="\"`$INST_JAVA\" -jar packwiz-installer-bootstrap.jar $PackUrl"
OverrideMemory=true
MinMemAlloc=4096
MaxMemAlloc=8192
"@
WriteText (Join-Path $inst 'instance.cfg') $cfg

$pack = @'
{
    "components": [
        { "uid": "net.minecraft", "version": "1.21.1", "important": true },
        { "uid": "net.fabricmc.intermediary", "version": "1.21.1" },
        { "uid": "net.fabricmc.fabric-loader", "version": "0.19.5" }
    ],
    "formatVersion": 1
}
'@
WriteText (Join-Path $inst 'mmc-pack.json') $pack

Say 'Downloading the pack updater...'
Invoke-WebRequest -UseBasicParsing -Uri $BootUrl -OutFile (Join-Path $mc 'packwiz-installer-bootstrap.jar')

# 3. Bring over settings from a CurseForge copy, if there is one
$cfRoot = Join-Path $env:USERPROFILE 'curseforge\minecraft\Instances'
$src = $null
# Only a real, recent Cobbled Up copy counts (core mod 1.0.30 or newer), so old test builds are never used,
# and only when the Prism copy is brand new (running the setup again never copies over your Prism settings)
function IsCurrentPack($dir) {
    $m = Join-Path $dir 'mods'
    if (-not (Test-Path $m)) { return $false }
    foreach ($j in Get-ChildItem $m -Filter 'cobbledup_core-*.jar') {
        if ($j.Name -match '^cobbledup_core-(\d+)\.(\d+)\.(\d+)\.jar$') {
            $v = [int]$matches[1] * 1000000 + [int]$matches[2] * 1000 + [int]$matches[3]
            if ($v -ge 1000030) { return $true }
        }
    }
    return $false
}
if ($fresh -and (Test-Path $cfRoot)) {
    $src = Get-ChildItem $cfRoot -Directory | Where-Object { $_.Name -like 'Cobbled Up*' -and (Test-Path (Join-Path $_.FullName 'options.txt')) -and (IsCurrentPack $_.FullName) } |
        Sort-Object { (Get-Item (Join-Path $_.FullName 'options.txt')).LastWriteTime } -Descending | Select-Object -First 1
}
if ($src) {
    Say "Copying your settings, keybinds, maps and waypoints from CurseForge: '$($src.Name)'"
    foreach ($f in @('options.txt', 'servers.dat')) {
        $p = Join-Path $src.FullName $f
        if (Test-Path $p) { Copy-Item $p $mc -Force }
    }
    # Resource packs and shaders come from the pack itself, so they are not copied
    foreach ($d in @('xaero', 'XaeroWaypoints', 'XaeroWorldMap', 'screenshots', 'config\xaero')) {
        $p = Join-Path $src.FullName $d
        if (Test-Path $p) {
            $dest = Join-Path $mc $d
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Copy-Item (Join-Path $p '*') $dest -Recurse -Force
        }
    }
    Write-Host "Your CurseForge copy was not changed. You can keep it as a backup." -ForegroundColor Green
} elseif ($fresh) {
    Say 'No current CurseForge copy of Cobbled Up found - starting fresh with the pack defaults.'
}

# Shaders: move out COBBLEVERSE shader folders left by an older setup (the pack has them as .zip), point Iris at the .zip
$sp = Join-Path $mc 'shaderpacks'
if (Test-Path $sp) {
    $dup = @(Get-ChildItem $sp -Force | Where-Object { $_.Name -like 'COBBLEVERSE - Shaders*' -and $_.Name -notlike '*.zip*' })
    if ($dup.Count -gt 0) {
        $old = Join-Path $inst 'old_shader_folders'
        New-Item -ItemType Directory -Force -Path $old | Out-Null
        foreach ($x in $dup) { Move-Item $x.FullName (Join-Path $old $x.Name) -Force }
    }
}
$ip = Join-Path $mc 'config\iris.properties'
if (Test-Path $ip) {
    $t = [IO.File]::ReadAllText($ip)
    $n = [regex]::Replace($t, '(?m)^shaderPack=(COBBLEVERSE - Shaders(?: \(High Quality\))?)\r?$', { param($m) $m.Value.TrimEnd("`r") + '.zip' + $(if ($m.Value.EndsWith("`r")) { "`r" } else { '' }) })
    if ($n -ne $t) { WriteText $ip $n }
}

# Server list: if there is none yet, add the Cobbled Up server
$sd = Join-Path $mc 'servers.dat'
if ((Test-Path $sd) -and -not ([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($sd)).Contains('cobbledup.duckdns.org'))) {
    Move-Item $sd (Join-Path $mc 'servers_old.dat') -Force   # a list without our server: keep it aside, start from ours
}
if (-not (Test-Path $sd)) { [IO.File]::WriteAllBytes($sd, [Convert]::FromBase64String('CgAACQAHc2VydmVycwoAAAABCAAEbmFtZQAKQ29iYmxlZCBVcAgAAmlwABVjb2JibGVkdXAuZHVja2Rucy5vcmcBAAZoaWRkZW4AAAA=')) }

# 4. Cobbled Up look for Prism (theme, background art, chest icon, cleaner layout, bigger window)
Say 'Applying the Cobbled Up look to Prism...'
$running = Get-Process -Name 'prismlauncher' -ErrorAction SilentlyContinue
if ($running) {
    Say 'Closing Prism for a moment so the new look sticks...'
    $running | ForEach-Object { $_.CloseMainWindow() | Out-Null }
    Start-Sleep -Seconds 3
    Get-Process -Name 'prismlauncher' -ErrorAction SilentlyContinue | Stop-Process -Force
}
try {
    foreach ($f in @('themes/CobbledUp/theme.json', 'themes/CobbledUp/themeStyle.css', 'catpacks/CobbledUp/catpack.json', 'catpacks/CobbledUp/background.png', 'icons/cobbledup.png')) {
        $dest = Join-Path $prismData ($f -replace '/', '\')
        New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
        Invoke-WebRequest -UseBasicParsing -Uri "$ThemeUrl/$f" -OutFile $dest
    }

    # Window: about 1500x900 (smaller on small screens), centred on the main screen
    Add-Type -AssemblyName System.Windows.Forms
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $sw = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
    $w = [Math]::Min(1500, [int]($wa.Width * 0.85)); $h = [Math]::Min(900, [int]($wa.Height * 0.85))
    $x = $wa.X + [int](($wa.Width - $w) / 2); $y = $wa.Y + [int](($wa.Height - $h) / 2) + 15
    $ms = New-Object IO.MemoryStream; $bw = New-Object IO.BinaryWriter $ms
    function BE([int]$v) { $b = [BitConverter]::GetBytes($v); [Array]::Reverse($b); $bw.Write($b) }
    function BE16([int]$v) { $b = [BitConverter]::GetBytes([int16]$v); [Array]::Reverse($b); $bw.Write($b) }
    BE 0x1D9D0CB; BE16 3; BE16 0
    BE $x; BE ($y - 31); BE ($x + $w - 1); BE ($y + $h - 1)
    BE $x; BE $y; BE ($x + $w - 1); BE ($y + $h - 1)
    BE 0; $bw.Write([byte]0); $bw.Write([byte]0); BE $sw
    BE $x; BE $y; BE ($x + $w - 1); BE ($y + $h - 1)
    $bw.Flush(); $geo = [Convert]::ToBase64String($ms.ToArray())

    $want = [ordered]@{
        ApplicationTheme = 'CobbledUp'; BackgroundCat = 'CobbledUp'; TheCat = 'true'; CatFit = 'fill'; CatOpacity = '100'
        StatusBarVisible = 'false'; ToolbarsLocked = 'true'; SelectedInstance = $InstName; MainWindowGeometry = $geo
    }
    $cfgPath = Join-Path $prismData 'prismlauncher.cfg'
    $lines = @()
    if (Test-Path $cfgPath) { $lines = @(Get-Content $cfgPath) }
    if (-not ($lines -match '^\[General\]')) { $lines = @('[General]', 'ConfigVersion=1.3') + $lines }
    $seen = @{}
    $out = @(foreach ($l in $lines) {
        $k = ($l -split '=', 2)[0]
        if ($want.Contains($k)) { "$k=$($want[$k])"; $seen[$k] = 1 } else { $l }
    })
    foreach ($k in $want.Keys) { if (-not $seen[$k]) { $out += "$k=$($want[$k])" } }
    WriteText $cfgPath (($out -join "`r`n") + "`r`n")
} catch {
    Write-Host 'Could not apply the Cobbled Up look (Prism still works with its normal look).' -ForegroundColor Yellow
}

Write-Host ''
Write-Host 'All set!' -ForegroundColor Green
Write-Host '1. Prism will open now. Sign in with your Microsoft account (Accounts, top right) if it asks.'
Write-Host '2. Click "Cobbled Up", then Launch. The first launch downloads the whole pack once (a few minutes).'
Write-Host '3. In Multiplayer, click "Cobbled Up" to join the server.'
if ($prismExe) { Start-Process $prismExe }
