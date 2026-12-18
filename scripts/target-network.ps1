param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('connect-ethernet', 'disconnect-ethernet', 'connect-wifi', 'disconnect-wifi', 'watchdog')]
    [string]$Mode,
    [string]$TargetSsid = ''
)

$nordScript = "$env:USERPROFILE\.nordvpn\nord.ps1"
$powerShellExe = (Get-Process -Id $PID).Path
if (-not $powerShellExe) { $powerShellExe = 'powershell.exe' }
$targetSsidFile = "$env:USERPROFILE\.nordvpn\target-ssid.txt"

function Get-ConfiguredTargetSsid {
    param([string]$Override)

    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        return $Override.Trim()
    }

    try {
        if (Test-Path -LiteralPath $targetSsidFile) {
            $line = Get-Content -LiteralPath $targetSsidFile -ErrorAction Stop |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                Select-Object -First 1
            if ($line) { return $line.Trim() }
        }
    } catch {}

    return 'SSN'
}

function Get-ActiveWlanSsid {
    try {
        $lines = @(netsh wlan show interfaces 2>$null)
        $ssids = @()
        foreach ($line in $lines) {
            if ($line -match '^\s*SSID\s*:' -and $line -notmatch 'BSSID') {
                $parts = $line -split ':', 2
                if ($parts.Count -eq 2) {
                    $ssid = $parts[1].Trim()
                    if (-not [string]::IsNullOrWhiteSpace($ssid)) { $ssids += $ssid }
                }
            }
        }
        if ($ssids.Count -gt 0) { return $ssids[0] }
    } catch {}
    return $null
}

function Test-EthernetUp {
    try {
        $adapter = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue) |
            Where-Object {
                $_.Status -eq 'Up' -and
                (
                    $_.MediaType -eq '802.3' -or
                    (
                        [string]::IsNullOrWhiteSpace("$($_.MediaType)") -and
                        $_.Name -match '^Ethernet' -and
                        $_.InterfaceDescription -notmatch 'Wi-?Fi|Wireless|WLAN|802\.11|TAP|VPN|OpenVPN|WireGuard'
                    )
                )
            } |
            Select-Object -First 1
        return [bool]$adapter
    } catch {
        return $false
    }
}

function Get-ManagedVpnStatus {
    $offline = [pscustomobject]@{ connected = $false; source = $null }
    if (-not (Test-Path -LiteralPath $nordScript)) { return $offline }

    try {
        $line = & $powerShellExe -NoProfile -ExecutionPolicy Bypass -File $nordScript status -JSON 2>$null | Select-Object -First 1
        if (-not $line) { return $offline }
        $status = $line | ConvertFrom-Json -ErrorAction Stop
        if (-not $status.connected) { return $offline }
        return $status
    } catch {
        return $offline
    }
}

function Invoke-NordConnect {
    if (-not (Test-Path -LiteralPath $nordScript)) {
        Write-Error "Missing $nordScript"
        exit 1
    }

    $env:NORDVPN_AUTOMATION = '1'
    try {
        & $powerShellExe -NoProfile -ExecutionPolicy Bypass -File $nordScript us -TCP
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "managed connect exited with code $LASTEXITCODE"
            exit $LASTEXITCODE
        }
    } finally {
        Remove-Item -Path Env:\NORDVPN_AUTOMATION -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-NordDisconnect {
    if (-not (Test-Path -LiteralPath $nordScript)) {
        Write-Error "Missing $nordScript"
        exit 1
    }

    & $powerShellExe -NoProfile -ExecutionPolicy Bypass -File $nordScript disconnect
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "managed disconnect exited with code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
}

$target = Get-ConfiguredTargetSsid -Override $TargetSsid
$activeSsid = Get-ActiveWlanSsid
$ethernetUp = Test-EthernetUp
$targetWifiUp = ($null -ne $activeSsid -and $activeSsid -eq $target)
$vpnStatus = Get-ManagedVpnStatus
$vpnRunning = [bool]$vpnStatus.connected
$vpnSource = if ($vpnStatus.source) { [string]$vpnStatus.source } else { 'unknown' }

Write-Output "state mode=$Mode ethernet=$ethernetUp wifi_ssid=[$activeSsid] target_ssid=[$target] vpn=$vpnRunning vpn_source=$vpnSource"

switch ($Mode) {
    'connect-ethernet' {
        if ($ethernetUp -and -not $vpnRunning) {
            Write-Output 'action connect: Ethernet target network is up and managed VPN is not running'
            Invoke-NordConnect
        } else {
            Write-Output 'action none: Ethernet connect condition not satisfied'
        }
    }
    'disconnect-ethernet' {
        if (-not $vpnRunning) {
            Write-Output 'action none: managed VPN is not running'
        } elseif ($ethernetUp) {
            Write-Output 'action none: Ethernet fallback is still active'
        } elseif ($targetWifiUp) {
            Write-Output 'action none: target WiFi fallback is still active'
        } else {
            if ($vpnSource -eq 'automation') {
                Write-Output 'action disconnect: no target-network fallback remains for automation-started VPN'
                Invoke-NordDisconnect
            } else {
                Write-Output 'action none: preserving manual or unknown-source VPN outside the target network'
            }
        }
    }
    'connect-wifi' {
        if ($targetWifiUp -and -not $vpnRunning) {
            Write-Output 'action connect: exact target SSID is active and managed VPN is not running'
            Invoke-NordConnect
        } else {
            Write-Output 'action none: target WiFi connect condition not satisfied'
        }
    }
    'disconnect-wifi' {
        if (-not $vpnRunning) {
            Write-Output 'action none: managed VPN is not running'
        } elseif ($targetWifiUp) {
            Write-Output 'action none: exact target SSID is still active'
        } elseif ($ethernetUp) {
            Write-Output 'action none: Ethernet fallback is still active'
        } else {
            if ($vpnSource -eq 'automation') {
                Write-Output 'action disconnect: target SSID is absent and no Ethernet fallback remains for automation-started VPN'
                Invoke-NordDisconnect
            } else {
                Write-Output 'action none: preserving manual or unknown-source VPN outside the target network'
            }
        }
    }
    'watchdog' {
        if (($ethernetUp -or $targetWifiUp) -and -not $vpnRunning) {
            Write-Output 'action connect: watchdog found target network active and managed VPN down'
            Invoke-NordConnect
        } elseif (-not $ethernetUp -and -not $targetWifiUp -and $vpnRunning -and $vpnSource -eq 'automation') {
            Write-Output 'action disconnect: watchdog found no target network and VPN was automation-started'
            Invoke-NordDisconnect
        } elseif (-not $ethernetUp -and -not $targetWifiUp -and $vpnRunning -and $vpnSource -eq 'manual') {
            Write-Output 'action none: watchdog preserves manually started VPN outside the target network'
        } else {
            Write-Output 'action none: watchdog state is already correct or ownership source is unknown'
        }
    }
}
