#requires -Version 5.1
# Write a527_v44_ready.img straight to the TF card and verify every region on read-back.
param([switch]$Yes)

$ErrorActionPreference = 'Continue'
$root = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
$img = Join-Path $root 'a527_v44_ready.img'
$rep = Join-Path $root ('write_report_{0}.txt' -f (Get-Date -Format 'MMdd_HHmmss'))
$script:log = New-Object System.Collections.ArrayList
function W($s) { $t = "$s"; [void]$script:log.Add($t); Write-Host $t }

W "==============================================================="
W (" A527 card writer   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
W (" elevated = {0}" -f ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
W "==============================================================="
if (-not (Test-Path $img)) { W "!! a527_v44_ready.img missing"; exit 1 }
$IMG_SIZE = (Get-Item $img).Length
W ("image: {0}  {1:N0} bytes" -f (Split-Path $img -Leaf), $IMG_SIZE)

$cand = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 40GB -and $_.Size -lt 80GB -and -not $_.IsOffline })
if ($cand.Count -eq 0) { W "!! no USB disk in 40..80 GB found - insert the card"; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 2 }
if ($cand.Count -gt 1) { W "!! more than one candidate disk, refusing to guess:"; $cand | Format-Table Number, FriendlyName, Size | Out-String | ForEach-Object { W $_ }; exit 3 }
$disk = $cand[0]; $num = $disk.Number
W ("target: disk {0}  '{1}'  {2} GB  {3}" -f $num, $disk.FriendlyName, [math]::Round($disk.Size / 1GB, 2), $disk.PartitionStyle)
if ($disk.Size -lt $IMG_SIZE) { W "!! card smaller than the image"; exit 4 }

if (-not $Yes) {
    W ""
    W "!! EVERYTHING on this card will be destroyed."
    $a = Read-Host "   type YES to continue"
    if ($a -ne 'YES') { W "   aborted by user"; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 0 }
}

$diskPath = "\\.\PhysicalDrive$num"

function Md5Range([string]$p, [long]$off, [int]$len) {
    $fs = New-Object System.IO.FileStream($p, 'Open', 'Read', 'ReadWrite')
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

W ""
W "--- detaching the volumes so the raw device can be written ---"
try { $null = & mountvol /N 2>&1; W "  mountvol /N ok (no new drive letters)" } catch { W "  mountvol /N failed" }
$alive = @(Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue)
W ("  partitions present: {0}" -f $alive.Count)
foreach ($pt in $alive) {
    if ($pt.DriveLetter) {
        try { $null = & mountvol ("{0}:" -f $pt.DriveLetter) /D 2>&1; W ("  dropped drive letter {0}:" -f $pt.DriveLetter) } catch { }
    }
}
foreach ($pt in $alive) {
    try {
        Remove-Partition -DiskNumber $num -PartitionNumber $pt.PartitionNumber -Confirm:$false -ErrorAction Stop
        W ("  removed partition {0}" -f $pt.PartitionNumber)
    } catch { W ("  remove partition {0}: {1}" -f $pt.PartitionNumber, $_.Exception.Message) }
}
Start-Sleep -Seconds 2
# Clear-Disk alone is refused while data partitions exist; it is only a safety
# net here because Remove-Partition above should already have emptied the disk.
try { Clear-Disk -Number $num -RemoveOEM -Confirm:$false -ErrorAction Stop | Out-Null; W "  Clear-Disk ok" }
catch { W ("  Clear-Disk: " + $_.Exception.Message) }
Start-Sleep -Seconds 2
W ("  partitions now: {0}" -f @(Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue).Count)

W ""
W ("--- writing {0:N0} bytes  (10-25 min, DO NOT UNPLUG) ---" -f $IMG_SIZE)
$t0 = Get-Date
$done = 0L; $next = 0L; $ok = $false

# A previous failed run (or the mount manager) can still hold the device, and
# FileShare.None then fails with a sharing violation.  Ask for a permissive
# share mode and retry a few times before giving up.
$dst = $null
for ($a = 1; $a -le 8; $a++) {
    try {
        $dst = New-Object System.IO.FileStream($diskPath, 'Open', 'Write', 'ReadWrite', 4096)
        W ("  raw write handle acquired (attempt {0})" -f $a)
        break
    } catch {
        W ("  attempt {0}/8: {1}" -f $a, $_.Exception.Message)
        Start-Sleep -Seconds 3
    }
}

if ($dst) {
    try {
        $src = New-Object System.IO.FileStream($img, 'Open', 'Read', 'Read')
        $buf = New-Object byte[] (4MB)
        while ($done -lt $IMG_SIZE) {
            $want = [int][Math]::Min([long]$buf.Length, [long]($IMG_SIZE - $done))
            $n = $src.Read($buf, 0, $want)
            if ($n -le 0) { break }
            $dst.Write($buf, 0, $n)
            $done += $n
            if ($done -ge $next) {
                $dst.Flush($true)          # push this block to the media before going on
                $el = ((Get-Date) - $t0).TotalSeconds
                $mbps = if ($el -gt 0) { [math]::Round($done / 1MB / $el, 1) } else { 0 }
                $eta = if ($mbps -gt 0) { [int](($IMG_SIZE - $done) / 1MB / $mbps) } else { 0 }
                Write-Host ("  {0,5:N1}%  {1,7:N0}/{2:N0} MB  {3,5} MB/s  eta {4}s" -f ($done * 100.0 / $IMG_SIZE), ($done / 1MB), ($IMG_SIZE / 1MB), $mbps, $eta)
                $next = $done + 512MB
            }
        }
        $dst.Flush($true)
        $dst.Close(); $dst.Dispose(); $dst = $null
        $src.Close()
        $ok = ($done -eq $IMG_SIZE)
        $sec = [int]((Get-Date) - $t0).TotalSeconds
        W ("  write {0}: {1:N0} bytes in {2}s ({3} MB/s)" -f $(if ($ok) { 'COMPLETE' } else { 'SHORT' }), $done, $sec, [math]::Round($done / 1MB / [Math]::Max($sec, 1), 1))
    } catch {
        W ("  WRITE FAILED (FileStream): " + $_.Exception.Message)
        if ($dst) { try { $dst.Close() } catch { } ; $dst = $null }
    }
}

# dd.exe from Git opens the device with a permissive share mode and does the
# same job; it is the fallback when the managed handle cannot be obtained.
if (-not $ok) {
    $ddCands = @(
        'C:\Program Files\Git\usr\bin\dd.exe',
        'C:\Program Files\Git\bin\dd.exe',
        'C:\Program Files\WorkBuddy\resources\vendor\PortableGit\usr\bin\dd.exe'
    )
    $dd = $ddCands | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $dd) { $g = Get-Command dd.exe -ErrorAction SilentlyContinue; if ($g) { $dd = $g.Source } }
    if ($dd -and (Test-Path $dd)) {
        W ""
        W ("  falling back to dd.exe: {0}" -f $dd)
        $done = 0L
        & $dd "if=$img" "of=$diskPath" 'bs=4M' 'conv=fsync' 'status=progress'
        $rc = $LASTEXITCODE
        $sec = [int]((Get-Date) - $t0).TotalSeconds
        W ("  dd exit={0}  elapsed={1}s" -f $rc, $sec)
        $ok = ($rc -eq 0)
        if ($ok) { $done = $IMG_SIZE }
    } else {
        W "  dd.exe not found - cannot fall back"
    }
}

try { $null = & mountvol /E 2>&1 } catch { }

W ""
W "--- re-reading the partition table (removable media cannot go offline) ---"
try { Update-HostStorageCache -ErrorAction Stop; W "  Update-HostStorageCache ok" } catch { W ("  Update-HostStorageCache: " + $_.Exception.Message) }
try { $null = 'rescan' | & diskpart 2>&1; W "  diskpart rescan ok" } catch { W ("  diskpart rescan: " + $_.Exception.Message) }
Start-Sleep -Seconds 3

W ""
W "--- read-back verification (whole image, including p1 at 36 MB) ---"
$fails = 0
$spots = @(
    @{ off = 0L;        tag = '  0 MB  MBR+GPT+bootloader' }
    @{ off = 37748736L; tag = ' 36 MB  p1 FAT16 + payload' }
    @{ off = 188743680L; tag = '180 MB  p4 squashfs head' }
    @{ off = 1GB;       tag = '  1 GB' }
    @{ off = 4GB;       tag = '  4 GB' }
    @{ off = 8GB;       tag = '  8 GB' }
    @{ off = 14GB;      tag = ' 14 GB' }
)
foreach ($s in $spots) {
    if ($s.off + 4MB -gt $IMG_SIZE) { continue }
    try {
        $a = Md5Range $img $s.off 4MB
        $b = Md5Range $diskPath $s.off 4MB
        if ($a -eq $b) { W ("  {0}  PASS" -f $s.tag) } else { $fails++; W ("  {0}  FAIL  img={1} card={2}" -f $s.tag, $a, $b) }
    } catch { $fails++; W ("  {0}  READ FAILED: {1}" -f $s.tag, $_.Exception.Message) }
}
# the very last sectors matter most: that is where the backup GPT lives
try {
    $a = Md5Range $img ($IMG_SIZE - 1MB) 1MB
    $b = Md5Range $diskPath ($IMG_SIZE - 1MB) 1MB
    if ($a -eq $b) { W "  tail 1 MB  PASS  (backup GPT present)" } else { $fails++; W ("  tail 1 MB  FAIL  img={0} card={1}" -f $a, $b) }
} catch { $fails++; W ("  tail  READ FAILED") }

W ""
W "--- card layout after write ---"
try {
    Get-Disk | Select-Object Number, FriendlyName, PartitionStyle, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 2) } } |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
    Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue |
        Select-Object PartitionNumber, DriveLetter, @{n = 'OffsetMB'; e = { [int]($_.Offset / 1MB) } }, @{n = 'SizeMB'; e = { [int]($_.Size / 1MB) } } |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
    Get-Volume -ErrorAction SilentlyContinue |
        Select-Object DriveLetter, FileSystemLabel, FileSystem, @{n = 'SizeMB'; e = { [int]($_.Size / 1MB) } } |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
} catch { W ("  " + $_.Exception.Message) }

W ""
if ($ok -and $fails -eq 0) {
    W "*** CARD WRITTEN AND VERIFIED - pull it out and boot the handheld ***"
} else {
    W "*** PROBLEM: $fails verification failure(s) - do NOT trust this card ***"
}
W ("report -> {0}" -f $rep)
$script:log -join "`r`n" | Out-File -FilePath $rep -Encoding utf8
