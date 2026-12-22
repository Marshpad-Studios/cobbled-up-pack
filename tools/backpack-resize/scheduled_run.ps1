<#
Warns players 10, 5 and 1 minute before, then runs run_backpack_resize.ps1 -Live at 11:59 PM ET on Dec 22 2026.
Started by a one-time Windows task a few minutes earlier, so it doesn't depend on anything else being online.
If it starts late (PC asleep), players still get the full 10 minutes first.
  -DryRun  prints what would be sent and when, sends and runs nothing. -RconTest  sends only the "list" command.
#>
param([switch]$DryRun, [switch]$RconTest, [string]$Root = 'C:\CobbledUpServer', [string]$Java = 'java', [string]$RunHash = '13436D60B0DC5CCE95EC3B8D0E96CB1D7A5D3B7AE0915B3A74B495D73F2A0712')
$ErrorActionPreference = 'Stop'
$at = [datetime]::new(2026, 12, 23, 4, 59, 0, [DateTimeKind]::Utc)   # 11:59 PM ET, Dec 22
$config = Join-Path $Root 'server\config\sophisticatedbackpacks-server.toml'
$run = Join-Path $PSScriptRoot 'run_backpack_resize.ps1'
$done = Join-Path $PSScriptRoot 'LIVE_RUN_STARTED.txt'
$release = Join-Path $Root '_release_2359'   # see run_backpack_resize.ps1; skipped unless READY.txt is there
$jarHash = '00EAB062D6325418AF4E2F99BFB724E4117CC2C448C498EBFB3958AFA026A5DC'

function Send-Rcon([string]$Command) {
    $p = @{}; Get-Content (Join-Path $Root 'server\server.properties') | ForEach-Object { if ($_ -match '^([^#=]+)=(.*)$') { $p[$Matches[1].Trim()] = $Matches[2] } }
    $c = New-Object Net.Sockets.TcpClient; $c.Connect('127.0.0.1', [int]$p['rcon.port']); $c.ReceiveTimeout = 15000
    $s = $c.GetStream(); $r = New-Object IO.BinaryReader($s)
    function Pkt([int]$Id, [int]$Type, [string]$Body) {
        $b = [Text.Encoding]::UTF8.GetBytes($Body); $m = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter($m)
        $w.Write([int]($b.Length + 10)); $w.Write($Id); $w.Write($Type); $w.Write($b); $w.Write([int16]0); $w.Flush()
        $a = $m.ToArray(); $s.Write($a, 0, $a.Length)
        $n = $r.ReadInt32(); $x = $r.ReadBytes($n); [pscustomobject]@{ Id = [BitConverter]::ToInt32($x, 0); Body = [Text.Encoding]::UTF8.GetString($x, 8, $n - 10) }
    }
    try { if ((Pkt 1 3 $p['rcon.password']).Id -eq -1) { throw 'RCON refused the password.' }; (Pkt 2 2 $Command).Body } finally { $c.Close() }
}
if ($RconTest) { Send-Rcon 'list'; return }

if (-not $DryRun) { Start-Transcript (Join-Path $PSScriptRoot 'scheduled_run.log') -Append | Out-Null }
$exit = 1
try {
    if (Test-Path $done) { throw 'The live run was already started once.' }
    if ((Get-FileHash $run -Algorithm SHA256).Hash -ne $RunHash) { throw 'run_backpack_resize.ps1 is not the tested version.' }
    if ((Get-FileHash (Join-Path $PSScriptRoot 'BackpackResize.jar') -Algorithm SHA256).Hash -ne $jarHash) { throw 'BackpackResize.jar is not the tested version.' }
    $sizes = (Select-String -Path $config -Pattern '^\s*inventorySlotCount\s*=\s*(\d+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) -join ' '
    if ($sizes -ne '27 36 45 54 63 72') { throw "The configured backpack sizes are not the announced ones: $sizes" }
    if ((Get-PSDrive C).Free -lt 20GB) { throw 'Less than 20 GB free on C:.' }

    $now = [datetime]::UtcNow
    if ($now -gt $at.AddHours(3)) { throw 'More than 3 hours late; ask before running.' }
    if ($now.AddMinutes(10) -gt $at) { $at = $now.AddMinutes(10); Write-Output "Started late: running at $at UTC instead" }
    foreach ($m in 10, 5, 1) {
        $when = $at.AddMinutes(-$m)
        $unit = if ($m -eq 1) { 'minute' } else { 'minutes' }
        $more = if (Test-Path (Join-Path $release 'READY.txt')) { ' When it is back, close the game and start it from the launcher to get the new pack update.' } else { '' }
        $text = '{"text":"[Server] Old backpacks change to the new, smaller sizes in ' + $m + ' ' + $unit + '. Anything in the extra slots will be lost, so empty them now! The server will be offline for about 10 minutes.' + $more + '","color":"' + $(if ($m -eq 1) { 'red' } else { 'gold' }) + '","bold":true}'
        if ($DryRun) { Write-Output "$when UTC: tellraw @a $text"; continue }
        while ([datetime]::UtcNow -lt $when) { Start-Sleep -Milliseconds 500 }
        # a server that is down has nobody to warn, so a failed warning is logged and the change goes on
        try { Send-Rcon "tellraw @a $text" | Out-Null; Write-Output "$([datetime]::UtcNow) UTC: sent the $m minute warning" } catch { Write-Output "$m minute warning failed: $_" }
    }
    if ($DryRun) { Write-Output "$at UTC: $run -Live -Release $release"; $exit = 0; return }
    while ([datetime]::UtcNow -lt $at) { Start-Sleep -Milliseconds 500 }
    Set-Content $done ([datetime]::UtcNow.ToString('u'))
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $run -Live -Java $Java -Release $release | Out-Host
    $exit = $LASTEXITCODE
    Write-Output "run_backpack_resize.ps1 ended with exit code $exit"
} catch { Write-Output "NOT RUN: $_" }
finally { if (-not $DryRun) { Stop-Transcript | Out-Null } }
exit $exit
