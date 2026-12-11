# =============================================================================
#  find_handheld.ps1 -- find the A527 on the LAN without pulling the card
# =============================================================================
#  The handheld gets its address from the 360 router by DHCP, so it is not a
#  fixed number (the 2026-11-27 v22 boot ended up on 192.168.0.26, not on the
#  192.168.0.177 we had guessed).  Guessing wastes a round trip every time.
#
#  Two independent ways to find it, both cheap:
#    1. sweep TCP/22 across the /24 - sshd is always listening on this box, and
#       port 22 is a much better beacon than ICMP (a firewall can hide a ping,
#       it cannot hide an open port)
#    2. look the two known MACs up in the ARP/neighbour table
#         4c:a3:8f:90:7d:8b  = wlan0
#         4e:a3:8f:90:7d:8b  = wlan1   (connman associates on wlan1)
#
#  Run it with:  powershell -NoProfile -ExecutionPolicy Bypass -File find_handheld.ps1
#  or from the agent:  & .\find_handheld.ps1
# =============================================================================

$ErrorActionPreference = 'Continue'
$subnet = '192.168.0.'
$port   = 22
$macs   = @('4c-a3-8f-90-7d-8b', '4e-a3-8f-90-7d-8b')

# ---------------------------------------------------------------- 1. sweep ---
Write-Host ''
Write-Host ("=== sweeping {0}1-254 port {1} ===" -f $subnet, $port) -ForegroundColor Cyan

$tasks = @()
foreach ($n in 1..254) {
    $ip = "$subnet$n"
    $c  = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($ip, $port, $null, $null)
        $tasks += [pscustomobject]@{ Ip = $ip; Client = $c; Async = $ar }
    } catch {
        $c.Dispose()
    }
}

# a /24 on a quiet LAN answers in well under a second; 2 s is generous
$deadline = (Get-Date).AddSeconds(8)
foreach ($t in $tasks) {
    $left = [int][math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
    $null = $t.Async.AsyncWaitHandle.WaitOne($left)
}

$hit = @()
foreach ($t in $tasks) {
    $ok = $false
    try { $ok = $t.Client.Connected } catch { $ok = $false }
    if ($ok) { $hit += $t.Ip }
    try { $t.Client.Close() } catch { }
}

if ($hit.Count -eq 0) {
    Write-Host '    nothing answered on 22 - the box is off, or not on this LAN' -ForegroundColor Yellow
} else {
    foreach ($ip in ($hit | Sort-Object { [int]($_ -split '\.')[3] })) {
        Write-Host ("    OPEN  {0,-15}  <-- ssh root@{0}" -f $ip) -ForegroundColor Green
    }
}

# ------------------------------------------------------------- 2. by MAC -----
Write-Host ''
Write-Host '=== ARP / neighbour table, the two known MACs ===' -ForegroundColor Cyan
$found = $false
foreach ($m in $macs) {
    $nb = Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue |
          Where-Object { $_.LinkLayerAddress -eq $m }
    foreach ($x in $nb) {
        $found = $true
        Write-Host ("    {0}  {1}  ({2})" -f $m, $x.IPAddress, $x.State) -ForegroundColor Green
    }
}
if (-not $found) {
    Write-Host '    not in the table right now' -ForegroundColor Yellow
    Write-Host '    (the entry expires quickly; the device pings this PC every ~50 s'
    Write-Host '     through ip45/ip100/ip200.txt, so re-run this a few seconds later)'
}

# --------------------------------------------------------------- 3. verdict ---
Write-Host ''
if ($hit.Count -gt 0) {
    Write-Host 'NEXT: ssh root@<one of the OPEN addresses above>   password: linux' -ForegroundColor Green
} else {
    Write-Host 'Try again in 30 s - the box reloads connman at t+30 and needs ~10 s more.' -ForegroundColor Yellow
}
Write-Host ''
