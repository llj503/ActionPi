# =============================================================================
#  a527_serial.ps1 -- a tiny "ssh over COM22" for the A527's CDC-ACM gadget
# =============================================================================
#  The RNDIS half of the gadget has no driver on this Windows build, but the
#  ACM half enumerated as COM22 and the device parks a root shell on
#  /dev/ttyGS0, so the cable is already a full remote shell - just not an IP
#  one.
#
#  Two modes:
#
#    -Cmd "<shell command>"       run it, print its output
#    -PutLocal <local> [-RemotePath /tmp/x.sh]
#                                upload a text file through a quoted heredoc
#
#  Examples:
#    powershell -File a527_serial.ps1 -Cmd "uname -a"
#    powershell -File a527_serial.ps1 -Cmd "cat /mnt/ch/usbnet.log" -Seconds 40
#    powershell -File a527_serial.ps1 -PutLocal r1.sh -RemotePath /tmp/r1.sh
#
#  Framing: the command is followed by "echo <random marker>" and we read until
#  that marker comes back.  The shell echoes the whole line we typed, so the
#  marker appears TWICE in the raw stream - once in the echo, once in the
#  output.  The first newline therefore has to be discarded before looking for
#  the marker, otherwise the loop exits on the echo and returns nothing.
#
#  Upload note: lines are pushed with a small delay on purpose.  The gadget's
#  tty is a canonical-mode N_TTY line discipline with a 4096-byte input
#  buffer, and 115200 baud is ~11.5 kB/s, so blasting a file in one Write()
#  can overflow it and silently lose the tail.
# =============================================================================

param(
    [string]$Cmd,
    [string]$PutLocal,
    [string]$RemotePath = '/tmp/a527.sh',
    [string]$Port    = 'COM22',
    [int]   $Baud    = 115200,
    [int]   $Seconds = 20
)

$ErrorActionPreference = 'Stop'

if (-not $Cmd -and -not $PutLocal) {
    Write-Output 'usage: a527_serial.ps1 -Cmd "<cmd>"  |  -PutLocal <file> [-RemotePath /tmp/x.sh]'
    exit 1
}

$sp = New-Object System.IO.Ports.SerialPort($Port, $Baud, 'None', 8, 'One')
$sp.ReadTimeout  = 1500
$sp.WriteTimeout = 3000
$sp.NewLine = "`n"

try {
    $sp.Open()
} catch {
    Write-Output ("CANNOT OPEN " + $Port + ": " + $_.Exception.Message)
    exit 2
}

function Read-Until([string]$marker, [int]$timeoutSec) {
    $sb   = New-Object System.Text.StringBuilder
    $body = ""
    $hit  = $false
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 120
        $chunk = $sp.ReadExisting()
        if ($chunk) { [void]$sb.Append($chunk) }
        $full = $sb.ToString()
        $nl   = $full.IndexOf("`n")
        if ($nl -lt 0) { continue }
        $body = $full.Substring($nl + 1)
        if ($body.Contains($marker)) { $hit = $true; break }
    }
    if (-not $hit) {
        $full = $sb.ToString()
        $nl   = $full.IndexOf("`n")
        if ($nl -ge 0) { $body = $full.Substring($nl + 1) }
    }
    $ix = $body.IndexOf($marker)
    if ($ix -ge 0) { $body = $body.Substring(0, $ix) }
    return @{ Text = ($body -replace "`r", "").TrimEnd(); Hit = $hit }
}

try {
    Start-Sleep -Milliseconds 250
    $sp.DiscardInBuffer()
    $sp.Write("`r`n")
    Start-Sleep -Milliseconds 400
    $null = $sp.ReadExisting()

    $tag = "__A527_" + ([guid]::NewGuid().ToString('N').Substring(0, 10)) + "__"

    if ($PutLocal) {
        if (-not (Test-Path $PutLocal)) { Write-Output ("NO SUCH FILE: " + $PutLocal); exit 3 }
        $lines = (Get-Content -LiteralPath $PutLocal) | ForEach-Object { $_ -replace "`r", "" }

        $eof = "A527EOF_" + ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $sp.Write("cat > " + $RemotePath + " << '" + $eof + "'`n")
        Start-Sleep -Milliseconds 250
        foreach ($l in $lines) {
            $sp.Write($l + "`n")
            Start-Sleep -Milliseconds 12
        }
        Start-Sleep -Milliseconds 250
        $sp.Write($eof + "`n")
        Start-Sleep -Milliseconds 300
        $sp.Write("echo " + $tag + "`n")

        $r = Read-Until $tag 25
        Write-Output ("uploaded " + $lines.Count + " lines -> " + $RemotePath)
        # verify with wc -l rather than trusting the heredoc
        $sp.Write("wc -l " + $RemotePath + "; ls -l " + $RemotePath + "; echo " + $tag + "`n")
        $r2 = Read-Until $tag 15
        Write-Output $r2.Text
    }
    else {
        $sp.Write($Cmd + "; echo " + $tag + "`r`n")
        $r = Read-Until $tag $Seconds
        Write-Output $r.Text
        if (-not $r.Hit) { Write-Output ("[timeout after " + $Seconds + "s - output may be truncated]") }
    }
} finally {
    if ($sp.IsOpen) { $sp.Close() }
    $sp.Dispose()
}
