param(
    [int]$DriveNumber = 3,
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$ChannelDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\channel',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_gpt2.log'
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}

Set-Content -Path $LogFile -Value ("=== gpt v2 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

$LAST = 244306943
$devPath = "\\.\PhysicalDrive$DriveNumber"

# offset, file
$items = @(
    @{ off = 0;                f = 'gpt2_mbr.bin' },
    @{ off = 512;              f = 'gpt2_primary_hdr.bin' },
    @{ off = 1024;             f = 'gpt2_entries.bin' },
    @{ off = 125085138432;     f = 'gpt2_backup.bin' }
)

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
    Write-Log ("disk #{0} {1} size={2} style={3}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.PartitionStyle)
    if ($disk.Size -ne 125085155328) { throw ("unexpected disk size " + $disk.Size) }

    # ---- pre check
    $sig = New-Object byte[] 8
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        Fill-Bytes $fs 512 $sig
        Write-Log ("current LBA1 sig = '" + [Text.Encoding]::ASCII.GetString($sig) + "'")
        if ([Text.Encoding]::ASCII.GetString($sig) -ne 'EFI PART') { throw "LBA1 is not a GPT header - wrong disk?" }
    } finally { $fs.Dispose() }

    # ---- write
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        foreach ($it in $items) {
            $p = Join-Path $WorkDir $it.f
            $bytes = [System.IO.File]::ReadAllBytes($p)
            $null = $out.Seek([long]$it.off, 'Begin')
            $out.Write($bytes, 0, $bytes.Length)
            Write-Log ("wrote " + $it.f + " (" + $bytes.Length + " B) @ " + $it.off)
        }
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
    } finally { $out.Dispose() }

    # ---- verify
    Start-Sleep -Milliseconds 300
    $bad = 0
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        foreach ($it in $items) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir $it.f))
            $got = New-Object byte[] $bytes.Length
            Fill-Bytes $fs2 ([long]$it.off) $got
            if ((Get-Md5 $got) -eq (Get-Md5 $bytes)) { Write-Log ("verify " + $it.f + " OK") }
            else { Write-Log ("verify " + $it.f + " MISMATCH"); $bad++ }
        }
    } finally { $fs2.Dispose() }
    if ($bad -eq 0) { Write-Log "RESULT: MATCH - GPT v2 written and verified" } else { Write-Log ("RESULT: " + $bad + " MISMATCHES") }

    # ---- rescan
    Write-Log "diskpart rescan"
    $dp = Join-Path $WorkDir 'dp_rescan.txt'
    Set-Content -Path $dp -Value "rescan`nexit" -Encoding ASCII
    try {
        $o = & diskpart /s $dp 2>&1
        Write-Log ("  " + (($o | Select-Object -Last 4) -join ' / '))
    } catch { Write-Log ("  diskpart failed: " + $_.Exception.Message) }
    try { Update-HostStorageCache } catch {}

    for ($k = 0; $k -lt 6; $k++) {
        Start-Sleep -Seconds 2
        try {
            $parts = @(Get-Partition -DiskNumber $DriveNumber)
            Write-Log ("partitions(" + $parts.Count + "): " + (($parts | ForEach-Object { "p" + $_.PartitionNumber + "@" + $_.Offset + " " + $_.DriveLetter }) -join ' | '))
            if ($parts.Count -ge 7) { break }
        } catch {}
        try { Update-HostStorageCache } catch {}
    }

    # ---- channel
    $seeded = $false
    for ($k = 0; $k -lt 5 -and -not $seeded; $k++) {
        Start-Sleep -Seconds 2
        try {
            $part1 = Get-Partition -DiskNumber $DriveNumber -PartitionNumber 1 -ErrorAction Stop
            if ($part1.Offset -ne 37748736) { Write-Log ("  p1 offset " + $part1.Offset + " - still stale"); continue }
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
                Write-Log ("p1 at " + $vol.DriveLetter + ": filesystem still unreadable")
            }
        } catch { Write-Log ("  probe: " + $_.Exception.Message) }
    }
    if (-not $seeded) { Write-Log "p1 not readable yet - unplug the card reader and plug it back in" }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
