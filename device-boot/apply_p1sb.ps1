param(
    [int]$DriveNumber = 3,
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$ChannelDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\channel',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_p1sb.log'
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}

Set-Content -Path $LogFile -Value ("=== p1 rebuild " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

$P1_OFF = 37748736
$CHUNK = 4194304
$devPath = "\\.\PhysicalDrive$DriveNumber"
$src = Join-Path $WorkDir 'p1_patched.img'

function Get-DevStream([System.IO.FileAccess]$acc) {
    return [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open, $acc, [System.IO.FileShare]::ReadWrite)
}
function Fill-Bytes([System.IO.FileStream]$s, [long]$off, [byte[]]$buf) {
    $null = $s.Seek($off, 'Begin')
    $want = $buf.Length
    $read = 0
    while ($read -lt $want) {
        $n = $s.Read($buf, $read, $want - $read)
        if ($n -le 0) { throw ("short read at " + $off) }
        $read += $n
    }
}
function Get-Md5([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    $h = $m.ComputeHash($b)
    $m.Dispose()
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}

try {
    $disk = Get-Disk -Number $DriveNumber
    Write-Log ("disk #{0} {1} size={2}" -f $disk.Number, $disk.FriendlyName, $disk.Size)

    if (-not (Test-Path $src)) { throw ("missing " + $src) }
    $len = (Get-Item $src).Length
    if ($len -ne 33554432) { throw ("p1_patched.img must be 33554432 bytes, is " + $len) }
    Write-Log ("source: " + $src + "  " + $len + " B  md5 " + (Get-FileHash -Algorithm MD5 $src).Hash.ToLower())

    # ---- pre-state check: p1 must currently hold a FAT16 boot sector
    $cur = New-Object byte[] 512
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        Fill-Bytes $fs $P1_OFF $cur
        $gpt = New-Object byte[] 8
        Fill-Bytes $fs 512 $gpt
        Write-Log ("gpt sig = " + [Text.Encoding]::ASCII.GetString($gpt))
    } finally { $fs.Dispose() }
    $fstype = [Text.Encoding]::ASCII.GetString($cur, 54, 8)
    Write-Log ("p1 fs type field = '" + $fstype + "'")
    if (-not $fstype.StartsWith('FAT')) { throw ("p1 does not look like FAT: " + $fstype) }

    # ---- write 8 x 4 MiB
    $buf = New-Object byte[] $CHUNK
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    $in = [System.IO.File]::Open($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $n = 0
        while ($n * $CHUNK -lt $len) {
            Fill-Bytes $in ([long]$n * $CHUNK) $buf
            $null = $out.Seek([long]$P1_OFF + [long]$n * $CHUNK, 'Begin')
            $out.Write($buf, 0, $CHUNK)
            $n++
        }
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
        Write-Log ("p1: wrote " + $n + " chunks (" + ($n * $CHUNK / 1MB) + " MiB)")
    } finally { $in.Dispose(); $out.Dispose() }

    # ---- verify
    Start-Sleep -Milliseconds 300
    $bad = 0
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    $vin = [System.IO.File]::Open($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $vbuf = New-Object byte[] $CHUNK
    try {
        for ($n = 0; $n -lt ($len / $CHUNK); $n++) {
            Fill-Bytes $vin ([long]$n * $CHUNK) $buf
            $want = Get-Md5 $buf
            Fill-Bytes $fs2 ([long]$P1_OFF + [long]$n * $CHUNK) $vbuf
            $got = Get-Md5 $vbuf
            if ($got -ne $want) { Write-Log ("  MISMATCH chunk " + $n + ": " + $got + " != " + $want); $bad++ }
        }
    } finally { $fs2.Dispose(); $vin.Dispose() }
    if ($bad -eq 0) { Write-Log "RESULT: MATCH - p1 rewritten and verified" } else { Write-Log ("RESULT: " + $bad + " MISMATCHES") }

    # ------------------------------------------------------------ rescan
    Write-Log "forcing windows to re-read the disk"
    try { Set-Disk -Number $DriveNumber -IsOffline $true -ErrorAction Stop; Write-Log "  offline" } catch { Write-Log ("  offline failed: " + $_.Exception.Message) }
    Start-Sleep -Seconds 2
    try { Set-Disk -Number $DriveNumber -IsOffline $false -ErrorAction Stop; Write-Log "  online" } catch { Write-Log ("  online failed: " + $_.Exception.Message) }
    try { Update-HostStorageCache } catch {}

    for ($k = 0; $k -lt 6; $k++) {
        Start-Sleep -Seconds 2
        try {
            $parts = @(Get-Partition -DiskNumber $DriveNumber)
            Write-Log ("partitions: " + (($parts | ForEach-Object { "p" + $_.PartitionNumber + "@" + $_.Offset + " " + $_.DriveLetter }) -join ' | '))
            if ($parts.Count -ge 7) { break }
        } catch {}
        try { Update-HostStorageCache } catch {}
    }

    # ------------------------------------------------------------ channel
    $seeded = $false
    for ($k = 0; $k -lt 5 -and -not $seeded; $k++) {
        Start-Sleep -Seconds 2
        try {
            $part1 = Get-Partition -DiskNumber $DriveNumber -PartitionNumber 1 -ErrorAction Stop
            if ($part1.Offset -ne $P1_OFF) { Write-Log ("  p1 offset is " + $part1.Offset + " (expected 37748736) - still stale"); continue }
            $vol = Get-Volume -Partition $part1 -ErrorAction Stop
            if (-not $vol.DriveLetter) {
                try { Add-PartitionAccessPath -DiskNumber $DriveNumber -PartitionNumber 1 -AssignDriveLetter -ErrorAction Stop } catch {}
                Start-Sleep -Seconds 2
                $part1 = Get-Partition -DiskNumber $DriveNumber -PartitionNumber 1 -ErrorAction Stop
                $vol = Get-Volume -Partition $part1 -ErrorAction Stop
            }
            if ($vol.DriveLetter -and $vol.FileSystem) {
                $dst = $vol.DriveLetter + ':\'
                Write-Log ("p1 at " + $dst + "  fs=" + $vol.FileSystem + "  label=" + $vol.FileSystemLabel + "  free=" + [math]::Round($vol.SizeRemaining / 1MB, 1) + " MiB")
                Copy-Item -Path (Join-Path $ChannelDir '*') -Destination $dst -Force
                Write-Log ("channel files: " + ((Get-ChildItem $dst -File | Select-Object -ExpandProperty Name) -join ', '))
                $seeded = $true
            } elseif ($vol.DriveLetter) {
                Write-Log ("p1 at " + $vol.DriveLetter + ": but filesystem still unreadable")
            }
        } catch { Write-Log ("  probe: " + $_.Exception.Message) }
    }
    if (-not $seeded) { Write-Log "p1 still not readable - unplug the card reader and plug it back in" }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
