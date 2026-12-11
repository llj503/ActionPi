#requires -Version 5.1
# A527 / Batocera v44 TF card tool  (v2)
#   diagnose -> persistence probe -> write a GPT sized for THIS card -> 3-stage verify -> deploy payload
param([string]$Mode = 'auto')

$ErrorActionPreference = 'Continue'
$root = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
$img = Join-Path $root 'worker_tf.img'
$payload = Join-Path $root 'payload'
$rep = Join-Path $root ('card_report_{0}.txt' -f (Get-Date -Format 'MMdd_HHmmss'))
$script:log = New-Object System.Collections.ArrayList
function W($s) { $t = "$s"; [void]$script:log.Add($t); Write-Host $t }

W "=============================================================="
W (" A527 card tool v2   {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
W (" elevated = {0}" -f ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
W "=============================================================="
if (-not (Test-Path $img)) { W "!! worker_tf.img missing"; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 1 }

$IMG_SIZE = 15747969280
$EXP = @(
    @{ n = 'p1 boot-resource 73728'; lba = 73728; md5 = '4a18f81847a8a6647e9db71b487b3eff' }
    @{ n = 'p2 env 139264'; lba = 139264; md5 = 'b3d242be71baea43fa9d2eba72e3db8b' }
    @{ n = 'p3 boot 172032'; lba = 172032; md5 = 'aa21589ec3ee53b713c237c9eca4b3fa' }
    @{ n = 'p4 emusystem 368640'; lba = 368640; md5 = '563a4d5a47a63a7910b26db7eede3ab1' }
)
$WIN = @(0L, 1GB, 4GB, 8GB, 14GB)
$WINLEN = 4MB

# ---------------------------------------------------------------- helpers ---
function Md5Of([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    return (([BitConverter]::ToString($m.ComputeHash($b)) -replace '-', '')).ToLower()
}
function Open-Raw([string]$p, [string]$acc, [string]$shr) {
    return (New-Object System.IO.FileStream($p, 'Open', $acc, $shr))
}
# every write goes straight to the media: FILE_FLAG_WRITE_THROUGH, no OS cache
function Open-RawWT([string]$p) {
    return (New-Object System.IO.FileStream($p, 'Open', 'ReadWrite', 'None', 4096, [System.IO.FileOptions]::WriteThrough))
}
function Read-Sectors([string]$p, [long]$lba, [int]$bytes) {
    $fs = Open-Raw $p 'Read' 'ReadWrite'
    try { [void]$fs.Seek($lba * 512, 'Begin'); $b = New-Object byte[] $bytes; [void]$fs.Read($b, 0, $bytes); return $b }
    finally { $fs.Close() }
}
function Md5Range([string]$p, [long]$off, [int]$len) {
    $share = 'Read'; if ($p.StartsWith('\\.\')) { $share = 'ReadWrite' }
    $fs = Open-Raw $p 'Read' $share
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
function Crc32([byte[]]$data, [int]$len) {
    # 0xEDB88320 does not fit an Int32 literal in PowerShell 5.1 -> use the decimal form
    $poly = [uint32]3988292384
    $table = New-Object uint32[] 256
    for ($n = 0; $n -lt 256; $n++) {
        $c = [uint32]$n
        for ($k = 0; $k -lt 8; $k++) {
            if (($c -band 1) -eq 1) { $c = [uint32]($poly -bxor ($c -shr 1)) } else { $c = [uint32]($c -shr 1) }
        }
        $table[$n] = $c
    }
    $crc = [uint32]::MaxValue
    for ($i = 0; $i -lt $len; $i++) { $crc = [uint32]($table[($crc -bxor $data[$i]) -band 0xFF] -bxor ($crc -shr 8)) }
    return [uint32]($crc -bxor [uint32]::MaxValue)
}
function Dump-Head([string]$tag, [byte[]]$b) {
    $hex = ($b[0..31] | ForEach-Object { '{0:X2}' -f $_ }) -join ' '
    $asc = -join ($b[0..31] | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })
    W ("  {0,-18} {1}  |{2}|" -f $tag, $hex, $asc)
}
function Invoke-Rescan([int]$n) {
    $done = @()
    try { Update-HostStorageCache -ErrorAction Stop; $done += 'Update-HostStorageCache' } catch { }
    try {
        Set-Disk -Number $n -IsOffline $true -ErrorAction Stop
        Start-Sleep -Seconds 2
        Set-Disk -Number $n -IsOffline $false -ErrorAction Stop
        Start-Sleep -Seconds 2
        $done += 'offline/online'
    } catch { }
    try {
        $o = 'rescan' | & diskpart 2>&1
        if ($LASTEXITCODE -eq 0) { $done += 'diskpart rescan' }
    } catch { }
    if ($done.Count -eq 0) { W "  rescan: every method failed" } else { W ("  rescan via " + ($done -join ' + ')) }
}

# ---------------------------------------------------------------- locate ----
W ""
Get-Disk | Select-Object Number, FriendlyName, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 2) } }, BusType, PartitionStyle, IsOffline |
    Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }

$cand = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 40GB -and $_.Size -lt 80GB -and -not $_.IsOffline })
if ($cand.Count -eq 0) { W "!! no USB disk in 40..80 GB. Insert the card."; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 2 }
$disk = $cand[0]; $num = $disk.Number
$diskPath = "\\.\PhysicalDrive$num"
$lastLba = [long]([math]::Floor($disk.Size / 512)) - 1
W ("TARGET -> disk {0} '{1}' {2} GB  style={3}  lastLba={4}" -f $num, $disk.FriendlyName, [math]::Round($disk.Size / 1GB, 2), $disk.PartitionStyle, $lastLba)
if ($disk.Size -lt $IMG_SIZE) { W "!! card smaller than image"; $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 4 }

# ---------------------------------------------------------------- diagnose --
W ""
W "--- content fingerprints vs worker_tf.img ---"
$ok = 0
foreach ($e in $EXP) {
    try {
        $got = Md5Of (Read-Sectors $diskPath $e.lba 512)
        if ($got -eq $e.md5) { $ok++; W ("  {0,-28} MATCH" -f $e.n) }
        else { W ("  {0,-28} MISMATCH {1}" -f $e.n, $got) }
    } catch { W ("  {0,-28} READ FAILED: {1}" -f $e.n, $_.Exception.Message) }
}
W ("  data region: {0}/{1} match" -f $ok, $EXP.Count)
if ($ok -eq 0) {
    W "!! nothing readable - must run as administrator"
    $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 5
}
$dataIntact = ($ok -eq $EXP.Count)
W ("  -> data region {0}" -f $(if ($dataIntact) { 'INTACT' } else { 'INCOMPLETE (full reflash needed)' }))

W ""
W "--- current head of card ---"
Dump-Head 'LBA0' (Read-Sectors $diskPath 0 32)
Dump-Head 'LBA1' (Read-Sectors $diskPath 1 32)

# ---------------------------------------------------------------- probe -----
W ""
W "--- write persistence probe (LBA 70000 free space, restored afterwards) ---"
$probeLba = 70000
$save = Read-Sectors $diskPath $probeLba 512
$marker = New-Object byte[] 512
for ($i = 0; $i -lt 512; $i++) { $marker[$i] = 0xA5 }
$probeOk = $false
try {
    $fs = Open-RawWT $diskPath
    [void]$fs.Seek($probeLba * 512, 'Begin'); $fs.Write($marker, 0, 512); $fs.Flush($true); $fs.Close()
    $want = Md5Of $marker
    $r1 = Md5Of (Read-Sectors $diskPath $probeLba 512)
    Start-Sleep -Seconds 4
    $r2 = Md5Of (Read-Sectors $diskPath $probeLba 512)
    W ("  read#1 {0}   read#2 (+4s) {1}" -f $(if ($r1 -eq $want) { 'OK' } else { 'STALE' }), $(if ($r2 -eq $want) { 'OK' } else { 'STALE' }))
    $probeOk = ($r1 -eq $want -and $r2 -eq $want)
} catch { W ("  PROBE FAILED: " + $_.Exception.Message) }
try {
    $fs = Open-RawWT $diskPath
    [void]$fs.Seek($probeLba * 512, 'Begin'); $fs.Write($save, 0, 512); $fs.Flush($true); $fs.Close()
    W "  probe sector restored"
} catch { W ("  restore failed: " + $_.Exception.Message) }

if (-not $probeOk) {
    W ""
    W "*** WRITES DO NOT REACH THE MEDIA ***"
    W "  the card or the reader reports success but keeps the data in cache only."
    W "  -> card write protected / failing. Try another card or another reader,"
    W "     or reflash with Rufus in DD mode. Nothing was changed on the card."
    W ("report -> {0}" -f $rep)
    $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 6
}

# ---------------------------------------------------------------- fix -------
if ($dataIntact) {
    W ""
    W "--- building a GPT sized for THIS card (backup at the real end of the disk) ---"
    $src = Open-Raw $img 'Read' 'Read'
    $srcHead = New-Object byte[] 17408
    [void]$src.Read($srcHead, 0, 17408)
    $src.Close()

    $mbr = New-Object byte[] 512;  [Array]::Copy($srcHead, 0, $mbr, 0, 512)
    $hdr = New-Object byte[] 512;  [Array]::Copy($srcHead, 512, $hdr, 0, 512)
    $ent = New-Object byte[] 896;  [Array]::Copy($srcHead, 1024, $ent, 0, 896)
    $hsize = [BitConverter]::ToUInt32($hdr, 12)
    $numEnt = [BitConverter]::ToUInt32($hdr, 80)
    $entSize = [BitConverter]::ToUInt32($hdr, 84)
    W ("  image header: hdrSize={0} numEnt={1} entSize={2} altLba={3} lastUsable={4}" -f $hsize, $numEnt, $entSize, ([BitConverter]::ToUInt64($hdr, 32)), ([BitConverter]::ToUInt64($hdr, 48)))

    function Fix-HdrCrc([byte[]]$h, [int]$hs) {
        for ($k = 16; $k -lt 20; $k++) { $h[$k] = 0 }
        $c = Crc32 $h $hs
        [Array]::Copy([BitConverter]::GetBytes([uint32]$c), 0, $h, 16, 4)
        return , $h      # the comma stops PowerShell from unrolling the byte[]
    }

    [Array]::Copy([BitConverter]::GetBytes([uint64]([long]$lastLba - 33)), 0, $hdr, 48, 8)
    [Array]::Copy([BitConverter]::GetBytes([uint64]$lastLba), 0, $hdr, 32, 8)
    $hdr = Fix-HdrCrc $hdr $hsize

    $head = New-Object byte[] 17408
    [Array]::Copy($mbr, 0, $head, 0, 512)
    [Array]::Copy($hdr, 0, $head, 512, 512)
    [Array]::Copy($ent, 0, $head, 1024, 896)

    $bhdr = New-Object byte[] 512; [Array]::Copy($hdr, 0, $bhdr, 0, 512)
    [Array]::Copy([BitConverter]::GetBytes([uint64]$lastLba), 0, $bhdr, 24, 8)
    [Array]::Copy([BitConverter]::GetBytes([uint64]1), 0, $bhdr, 32, 8)
    [Array]::Copy([BitConverter]::GetBytes([uint64]([long]$lastLba - 32)), 0, $bhdr, 72, 8)
    $bhdr = Fix-HdrCrc $bhdr $hsize

    $tail = New-Object byte[] 16896
    [Array]::Copy($ent, 0, $tail, 0, 896)
    [Array]::Copy($bhdr, 0, $tail, 16384, 512)

    try {
        $fs = Open-RawWT $diskPath
        [void]$fs.Seek(0, 'Begin'); $fs.Write($head, 0, $head.Length); $fs.Flush($true)
        [void]$fs.Seek(([long]$lastLba - 32) * 512, 'Begin'); $fs.Write($tail, 0, $tail.Length); $fs.Flush($true)
        $fs.Close()
        W ("  written: primary LBA0..33 + backup at LBA{0}..{1}" -f ([long]$lastLba - 32), $lastLba)
    } catch {
        W ("  WRITE FAILED: " + $_.Exception.Message)
        W ("report -> {0}" -f $rep); $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 7
    }
} else {
    W ""
    W "!! data region incomplete - a full reflash of 15.7 GB is required (not done by this run)"
    W ("report -> {0}" -f $rep); $script:log -join "`r`n" | Out-File $rep -Encoding utf8; exit 8
}

# ---------------------------------------------------------------- verify ----
W ""
W "--- 3-stage verify ---"
$v1 = Md5Of (Read-Sectors $diskPath 1 512)
Dump-Head 'LBA1 immediate' (Read-Sectors $diskPath 1 32)
Start-Sleep -Seconds 6
$v2 = Md5Of (Read-Sectors $diskPath 1 512)
W ("  read#1 {0}" -f $v1)
W ("  read#2 (+6s, no rescan) {0}  {1}" -f $v2, $(if ($v2 -eq $v1) { 'stable' } else { 'CHANGED' }))

Start-Sleep -Seconds 2
Invoke-Rescan $num
Start-Sleep -Seconds 3
$v3 = Md5Of (Read-Sectors $diskPath 1 512)
Dump-Head 'LBA1 after rescan' (Read-Sectors $diskPath 1 32)
W ("  read#3 (after rescan) {0}  {1}" -f $v3, $(if ($v3 -eq $v2) { 'stable' } else { 'CHANGED -> storage stack rewrote it' }))

W ""
W "--- window compare vs image ---"
foreach ($off in $WIN) {
    if ($off + $WINLEN -gt $IMG_SIZE) { continue }
    try {
        $a = Md5Range $img $off $WINLEN
        $b = Md5Range $diskPath $off $WINLEN
        W ("  window @{0,5:N1} GB  {1}" -f ($off / 1GB), $(if ($a -eq $b) { 'PASS' } else { 'differs' }))
    } catch { W ("  window @{0} GB  READ FAILED" -f ($off / 1GB)) }
}

# ---------------------------------------------------------------- windows ---
W ""
W "--- windows view ---"
try {
    Get-Disk | Select-Object Number, FriendlyName, PartitionStyle, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 2) } } |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
    Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue |
        Select-Object PartitionNumber, DriveLetter, @{n = 'StartMB'; e = { [int]($_.Offset / 1MB) } }, @{n = 'SizeMB'; e = { [int]($_.Size / 1MB) } }, Type |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
    Get-Volume -ErrorAction SilentlyContinue |
        Select-Object DriveLetter, FileSystemLabel, FileSystem, @{n = 'SizeMB'; e = { [int]($_.Size / 1MB) } } |
        Format-Table -AutoSize | Out-String -Width 160 | ForEach-Object { W $_ }
} catch { W ("  " + $_.Exception.Message) }

# ---------------------------------------------------------------- deploy ----
$chan = $null
W ""
W "--- channel partition (p1, 32 MB FAT16) ---"
try {
    $p1 = Get-Partition -DiskNumber $num -ErrorAction Stop |
        Where-Object { [int]($_.Offset / 1MB) -eq 36 -or [int]($_.Size / 1MB) -eq 32 } | Select-Object -First 1
    if ($null -eq $p1) { W "  !! 32 MB partition not visible to Windows - GPT still not accepted" }
    elseif ($p1.DriveLetter) { $chan = [string]$p1.DriveLetter; W ("  mounted as {0}:" -f $chan) }
    else {
        $used = @(Get-Volume | Where-Object { $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
        $free = @('M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z') | Where-Object { $used -notcontains $_ }
        if ($free.Count -gt 0) {
            Set-Partition -DiskNumber $num -PartitionNumber $p1.PartitionNumber -NewDriveLetter $free[0] -ErrorAction Stop
            Start-Sleep -Seconds 3; $chan = $free[0]; W ("  assigned {0}:" -f $chan)
        } else { W "  no free drive letter" }
    }
} catch { W ("  " + $_.Exception.Message) }

if ($chan) {
    $dstRoot = "${chan}:\"
    W ""
    W ("--- deploying payload to {0} ---" -f $dstRoot)
    if (-not (Test-Path (Join-Path $dstRoot 'BOOTLOGO.BMP'))) {
        W "  !! BOOTLOGO.BMP missing - not the boot-resource channel, refusing to write"
    } elseif (-not (Test-Path $payload)) { W "  !! payload folder missing" }
    else {
        foreach ($f in (Get-ChildItem $payload -File | Sort-Object Name)) {
            try {
                Copy-Item $f.FullName $dstRoot -Force -ErrorAction Stop
                $a = (Get-FileHash $f.FullName -Algorithm MD5).Hash.ToLower()
                $b = (Get-FileHash (Join-Path $dstRoot $f.Name) -Algorithm MD5).Hash.ToLower()
                W ("  {0,-14} {1,9:N0} B  {2}" -f $f.Name, $f.Length, $(if ($a -eq $b) { 'OK' } else { 'HASH MISMATCH' }))
            } catch { W ("  {0,-14} FAILED: {1}" -f $f.Name, $_.Exception.Message) }
        }
        W ""
        Get-ChildItem $dstRoot -Force | Sort-Object Name | Select-Object Name, @{n = 'Bytes'; e = { $_.Length } } |
            Format-Table -AutoSize | Out-String -Width 100 | ForEach-Object { W $_ }
        if (Test-Path (Join-Path $dstRoot 'wifi.off')) { W "  !! wifi.off present - delete it or the radio stays off" }
        else { W "  wifi.off absent - good, the radio will come up" }
        W ""
        W "*** READY TO BOOT: pull the card, put it in the handheld, power on ***"
    }
} else {
    W ""
    W "*** GPT written but Windows did not pick it up - see the 3-stage verify above ***"
}

W ""
W ("report -> {0}" -f $rep)
$script:log -join "`r`n" | Out-File -FilePath $rep -Encoding utf8
