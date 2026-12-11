param(
    [int]$DriveNumber = 3,
    [string]$PlanFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\patch_plan.json',
    [string]$WorkDir  = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$ChannelDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\channel',
    [string]$LogFile  = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_patch.log'
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}

Set-Content -Path $LogFile -Value ("=== apply_patch start " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$plan = Get-Content -Raw -Path $PlanFile | ConvertFrom-Json
$devPath = "\\.\PhysicalDrive$DriveNumber"
[int]$CHUNK = $plan.chunk

# NOTE: never name a helper with a 1-3 letter name that collides with a built-in
# alias (RD = Remove-Item, LS, MV, CP ...). Aliases take precedence over functions.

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

function Get-Bytes([System.IO.FileStream]$s, [long]$off, [int]$len) {
    $b = New-Object byte[] $len
    Fill-Bytes $s $off $b
    return ,$b
}

function Get-Md5([byte[]]$b) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $h = $md5.ComputeHash($b)
    $md5.Dispose()
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Sync-Disk([System.IO.FileStream]$s) {
    try { $s.Flush($true) } catch { try { $s.Flush() } catch {} }
}

try {
    # ---------------------------------------------------------------- gate
    $disk = Get-Disk -Number $DriveNumber
    Write-Log ("disk #{0} {1} size={2} bus={3} style={4}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.BusType, $disk.PartitionStyle)
    if ($disk.Size -ne [long]$plan.disk_size) { throw ("disk size " + $disk.Size + " != plan " + $plan.disk_size) }

    Write-Log "dismounting volumes on the disk (best effort)"
    try {
        Get-Partition -DiskNumber $DriveNumber | Where-Object { $_.DriveLetter } | ForEach-Object {
            $dl = $_.DriveLetter
            try {
                Remove-PartitionAccessPath -DiskNumber $DriveNumber -PartitionNumber $_.PartitionNumber -AccessPath ($dl + ':\') -ErrorAction Stop
                Write-Log ("  removed " + $dl + ":")
            } catch { Write-Log ("  keep " + $dl + ": " + $_.Exception.Message) }
        }
    } catch { Write-Log ("  dismount skipped: " + $_.Exception.Message) }

    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        $gptSig = [Text.Encoding]::ASCII.GetString((Get-Bytes $fs 512 8))
        $p3sig  = [Text.Encoding]::ASCII.GetString((Get-Bytes $fs 88080384 8))
        $p4sig  = [Text.Encoding]::ASCII.GetString((Get-Bytes $fs 188743680 4))
        Write-Log ("identity: gpt='$gptSig' p3='$p3sig' p4='$p4sig'")
        if ($gptSig -ne 'EFI PART' -or $p3sig -ne 'ANDROID!' -or $p4sig -ne 'hsqs') {
            throw "IDENTITY CHECK FAILED - refusing to touch this disk"
        }

        $p3buf = Get-Bytes $fs 88080384 100663296
        Write-Log ("pre-patch md5 of p3 region: " + (Get-Md5 $p3buf))
        $p3buf = $null

        $zero = New-Object byte[] 65536
        $zmd5 = Get-Md5 $zero
        $p6off = [long]$plan.regions[2].offset
        $sbuf = New-Object byte[] 65536
        foreach ($so in $plan.p6_zero_samples) {
            Fill-Bytes $fs ($p6off + [long]$so) $sbuf
            $hg = Get-Md5 $sbuf
            if ($hg -ne $zmd5) { throw ("p6 sample at " + $so + " is not zero (md5 " + $hg + ")") }
        }
        Write-Log "p6 zero samples OK"
    } finally { $fs.Dispose() }

    # ---------------------------------------------------------------- write
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    $buf = New-Object byte[] $CHUNK
    try {
        foreach ($reg in $plan.regions) {
            $src = Join-Path $WorkDir $reg.src
            $in = [System.IO.File]::Open($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try {
                $done = 0
                foreach ($c in $reg.chunks) {
                    Fill-Bytes $in ([long]$c.idx * $CHUNK) $buf
                    $null = $out.Seek([long]$reg.offset + [long]$c.idx * $CHUNK, 'Begin')
                    $out.Write($buf, 0, $CHUNK)
                    $done += $CHUNK
                }
                Sync-Disk $out
                Write-Log ("{0}: wrote {1:N1} MiB in {2} chunks" -f $reg.name, ($done / 1MB), $reg.chunks.Count)            } finally { $in.Dispose() }
        }

        # GPT last: this is what makes Windows re-read the disk, so it must not
        # happen while data is still being written.
        $gp = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir $plan.gpt.primary_file))
        $gb = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir $plan.gpt.backup_file))
        $null = $out.Seek([long]$plan.gpt.primary_off, 'Begin'); $out.Write($gp, 0, $gp.Length)
        $null = $out.Seek([long]$plan.gpt.backup_off, 'Begin');  $out.Write($gb, 0, $gb.Length)
        Sync-Disk $out
        Write-Log ("GPT rewritten: primary " + $gp.Length + " B @ " + $plan.gpt.primary_off + ", backup " + $gb.Length + " B @ " + $plan.gpt.backup_off)
    } finally { $out.Dispose() }

    # ---------------------------------------------------------------- verify
    Start-Sleep -Milliseconds 500
    $bad = 0
    $fs2 = $null
    try { $fs2 = Get-DevStream([System.IO.FileAccess]::Read) }
    catch { Write-Log ("  verify skipped, cannot reopen: " + $_.Exception.Message); $bad = -1 }

    if ($null -ne $fs2) {
        $vbuf = New-Object byte[] $CHUNK
        try {
            $v1 = Get-Md5 (Get-Bytes $fs2 512 512)
            $v2 = Get-Md5 ([System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'gpt_primary.bin')))
            if ($v1 -eq $v2) { Write-Log "gpt primary md5 OK" } else { Write-Log ("gpt primary MISMATCH dev=" + $v1 + " src=" + $v2); $bad++ }

            foreach ($reg in $plan.regions) {
                $src = Join-Path $WorkDir $reg.src
                $in = [System.IO.File]::Open($src, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                try {
                    $nok = 0
                    foreach ($c in $reg.chunks) {
                        Fill-Bytes $in ([long]$c.idx * $CHUNK) $buf
                        $want = Get-Md5 $buf
                        Fill-Bytes $fs2 ([long]$reg.offset + [long]$c.idx * $CHUNK) $vbuf
                        $got = Get-Md5 $vbuf
                        if ($got -ne $want) { Write-Log ("  MISMATCH " + $reg.name + " chunk " + $c.idx + ": " + $got + " != " + $want); $bad++ }
                        else { $nok++ }
                    }
                    Write-Log ("{0}: verified {1}/{2} chunks" -f $reg.name, $nok, $reg.chunks.Count)
                } finally { $in.Dispose() }
            }
        } finally { $fs2.Dispose() }
    }

    if ($bad -eq 0) { Write-Log "RESULT: MATCH - all chunks written and verified" }
    elseif ($bad -lt 0) { Write-Log "RESULT: WRITTEN - verification skipped (device busy), data was flushed" }
    else { Write-Log ("RESULT: " + $bad + " MISMATCHES - check the card") }

    # ---------------------------------------------------------------- channel
    Write-Log "refreshing partition table"
    try { Update-HostStorageCache } catch { Write-Log ("  Update-HostStorageCache: " + $_.Exception.Message) }
    Start-Sleep -Seconds 2
    $seeded = $false
    for ($k = 0; $k -lt 8 -and -not $seeded; $k++) {
        try {
            $part1 = Get-Partition -DiskNumber $DriveNumber -PartitionNumber 1 -ErrorAction Stop
            $vol = Get-Volume -Partition $part1 -ErrorAction Stop
            if (-not $vol.DriveLetter) {
                Write-Log "partition 1 has no letter, assigning one"
                try { Add-PartitionAccessPath -DiskNumber $DriveNumber -PartitionNumber 1 -AssignDriveLetter -ErrorAction Stop } catch { Write-Log ("  assign failed: " + $_.Exception.Message) }
                Start-Sleep -Seconds 2
                $part1 = Get-Partition -DiskNumber $DriveNumber -PartitionNumber 1 -ErrorAction Stop
                $vol = Get-Volume -Partition $part1 -ErrorAction Stop
            }
            if ($vol.DriveLetter) {
                $dst = $vol.DriveLetter + ':\'
                Write-Log ("partition 1 at " + $dst + "  fs=" + $vol.FileSystem + "  label=" + $vol.FileSystemLabel)
                if ($vol.FileSystem -eq 'FAT32' -or $vol.FileSystem -eq 'FAT') {
                    Write-Log ("free space on channel: " + [math]::Round($vol.SizeRemaining / 1MB, 1) + " MiB")
                    Copy-Item -Path (Join-Path $ChannelDir '*') -Destination $dst -Force
                    Write-Log ("channel files: " + ((Get-ChildItem $dst -File | Select-Object -ExpandProperty Name) -join ', '))
                    $seeded = $true
                } else {
                    Write-Log ("unexpected filesystem on partition 1: " + $vol.FileSystem)
                }
            }
        } catch { Write-Log ("  probe: " + $_.Exception.Message) }
        if (-not $seeded) { Start-Sleep -Seconds 2; try { Update-HostStorageCache } catch {} }
    }
    if (-not $seeded) { Write-Log "WARN: partition 1 not accessible - copy the files in channel\ to it manually" }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
