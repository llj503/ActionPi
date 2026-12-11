param(
    [int]$DriveNumber = 3,
    [string]$SourceImage = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\p3_v44_fix.img',
    [long]$OffsetBytes = 88080384,
    [long]$LengthBytes = 100663296,
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\write_p3_fix.log'
)

$ErrorActionPreference = 'Stop'
$log = New-Object System.Collections.Generic.List[string]
function L($m) { $log.Add($m); try { Add-Content -Path $LogFile -Value $m -Encoding UTF8 } catch {} }

Set-Content -Path $LogFile -Value ("=== write_p3_fix start " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8

try {
    $disk = Get-Disk -Number $DriveNumber
    L ("disk #{0}: {1} size={2:N0} bus={3} style={4}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.BusType, $disk.PartitionStyle)
    if ($disk.Size -lt 15747969280) { throw ("disk smaller than worker image: {0}" -f $disk.Size) }

    $devPath = "\\.\PhysicalDrive$DriveNumber"
    $fs = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        function RD([System.IO.FileStream]$s, [long]$off, [int]$len) {
            $null = $s.Seek($off, 'Begin')
            $b = New-Object byte[] $len
            $read = 0
            while ($read -lt $len) {
                $n = $s.Read($b, $read, $len - $read)
                if ($n -le 0) { throw ("short read at " + $off) }
                $read += $n
            }
            return $b
        }
        $gpt = [Text.Encoding]::ASCII.GetString((RD $fs 512 8))
        $p3  = [Text.Encoding]::ASCII.GetString((RD $fs $OffsetBytes 8))
        $p4  = [Text.Encoding]::ASCII.GetString((RD $fs 188743680 4))
        L ("identity: GPT@512='$gpt' p3sig='$p3' p4sig='$p4'")
        if ($gpt -ne 'EFI PART' -or $p3 -ne 'ANDROID!' -or $p4 -ne 'hsqs') {
            throw "IDENTITY CHECK FAILED - refusing to write"
        }
        L "identity OK"

        # backup current p3 region
        $bak = $SourceImage + '.bak_region'
        $bfs = [System.IO.File]::Create($bak)
        try {
            $null = $fs.Seek($OffsetBytes, 'Begin')
            $remain = $LengthBytes
            $chunk = New-Object byte[] (4194304)
            while ($remain -gt 0) {
                $want = [Math]::Min($chunk.Length, $remain)
                $n = $fs.Read($chunk, 0, $want)
                if ($n -le 0) { throw "short read during backup" }
                $bfs.Write($chunk, 0, $n)
                $remain -= $n
            }
        } finally { $bfs.Dispose() }
        L ("backup written: " + $bak + " (" + (Get-Item $bak).Length + " bytes)")
    } finally { $fs.Dispose() }

    # write
    $out = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    try {
        $null = $out.Seek($OffsetBytes, 'Begin')
        $in = [System.IO.File]::OpenRead($SourceImage)
        try {
            $chunk = New-Object byte[] (4194304)
            $done = 0
            while (($n = $in.Read($chunk, 0, $chunk.Length)) -gt 0) {
                $out.Write($chunk, 0, $n)
                $done += $n
            }
            $out.Flush($true)
            L ("written bytes: $done")
            if ($done -ne $LengthBytes) { throw "size mismatch during write" }
        } finally { $in.Dispose() }
    } finally { $out.Dispose() }

    # verify
    Start-Sleep -Milliseconds 300
    $fs2 = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $md5 = [System.Security.Cryptography.MD5]::Create()
        $null = $fs2.Seek($OffsetBytes, 'Begin')
        $remain = $LengthBytes
        $chunk = New-Object byte[] (4194304)
        while ($remain -gt 0) {
            $want = [Math]::Min($chunk.Length, $remain)
            $n = $fs2.Read($chunk, 0, $want)
            if ($n -le 0) { throw "short read during verify" }
            $null = $md5.TransformBlock($chunk, 0, $n, $null, 0)
            $remain -= $n
        }
        $null = $md5.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        $got = ($md5.Hash | ForEach-Object { $_.ToString('x2') }) -join ''
        $md5.Dispose()
    } finally { $fs2.Dispose() }

    $srcMd5 = (Get-FileHash -Algorithm MD5 -Path $SourceImage).Hash.ToLower()
    L ("device md5: $got")
    L ("source md5: $srcMd5")
    if ($got -ne $srcMd5) { throw "VERIFY MISMATCH" }
    L "RESULT: MATCH - p3 region written and verified"
} catch {
    L ("ERROR: " + $_.Exception.Message)
} finally {
    L "=== done"
}
