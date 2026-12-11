param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_p2v5.log'
)

# Writes ONLY the 128 KiB U-Boot env block (p2 @ 71303168) with p2_v5.bin.
# Delta vs the env currently on the card:
#   extra       = console=tty0      <- makes kernel/init output appear on the LCD
#   loglevel    = 7                 (was 4)
#   boot_normal = staged markers m3/m4 instead of the broken setenv m2 ${?}
#   bootcmd     = run setargs_mmc boot_normal   (m1 marker removed)
# Everything else is preserved from the env the device itself saved.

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

Set-Content -Path $LogFile -Value ("=== write p2_v5 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1}" -f $cands[0].Number, $cands[0].FriendlyName)

    $src = Join-Path $WorkDir 'p2_v5.bin'
    $buf = [System.IO.File]::ReadAllBytes($src)
    if ($buf.Length -ne $P2_LEN) { throw ("p2_v5.bin is " + $buf.Length + " bytes") }
    Write-Log ("source p2_v5.bin md5 " + (Get-Md5 $buf))

    # ---- forensic copy of what is there now ----
    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory $dumpDir }
    $before = New-Object byte[] $P2_LEN
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs $P2_OFF $before } finally { $fs.Dispose() }
    $bpath = Join-Path $dumpDir 'p2_before_v5.bin'
    [System.IO.File]::WriteAllBytes($bpath, $before)
    Write-Log ("before: md5 " + (Get-Md5 $before) + "  flags 0x" + $before[4].ToString('x2'))

    # ---- refuse to write if the block we are about to replace is not an env ----
    if ($before[0] -eq 0 -and $before[1] -eq 0 -and $before[2] -eq 0 -and $before[3] -eq 0) {
        throw "p2 looks empty - refusing to write"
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

        # decode the four variables that matter, straight out of the card
        $txt = [Text.Encoding]::ASCII.GetString($got, 5, $P2_LEN - 5)
        $vars = @{}
        foreach ($kv in $txt.Split([char]0)) {
            if ($kv.Length -lt 3) { continue }
            $i = $kv.IndexOf('=')
            if ($i -lt 1) { continue }
            $vars[$kv.Substring(0, $i)] = $kv.Substring($i + 1)
        }
        Write-Log ("decoded " + $vars.Count + " variables")
        foreach ($k in @('extra', 'loglevel', 'bootcmd', 'boot_normal', 'console', 'mmc_root')) {
            $v = '<absent>'
            if ($vars.ContainsKey($k)) { $v = $vars[$k] }
            Write-Log ("  {0} = {1}" -f $k, $v)
        }
        if (-not $vars.ContainsKey('extra') -or $vars['extra'] -ne 'console=tty0') {
            Write-Log "WARNING: extra is not console=tty0"
        }
        Write-Log "RESULT: OK - boot will now print to the LCD (console=tty0)"
    } else {
        Write-Log ("verify MISMATCH  card " + $mv)
        Write-Log "RESULT: FAILED"
    }
    Write-Log "p3 (boot image) and every other partition untouched."
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
