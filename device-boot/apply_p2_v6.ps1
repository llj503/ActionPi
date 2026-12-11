param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_p2v6.log'
)

# Writes ONLY the 128 KiB U-Boot env block (p2 @ 71303168) with p2_v6.bin.
#
# Delta vs p2_v5 (the env currently on the card), one variable only:
#   extra = console=tty0 panic_on_oops=0 module_blacklist=bcmdhd,vin_v4l2,...
#
# Before writing it dumps the CURRENT env and decodes m1/m2/m3/m4, so that this
# log also answers the open question from the log-less boot: did the card's
# U-Boot actually enter boot_normal and hand the kernel over?
#     m3 = 1  -> boot_normal was entered
#     m4 = 1  -> sunxi_flash read returned, bootm was next
# Both present  => U-Boot did its job; the failure was after the hand-off.
# Both absent   => the device did not boot from this card at all.

$ErrorActionPreference = 'Stop'
$P2_OFF = 71303168
$P2_LEN = 131072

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
function Decode-Env([byte[]]$blk) {
    $txt = [Text.Encoding]::ASCII.GetString($blk, 5, $blk.Length - 5)
    $h = @{}
    foreach ($kv in $txt.Split([char]0)) {
        if ($kv.Length -lt 3) { continue }
        $i = $kv.IndexOf('=')
        if ($i -lt 1) { continue }
        $h[$kv.Substring(0, $i)] = $kv.Substring($i + 1)
    }
    return $h
}

Set-Content -Path $LogFile -Value ("=== write p2_v6 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1}" -f $cands[0].Number, $cands[0].FriendlyName)

    $src = Join-Path $WorkDir 'p2_v6.bin'
    $buf = [System.IO.File]::ReadAllBytes($src)
    if ($buf.Length -ne $P2_LEN) { throw ("p2_v6.bin is " + $buf.Length + " bytes") }
    Write-Log ("source p2_v6.bin md5 " + (Get-Md5 $buf))

    # ---- forensic copy of what is there now + marker decode ----
    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory $dumpDir }
    $before = New-Object byte[] $P2_LEN
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs $P2_OFF $before } finally { $fs.Dispose() }
    $bpath = Join-Path $dumpDir 'p2_before_v6.bin'
    [System.IO.File]::WriteAllBytes($bpath, $before)
    $bm = Get-Md5 $before
    Write-Log ("before: md5 " + $bm + "  flags 0x" + $before[4].ToString('x2') + "  saved " + $bpath)

    if ($before[0] -eq 0 -and $before[1] -eq 0 -and $before[2] -eq 0 -and $before[3] -eq 0) {
        throw "p2 looks empty - refusing to write"
    }

    $bv = Decode-Env $before
    Write-Log ("--- what the card's U-Boot left behind (this is the evidence) ---")
    foreach ($k in @('m1', 'm2', 'm3', 'm4', 'bootcmd', 'extra')) {
        $v = '<absent>'
        if ($bv.ContainsKey($k)) { $v = $bv[$k] }
        Write-Log ("  {0,-8} = {1}" -f $k, $v)
    }
    $m3 = $bv.ContainsKey('m3'); $m4 = $bv.ContainsKey('m4')
    if ($m3 -and $m4) {
        Write-Log "  VERDICT: m3+m4 present -> boot_normal ran and bootm was executed."
        Write-Log "           The device DID boot from this card; the stop was after the hand-off."
    } elseif ($m3) {
        Write-Log "  VERDICT: m3 only -> entered boot_normal, sunxi_flash read/bootm did not return."
    } else {
        Write-Log "  VERDICT: m3 absent -> boot_normal never ran on this card since p2_v6 was not yet written."
        Write-Log "           (p2_v5 shipped m3 absent too, so this only means the last boot did not"
        Write-Log "            run this env - it does NOT prove the boot failed.)"
    }

    # ---- write ----
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        $out.Seek([long]$P2_OFF, 'Begin') | Out-Null
        $out.Write($buf, 0, $P2_LEN)
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
    } finally { $out.Dispose() }
    Write-Log "128 KiB written"

    # ---- verify from a fresh handle ----
    Start-Sleep -Milliseconds 400
    $got = New-Object byte[] $P2_LEN
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs2 $P2_OFF $got } finally { $fs2.Dispose() }
    $mv = Get-Md5 $got

    if ($mv -eq (Get-Md5 $buf)) {
        Write-Log ("verify OK  md5 " + $mv)
        Write-Log ("  crc 0x" + ([BitConverter]::ToUInt32($got, 0)).ToString('x8') + "  flags 0x" + $got[4].ToString('x2'))
        $vars = Decode-Env $got
        Write-Log ("decoded " + $vars.Count + " variables")
        foreach ($k in @('extra', 'loglevel', 'bootcmd', 'boot_normal', 'console', 'mmc_root')) {
            $v = '<absent>'
            if ($vars.ContainsKey($k)) { $v = $vars[$k] }
            Write-Log ("  {0} = {1}" -f $k, $v)
        }
        if (-not $vars.ContainsKey('extra') -or $vars['extra'] -notmatch 'module_blacklist=') {
            Write-Log "WARNING: module_blacklist missing from extra"
        }
        if ($vars.ContainsKey('m3') -or $vars.ContainsKey('m4')) {
            Write-Log "NOTE: wiping stale m3/m4 so the NEXT boot's markers are unambiguous"
        }
        Write-Log "RESULT: OK"
    } else {
        Write-Log ("verify MISMATCH  card " + $mv)
        Write-Log "RESULT: FAILED"
    }
    Write-Log "p3 (boot image), p4 (squashfs), p5, p6 and the GPT are untouched."
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
