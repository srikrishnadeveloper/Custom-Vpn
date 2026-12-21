$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSCommandPath)
$nordScript = Join-Path $repoRoot 'scripts/nord.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("nord-ownership-test-" + [System.Guid]::NewGuid().ToString('N'))
$binDir = Join-Path $testRoot 'bin'
$nordDir = Join-Path $testRoot '.nordvpn'
$results = @()

New-Item -ItemType Directory -Path $binDir -Force | Out-Null
New-Item -ItemType Directory -Path $nordDir -Force | Out-Null

$configDir = Join-Path $nordDir 'configs'
$authFile = Join-Path $nordDir 'auth.txt'
$pidFile = Join-Path $nordDir 'openvpn.pid'
$managedProcessFile = Join-Path $nordDir 'openvpn-process.json'
New-Item -ItemType Directory -Path $configDir -Force | Out-Null

$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($nordScript, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) {
    throw "nord.ps1 parse errors: $($parseErrors[0].Message)"
}

$wanted = @(
    'Get-ManagedProcessState',
    'Save-ManagedProcessState',
    'Test-SavedManagedProcess',
    'Test-CommandLineOwnership',
    'Get-OpenVpnProcessCandidates',
    'Get-ManagedOpenVpnProcesses',
    'Get-VpnTunnelAdapters',
    'Test-OpenVpnRouteEvidenceAmbiguous',
    'Test-ComplementaryVpnRoutesPresent',
    'Test-ManagedTunnelRoutes',
    'Get-ManagedProcessStartTime',
    'Get-ManagedTunnelState',
    'Status-VPN',
    'Disconnect-VPN',
    'Clear-ManagedProcessState'
)
$definitions = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($definition in $definitions) {
    if ($wanted -contains $definition.Name) {
        Invoke-Expression $definition.Extent.Text
    }
}

function Add-Result {
    param([string]$Name, [bool]$Pass, [string]$Detail = '')
    $script:results += [pscustomobject]@{ Name = $Name; Pass = $Pass; Detail = $Detail }
}

function New-FakeOpenVpn {
    param([int]$Seconds = 30)
    $exe = Join-Path $binDir 'openvpn'
    if (-not (Test-Path -LiteralPath $exe)) {
        $pythonCommand = Get-Command python3 -ErrorAction Stop
        Copy-Item -LiteralPath $pythonCommand.Source -Destination $exe
        chmod +x $exe
    }
    $sleeperScript = Join-Path $testRoot 'sleeper.py'
    if (-not (Test-Path -LiteralPath $sleeperScript)) {
        'import sys,time; time.sleep(float(sys.argv[1]))' | Set-Content -LiteralPath $sleeperScript -Encoding ascii
    }
    return Start-Process -FilePath $exe -ArgumentList @($sleeperScript, "$Seconds") -PassThru
}

function Save-TestManagedState {
    param($Process)
    @{
        pid = $Process.Id
        start_time = $Process.StartTime.ToUniversalTime().ToString('o')
    } | ConvertTo-Json -Compress | Set-Content -LiteralPath $managedProcessFile -Encoding ascii
}

$script:mockCandidates = @()
function global:Get-CimInstance {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$ClassName,
        [string]$Filter
    )

    $live = @()
    foreach ($candidate in $script:mockCandidates) {
        try {
            $null = [System.Diagnostics.Process]::GetProcessById([int]$candidate.ProcessId)
            $live += $candidate
        } catch {}
    }
    return $live
}

$managedProc = $null
$unrelatedProc = $null
$otherProc = $null

try {
    $fullCommandLine = "openvpn --config `"$configDir\us-tcp.ovpn`" --auth-user-pass `"$authFile`" --writepid `"$pidFile`""
    $managedCandidate = [pscustomobject]@{ ProcessId = 999001; CommandLine = $fullCommandLine }
    Add-Result 'full config/auth/writepid command line is owned' (Test-CommandLineOwnership -Candidate $managedCandidate)

    $unrelatedCandidate = [pscustomobject]@{ ProcessId = 999002; CommandLine = 'openvpn --config "C:\other\client.ovpn"' }
    Add-Result 'unrelated OpenVPN command line is not owned' (-not (Test-CommandLineOwnership -Candidate $unrelatedCandidate))

    $partialCandidate = [pscustomobject]@{ ProcessId = 999003; CommandLine = "openvpn --auth-user-pass `"$authFile`"" }
    Add-Result 'partial auth-only command line is not enough for ownership' (-not (Test-CommandLineOwnership -Candidate $partialCandidate))

    $caseCandidate = [pscustomobject]@{ ProcessId = 999004; CommandLine = $fullCommandLine.ToUpperInvariant() }
    Add-Result 'command-line ownership comparison is case-insensitive' (Test-CommandLineOwnership -Candidate $caseCandidate)

    $managedProc = New-FakeOpenVpn -Seconds 30
    Start-Sleep -Milliseconds 150
    Save-TestManagedState -Process $managedProc
    $savedCandidate = [pscustomobject]@{ ProcessId = $managedProc.Id; CommandLine = '' }
    Add-Result 'saved PID plus matching process start time proves ownership' (Test-SavedManagedProcess -Candidate $savedCandidate)

    $state = Get-Content -LiteralPath $managedProcessFile -Raw | ConvertFrom-Json
    $state.start_time = ([DateTimeOffset]::UtcNow.AddHours(-1)).ToString('o')
    $state | ConvertTo-Json -Compress | Set-Content -LiteralPath $managedProcessFile -Encoding ascii
    Add-Result 'same PID with wrong process start time is rejected' (-not (Test-SavedManagedProcess -Candidate $savedCandidate))
    Save-TestManagedState -Process $managedProc

    $unrelatedProc = New-FakeOpenVpn -Seconds 30
    Start-Sleep -Milliseconds 150
    Save-ManagedProcessState -Process $managedProc -Source 'manual'
    $savedState = Get-ManagedProcessState
    Add-Result 'managed state persists manual source ownership' ($savedState -and $savedState.source -eq 'manual' -and [int]$savedState.pid -eq $managedProc.Id)

    Save-ManagedProcessState -Process $managedProc -Source 'automation'
    $savedState = Get-ManagedProcessState
    Add-Result 'managed state replacement persists automation source ownership' ($savedState -and $savedState.source -eq 'automation' -and [int]$savedState.pid -eq $managedProc.Id)

    $script:mockCandidates = @(
        [pscustomobject]@{ ProcessId = $managedProc.Id; CommandLine = '' },
        [pscustomobject]@{ ProcessId = $unrelatedProc.Id; CommandLine = 'openvpn --config "C:\other\client.ovpn"' }
    )
    $owned = @(Get-ManagedOpenVpnProcesses)
    Add-Result 'managed-process enumeration selects saved process only' ($owned.Count -eq 1 -and [int]$owned[0].ProcessId -eq $managedProc.Id) ("count=$($owned.Count)")

    Disconnect-VPN | Out-Null
    Start-Sleep -Milliseconds 200
    $managedExited = $managedProc.HasExited
    $unrelatedAlive = -not $unrelatedProc.HasExited
    Add-Result 'disconnect kills the managed process' $managedExited
    Add-Result 'disconnect leaves unrelated OpenVPN process running' $unrelatedAlive
    Add-Result 'ownership state is cleared after managed disconnect' (-not (Test-Path -LiteralPath $managedProcessFile) -and -not (Test-Path -LiteralPath $pidFile))

    $script:mockRoutesReady = $false
    function global:Get-NetAdapter {
        [pscustomobject]@{
            Status = 'Up'
            InterfaceDescription = 'TAP-Windows Adapter'
            Name = 'TAP-Nord'
            ifIndex = 7
        }
    }
    function global:Get-NetRoute {
        param([string]$DestinationPrefix)
        if ($script:mockRoutesReady) {
            [pscustomobject]@{ DestinationPrefix = $DestinationPrefix; InterfaceIndex = 7 }
        }
    }

    function global:Get-NetAdapter {
        @(
            [pscustomobject]@{ Status = 'Up'; InterfaceDescription = 'WireGuard Tunnel'; Name = 'NordLynx'; ifIndex = 9 },
            [pscustomobject]@{ Status = 'Up'; InterfaceDescription = 'TAP-Windows Adapter'; Name = 'TAP-Nord'; ifIndex = 7 }
        )
    }
    $vpnAdapters = @(Get-VpnTunnelAdapters)
    Add-Result 'WireGuard adapters are not evidence for an OpenVPN tunnel' (
        $vpnAdapters.Count -eq 1 -and $vpnAdapters[0].InterfaceDescription -eq 'TAP-Windows Adapter'
    ) ("count=$($vpnAdapters.Count)")

    $youngCandidate = [pscustomobject]@{ ProcessId = 999101; CommandLine = ''; StartTime = (Get-Date).AddSeconds(-5) }
    $oldCandidate = [pscustomobject]@{ ProcessId = 999102; CommandLine = ''; StartTime = (Get-Date).AddHours(-2) }
    Add-Result 'routeless young managed process is starting rather than degraded' ((Get-ManagedTunnelState -ManagedProcesses @($youngCandidate)) -eq 'starting')
    Add-Result 'routeless old managed process is degraded' ((Get-ManagedTunnelState -ManagedProcesses @($oldCandidate)) -eq 'degraded')

    $script:mockRoutesReady = $true
    $routeOwnedCandidate = [pscustomobject]@{ ProcessId = $unrelatedProc.Id; CommandLine = $fullCommandLine; StartTime = (Get-Date).AddHours(-2) }
    $script:mockCandidates = @($routeOwnedCandidate)
    Add-Result 'unambiguous complementary VPN routes make managed process ready' ((Get-ManagedTunnelState -ManagedProcesses @($routeOwnedCandidate)) -eq 'ready')

    $otherProc = New-FakeOpenVpn -Seconds 30
    Start-Sleep -Milliseconds 150
    $ambiguousOwnedCandidate = [pscustomobject]@{ ProcessId = $otherProc.Id; CommandLine = 'openvpn --config "C:\other\client.ovpn"'; StartTime = (Get-Date) }
    $script:mockCandidates = @($routeOwnedCandidate, $ambiguousOwnedCandidate)
    Add-Result 'routes from an ambiguous multi-OpenVPN state are explicitly unverifiable' ((Get-ManagedTunnelState -ManagedProcesses @($routeOwnedCandidate)) -eq 'ambiguous')

    $script:externalIpLookups = 0
    function global:Get-IP {
        $script:externalIpLookups++
        return '203.0.113.10'
    }
    $script:JSON = $true
    $script:mockRoutesReady = $false
    $degradedOwnedCandidate = [pscustomobject]@{ ProcessId = $unrelatedProc.Id; CommandLine = $fullCommandLine; StartTime = (Get-Date).AddHours(-2) }
    $script:mockCandidates = @($degradedOwnedCandidate)
    $degradedStatus = Status-VPN | ConvertFrom-Json
    Add-Result 'degraded JSON status is not connected and exposes exact tunnel state' (
        -not $degradedStatus.connected -and
        $degradedStatus.processRunning -and
        $degradedStatus.tunnelState -eq 'degraded'
    ) ("state=$($degradedStatus.tunnelState), connected=$($degradedStatus.connected)")
    Add-Result 'degraded status does not generate external IP lookup' ($script:externalIpLookups -eq 0) ("lookups=$script:externalIpLookups")

    $script:mockRoutesReady = $true
    $readyStatus = Status-VPN | ConvertFrom-Json
    Add-Result 'ready JSON status is connected with exact tunnel state' (
        $readyStatus.connected -and
        $readyStatus.processRunning -and
        $readyStatus.tunnelState -eq 'ready' -and
        $readyStatus.ip -eq '203.0.113.10'
    ) ("state=$($readyStatus.tunnelState), connected=$($readyStatus.connected)")
    $script:JSON = $false

    $failed = @($results | Where-Object { -not $_.Pass })
    foreach ($result in $results) {
        $mark = if ($result.Pass) { 'PASS' } else { 'FAIL' }
        Write-Output ("[{0}] {1}{2}" -f $mark, $result.Name, $(if ($result.Detail) { " — $($result.Detail)" } else { '' }))
    }
    Write-Output ("Ownership validation: {0} passed, {1} failed" -f ($results.Count - $failed.Count), $failed.Count)
    if ($failed.Count -gt 0) { exit 1 }
} finally {
    foreach ($proc in @($managedProc, $unrelatedProc, $otherProc)) {
        try {
            if ($proc -and -not $proc.HasExited) { $proc.Kill() }
        } catch {}
    }
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
