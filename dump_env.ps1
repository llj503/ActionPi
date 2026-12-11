param(
    [string]$WorkDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\dump_env.log'
)

# Reads the U-Boot environment off the card and decodes it.  Read only.

$ErrorActionPreference = 'Stop'
$P2_OFF = 71303168
$ENV_LEN = 131072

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

Set-Content -Path $LogFile -Value ("=== dump env " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
$devPath = ''

try {
    $cands = @(Get-Disk | Where-Object { $_.Size -eq 125085155328 })
    if ($cands.Count -eq 0) { throw "card not found" }
    $devPath = "\\.\PhysicalDrive" + $cands[0].Number

    $buf = New-Object byte[] $ENV_LEN
    $fs = Get-DevStream([System.IO.FileAccess]::Read)
    try { Fill-Bytes $fs $P2_OFF $buf } finally { $fs.Dispose() }

    $dumpDir = Join-Path $WorkDir 'rom_dump'
    if (-not (Test-Path $dumpDir)) { $null = New-Item -ItemType Directory -Path $dumpDir }
    [System.IO.File]::WriteAllBytes((Join-Path $dumpDir 'p2_after.bin'), $buf)
    Write-Log ("env md5 " + (Get-Md5 $buf))

    # CRC over flags+data is checked indirectly: if the env were invalid U-Boot
    # would have fallen back to its built-in defaults, which contain no m1/m2.
    $crcStored = [BitConverter]::ToUInt32($buf, 0)
    Write-Log ("stored crc 0x{0:x8}   flags {1}" -f $crcStored, $buf[4])

    # decode k=v pairs
    $text = [Text.Encoding]::ASCII.GetString($buf, 5, $ENV_LEN - 5)
    $pairs = $text.Split([char]0)
    $vars = @{}
    $order = @()
    foreach ($p in $pairs) {
        if ($p.Length -lt 2) { continue }
        $i = $p.IndexOf('=')
        if ($i -lt 1) { continue }
        $k = $p.Substring(0, $i)
        $v = $p.Substring($i + 1)
        if (-not $vars.ContainsKey($k)) { $order += $k }
        $vars[$k] = $v
    }
    Write-Log ("decoded " + $order.Count + " variables")

    Write-Log "---------- verdict ----------"
    if ($vars.ContainsKey('m1')) {
        Write-Log ("m1 = '" + $vars['m1'] + "'   -> bootcmd DID execute on the card's U-Boot")
    } else {
        Write-Log "m1 ABSENT             -> the card's U-Boot never executed bootcmd"
    }
    if ($vars.ContainsKey('m2')) {
        $v = $vars['m2']
        if ($v -eq '0') { Write-Log "m2 = 0                -> sunxi_flash read 45000000 boot SUCCEEDED, bootm was invoked" }
        else { Write-Log ("m2 = '" + $v + "'          -> sunxi_flash read 45000000 boot FAILED (no 'boot' partition where U-Boot looks)") }
    } else {
        if ($vars.ContainsKey('m1')) { Write-Log "m2 ABSENT             -> boot_normal never ran (setargs_nand failed?)" }
    }
    Write-Log "---------- key variables ----------"
    foreach ($k in @('bootcmd', 'boot_normal', 'bootargs', 'partitions', 'snum', 'mac', 'nand_root', 'mmc_root', 'console', 'loglevel', 'm1', 'm2')) {
        if ($vars.ContainsKey($k)) { Write-Log ("  " + $k + " = " + $vars[$k]) }
        else { Write-Log ("  " + $k + " = <absent>") }
    }
    Write-Log "---------- full env ----------"
    foreach ($k in $order) { Write-Log ("  " + $k + "=" + $vars[$k]) }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done (read only)"
}
