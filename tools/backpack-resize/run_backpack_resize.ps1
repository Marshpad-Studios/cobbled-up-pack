<#
One-time backpack resize on the server PC (Windows PowerShell 5.1).

  Test on a copy (never touches the live server):
    .\run_backpack_resize.ps1 -World C:\path\to\copy\world -Test
  The real run, only from 11:59 PM ET on Dec 22 2026:
    .\run_backpack_resize.ps1 -Live

Real run: stop the server, back up the whole server folder, resize, start the server, wait for "Done".
If the backup or the resize fails, the world is left as it was and the server is started again.
#>
param([switch]$Live, [switch]$Test, [string]$World,
      [string]$Root = 'C:\CobbledUpServer', [string]$Service = 'CobbledUpControl', [string]$Java = 'java')
$ErrorActionPreference = 'Stop'
$notBefore = [datetime]::new(2026, 12, 23, 4, 59, 0, [DateTimeKind]::Utc)   # 11:59 PM ET, Dec 22
if ($Live -eq $Test) { throw 'Say either -Live or -Test.' }
$server = Join-Path $Root 'server'
$liveWorld = Join-Path $server 'world'
if ($Live) {
    if ([datetime]::UtcNow -lt $notBefore) { throw "Too early: players were told 11:59 PM ET on Dec 22 ($notBefore UTC)." }
    $World = $liveWorld
} elseif (-not $World -or ((Resolve-Path $World).Path -eq (Resolve-Path $liveWorld).Path)) { throw 'A test needs -World with a copy, not the live world.' }

$jar    = Join-Path $PSScriptRoot 'BackpackResize.jar'
$config = Join-Path $server 'config\sophisticatedbackpacks-server.toml'
$stamp  = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$out    = Join-Path $Root ("backpack_resize_{0}{1}" -f $stamp, $(if ($Test) { '_TEST' } else { '' }))
New-Item -ItemType Directory $out | Out-Null
Start-Transcript (Join-Path $out 'run.log') | Out-Null

# The service runs under its own account, so a normal user sees its java.exe with an empty command line: count that as the server.
function ServerJava { Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='javaw.exe'" | Where-Object { -not $_.CommandLine -or $_.ExecutablePath -like "$Root*" -or $_.CommandLine -match 'fabric|minecraft|nogui' } }
$code = 1; $applied = $false
try {
    if ($Live) {
        Write-Output "Stopping $Service"
        Stop-Service $Service
        $t = Get-Date
        while (ServerJava) { if (((Get-Date) - $t).TotalSeconds -gt 180) { throw 'The Minecraft server did not close within 3 minutes.' }; Start-Sleep 2 }
        $backup = Join-Path $Root "backup_$($stamp)_before_backpack_resize"
        Write-Output "Backing up $server to $backup"
        robocopy $server $backup /E /COPY:DAT /DCOPY:T /R:2 /W:2 /MT:4 /NFL /NDL /NP | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "The backup failed (robocopy $LASTEXITCODE)." }
        $a = (Get-ChildItem $server -Recurse -File -Force | Measure-Object Length -Sum); $b = (Get-ChildItem $backup -Recurse -File -Force | Measure-Object Length -Sum)
        if ($a.Count -ne $b.Count -or $a.Sum -ne $b.Sum) { throw "The backup does not match: $($a.Count) files / $($a.Sum) bytes against $($b.Count) / $($b.Sum)." }
        Write-Output "Backup checked: $($b.Count) files, $($b.Sum) bytes"
    }
    & $Java -Xmx2G -jar $jar apply $World $config (Join-Path $out 'result') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "The resize stopped (exit $LASTEXITCODE). The world was not changed." }
    $applied = $true
    # Swapped-in files keep the permissions of the output folder, which the server's service account can't write to:
    # give each one its world folder's permissions again, or players' progress would no longer be saved.
    $orig = Join-Path $out 'result\originals'
    foreach ($f in Get-ChildItem $orig -Recurse -File) {
        $target = Join-Path $World $f.FullName.Substring($orig.Length + 1)
        if ($f.Name -eq 'NEW_FILES.txt') { continue }
        icacls $target /reset /Q | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not restore the permissions of $target." }
        $want = (Get-Acl (Split-Path $target)).Access | Where-Object { $_.InheritanceFlags -match 'ObjectInherit' } | ForEach-Object { "$($_.IdentityReference)" } | Sort-Object -Unique
        $have = (Get-Acl $target).Access | ForEach-Object { "$($_.IdentityReference)" } | Sort-Object -Unique
        if ("$want" -ne "$have") { throw "Wrong permissions on ${target}: $have" }
    }
    Get-Content (Join-Path $orig 'NEW_FILES.txt') -ErrorAction SilentlyContinue | ForEach-Object { icacls (Join-Path $World $_) /reset /Q | Out-Null; if ($LASTEXITCODE -ne 0) { throw "Could not restore the permissions of $_." } }
    Write-Output 'Permissions of the changed files checked'
    & $Java -Xmx2G -jar $jar scan $World $config (Join-Path $out 'check_after') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'The check after the resize failed.' }
    if (-not (Select-String -Path (Join-Path $out 'check_after\summary.txt') -Pattern 'old size: 0 ' -Quiet)) { throw 'The check still finds old-size backpacks.' }
    $code = 0
    Write-Output 'RESIZE OK'
} catch {
    Write-Output "FAILED: $_"
    if ($applied) { Write-Output 'Putting the original files back'; & $Java -jar $jar undo $World (Join-Path $out 'result') | Out-Host }
}
finally {
    if ($Live) {
        $log = Join-Path $server 'logs\latest.log'; $from = Get-Date
        Start-Service $Service
        $up = $false
        while (-not $up -and ((Get-Date) - $from).TotalMinutes -lt 10) { Start-Sleep 5; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $from) { $up = [bool](Select-String -Path $log -Pattern 'Done \(' -Quiet) } }
        Write-Output $(if ($up) { 'SERVER IS UP' } else { 'SERVER DID NOT REPORT Done WITHIN 10 MINUTES' })
        if (-not $up) { $code = 1 }
    }
    Stop-Transcript | Out-Null
}
exit $code
