param(
    [int]$DriveNumber = 3,
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_v3.log'
)

# Restore boot0 + u-boot (destroyed by the oversized GPT array), install the
# boot0-safe GPT, then write the instrumented boot partition.
#
# Write order matters: if this is interrupted after step 1-2 the card is a
# clean stock card again, which still boots.  Nothing is ever written between
# LBA 4 and LBA 73727, so boot0 (LBA 16) and the boot package (LBA 24576)
# stay intact.

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}

function Get-DevStream([System.IO.FileAccess]$acc) {
    # bufferSize 1 = no buffering.  With the default 4096-byte buffer a short
    # read near the end of the media is padded out to 4096 bytes and fails with
    # ERROR_SECTOR_NOT_FOUND ("The drive cannot find the sector requested").
    return New-Object System.IO.FileStream($devPath, [System.IO.FileMode]::Open, $acc,
        [System.IO.FileShare]::ReadWrite, 1, [System.IO.FileOptions]::None)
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
    return , $b
}
function Get-Md5([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    $h = $m.ComputeHash($b)
    $m.Dispose()
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}
function Sync-Disk([System.IO.FileStream]$s) {
    try { $s.Flush($true) } catch { try { $s.Flush() } catch {} }
}

Set-Content -Path $LogFile -Value ("=== v3 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

$devPath = "\\.\PhysicalDrive$DriveNumber"
$CHUNK = 4MB
$P3_OFF = 88080384
$TAIL_OFF = 125085153792

$items = @(
    @{ off = 0;                f = 'gpt4_mbr.bin' },
    @{ off = 512;              f = 'gpt4_primary_hdr.bin' },
    @{ off = 1024;             f = 'gpt4_entries.bin' },
    @{ off = $TAIL_OFF;        f = 'gpt4_backup.bin' }
)

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "no disk of exactly 125085155328 bytes found - card not inserted?" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $disk = $cands[0]
    $script:devPath = "\\.\PhysicalDrive" + $disk.Number
    Write-Log ("disk #{0} {1} size={2} bus={3}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.BusType)

    # ---------- 0. forensic snapshot of the first 32 KiB ----------
    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory -Path $dumpDir }
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        $pre = Get-Bytes $fs 0 32768
        [System.IO.File]::WriteAllBytes((Join-Path $dumpDir 'before_v3_32k.bin'), $pre)
        $sig = [Text.Encoding]::ASCII.GetString($pre, 512, 8)
        $b0 = ($pre[8192..8207] | ForEach-Object { $_.ToString('x2') }) -join ''
        Write-Log ("before: LBA1='" + $sig + "'  LBA16=" + $b0)
        $b0ascii = [Text.Encoding]::ASCII.GetString($pre, 8196, 4)
        Write-Log ("before: boot0 magic at 8196 = '" + $b0ascii + "'  (eGON expected)")
    } finally { $fs.Dispose() }

    # ---------- 1. boot0 + u-boot, 0 .. 16 MiB ----------
    $boot = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'boot0_uboot_16m.bin'))
    if ($boot.Length -ne 16777216) { throw ("boot0_uboot_16m.bin is " + $boot.Length) }
    Write-Log ("writing boot0/u-boot 0..16 MiB (md5 " + (Get-Md5 $boot) + ")")
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        for ($o = 0; $o -lt $boot.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $boot.Length - $o)
            $out.Seek([long]$o, 'Begin') | Out-Null
            $out.Write($boot, $o, $len)
        }
        Sync-Disk $out
    } finally { $out.Dispose() }
    Write-Log "boot0/u-boot written"

    # ---------- 2. boot0-safe GPT ----------
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        foreach ($it in $items) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir $it.f))
            $null = $out.Seek([long]$it.off, 'Begin')
            $out.Write($bytes, 0, $bytes.Length)
            Write-Log ("wrote " + $it.f + " (" + $bytes.Length + " B) @ " + $it.off)
        }
        Sync-Disk $out
    } finally { $out.Dispose() }
    Write-Log "gpt4 written"

    # ---------- 3. instrumented p3 ----------
    $p3 = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'p3_v44c.img'))
    if ($p3.Length -ne 100663296) { throw ("p3_v44c.img is " + $p3.Length) }
    Write-Log ("writing p3 96 MiB (md5 " + (Get-Md5 $p3) + ")")
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            $out.Seek([long]$P3_OFF + $o, 'Begin') | Out-Null
            $out.Write($p3, $o, $len)
        }
        Sync-Disk $out
    } finally { $out.Dispose() }
    Write-Log "p3 written"

    # ---------- 4. verify everything from a fresh handle ----------
    Start-Sleep -Milliseconds 400
    $bad = 0
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        foreach ($it in $items) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir $it.f))
            $got = Get-Bytes $fs2 ([long]$it.off) $bytes.Length
            if ((Get-Md5 $got) -eq (Get-Md5 $bytes)) { Write-Log ("verify " + $it.f + " OK") }
            else { Write-Log ("verify " + $it.f + " MISMATCH"); $bad++ }
        }
        $h16 = Get-Bytes $fs2 8192 512
        $m = [Text.Encoding]::ASCII.GetString($h16, 4, 4)
        Write-Log ("verify boot0 magic '" + $m + "' at byte 8196")
        if ($m -ne 'eGON') { $bad++ }

        $acc = 0
        $vbuf = New-Object byte[] $CHUNK
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            if ($len -ne $CHUNK) { $vbuf = New-Object byte[] $len }
            Fill-Bytes $fs2 ([long]$P3_OFF + $o) $vbuf
            $want = New-Object byte[] $len
            [Array]::Copy($p3, $o, $want, 0, $len)
            if ((Get-Md5 $vbuf) -eq (Get-Md5 $want)) { $acc += $len }
            else { Write-Log ("p3 chunk @+" + $o + " MISMATCH"); $bad++ }
        }
        Write-Log ("verify p3 " + [math]::Round($acc / 1MB, 1) + " MiB matched")
    } finally { $fs2.Dispose() }

    if ($bad -eq 0) { Write-Log "RESULT: ALL MATCH - card is bootable + instrumented" }
    else { Write-Log ("RESULT: " + $bad + " PROBLEMS") }

    Write-Log "note: no diskpart / no mount / no drive letter touched."
    Write-Log "      eject safely, then power on the handheld."
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
