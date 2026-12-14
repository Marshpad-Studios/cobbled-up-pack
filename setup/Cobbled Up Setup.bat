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
if (Test-Path $inst) {
    Say "A '$InstName' instance already exists in Prism - keeping it and only refreshing the updater."
}
New-Item -ItemType Directory -Force -Path $mc | Out-Null

@"
[General]
ConfigVersion=1.2
InstanceType=OneSix
name=$InstName
iconKey=default
OverrideCommands=true
PreLaunchCommand="\"`$INST_JAVA\" -jar packwiz-installer-bootstrap.jar $PackUrl"
OverrideMemory=true
MinMemAlloc=4096
MaxMemAlloc=8192
"@ | Set-Content -Encoding UTF8 (Join-Path $inst 'instance.cfg')

@'
{
    "components": [
        { "uid": "net.minecraft", "version": "1.21.1", "important": true },
        { "uid": "net.fabricmc.intermediary", "version": "1.21.1" },
        { "uid": "net.fabricmc.fabric-loader", "version": "0.19.5" }
    ],
    "formatVersion": 1
}
'@ | Set-Content -Encoding UTF8 (Join-Path $inst 'mmc-pack.json')

Say 'Downloading the pack updater...'
Invoke-WebRequest -UseBasicParsing -Uri $BootUrl -OutFile (Join-Path $mc 'packwiz-installer-bootstrap.jar')

# 3. Bring over settings from a CurseForge copy, if there is one
$cfRoot = Join-Path $env:USERPROFILE 'curseforge\minecraft\Instances'
$src = $null
if (Test-Path $cfRoot) {
    $src = Get-ChildItem $cfRoot -Directory | Where-Object { $_.Name -like 'Cobbled Up*' -and (Test-Path (Join-Path $_.FullName 'options.txt')) } |
        Sort-Object { (Get-Item (Join-Path $_.FullName 'options.txt')).LastWriteTime } -Descending | Select-Object -First 1
}
if ($src) {
    Say "Copying your settings, keybinds, maps and waypoints from CurseForge: '$($src.Name)'"
    foreach ($f in @('options.txt', 'servers.dat')) {
        $p = Join-Path $src.FullName $f
        if (Test-Path $p) { Copy-Item $p $mc -Force }
    }
    foreach ($d in @('xaero', 'XaeroWaypoints', 'XaeroWorldMap', 'screenshots', 'resourcepacks', 'shaderpacks', 'config\xaero')) {
        $p = Join-Path $src.FullName $d
        if (Test-Path $p) {
            $dest = Join-Path $mc $d
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Copy-Item (Join-Path $p '*') $dest -Recurse -Force
        }
    }
    Write-Host "Your CurseForge copy was not changed. You can keep it as a backup." -ForegroundColor Green
} else {
    Say 'No CurseForge copy of Cobbled Up found - starting fresh with the pack defaults.'
}

Write-Host ''
Write-Host 'All set!' -ForegroundColor Green
Write-Host '1. Prism will open now. Sign in with your Microsoft account (Accounts, top right) if it asks.'
Write-Host '2. Click "Cobbled Up", then Launch. The first launch downloads the whole pack once (a few minutes).'
Write-Host '3. In Multiplayer, click "Cobbled Up" to join the server.'
if ($prismExe) { Start-Process $prismExe }
