#requires -Version 5.1
# Hand the physical card to WSL2 and inspect it from inside Linux.
$log = 'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\wsl_mount.log'
if (Test-Path $log) { Remove-Item $log -Force }
function L($s) { $s | Tee-Object -FilePath $log -Append }

L ("=== {0} ===" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
L ("elevated = {0}" -f ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))

L "--- wsl --mount ---"
$o = & wsl --mount '\\.\PHYSICALDRIVE3' --bare 2>&1
L ($o -join "`n")
Start-Sleep -Seconds 3

L "--- lsblk inside WSL ---"
$o = & wsl -d Ubuntu-24.04 -- bash -lc "lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL 2>&1 | head -40" 2>&1
L ($o -join "`n")

L "--- block devices ---"
$o = & wsl -d Ubuntu-24.04 -- bash -lc "ls -l /dev/sd* 2>&1 | head -20; echo ---; cat /proc/partitions | head -20" 2>&1
L ($o -join "`n")

L "--- whoami / sudo ---"
$o = & wsl -d Ubuntu-24.04 -- bash -lc "id; sudo -n true 2>&1 && echo 'sudo NOPASSWD ok' || echo 'sudo needs password'" 2>&1
L ($o -join "`n")

L "done"
