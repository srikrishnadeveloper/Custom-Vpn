$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "FAILURE: run this script from an elevated PowerShell session." -ForegroundColor Red
    exit 1
}

$failed = @()
$changed = 0
$alreadyDisabled = 0

try {
    $adapters = @(Get-NetAdapterBinding -ComponentID ms_tcpip6 -ErrorAction Stop |
        Where-Object { $_.Name -match '^(Ethernet|Wi-?Fi)' })
} catch {
    Write-Host "FAILURE: could not inspect adapter bindings: $_" -ForegroundColor Red
    exit 1
}

if ($adapters.Count -eq 0) {
    Write-Host "FAILURE: no Ethernet/WiFi adapters found." -ForegroundColor Red
    exit 1
}

foreach ($adapter in $adapters) {
    try {
        if ($adapter.Enabled) {
            Disable-NetAdapterBinding -Name $adapter.Name -ComponentID ms_tcpip6 -Confirm:$false -ErrorAction Stop
            $afterDisable = Get-NetAdapterBinding -Name $adapter.Name -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
            if ($afterDisable -and -not $afterDisable.Enabled) {
                $changed++
            } else {
                $failed += "$($adapter.Name): disable command completed but IPv6 is still enabled"
            }
        } else {
            $alreadyDisabled++
        }
    } catch {
        $failed += "$($adapter.Name): $_"
    }
}

Get-NetAdapterBinding -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(Ethernet|Wi-?Fi)' } |
    Format-Table Name, Enabled

if ($failed.Count -gt 0) {
    foreach ($failure in $failed) { Write-Host "FAILURE: $failure" -ForegroundColor Red }
    exit 1
}

Write-Host "SUCCESS: IPv6 disabled on $changed adapter(s); $alreadyDisabled already disabled." -ForegroundColor Green
exit 0
