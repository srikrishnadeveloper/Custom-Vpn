param(
    [string]$Action = "us",
    [switch]$TCP,
    [int]$Timeout = 45,
    [switch]$JSON
)

$ErrorActionPreference = "Stop"

$homeDir = $env:USERPROFILE
if (-not $homeDir) { $homeDir = "$env:SystemDrive\Users\default" }

$configDir = "$homeDir\.nordvpn\configs"
$authFile = "$homeDir\.nordvpn\auth.txt"
$suffix = if ($TCP) { "-tcp" } else { "" }
$config = "$configDir\$Action$suffix.ovpn"
$lockFile = "$homeDir\.nordvpn\.nord.lock"
$pidFile = "$homeDir\.nordvpn\openvpn.pid"
$managedProcessFile = "$homeDir\.nordvpn\openvpn-process.json"

if ($Action -match '[^\w-]' -or [string]::IsNullOrWhiteSpace($Action)) {
    Write-Error "Usage: nord <country|disconnect|status|list|monitor> [-tcp]" -ErrorAction Continue
    exit 1
}

function Get-LockPid {
    try { return [System.IO.File]::ReadAllText($lockFile).Trim() } catch { return $null }
}


function Test-LockOwnerActive {
    param([string]$ProcessIdText)

    if ($ProcessIdText -notmatch '^\d+$') { return $false }
    try {
        $ownerProcess = [System.Diagnostics.Process]::GetProcessById([int]$ProcessIdText)
        $ownerName = $ownerProcess.ProcessName -replace '\.exe$', ''
        if ($ownerName -ne 'powershell' -and $ownerName -ne 'pwsh') { return $false }

        try {
            $ownerCim = Get-CimInstance Win32_Process -Filter "ProcessId=$([int]$ProcessIdText)" -ErrorAction Stop
            $ownerCommandLine = "$($ownerCim.CommandLine)"
            if (-not [string]::IsNullOrWhiteSpace($ownerCommandLine) -and $ownerCommandLine -notmatch 'nord\.ps1') {
                return $false
            }
        } catch {
            # If the command line is unavailable, preserve the lock conservatively.
        }
        return $true
    } catch {
        return $false
    }
}

function Clean-StaleLock {
    $existing = Get-LockPid
    if (-not $existing -or $existing -notmatch '^\d+$') {
        try { [System.IO.File]::Delete($lockFile) } catch {}
        return
    }
    if (-not (Test-LockOwnerActive -ProcessIdText $existing)) {
        try { [System.IO.File]::Delete($lockFile) } catch {}
    }
}

function Acquire-Lock {
    Clean-StaleLock
    for ($retry = 0; $retry -lt 5; $retry++) {
        try {
            $stream = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($pid.ToString())
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
            $stream.Close()
            return $true
        } catch {
            Start-Sleep -Milliseconds 200
            $existing = Get-LockPid
            if ($existing -match '^\d+$') {
                if (Test-LockOwnerActive -ProcessIdText $existing) {
                    Write-Warning "Already running (PID $existing). Use: nord disconnect"
                    return $false
                }
                try { [System.IO.File]::Delete($lockFile) } catch {}
                continue
            }
            try { [System.IO.File]::Delete($lockFile) } catch {}
        }
    }
    return $false
}

function Release-Lock {
    try {
        $pidInFile = Get-LockPid
        if ($pidInFile -eq $pid.ToString()) {
            [System.IO.File]::Delete($lockFile)
        }
    } catch {}
}


function Get-CurlExecutable {
    $curlCommand = Get-Command curl.exe, curl -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($curlCommand) { return $curlCommand.Source }
    return $null
}

function Get-IP {
    try {
        $curlExe = Get-CurlExecutable
        if ($curlExe) {
            $output = & $curlExe -s --max-time 3 "https://api.ipify.org" 2>$null
            $ip = ($output | Select-Object -First 1).Trim()
            if ($ip -match '^\d+\.\d+\.\d+\.\d+$') { return $ip }
        }
    } catch {}
    try { return (Invoke-WebRequest -Uri "https://api.ipify.org" -TimeoutSec 3 -UseBasicParsing).Content.Trim() } catch {}
    return $null
}

function Get-ManagedProcessState {
    try {
        if (-not (Test-Path -LiteralPath $managedProcessFile)) { return $null }
        return [System.IO.File]::ReadAllText($managedProcessFile) | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return $null
    }
}

function Save-ManagedProcessState {
    param($Process, [string]$Source = 'manual')
    try {
        $payload = @{
            pid = $Process.Id
            start_time = $Process.StartTime.ToUniversalTime().ToString('o')
            source = $Source
        } | ConvertTo-Json -Compress
        $tempStateFile = "$managedProcessFile.tmp"
        [System.IO.File]::WriteAllText($tempStateFile, $payload, [System.Text.Encoding]::UTF8)
        Move-Item -LiteralPath $tempStateFile -Destination $managedProcessFile -Force
        return $true
    } catch {
        try { Remove-Item -LiteralPath "$managedProcessFile.tmp" -Force -ErrorAction SilentlyContinue } catch {}
        return $false
    }
}

function Clear-ManagedProcessState {
    try { Remove-Item -LiteralPath $managedProcessFile -Force -ErrorAction SilentlyContinue } catch {}
    try { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue } catch {}
}

function Test-SavedManagedProcess {
    param($Candidate)

    try {
        if (-not (Test-Path -LiteralPath $managedProcessFile)) { return $false }
        $state = Get-ManagedProcessState
        if (-not $state) { return $false }
        if ([int]$state.pid -ne [int]$Candidate.ProcessId) { return $false }

        $live = [System.Diagnostics.Process]::GetProcessById([int]$Candidate.ProcessId)
        $processName = $live.ProcessName -replace '\.exe$', ''
        if ($processName -ne 'openvpn') { return $false }

        $savedStart = [DateTimeOffset]::Parse($state.start_time).UtcDateTime
        $actualStart = $live.StartTime.ToUniversalTime()
        return ([Math]::Abs(($actualStart - $savedStart).TotalSeconds) -lt 2)
    } catch {
        return $false
    }
}

function Test-CommandLineOwnership {
    param($Candidate)

    $commandLine = "$($Candidate.CommandLine)"
    if ([string]::IsNullOrWhiteSpace($commandLine)) { return $false }

    foreach ($marker in @($configDir, $authFile, $pidFile)) {
        if ($commandLine.IndexOf($marker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            return $false
        }
    }
    return $true
}

function Get-OpenVpnProcessCandidates {
    try {
        return @(Get-CimInstance Win32_Process -Filter "Name='openvpn.exe'" -ErrorAction Stop)
    } catch {
        return @()
    }
}

function Get-ManagedOpenVpnProcesses {
    $candidates = @(Get-OpenVpnProcessCandidates)

    $managed = @()
    foreach ($candidate in $candidates) {
        if ((Test-CommandLineOwnership -Candidate $candidate) -or (Test-SavedManagedProcess -Candidate $candidate)) {
            $managed += $candidate
        }
    }
    return $managed
}

function Get-VpnTunnelAdapters {
    try {
        return @(Get-NetAdapter -ErrorAction Stop | Where-Object {
            $_.Status -eq "Up" -and
            ($_.InterfaceDescription -match 'TAP|OpenVPN' -or $_.Name -match 'TAP')
        })
    } catch {
        return @()
    }
}

function Test-OpenVpnRouteEvidenceAmbiguous {
    param($ManagedProcesses)

    # Route evidence is ambiguous whenever another OpenVPN process exists: a
    # /1 route cannot be attributed to a specific process through the adapter
    # table alone. Privacy status must fail closed rather than treating an
    # unrelated tunnel as proof that this managed process protects traffic.
    $managedIds = @($ManagedProcesses | ForEach-Object { [int]$_.ProcessId })
    $allOpenVpn = @(Get-OpenVpnProcessCandidates)
    $unrelatedOpenVpn = @($allOpenVpn | Where-Object { $managedIds -notcontains [int]$_.ProcessId })
    return ($unrelatedOpenVpn.Count -gt 0)
}

function Test-ComplementaryVpnRoutesPresent {
    $vpnAdapters = @(Get-VpnTunnelAdapters)
    if ($vpnAdapters.Count -eq 0) { return $false }

    try {
        foreach ($tapAdapter in $vpnAdapters) {
            $route1 = Get-NetRoute -DestinationPrefix "0.0.0.0/1" -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tapAdapter.ifIndex }
            $route2 = Get-NetRoute -DestinationPrefix "128.0.0.0/1" -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tapAdapter.ifIndex }
            if ($route1 -and $route2) { return $true }
        }
    } catch {}
    return $false
}

function Test-ManagedTunnelRoutes {
    param($ManagedProcesses)

    if (Test-OpenVpnRouteEvidenceAmbiguous -ManagedProcesses $ManagedProcesses) { return $false }
    return (Test-ComplementaryVpnRoutesPresent)
}

function Get-ManagedProcessStartTime {
    param($ManagedProcess)

    try {
        $startProperty = $ManagedProcess.PSObject.Properties['StartTime']
        if ($startProperty -and $startProperty.Value) {
            return [DateTime]$startProperty.Value
        }
    } catch {}

    try {
        return [System.Diagnostics.Process]::GetProcessById([int]$ManagedProcess.ProcessId).StartTime
    } catch {}

    try {
        $state = Get-ManagedProcessState
        if ($state -and [int]$state.pid -eq [int]$ManagedProcess.ProcessId) {
            return [DateTimeOffset]::Parse($state.start_time).LocalDateTime
        }
    } catch {}

    return $null
}

function Get-ManagedTunnelState {
    param($ManagedProcesses)

    $managed = @($ManagedProcesses)
    if ($managed.Count -eq 0) { return 'down' }
    if (Test-ManagedTunnelRoutes -ManagedProcesses $managed) { return 'ready' }
    if ((Test-OpenVpnRouteEvidenceAmbiguous -ManagedProcesses $managed) -and (Test-ComplementaryVpnRoutesPresent)) { return 'ambiguous' }

    $youngestAgeSeconds = $null
    foreach ($managedProcess in $managed) {
        $startTime = Get-ManagedProcessStartTime -ManagedProcess $managedProcess
        if ($startTime) {
            $ageSeconds = ((Get-Date) - $startTime).TotalSeconds
            if ($null -eq $youngestAgeSeconds -or $ageSeconds -lt $youngestAgeSeconds) {
                $youngestAgeSeconds = $ageSeconds
            }
        }
    }

    # Normal connect waits up to 45 seconds. Give a young process enough time to
    # receive pushed routes before automation treats it as failed and restarts it.
    if ($null -ne $youngestAgeSeconds -and $youngestAgeSeconds -lt 75) { return 'starting' }
    return 'degraded'
}

function Disconnect-VPN {
    $managed = @(Get-ManagedOpenVpnProcesses)
    foreach ($managedProcess in $managed) {
        try {
            $live = [System.Diagnostics.Process]::GetProcessById([int]$managedProcess.ProcessId)
            $live.Kill()
            $live.WaitForExit(2000) | Out-Null
        } catch {}
    }

    $remaining = @(Get-ManagedOpenVpnProcesses)
    if ($remaining.Count -eq 0) {
        Clear-ManagedProcessState
        if ($managed.Count -eq 0) { Write-Host "No managed OpenVPN process running" } else { Write-Host "Disconnected" }
        return $true
    }

    Write-Error "Failed to stop $($remaining.Count) managed OpenVPN process(es)" -ErrorAction Continue
    return $false
}

function Status-VPN {
    $proc = @(Get-ManagedOpenVpnProcesses)
    $processRunning = ($proc.Count -gt 0)
    $state = Get-ManagedProcessState
    $source = if ($processRunning) { if ($state -and $state.source) { [string]$state.source } else { 'unknown' } } else { $null }
    $tunnelState = if ($processRunning) { Get-ManagedTunnelState -ManagedProcesses $proc } else { 'down' }
    $connected = ($tunnelState -eq 'ready')

    # Do not generate an external lookup when route evidence already says the
    # tunnel is not protecting traffic; the diagnostic itself must not add
    # direct-network exposure during a degraded state.
    $ip = if ($connected) { Get-IP } else { $null }

    if ($JSON) {
        $result = @{
            connected = $connected
            processRunning = $processRunning
            tunnelState = $tunnelState
            ip = if ($ip) { $ip } else { $null }
            source = $source
        }
        Write-Output ($result | ConvertTo-Json -Compress)
        return
    }

    if (-not $processRunning) { Write-Output "Disconnected"; return }
    switch ($tunnelState) {
        'ready' {
            if ($ip) { Write-Output "Connected ($ip)" } else { Write-Output "Connected" }
        }
        'starting' { Write-Output "Connecting (managed process started; VPN routes are not ready yet)" }
        'ambiguous' { Write-Output "Unverifiable (another OpenVPN process makes VPN route ownership ambiguous)" }
        default { Write-Output "Degraded (managed process is running without VPN route evidence)" }
    }
}

$lastServerFile = "$homeDir\.nordvpn\.nord.last"

function Save-LastServer {
    param([string]$Server, [switch]$WasTCP)
    try {
        $data = @{ server = $Server; tcp = [bool]$WasTCP } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText($lastServerFile, $data, [System.Text.Encoding]::UTF8)
    } catch {}
}

function Load-LastServer {
    try {
        $data = [System.IO.File]::ReadAllText($lastServerFile).Trim() | ConvertFrom-Json
        return $data
    } catch { return $null }
}

function Health-Check {
    $passCount = 0
    $failCount = 0
    if ($JSON) { $checks = @() } else { $checks = $null }

    $proc = @(Get-ManagedOpenVpnProcesses)
    $managedVpnRunning = ($proc.Count -gt 0)
    if ($managedVpnRunning) { if ($JSON) { $checks += @{ name = "OpenVPN process"; status = "pass" } } else { Write-Output "[PASS] Managed OpenVPN process is running" }; $passCount++ }
    else { if ($JSON) { $checks += @{ name = "OpenVPN process"; status = "info" } } else { Write-Output "[INFO] Managed OpenVPN process is not running; tunnel-dependent checks are skipped" } }

    $vpnAdapters = @()
    if ($managedVpnRunning) {
        $vpnAdapters = @(Get-VpnTunnelAdapters)
    }

    $internetOk = $false
    $testSites = @("https://api.ipify.org", "https://www.google.com", "https://www.cloudflare.com")
    foreach ($site in $testSites) {
        try {
            $null = Invoke-WebRequest -Uri $site -TimeoutSec 3 -UseBasicParsing -ErrorAction Stop
            $internetOk = $true
            break
        } catch {
            try {
                $curlExe = Get-CurlExecutable
                if ($curlExe) {
                    $null = & $curlExe -s --max-time 3 $site 2>$null
                    if ($LASTEXITCODE -eq 0) {
                        $internetOk = $true
                        break
                    }
                }
            } catch {}
        }
    }
    if ($internetOk) { if ($JSON) { $checks += @{ name = "Internet"; status = "pass" } } else { Write-Output "[PASS] Internet is reachable" }; $passCount++ }
    else { if ($JSON) { $checks += @{ name = "Internet"; status = "fail" } } else { Write-Output "[FAIL] Internet is not reachable" }; $failCount++ }

    if (-not $managedVpnRunning) {
        if ($JSON) { $checks += @{ name = "DNS"; status = "skip" } } else { Write-Output "[SKIP] DNS resolver check requires a running managed tunnel" }
    } else {
        $dnsOk = $false
        try {
            foreach ($adapter in $vpnAdapters) {
                $dnsServers = Get-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ErrorAction SilentlyContinue
                foreach ($dns in $dnsServers) {
                    if ($dns.ServerAddresses -contains "103.86.96.100" -or $dns.ServerAddresses -contains "103.86.99.100") {
                        $dnsOk = $true
                        break
                    }
                }
                if ($dnsOk) { break }
            }
        } catch {}
        if ($dnsOk) { if ($JSON) { $checks += @{ name = "DNS"; status = "pass" } } else { Write-Output "[PASS] DNS using a NordVPN resolver" }; $passCount++ }
        else { if ($JSON) { $checks += @{ name = "DNS"; status = "fail" } } else { Write-Output "[FAIL] DNS not using a NordVPN resolver on the OpenVPN adapter" }; $failCount++ }
    }

    $ipv6Known = $false
    $ipv6Ok = $false
    try {
        $ipv6Bindings = @(Get-NetAdapterBinding -ComponentID ms_tcpip6 -ErrorAction Stop | Where-Object { $_.Name -match '^(Ethernet|Wi-?Fi)' })
        $ipv6Known = $true
        if ($ipv6Bindings.Count -gt 0) {
            $ipv6Ok = $true
            foreach ($b in $ipv6Bindings) {
                if ($b.Enabled) {
                    $ipv6Ok = $false
                    break
                }
            }
        }
    } catch {}
    if (-not $ipv6Known -or $ipv6Bindings.Count -eq 0) {
        if ($JSON) { $checks += @{ name = "IPv6"; status = "skip" } } else { Write-Output "[SKIP] IPv6 adapter bindings could not be evaluated" }
    } elseif ($ipv6Ok) { if ($JSON) { $checks += @{ name = "IPv6"; status = "pass" } } else { Write-Output "[PASS] IPv6 disabled on Ethernet/WiFi adapters" }; $passCount++ }
    else { if ($JSON) { $checks += @{ name = "IPv6"; status = "fail" } } else { Write-Output "[FAIL] IPv6 is enabled on one or more Ethernet/WiFi adapters" }; $failCount++ }

    if (-not $managedVpnRunning) {
        if ($JSON) { $checks += @{ name = "Routes"; status = "skip" } } else { Write-Output "[SKIP] route check requires a running managed tunnel" }
    } else {
        $routesOk = Test-ManagedTunnelRoutes -ManagedProcesses $proc
        if ($routesOk) { if ($JSON) { $checks += @{ name = "Routes"; status = "pass" } } else { Write-Output "[PASS] VPN routes 0.0.0.0/1 and 128.0.0.0/1 present via the OpenVPN adapter" }; $passCount++ }
        else { if ($JSON) { $checks += @{ name = "Routes"; status = "fail" } } else { Write-Output "[FAIL] VPN routes not found in routing table" }; $failCount++ }
    }

    $lockOk = $true
    $existing = Get-LockPid
    if ($existing -and $existing -match '^\d+$') {
        if (-not (Test-LockOwnerActive -ProcessIdText $existing)) {
            $lockOk = $false
        }
    }
    if ($lockOk) { if ($JSON) { $checks += @{ name = "Lock file"; status = "pass" } } else { Write-Output "[PASS] Lock file is valid" }; $passCount++ }
    else { if ($JSON) { $checks += @{ name = "Lock file"; status = "fail" } } else { Write-Output "[FAIL] Lock file is stale (PID $existing)" }; $failCount++ }

    $blockedSites = @(
        @{ Name = "krunker.io"; Url = "https://krunker.io" },
        @{ Name = "chatgpt.com"; Url = "https://chatgpt.com" }
    )
    foreach ($s in $blockedSites) {
        try {
            $curlExe = Get-CurlExecutable
            if (-not $curlExe) { throw "curl is unavailable" }
            $nullDevice = if ($env:OS -eq 'Windows_NT') { 'NUL' } else { '/dev/null' }
            $code = & $curlExe -s -o $nullDevice -w "%{http_code}" --max-time 8 $s.Url 2>$null
            $code = "$code".Trim()
            if ($code -eq "200") {
                if ($JSON) { $checks += @{ name = $s.Name; status = "pass"; code = 200 } } else { Write-Output "[PASS] $($s.Name) returns 200 (accessible)" }
                $passCount++
            } elseif ($code -eq "403") {
                if ($JSON) { $checks += @{ name = $s.Name; status = "warn"; code = 403 } } else { Write-Output "[WARN] $($s.Name) returns 403 (VPN IP blocked by site)" }
                $passCount++
            } elseif ($code -eq "000") {
                if ($JSON) { $checks += @{ name = $s.Name; status = "fail" } } else { Write-Output "[WARN] $($s.Name) unreachable (connection failed)" }
                $failCount++
            } else {
                if ($JSON) { $checks += @{ name = $s.Name; status = "fail"; code = [int]$code } } else { Write-Output "[WARN] $($s.Name) returns $code" }
                $failCount++
            }
        } catch {
            if ($JSON) { $checks += @{ name = $s.Name; status = "fail" } } else { Write-Output "[WARN] $($s.Name) test failed" }
            $failCount++
        }
    }

    if ($JSON) {
        Write-Output (@{ pass = $passCount; fail = $failCount; checks = $checks } | ConvertTo-Json -Depth 3)
    } else {
        Write-Output ""
        Write-Output "Summary: $passCount passed, $failCount failed"
    }
    $script:LastHealthFailCount = $failCount
}

$readOnlyActions = @('status', 'state', 'check', 'list', 'monitor', 'health')
$requiresElevation = $Action -notin $readOnlyActions
if ($requiresElevation) {
    if ($env:OS -ne 'Windows_NT') {
        Write-Error "Tunnel mutation is supported only on Windows because this project controls OpenVPN and Windows network adapters directly." -ErrorAction Continue
        exit 1
    }
    $currentPrincipal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Error "Tunnel mutation requires an elevated PowerShell terminal because this project controls OpenVPN directly. Rerun as Administrator." -ErrorAction Continue
        exit 1
    }
}

if ($Action -in "disconnect","down","off","stop") { if (Disconnect-VPN) { exit 0 } else { exit 1 } }
if ($Action -in "status","state","check") { Status-VPN; return }

if ($Action -eq "list") {
    $files = Get-ChildItem "$configDir\*.ovpn" -Name -ErrorAction SilentlyContinue
    if (-not $files) { Write-Output "No configs found in $configDir"; return }
    $files | ForEach-Object { $_ -replace '\.ovpn$','' } | Sort-Object
    return
}

if ($Action -eq "monitor") {
    Write-Output "Use: nord monitor (from cmd.exe)"
    return
}

if ($Action -eq "health") {
    Health-Check
    if ($script:LastHealthFailCount -gt 0) { exit 1 }
    exit 0
}

if ($Action -eq "reconnect") {
    $lastData = Load-LastServer
    if (-not $lastData -or [string]::IsNullOrWhiteSpace($lastData.server) -or $lastData.server -match '[^\w-]') {
        Write-Error "No valid previous connection found. Connect first with: nord <server>" -ErrorAction Continue
        exit 1
    }
    $TCP = [bool]$lastData.tcp
    $suffix = if ($TCP) { "-tcp" } else { "" }
    $Action = $lastData.server
    $config = "$configDir\$Action$suffix.ovpn"
}

if (-not (Test-Path $authFile)) {
    Write-Error "Missing $authFile -- add your NordVPN service credentials" -ErrorAction Continue
    Write-Output "Get them: https://my.nordaccount.com > Services > NordVPN > Manual setup"
    exit 1
}

$auth = Get-Content $authFile -TotalCount 2 -ErrorAction SilentlyContinue
$auth = $auth | ForEach-Object { $_.TrimStart([char]0xFEFF) }
if ($auth.Count -lt 2 -or [string]::IsNullOrWhiteSpace($auth[0]) -or [string]::IsNullOrWhiteSpace($auth[1])) {
    Write-Error "auth.txt must have username on line 1 and password on line 2" -ErrorAction Continue
    exit 1
}
if ($auth[0] -eq "YOUR_NORDVPN_USERNAME") {
    Write-Error "Edit auth.txt with your real NordVPN service credentials (not your email)" -ErrorAction Continue
    Write-Output "Get them: https://my.nordaccount.com > Services > NordVPN > Manual setup"
    exit 1
}

if (-not (Test-Path $config)) {
    $available = Get-ChildItem "$configDir\*.ovpn" -Name -ErrorAction SilentlyContinue | ForEach-Object { $_ -replace '\.ovpn$','' } | Sort-Object
    if (-not $available) { $available = @("<none>") }
    Write-Output "Available: $($available -join ', ')"
    Write-Error "No config for '$Action'." -ErrorAction Continue
    exit 1
}

$openvpnPaths = @(
    "C:\Program Files\OpenVPN\bin\openvpn.exe",
    "C:\Program Files (x86)\OpenVPN\bin\openvpn.exe",
    "$homeDir\AppData\Local\OpenVPN\bin\openvpn.exe"
)
$openvpnExe = $null
foreach ($p in $openvpnPaths) { if (Test-Path $p) { $openvpnExe = $p; break } }
if (-not $openvpnExe) {
    $openvpnExe = Get-Command "openvpn.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
}
if (-not $openvpnExe) {
    Write-Error "OpenVPN not found. Install from https://openvpn.net/community-downloads/" -ErrorAction Continue
    exit 1
}

if (-not (Acquire-Lock)) { exit 1 }

try {
    if ($env:NORDVPN_AUTOMATION -eq '1') {
        $existingManaged = @(Get-ManagedOpenVpnProcesses)
        if ($existingManaged.Count -gt 0) {
            $existingState = Get-ManagedProcessState
            $existingSource = if ($existingState -and $existingState.source) { [string]$existingState.source } else { 'unknown' }
            if ($existingSource -ne 'automation') {
                Write-Output "Existing $existingSource managed VPN preserved; automation connect skipped"
                return
            }
        }
    }

    if (-not (Disconnect-VPN)) {
        Write-Error "Cannot replace the existing managed tunnel; aborting connect." -ErrorAction Continue
        exit 1
    }
    Start-Sleep -Seconds 2

    Write-Output "NordVPN -> $Action ..."
    $logFile = Join-Path "$homeDir\.nordvpn" ($Action + $suffix + ".log")

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $openvpnExe
    $psi.Arguments = "--config `"$config`" --auth-user-pass `"$authFile`" --log `"$logFile`" --auth-nocache --writepid `"$pidFile`""
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $psi.CreateNoWindow = $true
    $psi.UseShellExecute = $false

    $proc = [System.Diagnostics.Process]::Start($psi)
    if (-not $proc -or $proc.HasExited) {
        Write-Error "OpenVPN failed to start" -ErrorAction Continue
        exit 1
    }
    $connectionSource = if ($env:NORDVPN_AUTOMATION -eq '1') { 'automation' } else { 'manual' }
    if (-not (Save-ManagedProcessState -Process $proc -Source $connectionSource)) {
        try {
            if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit(2000) | Out-Null }
        } catch {}
        Write-Error "Could not record managed OpenVPN ownership state; aborting unsafe untracked tunnel." -ErrorAction Continue
        exit 1
    }

    $connected = $false
    $authFailed = $false
    $fatal = $false
    $lastSize = 0
    $checkInterval = 1
    $reader = $null

    for ($i = 0; $i -lt $Timeout; $i += $checkInterval) {
        Start-Sleep -Seconds $checkInterval
        if ($proc.HasExited) { break }
        if (Test-Path $logFile) {
            $currentSize = (Get-Item $logFile).Length
            if ($currentSize -gt $lastSize) {
                try {
                    if (-not $reader) {
                        $fs = [System.IO.FileStream]::new($logFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        $reader = [System.IO.StreamReader]::new($fs)
                    }
                    $reader.BaseStream.Seek($lastSize, [System.IO.SeekOrigin]::Begin) | Out-Null
                    while (-not $reader.EndOfStream) {
                        $text = $reader.ReadLine()
                        if ($text -match "Initialization Sequence Completed") { $connected = $true; break }
                        if ($text -match "AUTH_FAILED") { $authFailed = $true; break }
                        if ($text -match "FATAL:" -or $text -match "Exiting due to fatal error") { $fatal = $true; break }
                    }
                    $lastSize = $currentSize
                } catch {}
                if ($connected -or $authFailed -or $fatal) { break }
            }
        }
    }

    if ($authFailed) {
        Write-Error "Authentication failed. Update your credentials in $authFile" -ErrorAction Continue
        try {
            if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit(2000) | Out-Null }
        } catch {}
        Clear-ManagedProcessState
        exit 1
    }

    if ($connected) {
        Write-Output "Initialization Sequence Completed"
        Save-LastServer -Server $Action -WasTCP:$TCP
        Status-VPN
        exit 0
    } else {
        if (Test-Path $logFile) {
            $lastLines = Get-Content $logFile -Tail 3 -ErrorAction SilentlyContinue
            Write-Warning "Connection may have failed. Last log lines:"
            $lastLines | ForEach-Object { Write-Output "  $_" }
        }
        try {
            if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit(2000) | Out-Null }
        } catch {}
        Clear-ManagedProcessState
        Status-VPN
        exit 1
    }
}
finally {
    if ($reader) { $reader.Close() }
    Release-Lock
}
