param([long]$LastLba = 0)
$ErrorActionPreference = 'Stop'
$root = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
$img = Join-Path $root 'worker_tf.img'

function Crc32([byte[]]$data, [int]$len) {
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

if ($LastLba -le 0) {
    $d = Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 40GB -and $_.Size -lt 80GB } | Select-Object -First 1
    if (-not $d) { "no card"; exit 1 }
    $LastLba = [long]([math]::Floor($d.Size / 512)) - 1
    "disk size = $($d.Size) bytes -> lastLba = $LastLba"
}

$src = New-Object System.IO.FileStream($img, 'Open', 'Read', 'Read')
$srcHead = New-Object byte[] 17408
[void]$src.Read($srcHead, 0, 17408)
$src.Close()

$mbr = New-Object byte[] 512;  [Array]::Copy($srcHead, 0, $mbr, 0, 512)
$hdr = New-Object byte[] 512;  [Array]::Copy($srcHead, 512, $hdr, 0, 512)
$ent = New-Object byte[] 896;  [Array]::Copy($srcHead, 1024, $ent, 0, 896)
$hsize = [BitConverter]::ToUInt32($hdr, 12)

function Fix-HdrCrc([byte[]]$h, [int]$hs) {
    for ($k = 16; $k -lt 20; $k++) { $h[$k] = 0 }
    $c = Crc32 $h $hs
    [Array]::Copy([BitConverter]::GetBytes([uint32]$c), 0, $h, 16, 4)
    return , $h
}

[Array]::Copy([BitConverter]::GetBytes([uint64]($LastLba - 33)), 0, $hdr, 48, 8)
[Array]::Copy([BitConverter]::GetBytes([uint64]$LastLba), 0, $hdr, 32, 8)
$hdr = Fix-HdrCrc $hdr $hsize

$head = New-Object byte[] 17408
[Array]::Copy($mbr, 0, $head, 0, 512)
[Array]::Copy($hdr, 0, $head, 512, 512)
[Array]::Copy($ent, 0, $head, 1024, 896)

$bhdr = New-Object byte[] 512; [Array]::Copy($hdr, 0, $bhdr, 0, 512)
[Array]::Copy([BitConverter]::GetBytes([uint64]$LastLba), 0, $bhdr, 24, 8)
[Array]::Copy([BitConverter]::GetBytes([uint64]1), 0, $bhdr, 32, 8)
[Array]::Copy([BitConverter]::GetBytes([uint64]($LastLba - 32)), 0, $bhdr, 72, 8)
$bhdr = Fix-HdrCrc $bhdr $hsize

$tail = New-Object byte[] 16896
[Array]::Copy($ent, 0, $tail, 0, 896)
[Array]::Copy($bhdr, 0, $tail, 16384, 512)

[System.IO.File]::WriteAllBytes((Join-Path $root 'test_head.bin'), $head)
[System.IO.File]::WriteAllBytes((Join-Path $root 'test_tail.bin'), $tail)
"wrote test_head.bin ($($head.Length) B) and test_tail.bin ($($tail.Length) B) for lastLba=$LastLba"
