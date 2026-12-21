$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSCommandPath)
$targetScript = Join-Path $repoRoot 'scripts/target-network.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("nord-target-test-" + [System.Guid]::NewGuid().ToString('N'))
$nordDir = Join-Path $testRoot '.nordvpn'
$fakeNord = Join-Path $nordDir 'nord.ps1'
$invocationLog = Join-Path $testRoot 'invocations.log'
$results = @()

New-Item -ItemType Directory -Path $nordDir -Force | Out-Null
$env:USERPROFILE = $testRoot
'TestSSID' | Out-File -LiteralPath (Join-Path $nordDir 'target-ssid.txt') -Encoding ascii

@'
param(
    [string]$Action,
    [switch]$TCP,
    [switch]$JSON
)

if ($Action -eq 'status') {
    $connected = $env:FAKE_VPN_CONNECTED -eq '1'
    $processRunning = if ($env:FAKE_VPN_PROCESS) { $env:FAKE_VPN_PROCESS -eq '1' } else { $connected }
    $tunnelState = if ($env:FAKE_TUNNEL_STATE) { $env:FAKE_TUNNEL_STATE } elseif (-not $processRunning) { 'down' } elseif ($connected) { 'ready' } else { 'degraded' }
    $sourceFile = Join-Path $env:USERPROFILE '.nordvpn\fake-source.txt'
    $source = if (Test-Path -LiteralPath $sourceFile) { (Get-Content -LiteralPath $sourceFile -Raw).Trim() } else { 'unknown' }
    @{
        connected = $connected
        processRunning = $processRunning
        tunnelState = $tunnelState
        ip = $null
        source = if ($processRunning) { $source } else { $null }
    } | ConvertTo-Json -Compress
    return
}

$kind = if ($Action -eq 'disconnect') { 'disconnect' } else { "connect tcp=$([bool]$TCP)" }
$sourceFile = Join-Path $env:USERPROFILE '.nordvpn\fake-source.txt'
if ($Action -eq 'disconnect') {
    Remove-Item -LiteralPath $sourceFile -Force -ErrorAction SilentlyContinue
} else {
    $source = if ($env:NORDVPN_AUTOMATION -eq '1') { 'automation' } else { 'manual' }
    Set-Content -LiteralPath $sourceFile -Value $source -Encoding ascii
}
Add-Content -LiteralPath $env:FAKE_INVOCATION_LOG -Value $kind
if ($Action -ne 'disconnect' -and $env:FAKE_FAIL_CONNECT -eq '1') { exit 1 }
'@ | Out-File -LiteralPath $fakeNord -Encoding ascii

$runnerScript = Join-Path $testRoot 'invoke-target-with-mocks.ps1'
@'
param([string]$Mode)

function netsh {
    if ($env:FAKE_SSID) {
        Write-Output ""
        Write-Output "    SSID                   : $env:FAKE_SSID"
        Write-Output "    BSSID                  : 00:00:00:00:00:00"
    } else {
        Write-Output "There is no wireless interface on the system."
    }
}

function Get-NetAdapter {
    [CmdletBinding()]
    param([switch]$Physical)

    if ($env:FAKE_ETHERNET -eq '1') {
        [pscustomobject]@{
            Status = 'Up'
            MediaType = '802.3'
            Name = 'Ethernet'
            InterfaceDescription = 'Test Ethernet Adapter'
        }
    }
}

& TARGET_SCRIPT_PLACEHOLDER -Mode $Mode
exit $LASTEXITCODE
'@.Replace('TARGET_SCRIPT_PLACEHOLDER', '"' + $targetScript.Replace('\', '\\') + '"') | Out-File -LiteralPath $runnerScript -Encoding ascii

function Reset-FakeState {
    param(
        [string]$Ssid = '',
        [bool]$Ethernet = $false,
        [bool]$Vpn = $false,
        [string]$Source = '',
        [Nullable[bool]]$ProcessRunning = $null,
        [string]$TunnelState = ''
    )

    $env:FAKE_SSID = $Ssid
    $env:FAKE_ETHERNET = if ($Ethernet) { '1' } else { '0' }
    $env:FAKE_VPN_CONNECTED = if ($Vpn) { '1' } else { '0' }
    if ($null -eq $ProcessRunning) {
        Remove-Item -Path Env:\FAKE_VPN_PROCESS -Force -ErrorAction SilentlyContinue
    } else {
        $env:FAKE_VPN_PROCESS = if ($ProcessRunning) { '1' } else { '0' }
    }
    if ($TunnelState) {
        $env:FAKE_TUNNEL_STATE = $TunnelState
    } else {
        Remove-Item -Path Env:\FAKE_TUNNEL_STATE -Force -ErrorAction SilentlyContinue
    }
    $env:FAKE_INVOCATION_LOG = $invocationLog
    $sourceFile = Join-Path $nordDir 'fake-source.txt'
    if ($Source) {
        Set-Content -LiteralPath $sourceFile -Value $Source -Encoding ascii
    } else {
        Remove-Item -LiteralPath $sourceFile -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $invocationLog -Force -ErrorAction SilentlyContinue
}

function Get-Invocations {
    if (Test-Path -LiteralPath $invocationLog) {
        $lines = @(Get-Content -LiteralPath $invocationLog)
    } else {
        $lines = @()
    }
    Write-Output -NoEnumerate $lines
}

function Add-Result {
    param([string]$Name, [bool]$Pass, [string]$Detail = '')
    $script:results += [pscustomobject]@{ Name = $Name; Pass = $Pass; Detail = $Detail }
}

function Invoke-TargetMode {
    param([string]$Mode)
    $powerShellExe = (Get-Process -Id $PID).Path
    if (-not $powerShellExe) { $powerShellExe = 'powershell.exe' }
    & $powerShellExe -NoProfile -ExecutionPolicy Bypass -File $runnerScript -Mode $Mode | Out-Null
    $script:LastTargetExitCode = $LASTEXITCODE
    Write-Output -NoEnumerate (Get-Invocations)
}

try {
    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'ethernet up + vpn down connects with TCP' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True') ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $true
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'ethernet up + managed vpn running does not reconnect' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false
    $calls = Invoke-TargetMode 'connect-ethernet'
    $sourceFile = Join-Path $nordDir 'fake-source.txt'
    $recordedSource = if (Test-Path -LiteralPath $sourceFile) { (Get-Content -LiteralPath $sourceFile -Raw).Trim() } else { '' }
    Add-Result 'automation connect records automation ownership source' ($calls.Count -eq 1 -and $recordedSource -eq 'automation') "calls=$($calls -join ','), source=$recordedSource"

    Reset-FakeState -Ssid 'TestSSID' -Ethernet $false -Vpn $false
    $calls = Invoke-TargetMode 'connect-wifi'
    Add-Result 'exact target SSID + vpn down connects with TCP' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True') ($calls -join ',')

    Reset-FakeState -Ssid 'OtherSSID' -Ethernet $false -Vpn $false
    $calls = Invoke-TargetMode 'connect-wifi'
    Add-Result 'wrong SSID does not connect' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid 'TestSSID' -Ethernet $false -Vpn $true
    $calls = Invoke-TargetMode 'disconnect-wifi'
    Add-Result 'active target SSID preserves VPN on wifi disconnect event' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid 'OtherSSID' -Ethernet $false -Vpn $true -Source 'automation'
    $calls = Invoke-TargetMode 'disconnect-wifi'
    Add-Result 'wrong SSID without ethernet fallback disconnects automation VPN' ($calls.Count -eq 1 -and $calls[0] -eq 'disconnect') ($calls -join ',')

    Reset-FakeState -Ssid 'OtherSSID' -Ethernet $true -Vpn $true
    $calls = Invoke-TargetMode 'disconnect-wifi'
    Add-Result 'wrong SSID with ethernet fallback preserves VPN' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid 'OtherSSID' -Ethernet $false -Vpn $true -Source 'manual'
    $calls = Invoke-TargetMode 'disconnect-wifi'
    Add-Result 'wifi disconnect event preserves manually started VPN' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $true -Source 'automation'
    $calls = Invoke-TargetMode 'disconnect-ethernet'
    Add-Result 'ethernet loss without target fallback disconnects automation VPN' ($calls.Count -eq 1 -and $calls[0] -eq 'disconnect') ($calls -join ',')

    Reset-FakeState -Ssid 'TestSSID' -Ethernet $false -Vpn $true
    $calls = Invoke-TargetMode 'disconnect-ethernet'
    Add-Result 'target WiFi fallback preserves VPN on ethernet loss' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog recovers missing VPN on ethernet target' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True') ($calls -join ',')

    Reset-FakeState -Ssid 'TestSSID' -Ethernet $false -Vpn $false
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog recovers missing VPN on exact target SSID' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True') ($calls -join ',')

    Reset-FakeState -Ssid 'OtherSSID' -Ethernet $false -Vpn $false
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog stays inactive on wrong network' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid 'TestSSID' -Ethernet $false -Vpn $true
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog does not reconnect when managed VPN is healthy' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $true -Source 'automation'
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog disconnects automation-started VPN outside target network' ($calls.Count -eq 1 -and $calls[0] -eq 'disconnect') ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $true -Source 'manual'
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog preserves manually started VPN outside target network' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $true
    $calls = Invoke-TargetMode 'disconnect-ethernet'
    Add-Result 'ethernet disconnect event preserves unknown-source VPN conservatively' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $true
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'watchdog preserves unknown-source VPN conservatively' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false -ProcessRunning $true -TunnelState 'starting'
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'young starting tunnel is not restarted on target ethernet' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false -ProcessRunning $true -TunnelState 'degraded' -Source 'automation'
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'degraded automation tunnel is restarted on target ethernet' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True') ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $false -ProcessRunning $true -TunnelState 'degraded' -Source 'automation'
    $calls = Invoke-TargetMode 'disconnect-ethernet'
    Add-Result 'degraded automation tunnel is still disconnected off-target' ($calls.Count -eq 1 -and $calls[0] -eq 'disconnect') ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $false -Vpn $false -ProcessRunning $true -TunnelState 'degraded' -Source 'manual'
    $calls = Invoke-TargetMode 'watchdog'
    Add-Result 'degraded manual tunnel is preserved off-target' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false -ProcessRunning $true -TunnelState 'degraded' -Source 'manual'
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'degraded manual tunnel is not replaced on target ethernet' ($calls.Count -eq 0) ($calls -join ',')

    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false -ProcessRunning $true -TunnelState 'ambiguous' -Source 'automation'
    $calls = Invoke-TargetMode 'connect-ethernet'
    Add-Result 'ambiguous multi-OpenVPN tunnel is preserved rather than restart-looped' ($calls.Count -eq 0) ($calls -join ',')


    Reset-FakeState -Ssid '' -Ethernet $true -Vpn $false
    $env:FAKE_FAIL_CONNECT = '1'
    try {
        $calls = Invoke-TargetMode 'connect-ethernet'
    } finally {
        Remove-Item -Path Env:\FAKE_FAIL_CONNECT -Force -ErrorAction SilentlyContinue
    }
    Add-Result 'backend failure is isolated and propagated as target failure' ($calls.Count -eq 1 -and $calls[0] -eq 'connect tcp=True' -and $script:LastTargetExitCode -eq 1) ("calls=$($calls -join ','), exit=$script:LastTargetExitCode")

    $failed = @($results | Where-Object { -not $_.Pass })
    foreach ($result in $results) {
        $mark = if ($result.Pass) { 'PASS' } else { 'FAIL' }
        Write-Output ("[{0}] {1}{2}" -f $mark, $result.Name, $(if ($result.Detail) { " — $($result.Detail)" } else { '' }))
    }
    Write-Output ("Target-state validation: {0} passed, {1} failed" -f ($results.Count - $failed.Count), $failed.Count)
    if ($failed.Count -gt 0) { exit 1 }
} finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
