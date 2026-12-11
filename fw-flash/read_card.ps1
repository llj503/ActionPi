#requires -Version 5.1
# READ-ONLY analysis of the known-good 128 GB card.
# Nothing is ever written to the card. The only file created is the report
# plus a 32 MB copy of p1 so the FAT can be inspected without admin rights.
param([switch]$Dump)

$ErrorActionPreference = 'Continue'
$root = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
$img = Join-Path $root 'worker_tf.img'
$rep = Join-Path $root ('read_report_{0}.txt' -f (Get-Date -Format 'MMdd_HHmmss'))
$script:log = New-Object System.Collections.ArrayList
function W($s) { $t = "$s"; [void]$script:log.Add($t); Write-Host $t }

W "=============================================================="
W (" READ-ONLY card analysis   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
W (" elevated = {0}" -f ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
W "=============================================================="

# the good card is ~116-128 GB, the new one is ~59 GB
$cand = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 90GB -and $_.Size -lt 140GB -and -not $_.IsOffline })
W ""
Get-Disk | Select-Object Number, FriendlyName, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 2) } }, BusType, PartitionStyle |
    Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
if ($cand.Count -ne 1) {
    W ("!! expected exactly one USB disk of 90..140 GB, found {0}. Insert the 128 GB card and run again." -f $cand.Count)
    $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 2
}
$disk = $cand[0]; $num = $disk.Number
$path = "\\.\PhysicalDrive$num"
W ("SOURCE -> disk {0} '{1}' {2} GB  lastLba={3}" -f $num, $disk.FriendlyName, [math]::Round($disk.Size / 1GB, 2), ([long]([math]::Floor($disk.Size / 512)) - 1))

function Rd([long]$lba, [int]$bytes) {
    $fs = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
    try { [void]$fs.Seek($lba * 512, 'Begin'); $b = New-Object byte[] $bytes; [void]$fs.Read($b, 0, $bytes); return $b }
    finally { $fs.Close() }
}
function Md5Of([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    return (([BitConverter]::ToString($m.ComputeHash($b)) -replace '-', '')).ToLower()
}
function Md5RangeCard([long]$off, [int]$len) {
    $fs = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
    try {
        [void]$fs.Seek($off, 'Begin')
        $md5 = [System.Security.Cryptography.MD5]::Create()
        $buf = New-Object byte[] (1MB); $left = $len
        while ($left -gt 0) {
            $n = $fs.Read($buf, 0, [Math]::Min($buf.Length, $left))
            if ($n -le 0) { break }
            $md5.TransformBlock($buf, 0, $n, $null, 0) | Out-Null
            $left -= $n
        }
        $md5.TransformFinalBlock((New-Object byte[] 0), 0, 0) | Out-Null
        return (([BitConverter]::ToString($md5.Hash) -replace '-', '')).ToLower()
    } finally { $fs.Close() }
}
function Md5RangeFile([string]$f, [long]$off, [int]$len) {
    $fs = New-Object System.IO.FileStream($f, 'Open', 'Read', 'Read')
    try {
        [void]$fs.Seek($off, 'Begin')
        $md5 = [System.Security.Cryptography.MD5]::Create()
        $buf = New-Object byte[] (1MB); $left = $len
        while ($left -gt 0) {
            $n = $fs.Read($buf, 0, [Math]::Min($buf.Length, $left))
            if ($n -le 0) { break }
            $md5.TransformBlock($buf, 0, $n, $null, 0) | Out-Null
            $left -= $n
        }
        $md5.TransformFinalBlock((New-Object byte[] 0), 0, 0) | Out-Null
        return (([BitConverter]::ToString($md5.Hash) -replace '-', '')).ToLower()
    } finally { $fs.Close() }
}

# ---- MBR + GPT ----
W ""
W "--- MBR / GPT on the card ---"
$mbr = Rd 0 512
W ("  MBR sig {0:X2}{1:X2}  type0={2:X2} startLBA={3}" -f $mbr[510], $mbr[511], $mbr[450], ([BitConverter]::ToUInt32($mbr, 454)))
$hdr = Rd 1 512
W ("  LBA1 magic = [{0}]" -f ([System.Text.Encoding]::ASCII.GetString($hdr, 0, 8) -replace "[^ -~]", '.'))
$parts = @()
if ([System.Text.Encoding]::ASCII.GetString($hdr, 0, 8) -eq 'EFI PART') {
    $hsize = [BitConverter]::ToUInt32($hdr, 12)
    $my = [BitConverter]::ToUInt64($hdr, 24); $alt = [BitConverter]::ToUInt64($hdr, 32)
    $fu = [BitConverter]::ToUInt64($hdr, 40); $lu = [BitConverter]::ToUInt64($hdr, 48)
    $elba = [BitConverter]::ToUInt64($hdr, 72); $nent = [BitConverter]::ToUInt32($hdr, 80); $esz = [BitConverter]::ToUInt32($hdr, 84)
    W ("  my={0} alt={1} firstUsable={2} lastUsable={3} entriesLba={4} numEnt={5}" -f $my, $alt, $fu, $lu, $elba, $nent)
    $ent = Rd $elba ($nent * $esz)
    for ($i = 0; $i -lt $nent; $i++) {
        $o = $i * $esz
        $zero = $true
        for ($z = 0; $z -lt 16; $z++) { if ($ent[$o + $z] -ne 0) { $zero = $false; break } }
        if ($zero) { continue }
        $s = [BitConverter]::ToUInt64($ent, $o + 32); $e = [BitConverter]::ToUInt64($ent, $o + 40)
        $nm = [System.Text.Encoding]::Unicode.GetString($ent, $o + 56, 72).TrimEnd([char]0)
        W ("    #{0} {1,-14} LBA {2,8}..{3,8}  {4,8:N1} MB" -f $i, $nm, $s, $e, (($e - $s + 1) * 512 / 1MB))
        $parts += , @($i, $nm, $s, $e)
    }
} else {
    W "  !! the card has no readable GPT - dumping the raw head for inspection"
}

# ---- compare against worker_tf.img ----
W ""
W "--- byte comparison against worker_tf.img (same absolute offsets) ---"
$IMG_SIZE = (Get-Item $img).Length
W ("  worker_tf.img = {0:N0} bytes" -f $IMG_SIZE)
$spots = @(
    @{ off = 0L;        tag = '        0 MB  MBR+GPT' }
    @{ off = 37748736L; tag = '       36 MB  p1 head (FAT16)' }
    @{ off = 37986304L; tag = '       36 MB  p1 +128 KB (dirents)' }
    @{ off = 71303168L; tag = '       68 MB  p2 env' }
    @{ off = 88080384L; tag = '       84 MB  p3 boot' }
    @{ off = 188743680L; tag = '      180 MB  p4 squashfs' }
    @{ off = 2873098240L; tag = '     2740 MB  p5 rootfs' }
    @{ off = 3946840064L; tag = '     3764 MB  p6 rootfs-data' }
    @{ off = 15221129216L; tag = '    14516 MB  p7 UDISK' }
)
$same = 0; $diff = 0
foreach ($s in $spots) {
    if ($s.off + 4MB -gt $IMG_SIZE) { continue }
    try {
        $a = Md5RangeFile $img $s.off 4MB
        $b = Md5RangeCard $s.off 4MB
        if ($a -eq $b) { $same++; W ("  {0}  SAME" -f $s.tag) }
        else { $diff++; W ("  {0}  DIFF   img={1} card={2}" -f $s.tag, $a.Substring(0, 12), $b.Substring(0, 12)) }
    } catch { W ("  {0}  READ FAILED: {1}" -f $s.tag, $_.Exception.Message) }
}
W ("  -> {0} identical, {1} different" -f $same, $diff)

# ---- save p1 and the head so they can be inspected without admin ----
if ($Dump) {
    W ""
    W "--- dumping p1 (32 MB) and the first 36 MB of the card ---"
    foreach ($job in @(@('card128_p1.bin', 37748736L, 33554432), @('card128_head.bin', 0L, 37748736))) {
        $name = Join-Path $root $job[0]; $off = $job[1]; $len = [int]$job[2]
        try {
            $fs = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
            $o = New-Object System.IO.FileStream($name, 'Create', 'Write', 'None')
            [void]$fs.Seek($off, 'Begin')
            $buf = New-Object byte[] (4MB); $left = $len
            while ($left -gt 0) {
                $n = $fs.Read($buf, 0, [Math]::Min($buf.Length, $left))
                if ($n -le 0) { break }
                $o.Write($buf, 0, $n); $left -= $n
            }
            $o.Close(); $fs.Close()
            W ("  {0}  {1:N0} bytes" -f $job[0], (Get-Item $name).Length)
        } catch { W ("  dump {0} FAILED: {1}" -f $job[0], $_.Exception.Message) }
    }
}

W ""
W ("report -> {0}" -f $rep)
$script:log -join "`r`n" | Out-File -FilePath $rep -Encoding utf8
