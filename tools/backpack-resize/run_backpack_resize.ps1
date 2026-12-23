<#
One-time backpack resize on the server PC (Windows PowerShell 5.1).

  Test on a copy (never touches the live server):
    .\run_backpack_resize.ps1 -World C:\path\to\copy\world -Test
  The real run, only from 11:59 PM ET on Dec 22 2026:
    .\run_backpack_resize.ps1 -Live

Real run: stop the server, back up the whole server folder, resize, start the server, wait for "Done".
If the backup or the resize fails, the world is left as it was and the server is started again.

Pack release in the same stop (optional): -Release <folder> holding
    files\        the new server files, laid out as under server\
    manifest.tsv  one line per file in files\: <sha256><TAB><path under server\>
    remove.txt    optional: paths under server\ to delete, one per line
    READY.txt     put there last, when the folder is complete
It goes in after the backup and before the resize. A folder that isn't ready or doesn't match its list is skipped, and the
resize still runs. If the server doesn't come up with it, those files are put back from the backup and it is started again.
If it still doesn't come up, the whole world goes back to the backup as well. Files in remove.txt stay in the backup.
The outcome is written to RESULT.txt in the release folder.

-Now           skips the date check. Lior asked at 10:26 PM ET on Dec 22 to run the update right away.
-OnlyIfNoLoss  with the server stopped, looks first: if anyone has items in the slots that go away, the resize is held
               (the release still goes in) and the backpacks stay as they are.
#>
param([switch]$Live, [switch]$Test, [string]$World,
      [string]$Root = 'C:\CobbledUpServer', [string]$Service = 'CobbledUpControl', [string]$Java = 'java', [string]$Release = '', [int]$StartMinutes = 10, [switch]$Now, [switch]$OnlyIfNoLoss)
$ErrorActionPreference = 'Stop'
$notBefore = [datetime]::new(2026, 12, 23, 4, 59, 0, [DateTimeKind]::Utc)   # 11:59 PM ET, Dec 22
if ($Live -eq $Test) { throw 'Say either -Live or -Test.' }
$server = Join-Path $Root 'server'
$liveWorld = Join-Path $server 'world'
if ($Live) {
    if (-not $Now -and [datetime]::UtcNow -lt $notBefore) { throw "Too early: players were told 11:59 PM ET on Dec 22 ($notBefore UTC)." }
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
$code = 1; $applied = $false; $backup = $null; $relFiles = @(); $relRemove = @(); $relTouched = @()
$release_ = 'none'; $resize_ = 'not run'

function StopServer {
    Stop-Service $Service
    $t = Get-Date
    while (ServerJava) { if (((Get-Date) - $t).TotalSeconds -gt 180) { throw 'The Minecraft server did not close within 3 minutes.' }; Start-Sleep 2 }
}
# Up means: the log says Done and the same Minecraft process is still there a minute later.
function StartServer {
    $log = Join-Path $server 'logs\latest.log'; $from = Get-Date
    # nothing in here may throw: this runs in finally, and an error would skip the rollback
    try { Start-Service $Service } catch { Write-Host "The service did not start: $_"; return $false }
    while (((Get-Date) - $from).TotalMinutes -lt $StartMinutes) {
        Start-Sleep 5
        $said = $false
        try { $said = (Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $from -and (Select-String -Path $log -Pattern 'Done \(' -Quiet) } catch { }   # the log is being swapped: look again
        if ($said) {
            $before = @(ServerJava | ForEach-Object { $_.ProcessId })
            Start-Sleep 60
            $after = @(ServerJava | ForEach-Object { $_.ProcessId })
            return ($before.Count -gt 0 -and @($before | Where-Object { $after -notcontains $_ }).Count -eq 0)
        }
    }
    return $false
}
function CheckPath([string]$p) {
    if ($p -match '\.\.|^[\\/]|:|(^|[\\/])\.([\\/]|$)' -or $p -match '^(world|logs)([\\/]|$)' -or $p -match 'sophisticatedbackpacks-server\.toml$') { throw "The release may not touch $p." }
}
function ReadRelease {
    if (-not $Release -or -not (Test-Path $Release)) { return 'no release folder' }
    if (-not (Test-Path (Join-Path $Release 'READY.txt'))) { return 'READY.txt is not there' }
    try {
        $files = Join-Path $Release 'files'
        $list = @(Get-Content (Join-Path $Release 'manifest.tsv') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $h, $p = $_ -split "`t", 2; [pscustomobject]@{ Hash = $h.Trim(); Path = $p.Trim().Replace('/', '\') } })
        foreach ($f in $list) {
            CheckPath $f.Path
            if ((Get-FileHash -LiteralPath (Join-Path $files $f.Path) -Algorithm SHA256).Hash -ne $f.Hash) { throw "$($f.Path) does not match the manifest." }
        }
        $n = @(Get-ChildItem $files -Recurse -File -Force).Count
        if ($list.Count -eq 0 -or $n -ne $list.Count) { throw "$n files, but $($list.Count) in the manifest." }
        $rm = Join-Path $Release 'remove.txt'
        $gone = @(if (Test-Path $rm) { Get-Content $rm -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim().Replace('/', '\') } })
        foreach ($p in $gone) { CheckPath $p; if (-not (Test-Path -LiteralPath (Join-Path $server $p) -PathType Leaf)) { throw "remove.txt: $p is not on the server." } }
        $script:relFiles = $list; $script:relRemove = $gone
        return ''
    } catch { return "$_" }
}
function PutFile([string]$from, [string]$rel) {
    $to = Join-Path $server $rel
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    Copy-Item -LiteralPath $from -Destination $to -Force
    icacls $to /reset /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not set the permissions of $to." }
}
function InstallRelease {
    foreach ($p in $relRemove) { $script:relTouched += $p; Remove-Item -LiteralPath (Join-Path $server $p) -Force }
    foreach ($f in $relFiles) {
        $script:relTouched += $f.Path
        PutFile (Join-Path $Release "files\$($f.Path)") $f.Path
        if ((Get-FileHash -LiteralPath (Join-Path $server $f.Path) -Algorithm SHA256).Hash -ne $f.Hash) { throw "$($f.Path) was not copied correctly." }
    }
}
function UndoRelease {
    $bad = @()
    foreach ($p in ($relTouched | Select-Object -Unique)) {
        $old = Join-Path $backup $p; $cur = Join-Path $server $p
        # one file that can't be put back (in use) must not stop the others; a file that never changed needs nothing
        try {
            if (Test-Path -LiteralPath $old) {
                if (-not (Test-Path -LiteralPath $cur) -or (Get-FileHash -LiteralPath $cur -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash) { PutFile $old $p }
            } elseif (Test-Path -LiteralPath $cur) { Remove-Item -LiteralPath $cur -Force }
        } catch { $bad += $p; Write-Host "Could not put back ${p}: $_" }
    }
    $script:relTouched = $bad
    if ($bad) { throw "not put back: $($bad -join ', ')" }
}
try {
    if ($Live) {
        $why = ReadRelease
        $release_ = $(if ($why) { "skipped ($why)" } else { 'checked' })
        Write-Output $(if ($why) { "RELEASE SKIPPED: $why" } else { "Release checked: $($relFiles.Count) files, $($relRemove.Count) to remove" })
        Write-Output "Stopping $Service"
        StopServer
        $backup = Join-Path $Root "backup_$($stamp)_before_backpack_resize"
        Write-Output "Backing up $server to $backup"
        robocopy $server $backup /E /COPY:DAT /DCOPY:T /R:2 /W:2 /MT:4 /NFL /NDL /NP | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "The backup failed (robocopy $LASTEXITCODE)." }
        $a = (Get-ChildItem $server -Recurse -File -Force | Measure-Object Length -Sum); $b = (Get-ChildItem $backup -Recurse -File -Force | Measure-Object Length -Sum)
        if ($a.Count -ne $b.Count -or $a.Sum -ne $b.Sum) { throw "The backup does not match: $($a.Count) files / $($a.Sum) bytes against $($b.Count) / $($b.Sum)." }
        Write-Output "Backup checked: $($b.Count) files, $($b.Sum) bytes"
        if (-not $why) {
            try { InstallRelease; Write-Output 'RELEASE FILES IN'; $release_ = 'in' }
            catch { Write-Output "RELEASE FAILED: $_"; $release_ = "rolled back (copying failed: $_)"; try { UndoRelease; Write-Output 'The old release files are back' } catch { Write-Output "ROLLBACK NOT COMPLETE: $_"; $release_ += "; $_" } }
        }
    }
    $held = $false
    if ($OnlyIfNoLoss) {
        & $Java -Xmx2G -jar $jar scan $World $config (Join-Path $out 'check_before') | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'The check before the resize failed.' }
        $held = -not (Select-String -Path (Join-Path $out 'check_before\summary.txt') -Pattern 'items in the extra slots: 0 \(' -Quiet)
    }
    if ($held) { $code = 0; $resize_ = 'held (someone has items in the slots that go away, see check_before\removed_items.txt)'; Write-Output "RESIZE HELD: $resize_" }
    else {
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
        Write-Output 'RESIZE OK'; $resize_ = 'ok'
    }
} catch {
    Write-Output "FAILED: $_"; $resize_ = "failed, world as before ($_)"
    if ($applied) { Write-Output 'Putting the original files back'; & $Java -jar $jar undo $World (Join-Path $out 'result') | Out-Host }
}
finally {
    if ($Live) {
        $up = StartServer
        if (-not $up -and $relTouched) {
            Write-Output 'RELEASE FAILED: the server did not start with it. Putting the old files back'
            $release_ = 'rolled back (the server did not start with it)'; $code = 1
            try { StopServer; UndoRelease; $up = StartServer } catch { Write-Output "Could not put everything back: $_" }
        }
        if (-not $up -and $resize_ -eq 'ok') {
            Write-Output 'Still not up. Putting the whole world back from the backup'
            $resize_ = 'undone (the server did not start)'; $code = 1
            try {
                StopServer
                robocopy (Join-Path $backup 'world') $liveWorld /MIR /COPY:DAT /DCOPY:T /R:2 /W:2 /NFL /NDL /NP | Out-Host
                if ($LASTEXITCODE -ge 8) { throw "robocopy $LASTEXITCODE" }
                $up = StartServer
            } catch { Write-Output "Could not put the world back: $_" }
        }
        Write-Output $(if ($up) { 'SERVER IS UP' } else { "SERVER IS NOT UP (waited $StartMinutes minutes per start)" })
        if (-not $up) { $code = 1 }
        if ($Release -and (Test-Path $Release)) {
            Set-Content (Join-Path $Release 'RESULT.txt') @("release: $release_", "resize: $resize_", "server up: $up", "started: $stamp", "finished: $(Get-Date -Format 'yyyy-MM-dd_HHmmss') (local time)", "backup: $backup", "log: $out")
        }
    }
    Stop-Transcript | Out-Null
}
exit $code
