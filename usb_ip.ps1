# =============================================================================
#  usb_ip.ps1 -- put the PC end of the A527's RNDIS link on 10.0.0.1/24
# =============================================================================
#  The handheld presents itself as "Remote NDIS Compatible Device" (a normal
#  Ethernet adapter, no driver install).  Windows then asks it for an address
#  by DHCP, and the handheld has no DHCP server -- so nothing happens until
#  one end is configured.  This does that one end.
#
#  If you would rather not run this at all, skip it: the handheld also carries
#  169.254.99.99/16, so once Windows gives up on DHCP and self-assigns an
#  169.254.x.y address of its own, "ssh root@169.254.99.99" simply works.
#
#  Must run elevated (netsh needs it).  RUN_usb_ip_as_admin.cmd handles that.
# =============================================================================

$ErrorActionPreference = 'Stop'
$want = '10.0.0.1'
$mask = '255.255.255.0'

Write-Host ''
Write-Host '=== every network adapter Windows currently has ===' -ForegroundColor Cyan
Get-NetAdapter | Sort-Object Status |
    Format-Table Name, InterfaceDescription, Status, LinkSpeed -AutoSize |
    Out-String -Width 200 | Write-Host

# RNDIS shows up under several descriptions depending on the Windows build:
#   "Remote NDIS Compatible Device", "RNDIS", "USB Ethernet/RNDIS Gadget",
#   "Remote NDIS based Internet Sharing Device"
$cand = Get-NetAdapter | Where-Object {
    $_.InterfaceDescription -match 'RNDIS|Remote NDIS|USB Ethernet' -or
    $_.Name                 -match 'RNDIS|Remote NDIS'
}

if (-not $cand) {
    Write-Host ''
    Write-Host '!! No RNDIS adapter found.' -ForegroundColor Red
    Write-Host '   Check, in this order:' -ForegroundColor Yellow
    Write-Host '     1. is the cable in the OTG / USB-C port (not a host port)?'
    Write-Host '     2. does Device Manager show an unknown device or a warning?'
    Write-Host '     3. read usbwatch.txt on the card -- it says whether the'
    Write-Host '        gadget bound and whether usb0 got its addresses.'
    exit 1
}

foreach ($a in $cand) {
    Write-Host ''
    Write-Host ("=== configuring [{0}] {1} ===" -f $a.Name, $a.InterfaceDescription) -ForegroundColor Cyan

    if ($a.Status -ne 'Up') {
        Write-Host "    adapter is $($a.Status), enabling it"
        Enable-NetAdapter -Name $a.Name -Confirm:$false
        Start-Sleep -Seconds 2
    }

    # a leftover APIPA address would keep answering ARP for the wrong subnet
    Get-NetIPAddress -InterfaceAlias $a.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.PrefixOrigin -ne 'Manual' } |
        ForEach-Object {
            Write-Host "    dropping $($_.IPAddress)/$($_.PrefixLength)"
            Remove-NetIPAddress -InterfaceAlias $a.Name -IPAddress $_.IPAddress -Confirm:$false -ErrorAction SilentlyContinue
        }

    netsh interface ip set address name="$($a.Name)" static $want $mask | Out-Null
    netsh interface ip set dns    name="$($a.Name)" static none      | Out-Null

    Start-Sleep -Seconds 2
    Get-NetIPAddress -InterfaceAlias $a.Name -AddressFamily IPv4 |
        Format-Table IPAddress, PrefixLength, PrefixOrigin -AutoSize |
        Out-String -Width 200 | Write-Host
}

Write-Host ''
Write-Host '=== reachability ===' -ForegroundColor Cyan
foreach ($t in @('10.0.0.2','169.254.99.99')) {
    $r = Test-Connection -ComputerName $t -Count 2 -Quiet -ErrorAction SilentlyContinue
    if ($r) { Write-Host ("    {0,-16} answers ping" -f $t) -ForegroundColor Green }
    else    { Write-Host ("    {0,-16} no ping answer (this is normal: the handheld may have no ping, try ssh anyway)" -f $t) -ForegroundColor Yellow }
}

Write-Host ''
Write-Host '=== next ===' -ForegroundColor Cyan
Write-Host '    ssh root@10.0.0.2            password: linux'
Write-Host '    or with the key that is already on the card:'
Write-Host '    ssh -i <card>\id_ed25519 root@10.0.0.2'
Write-Host ''
Write-Host '    scp -r root@10.0.0.2:/mnt/ch  .\logs_from_a527'
Write-Host ''
