param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_p3f.log'
)

# Writes ONLY the 96 MiB boot partition (p3) with the vendor kernel + our
# instrumented initramfs (p3_v44f.img).  boot0, u-boot, the GPT and the
# other partitions are already verified good and are not touched.

$ErrorActionPreference = 'Stop'
$P3_OFF = 88080384
$CHUNK = 4MB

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

Set-Content -Path $LogFile -Value ("=== write p3 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1} size={2}" -f $cands[0].Number, $cands[0].FriendlyName, $cands[0].Size)

    $src = Join-Path $WorkDir 'p3_v44f.img'
    $p3 = [System.IO.File]::ReadAllBytes($src)
    if ($p3.Length -ne 100663296) { throw ("p3_v44f.img is " + $p3.Length + " bytes") }
    Write-Log ("source p3_v44f.img md5 " + (Get-Md5 $p3))

    # ---- pre-check: the current p3 must start with a boot image header ----
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        $cur = New-Object byte[] 2048
        Fill-Bytes $fs $P3_OFF $cur
        Write-Log ("current p3 magic '" + [Text.Encoding]::ASCII.GetString($cur, 0, 8) + "'")
        if ([Text.Encoding]::ASCII.GetString($cur, 0, 8) -ne 'ANDROID!') { throw "p3 does not hold a boot image - wrong disk?" }
    } finally { $fs.Dispose() }

    # ---- write ----
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            $out.Seek([long]$P3_OFF + $o, 'Begin') | Out-Null
            $out.Write($p3, $o, $len)
        }
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
    } finally { $out.Dispose() }
    Write-Log "96 MiB written"

    # ---- verify every chunk from a fresh handle ----
    Start-Sleep -Milliseconds 400
    $bad = 0
    $acc = 0
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            $got = New-Object byte[] $len
            $want = New-Object byte[] $len
            Fill-Bytes $fs2 ([long]$P3_OFF + $o) $got
            [Array]::Copy($p3, $o, $want, 0, $len)
            if ((Get-Md5 $got) -eq (Get-Md5 $want)) { $acc += $len }
            else { Write-Log ("  chunk @+" + $o + " MISMATCH"); $bad++ }
        }
    } finally { $fs2.Dispose() }
    Write-Log ("verify " + [math]::Round($acc / 1MB, 2) + " / 96 MiB matched")

    if ($bad -eq 0) { Write-Log "RESULT: OK - p3 written and verified" }
    else { Write-Log ("RESULT: " + $bad + " chunk(s) bad") }
    Write-Log "nothing else on the card was touched."
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
