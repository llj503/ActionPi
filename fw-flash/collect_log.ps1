param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\collect_log.log'
)

# Read-only.  Pulls the boot log off the card: lists the partition table the
# kernel would see, copies anything that looks like a log file out of the
# 32 MiB boot-resource partition, and always dumps that partition raw so it can
# be parsed locally if Windows refuses to mount it.

$ErrorActionPreference = 'Continue'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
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

Set-Content -Path $LogFile -Value ("=== collect " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

$P1_OFF = 37748736
$P1_LEN = 33554432
$dumpDir = Join-Path $WorkDir 'rom_dump'
$logDir = Join-Path $WorkDir 'logs'
if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory -Path $dumpDir }
if (-not (Test-Path $logDir)) { $null = New-Item -ItemType Directory -Path $logDir }

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found (no disk of exactly 125085155328 bytes)" }
    $disk = $cands[0]
    Write-Log ("disk #{0} {1}  partition style: {2}" -f $disk.Number, $disk.FriendlyName, $disk.PartitionStyle)

    $parts = @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue)
    Write-Log ("partitions Windows sees: " + $parts.Count)
    foreach ($p in $parts) {
        $fs = ''
        try { $fs = (Get-Volume -Partition $p -ErrorAction Stop).FileSystem } catch {}
        Write-Log ("  p{0}  offset {1,-12} size {2,-12} letter {3}  fs {4}" -f `
            $p.PartitionNumber, $p.Offset, $p.Size, $p.DriveLetter, $fs)
    }

    # ---- copy any log file we can reach through a mounted volume ----
    $found = $false
    foreach ($p in $parts) {
        if (-not $p.DriveLetter) { continue }
        $root = $p.DriveLetter + ':\'
        try { $names = @(Get-ChildItem -LiteralPath $root -Force -ErrorAction Stop | Select-Object -ExpandProperty Name) }
        catch { continue }
        Write-Log ("contents of " + $root + " : " + ($names -join ', '))
        foreach ($n in $names) {
            if ($n -match '\.(log|txt)$') {
                try {
                    Copy-Item -LiteralPath ($root + $n) -Destination (Join-Path $logDir $n) -Force -ErrorAction Stop
                    $sz = (Get-Item (Join-Path $logDir $n)).Length
                    Write-Log ("  copied " + $n + " (" + $sz + " B)")
                    if ($sz -gt 0) { $found = $true }
                } catch { Write-Log ("  cannot copy " + $n + ": " + $_.Exception.Message) }
            }
        }
    }
    if (-not $found) { Write-Log "no non-empty .log/.txt found on any mounted volume" }

    # ---- raw dump of the boot-resource partition, always ----
    $devPath = "\\.\PhysicalDrive" + $disk.Number
    $fs2 = New-Object System.IO.FileStream($devPath, [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite, 1, [System.IO.FileOptions]::None)
    try {
        $out = New-Object byte[] $P1_LEN
        Fill-Bytes $fs2 $P1_OFF $out
        $dst = Join-Path $dumpDir 'p1_v3.bin'
        [System.IO.File]::WriteAllBytes($dst, $out)
        $m = [System.Security.Cryptography.MD5]::Create()
        $h = ($m.ComputeHash($out) | ForEach-Object { $_.ToString('x2') }) -join ''
        $m.Dispose()
        Write-Log ("raw p1 dumped: " + $dst + "  " + $out.Length + " B  md5 " + $h)
    } finally { $fs2.Dispose() }

    Write-Log "RESULT: collected - send me the logs folder and rom_dump\p1_v3.bin"
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done (read only)"
}
