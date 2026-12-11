#requires -Version 5.1
# READ-ONLY clone of the known-good card: copy everything up to the end of p7.
# The card itself is only ever read.
param([string]$OutName = 'a527_golden.img')

$ErrorActionPreference = 'Continue'
$root = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
$out = Join-Path $root $OutName
$rep = Join-Path $root ('clone_report_{0}.txt' -f (Get-Date -Format 'MMdd_HHmmss'))
$script:log = New-Object System.Collections.ArrayList
function W($s) { $t = "$s"; [void]$script:log.Add($t); Write-Host $t }

W "=============================================================="
W (" CLONE (read-only)   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
W (" elevated = {0}" -f ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
W "=============================================================="

$cand = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 90GB -and $_.Size -lt 140GB })
if ($cand.Count -ne 1) {
    W ("!! need exactly one USB disk of 90..140 GB, found {0}" -f $cand.Count)
    $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 2
}
$disk = $cand[0]; $num = $disk.Number; $path = "\\.\PhysicalDrive$num"
# the failed "wsl --mount" left the disk offline; raw reads fail while it is
if ($disk.IsOffline) {
    W "  disk is OFFLINE (left behind by the failed wsl --mount) - bringing it back online"
    try { Set-Disk -Number $num -IsOffline $false -ErrorAction Stop; Start-Sleep -Seconds 3; $disk = Get-Disk -Number $num } catch { W ("  cannot bring it online: " + $_.Exception.Message) }
}
W ("SOURCE -> disk {0} '{1}' {2} GB  online={3}" -f $num, $disk.FriendlyName, [math]::Round($disk.Size / 1GB, 2), (-not $disk.IsOffline))

if (Test-Path $out) { Remove-Item $out -Force; W "  removed the previous $OutName" }

function ReadLba([long]$lba, [int]$bytes) {
    $fs = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
    try { [void]$fs.Seek($lba * 512, 'Begin'); $b = New-Object byte[] $bytes; [void]$fs.Read($b, 0, $bytes); return , $b }
    finally { $fs.Close() }
}

# ---- partition table ----
W ""
W "--- GPT on the card ---"
$hdr = ReadLba 1 512
$magic = [System.Text.Encoding]::ASCII.GetString($hdr, 0, 8)
W ("  magic = [{0}]" -f ($magic -replace "[^ -~]", '.'))
if ($magic -ne 'EFI PART') { W "  !! no GPT header, aborting"; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 3 }

$hsize = [BitConverter]::ToUInt32($hdr, 12)
$my = [BitConverter]::ToUInt64($hdr, 24); $alt = [BitConverter]::ToUInt64($hdr, 32)
$lu = [BitConverter]::ToUInt64($hdr, 48)
$elba = [BitConverter]::ToUInt64($hdr, 72); $nent = [BitConverter]::ToUInt32($hdr, 80); $esz = [BitConverter]::ToUInt32($hdr, 84)
$stored = [BitConverter]::ToUInt32($hdr, 16)
$tmp = New-Object byte[] $hsize; [Array]::Copy($hdr, 0, $tmp, 0, $hsize); $tmp[16] = 0; $tmp[17] = 0; $tmp[18] = 0; $tmp[19] = 0
W ("  hdrSize={0} my={1} alt={2} lastUsable={3} entriesLba={4} numEnt={5} entSize={6}" -f $hsize, $my, $alt, $lu, $elba, $nent, $esz)
W ("  hdrCrc stored=0x{0:X8}" -f $stored)

$ent = ReadLba $elba ($nent * $esz)
$maxEnd = 0L
for ($i = 0; $i -lt $nent; $i++) {
    $o = $i * $esz
    $zero = $true
    for ($z = 0; $z -lt 16; $z++) { if ($ent[$o + $z] -ne 0) { $zero = $false; break } }
    if ($zero) { continue }
    $s = [BitConverter]::ToUInt64($ent, $o + 32); $e = [BitConverter]::ToUInt64($ent, $o + 40)
    if ($e -gt $maxEnd) { $maxEnd = $e }
    $nm = [System.Text.Encoding]::Unicode.GetString($ent, $o + 56, 72).TrimEnd([char]0)
    W ("    #{0} {1,-14} LBA {2,8}..{3,8}  {4,8:N1} MB" -f $i, $nm, $s, $e, (($e - $s + 1) * 512 / 1MB))
}

# keep the backup GPT slot of the new image: maxEnd + 32 (entries) + 1 (header)
$newLast = $maxEnd + 33
$total = ($newLast + 1) * 512
W ("  -> clone length = {0} sectors = {1:N0} bytes (backup GPT will sit at LBA {2})" -f ($newLast + 1), $total, $newLast)

if ($disk.Size -lt $total) { W "  !! card smaller than the clone length"; exit 4 }

# ---- copy ----
W ""
W ("--- copying (read-only from the card) ---")
$t0 = Get-Date
$done = 0L; $next = 0L
try {
    $src = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
    $o = New-Object System.IO.FileStream($out, 'Create', 'Write', 'None', 4096)
    $buf = New-Object byte[] (4MB)
    while ($done -lt $total) {
        $n = $src.Read($buf, 0, [int][Math]::Min([long]$buf.Length, [long]($total - $done)))
        if ($n -le 0) { break }
        $o.Write($buf, 0, $n)
        $done += $n
        if ($done -ge $next) {
            $el = ((Get-Date) - $t0).TotalSeconds
            $mbps = if ($el -gt 0) { [math]::Round($done / 1MB / $el, 1) } else { 0 }
            Write-Host ("  {0,5:N1}%  {1,7:N0}/{2:N0} MB  {3,5} MB/s" -f ($done * 100.0 / $total), ($done / 1MB), ($total / 1MB), $mbps)
            $next = $done + 1GB
        }
    }
    $o.Flush($true); $o.Close(); $src.Close()
    $sec = [int]((Get-Date) - $t0).TotalSeconds
    W ("  copied {0:N0} / {1:N0} bytes in {2}s ({3} MB/s)" -f $done, $total, $sec, [math]::Round($done / 1MB / [Math]::Max($sec, 1), 1))
    if ($done -ne $total) { W "  !! SHORT COPY" }
} catch { W ("  COPY FAILED: " + $_.Exception.Message) }

W ""
W "--- result ---"
if (Test-Path $out) {
    $len = (Get-Item $out).Length
    W ("  {0}  {1:N0} bytes" -f $OutName, $len)
    W ("  expected {0:N0} bytes -> {1}" -f $total, $(if ($len -eq $total) { 'OK' } else { 'MISMATCH' }))
    # the head must be a byte copy of the card
    try {
        $a = ReadLba 0 512
        $fs = New-Object System.IO.FileStream($out, 'Open', 'Read', 'Read'); $b = New-Object byte[] 512; [void]$fs.Read($b, 0, 512); $fs.Close()
        $same = $true; for ($i = 0; $i -lt 512; $i++) { if ($a[$i] -ne $b[$i]) { $same = $false; break } }
        W ("  first sector identical to the card: {0}" -f $same)
    } catch { W "  head compare failed" }
} else { W "  !! no output file" }

W ""
W ("report -> {0}" -f $rep)
$script:log -join "`r`n" | Out-File -FilePath $rep -Encoding utf8
