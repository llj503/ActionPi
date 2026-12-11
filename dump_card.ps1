param(
    [int]$DriveNumber = 3,
    [string]$OutDir = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\rom_dump',
    [string]$LogFile = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\dump_card.log'
)

$ErrorActionPreference = 'Stop'

function Write-Log([string]$m) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}
function Get-Md5([byte[]]$b) {
    $m = [System.Security.Cryptography.MD5]::Create()
    $h = $m.ComputeHash($b)
    $m.Dispose()
    return (($h | ForEach-Object { $_.ToString('x2') }) -join '')
}

Set-Content -Path $LogFile -Value ("=== dump_card " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir | Out-Null }

$devPath = "\\.\PhysicalDrive$DriveNumber"

# name, offset, length
$items = @(
    @{ n = 'head.bin';   off = 0;           len = 17408 },      # LBA 0..33
    @{ n = 'tail.bin';   off = 125085138432; len = 16896 },     # backup entries(32) + header(1)
    @{ n = 'ent2.bin';   off = 37732352;    len = 16384 },      # what entrylba=73696 points at
    @{ n = 'p1.bin';     off = 37748736;    len = 33554432 },   # whole boot-resource
    @{ n = 'p3.bin';     off = 88080384;    len = 8192 },       # boot.img header
    @{ n = 'p4.bin';     off = 188743680;   len = 8192 },
    @{ n = 'p5.bin';     off = 2873098240;  len = 8192 },
    @{ n = 'p6.bin';     off = 3946840064;  len = 8192 },
    @{ n = 'p7.bin';     off = 15221129216; len = 8192 }
)

try {
    $disk = Get-Disk -Number $DriveNumber
    Write-Log ("disk #{0} {1} size={2} style={3}" -f $disk.Number, $disk.FriendlyName, $disk.Size, $disk.PartitionStyle)

    $fs = [System.IO.File]::Open($devPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        foreach ($it in $items) {
            $b = New-Object byte[] $it.len
            $null = $fs.Seek([long]$it.off, 'Begin')
            $read = 0
            while ($read -lt $it.len) {
                $n = $fs.Read($b, $read, $it.len - $read)
                if ($n -le 0) { throw ("short read " + $it.n) }
                $read += $n
            }
            $p = Join-Path $OutDir $it.n
            [System.IO.File]::WriteAllBytes($p, $b)
            Write-Log ("{0,-10} off={1,-13} len={2,-9} md5={3}" -f $it.n, $it.off, $it.len, (Get-Md5 $b))
        }
    } finally { $fs.Dispose() }

    Write-Log "RESULT: dump complete (read-only, nothing written)"
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
} finally {
    Write-Log "=== done"
}
