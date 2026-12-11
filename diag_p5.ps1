param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\diag_p5.log'
)

# Read-only diagnosis that does not depend on p1 being writable by the device.
#   1. p2 (U-Boot env)  -> m3 / m4 markers prove how far the boot chain got
#   2. p5 head 1 GiB    -> looked at locally with debugfs for /bootlog.txt,
#                          the fallback file boot-custom.sh writes when it
#                          cannot find the FAT32 channel partition
#   3. FAT dirty bit of G:
# Nothing is written to the card.

$ErrorActionPreference = 'Stop'
$P2_OFF = 71303168
$P2_LEN = 131072
$P5_OFF = 2873098240
$P5_LEN = 1073741824

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}
function Get-DevStream([System.IO.FileAccess]$acc) {
    return New-Object System.IO.FileStream($devPath, [System.IO.FileMode]::Open, $acc,
        [System.IO.FileShare]::ReadWrite, 1, [System.IO.FileOptions]::None)
}
function Fill-Bytes([System.IO.FileStream]$s, [long]$off, [byte[]]$buf, [int]$len) {
    $null = $s.Seek($off, 'Begin')
    $read = 0
    while ($read -lt $len) {
        $n = $s.Read($buf, $read, $len - $read)
        if ($n -le 0) { throw ("short read at " + $off) }
        $read += $n
    }
}

Set-Content -Path $LogFile -Value ("=== diag p2/p5 " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    if ($cands.Count -gt 1) { throw "ambiguous card" }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number
    Write-Log ("disk #{0} {1}" -f $cands[0].Number, $cands[0].FriendlyName)

    # ---------------- 1. U-Boot env: m3 / m4 ----------------
    $p2 = New-Object byte[] $P2_LEN
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs $P2_OFF $p2 $P2_LEN } finally { $fs.Dispose() }
    $txt = [Text.Encoding]::ASCII.GetString($p2, 5, $P2_LEN - 5)
    $vars = @{}
    foreach ($kv in $txt.Split([char]0)) {
        if ($kv.Length -lt 3) { continue }
        $i = $kv.IndexOf('=')
        if ($i -lt 1) { continue }
        $vars[$kv.Substring(0, $i)] = $kv.Substring($i + 1)
    }
    Write-Log ("env: crc 0x" + ([BitConverter]::ToUInt32($p2, 0)).ToString('x8') + " flags 0x" + $p2[4].ToString('x2') + " vars " + $vars.Count)
    foreach ($k in @('m3', 'm4', 'm1', 'm2', 'extra', 'loglevel', 'bootcmd', 'boot_normal')) {
        $v = '<absent>'
        if ($vars.ContainsKey($k)) { $v = $vars[$k] }
        Write-Log ("  {0} = {1}" -f $k, $v)
    }
    if ($vars.ContainsKey('m3')) { Write-Log "  -> boot_normal WAS entered" } else { Write-Log "  -> m3 absent: boot_normal never entered" }
    if ($vars.ContainsKey('m4')) { Write-Log "  -> sunxi_flash read returned, bootm is next" } else { Write-Log "  -> m4 absent" }

    # ---------------- 2. p5 head ----------------
    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory $dumpDir }
    $p5path = Join-Path $dumpDir 'p5_full.bin'
    Write-Log ("reading p5 1 GiB -> " + $p5path + "  (this takes ~1 minute)")
    $buf = New-Object byte[] (4MB)
    $out = [System.IO.File]::Create($p5path)
    try {
        $fs2 = Get-DevStream([System.IO.FileAccess]::Read)
        try {
            $null = $fs2.Seek([long]$P5_OFF, 'Begin')
            $left = $P5_LEN
            $done = 0
            while ($left -gt 0) {
                $want = [Math]::Min($buf.Length, $left)
                $n = $fs2.Read($buf, 0, $want)
                if ($n -le 0) { throw "short read on p5" }
                $out.Write($buf, 0, $n)
                $left -= $n; $done += $n
                if (($done % (64MB)) -eq 0) { Write-Log ("  " + [math]::Round($done / 1MB) + " / 1024 MiB") }
            }
        } finally { $fs2.Dispose() }
    } finally { $out.Dispose() }
    Write-Log "p5 dumped"

    $sb = New-Object byte[] 2048
    $fh = [System.IO.File]::OpenRead($p5path)
    try { $null = $fh.Read($sb, 0, 2048) } finally { $fh.Dispose() }
    if ($sb[1080] -eq 0x53 -and $sb[1081] -eq 0xEF) {
        $label = [Text.Encoding]::ASCII.GetString($sb, 1144, 16).Trim([char]0)
        Write-Log ("p5 ext4 OK  label='" + $label + "'")
    } else {
        Write-Log ("p5 does NOT look like ext4: " + $sb[1080].ToString('x2') + $sb[1081].ToString('x2'))
    }

    # ---------------- 3. FAT dirty bit ----------------
    Write-Log "fsutil dirty query G:"
    $d = & fsutil dirty query G: 2>&1 | Out-String
    Write-Log ("  " + $d.Trim())

    Write-Log "RESULT: done - now run  grep_bootlog"
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
