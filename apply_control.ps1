param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\apply_control.log'
)

# Control experiment, one boot:
#   1. dump the card's current U-Boot env (proves it is still the stock one)
#   2. write the TRUE stock boot partition  (does the chain work at all?)
#   3. write the marked env                 (where exactly does it stop?)
#
# boot0 / u-boot / GPT / p1 / p4 / p5 / p6 are not touched.

$ErrorActionPreference = 'Stop'
$P3_OFF = 88080384
$P2_OFF = 71303168
$ENV_LEN = 131072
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
    $want = $buf.Length; $read = 0
    while ($read -lt $want) {
        $n = $s.Read($buf, $read, $want - $read)
        if ($n -le 0) { throw ("short read at " + $off) }
        $read += $n
    }
}
function Get-Md5([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    $h = $m.ComputeHash($b); $m.Dispose()
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}

Set-Content -Path $LogFile -Value ("=== control " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    if ($cands.Count -gt 1) { throw ("ambiguous: disks " + (($cands | ForEach-Object { $_.Number }) -join ',')) }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1}" -f $cands[0].Number, $cands[0].FriendlyName)

    # ---------- 1. dump the current env ----------
    $cur = New-Object byte[] $ENV_LEN
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs $P2_OFF $cur } finally { $fs.Dispose() }
    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory -Path $dumpDir }
    [System.IO.File]::WriteAllBytes((Join-Path $dumpDir 'p2_before.bin'), $cur)
    Write-Log ("current env md5 " + (Get-Md5 $cur) + " (first 128 KiB)")

    # ---------- 2. write the stock boot partition ----------
    $p3 = [System.IO.File]::ReadAllBytes('F:\dropbear-ssh\batocera-fix\a527-port\stock\p3_boot.img')
    if ($p3.Length -ne 100663296) { throw ("stock p3 is " + $p3.Length) }
    Write-Log ("stock p3 md5 " + (Get-Md5 $p3) + "  kernel_size " + [BitConverter]::ToUInt32($p3, 8))
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            $out.Seek([long]$P3_OFF + $o, 'Begin') | Out-Null
            $out.Write($p3, $o, $len)
        }
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
    } finally { $out.Dispose() }
    Write-Log "stock p3 written (96 MiB)"

    # ---------- 3. write the marked env ----------
    $env2 = [System.IO.File]::ReadAllBytes((Join-Path $WorkDir 'p2_marked.bin'))
    if ($env2.Length -ne $ENV_LEN) { throw ("p2_marked.bin is " + $env2.Length) }
    $out = Get-DevStream([System.IO.FileAccess]::Write)
    try {
        $null = $out.Seek([long]$P2_OFF, 'Begin')
        $out.Write($env2, 0, $env2.Length)
        try { $out.Flush($true) } catch { try { $out.Flush() } catch {} }
    } finally { $out.Dispose() }
    Write-Log ("marked env written (md5 " + (Get-Md5 $env2) + ")")

    # ---------- verify ----------
    Start-Sleep -Milliseconds 400
    $bad = 0
    $acc = 0
    $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
    try {
        $buf = New-Object byte[] $CHUNK
        $want = New-Object byte[] $CHUNK
        for ($o = 0; $o -lt $p3.Length; $o += $CHUNK) {
            $len = [Math]::Min($CHUNK, $p3.Length - $o)
            if ($len -ne $CHUNK) { $buf = New-Object byte[] $len; $want = New-Object byte[] $len }
            Fill-Bytes $fs2 ([long]$P3_OFF + $o) $buf
            [Array]::Copy($p3, $o, $want, 0, $len)
            if ((Get-Md5 $buf) -eq (Get-Md5 $want)) { $acc += $len }
            else { Write-Log ("  p3 chunk @+" + $o + " MISMATCH"); $bad++ }
        }
        $back = New-Object byte[] $ENV_LEN
        Fill-Bytes $fs2 $P2_OFF $back
        if ((Get-Md5 $back) -eq (Get-Md5 $env2)) { Write-Log "verify env OK" }
        else { Write-Log "verify env MISMATCH"; $bad++ }
    } finally { $fs2.Dispose() }
    Write-Log ("verify p3 " + [math]::Round($acc / 1MB, 2) + " / 96 MiB")

    if ($bad -eq 0) { Write-Log "RESULT: OK - stock p3 + marked env in place" }
    else { Write-Log ("RESULT: " + $bad + " problem(s)") }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
