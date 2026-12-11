param(
    [Parameter(Mandatory=$true)][int]$DriveNumber,
    [Parameter(Mandatory=$true)][string]$SourceImage,
    [Parameter(Mandatory=$true)][long]$OffsetBytes,
    [Parameter(Mandatory=$true)][long]$LengthBytes,
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'

$disk = Get-Disk -Number $DriveNumber
Write-Host ("Target disk #{0}: {1} | size {2:N0} bytes | bus {3}" -f `
    $disk.Number, $disk.FriendlyName, $disk.Size, $disk.BusType)

$src = [System.IO.FileInfo]::new($SourceImage)
if (-not $src.Exists) { throw "source not found: $SourceImage" }
if ($src.Length -ne $LengthBytes) { throw ("source size {0} != expected {1}" -f $src.Length, $LengthBytes) }
Write-Host ("Source: {0} ({1:N0} bytes)" -f $src.FullName, $src.Length)

$devPath = "\\.\PhysicalDrive$DriveNumber"
$fs = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open,
    [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
try {
    $buf = New-Object byte[] 8
    function ReadAt($stream, [long]$off, [int]$len) {
        $null = $stream.Seek($off, 'Begin')
        $b = New-Object byte[] $len
        $read = 0
        while ($read -lt $len) {
            $n = $stream.Read($b, $read, $len - $read)
            if ($n -le 0) { throw "short read at $off" }
            $read += $n
        }
        return $b
    }
    # --- identity checks: this must be our worker image, not some other card ---
    $boot0 = ReadAt $fs 8192 6
    $gpt   = ReadAt $fs 512 8
    $p3sig = ReadAt $fs $OffsetBytes 8
    Write-Host ("boot0@8K   : {0}" -f (($boot0 | ForEach-Object { $_.ToString('x2') }) -join ' '))
    Write-Host ("GPT@512    : {0}" -f [System.Text.Encoding]::ASCII.GetString($gpt))
    Write-Host ("p3sig@{0,-10}: {1}" -f $OffsetBytes, [System.Text.Encoding]::ASCII.GetString($p3sig))

    $isWorker = ([System.Text.Encoding]::ASCII.GetString($gpt) -eq 'EFI PART')
    $isP3     = ([System.Text.Encoding]::ASCII.GetString($p3sig) -eq 'ANDROID!')
    if (-not ($isWorker -and $isP3)) {
        throw "IDENTITY CHECK FAILED: this does not look like the worker TF image - refusing to write"
    }
    Write-Host "Identity OK (worker image confirmed)" -ForegroundColor Green

    # --- backup existing region ---
    if (-not $VerifyOnly) {
        $bak = "$SourceImage.bak_region"
        Write-Host "Backing up existing region -> $bak"
        $bfs = [System.IO.File]::Create($bak)
        try {
            $null = $fs.Seek($OffsetBytes, 'Begin')
            $remain = $LengthBytes
            $chunk = New-Object byte[] (4MB)
            while ($remain -gt 0) {
                $want = [Math]::Min($chunk.Length, $remain)
                $n = $fs.Read($chunk, 0, $want)
                if ($n -le 0) { throw "short read during backup" }
                $bfs.Write($chunk, 0, $n)
                $remain -= $n
            }
        } finally { $bfs.Dispose() }
        Write-Host ("Backup done: {0:N0} bytes" -f (Get-Item $bak).Length)
    }

    if (-not $VerifyOnly) {
        Write-Host "Writing $SourceImage at offset $OffsetBytes ..."
        $out = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
        try {
            $null = $out.Seek($OffsetBytes, 'Begin')
            $in = [System.IO.File]::OpenRead($SourceImage)
            try {
                $chunk = New-Object byte[] (4MB)
                $done = 0
                while (($n = $in.Read($chunk, 0, $chunk.Length)) -gt 0) {
                    $out.Write($chunk, 0, $n)
                    $done += $n
                    if (($done % (16MB)) -eq 0) {
                        Write-Host ("  {0,10:N0} / {1:N0}" -f $done, $LengthBytes)
                    }
                }
                $out.Flush($true)
                Write-Host ("Written {0:N0} bytes" -f $done)
            } finally { $in.Dispose() }
        } finally { $out.Dispose() }
    }

    # --- verify readback md5 ---
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $null = $fs.Seek($OffsetBytes, 'Begin')
    $remain = $LengthBytes
    $chunk = New-Object byte[] (4MB)
    while ($remain -gt 0) {
        $want = [Math]::Min($chunk.Length, $remain)
        $n = $fs.Read($chunk, 0, $want)
        if ($n -le 0) { throw "short read during verify" }
        $null = $md5.TransformBlock($chunk, 0, $n, $null, 0)
        $remain -= $n
    }
    $null = $md5.TransformFinalBlock((New-Object byte[] 0), 0, 0)
    $got = ($md5.Hash | ForEach-Object { $_.ToString('x2') }) -join ''
    $md5.Dispose()

    $srcMd5 = (Get-FileHash -Algorithm MD5 -Path $SourceImage).Hash.ToLower()
    Write-Host ""
    Write-Host ("device region md5 : {0}" -f $got)
    Write-Host ("source file  md5 : {0}" -f $srcMd5)
    if ($got -eq $srcMd5) {
        Write-Host "RESULT: MATCH - region written and verified" -ForegroundColor Green
    } else {
        Write-Host "RESULT: MISMATCH - do not boot, retry write" -ForegroundColor Red
        exit 1
    }
} finally {
    $fs.Dispose()
}
