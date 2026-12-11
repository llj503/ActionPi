param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\verify_v3.log',
    [switch]$FixMbr = $true
)

# Read-only audit of what actually landed on the card.
#
# Two bugs in apply_v3.ps1 are worked around here:
#   * the tail read died with ERROR_SECTOR_NOT_FOUND because .NET FileStream
#     buffers to 4096 bytes, so asking for 1536 bytes at "disk_end - 1536"
#     actually issues a 4096-byte read that runs past the end of the media;
#     fixed by opening with bufferSize = 1 (no buffering, exact reads);
#   * the LBA 0 comparison is done field by field, because an MBR can legitimately
#     differ in its 4-byte disk signature without being wrong.
#
# $FixMbr only rewrites the 512-byte MBR when the protective entry itself is
# wrong; nothing else is ever written.

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}
function Get-DevStream([System.IO.FileAccess]$acc) {
    return New-Object System.IO.FileStream($devPath, [System.IO.FileMode]::Open, $acc,
        [System.IO.FileShare]::ReadWrite, 1, [System.IO.FileOptions]::None)
}
function Fill-Bytes([System.IO.FileStream]$s, [long]$off, [byte[]]$buf) {
    $null = $s.Seek($off, 'Begin')
    $want = $buf.Length
    $read = 0
    while ($read -lt $want) {
        $n = $s.Read($buf, $read, $want - $read)
        if ($n -le 0) { throw ("short read at " + $off + " (got " + $read + "/" + $want + ")") }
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
function Get-Hex([byte[]]$b, [int]$off, [int]$len) {
    return (($b[$off..($off + $len - 1)] | ForEach-Object { $_.ToString('x2') }) -join ' ')
}

Set-Content -Path $LogFile -Value ("=== verify v3 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

$CHUNK = 4MB
$P3_OFF = 88080384
$TAIL_OFF = 125085153792
$LAST = 244306943
$script:devPath = ''

$mbr = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'gpt4_mbr.bin'))
$hdr = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'gpt4_primary_hdr.bin'))
$ent = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'gpt4_entries.bin'))
$bkp = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'gpt4_backup.bin'))
$boot = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'boot0_uboot_16m.bin'))
$p3 = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'p3_v44c.img'))

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "no disk of exactly 125085155328 bytes found - card not inserted?" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $script:devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1} size={2} bus={3}" -f $cands[0].Number, $cands[0].FriendlyName, $cands[0].Size, $cands[0].BusType)
    Write-Log ("logical sector: " + $cands[0].LogicalSectorSize + " B   physical: " + $cands[0].PhysicalSectorSize + " B")

    $bad = 0
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        # ---------------- LBA 0 : MBR, field by field ----------------
        $m0 = Get-Bytes $fs 0 512
        Write-Log ("LBA0 md5 " + (Get-Md5 $m0) + "  expected " + (Get-Md5 $mbr))
        Write-Log ("LBA0 sig   " + (Get-Hex $m0 510 2))
        Write-Log ("LBA0 entry actual   " + (Get-Hex $m0 446 16))
        Write-Log ("LBA0 entry expected " + (Get-Hex $mbr 446 16))
        $status = $m0[446]; $type = $m0[450]
        $start = [BitConverter]::ToUInt32($m0, 454)
        $size = [BitConverter]::ToUInt32($m0, 458)
        # 0xFFFFFFFF is the classic "whole disk" protective size and is what the
        # stock Allwinner MBR uses - it is just as valid as disk_sectors-1.
        $okMbr = ($m0[510] -eq 0x55 -and $m0[511] -eq 0xAA -and $type -eq 0xEE -and
                  $start -eq 1 -and ($size -eq $LAST -or $size -eq 0xFFFFFFFF))
        if ($okMbr) {
            Write-Log ("LBA0 fields OK (0xEE @1 size=" + $size + ") - a md5 difference here is harmless")
        } else {
            Write-Log ("LBA0 fields WRONG: type=0x" + $type.ToString('x2') + " start=" + $start + " size=" + $size)
            $bad++
        }

        # ---------------- LBA 1 : primary GPT header ----------------
        $g1 = Get-Bytes $fs 512 512
        $okHdr = ((Get-Md5 $g1) -eq (Get-Md5 $hdr))
        Write-Log ("LBA1 md5 " + (Get-Md5 $g1) + "  expected " + (Get-Md5 $hdr) + "  " + $(if ($okHdr) { "OK" } else { "MISMATCH" }))
        if (-not $okHdr) { $bad++ }

        # ---------------- LBA 2..3 : entry array ----------------
        $g2 = Get-Bytes $fs 1024 1024
        $okEnt = ((Get-Md5 $g2) -eq (Get-Md5 $ent))
        Write-Log ("LBA2-3 md5 " + (Get-Md5 $g2) + "  expected " + (Get-Md5 $ent) + "  " + $(if ($okEnt) { "OK" } else { "MISMATCH" }))
        if (-not $okEnt) { $bad++ }

        # ---------------- LBA 16 : boot0 ----------------
        $b0 = Get-Bytes $fs 8192 512
        $b0hex = Get-Hex $b0 0 12
        $b0asc = [Text.Encoding]::ASCII.GetString($b0, 4, 8)
        Write-Log ("byte 8192 : " + $b0hex + "  ascii='" + $b0asc + "'")
        if ($b0[4] -eq 0x65 -and $b0[5] -eq 0x47 -and $b0[6] -eq 0x4F -and $b0[7] -eq 0x4E) {
            Write-Log "boot0 magic 'eGON' PRESENT"
        } else {
            Write-Log "boot0 magic MISSING - card is not bootable"
            $bad++
        }

        # ---------------- 0 .. 16 MiB : boot0 + u-boot package ----------------
        # Skip bytes 0..2047: that is the MBR + primary GPT + entry array, which
        # this pass deliberately replaced, so it can never match the file.
        # Everything from byte 2048 onwards must be byte-identical.
        $acc = 0
        foreach ($o in @(2048, 4MB, 8MB, 12MB)) {
            $len = [Math]::Min($CHUNK, $boot.Length - $o)
            $buf = New-Object byte[] $len
            $want = New-Object byte[] $len
            Fill-Bytes $fs ([long]$o) $buf
            [Array]::Copy($boot, $o, $want, 0, $len)
            if ((Get-Md5 $buf) -eq (Get-Md5 $want)) { $acc += $len }
            else { Write-Log ("  boot region chunk @+" + $o + " (" + $len + " B) MISMATCH"); $bad++ }
        }
        Write-Log ("2048..16 MiB matched " + [math]::Round($acc / 1MB, 2) + " MiB (MBR+GPT area excluded by design)")

        # ---------------- tail 3 sectors : backup GPT ----------------
        $t = Get-Bytes $fs $TAIL_OFF 1536
        $okTail = ((Get-Md5 $t) -eq (Get-Md5 $bkp))
        Write-Log ("tail md5 " + (Get-Md5 $t) + "  expected " + (Get-Md5 $bkp) + "  " + $(if ($okTail) { "OK" } else { "MISMATCH" }))
        if (-not $okTail) { $bad++ }

        # ---------------- p3 ----------------
        $acc3 = 0
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            if ($len -ne $CHUNK) { $buf = New-Object byte[] $len; $want = New-Object byte[] $len }
            Fill-Bytes $fs ([long]$P3_OFF + $o) $buf
            [Array]::Copy($p3, $o, $want, 0, $len)
            if ((Get-Md5 $buf) -eq (Get-Md5 $want)) { $acc3 += $len }
            else { Write-Log ("  p3 chunk @+" + $o + " MISMATCH"); $bad++ }
        }
        Write-Log ("p3 matched " + [math]::Round($acc3 / 1MB, 2) + " / 96 MiB")
    } finally { $fs.Dispose() }

    # ---------------- optional MBR repair ----------------
    if ($bad -gt 0 -and $FixMbr -and $okMbr -eq $false) {
        Write-Log "repairing the 512-byte MBR only"
        $o2 = Get-DevStream([System.IO.FileAccess]::Write)
        try {
            $null = $o2.Seek(0, 'Begin')
            $o2.Write($mbr, 0, 512)
            try { $o2.Flush($true) } catch { try { $o2.Flush() } catch {} }
        } finally { $o2.Dispose() }
        Start-Sleep -Milliseconds 300
        $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
        try {
            $m1 = Get-Bytes $fs2 0 512
            $s2 = [BitConverter]::ToUInt32($m1, 458)
            Write-Log ("after repair: type=0x" + $m1[450].ToString('x2') + " start=" + [BitConverter]::ToUInt32($m1, 454) + " size=" + $s2 + " md5=" + (Get-Md5 $m1))
            if ($m1[450] -eq 0xEE -and [BitConverter]::ToUInt32($m1, 454) -eq 1) { $bad = $bad - 1 }
        } finally { $fs2.Dispose() }
    }

    if ($bad -eq 0) { Write-Log "RESULT: VERIFIED - card is bootable and carries the instrumented boot image" }
    else { Write-Log ("RESULT: " + $bad + " problem(s), see above") }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done (read-only except a possible 512-byte MBR repair)"
}
